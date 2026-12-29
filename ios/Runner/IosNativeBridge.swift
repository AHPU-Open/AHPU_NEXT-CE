import CFNetwork
import Flutter
import UIKit
import UserNotifications
import WebKit
import WidgetKit

/// AHPU Next iOS 原生通道桥接（与 lib/core/native/native_bridge.dart 对齐）。
///
/// 核心职责：
/// - P0：`getWebViewCookies` / `flushWebViewCookies`（支持读取 WKWebView HttpOnly Cookie）与 `openExternalUrl`；
/// - P1：`getSystemProxy` / `nativeHttpGet` / `nativeDownloadFile`（基于 URLSession 自动适配系统 VPN/代理）；
/// - P1：`syncReminders` / `requestNotificationPermission` / `openNotificationSettings`（UNUserNotificationCenter 未来 60 条提醒）；
/// - P1：`getAppIcon` / `setAppIcon`（8 款应用图标原地切换，模拟器 supportsAlternateIcons 为 false 时安全降级）；
/// - P1：`.ahputheme` 外部皮肤包导入与通知点击路由分发。
final class IosNativeBridge: NSObject, UNUserNotificationCenterDelegate {
  static let shared = IosNativeBridge()

  private static let channelName = "com.goesblank.ahpu_next/native"
  private static let reminderPrefix = "ahpu_rem_"
  private static let maxPendingReminders = 60
  private static let maxSkinImportBytes: Int64 = 25 * 1024 * 1024
  private static let maxHttpBodyBytes: Int = 2 * 1024 * 1024
  private static let maxDownloadBytes: Int64 = 200 * 1024 * 1024

  private let widgetSyncQueue = DispatchQueue(label: "com.goesblank.ahpu_next.widget_sync", qos: .utility)
  private let skinImportQueue = DispatchQueue(label: "com.goesblank.ahpu_next.skin_import", qos: .userInitiated)
  private let reminderSyncQueue = DispatchQueue(label: "com.goesblank.ahpu_next.reminders", qos: .utility)
  private var reminderSyncGen: Int = 0

  private var channel: FlutterMethodChannel?
  private var dartConsumedInitial: Bool = false
  private var pendingRoute: String?
  private var pendingSkinPath: String?

  private override init() {
    super.init()
  }

  /// 在 FlutterImplicitEngineDelegate.didInitializeImplicitFlutterEngine 中绑定通道。
  func attach(messenger: FlutterBinaryMessenger) {
    let methodChannel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: messenger
    )
    methodChannel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call: call, result: result)
    }
    channel = methodChannel
    UNUserNotificationCenter.current().delegate = self
  }

  /// 处理来自「文件」/ QQ / 微信「拷贝到 AHPU Next」的 `.ahputheme` 文件，
  /// 以及来自桌面小组件与灵动岛点击的 `ahpunext://` 深度链接。
  @discardableResult
  func handleIncomingUrl(_ url: URL) -> Bool {
    let incomingScheme = url.scheme?.lowercased() ?? ""
    if incomingScheme == "ahpunext" || incomingScheme == AhpuSharedStore.urlScheme.lowercased() {
      let host = (url.host ?? "").lowercased()
      switch host {
      case "electricity":
        handleIncomingRoute("/apps/electricity")
      case "exam", "exams":
        handleIncomingRoute("/apps/exams")
      default:
        handleIncomingRoute("/apps/timetable")
      }
      return true
    }
    guard url.isFileURL else { return false }
    let ext = url.pathExtension.lowercased()
    guard ext == "ahputheme" || ext == "zip" else { return false }

    skinImportQueue.async { [weak self] in
      let scoped = url.startAccessingSecurityScopedResource()
      defer {
        if scoped {
          url.stopAccessingSecurityScopedResource()
        }
      }

      do {
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size >= 4 && size <= Self.maxSkinImportBytes else { return }

        // 校验 ZIP 魔数 (PK\x03\x04)
        let fh = try FileHandle(forReadingFrom: url)
        let magic = fh.readData(ofLength: 4)
        try? fh.close()
        guard magic.count == 4,
              magic[0] == 0x50, magic[1] == 0x4B, magic[2] == 0x03, magic[3] == 0x04 else {
          return
        }

        let caches = try fm.url(
          for: .cachesDirectory,
          in: .userDomainMask,
          appropriateFor: nil,
          create: true
        )
        let dir = caches.appendingPathComponent("incoming_skins", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
          try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // 清理历史临时皮肤文件，仅保留最近 3 份
        if let existing = try? fm.contentsOfDirectory(
          at: dir,
          includingPropertiesForKeys: [.contentModificationDateKey],
          options: [.skipsHiddenFiles]
        ), existing.count > 3 {
          let sorted = existing.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
          }
          for old in sorted.dropFirst(3) {
            try? fm.removeItem(at: old)
          }
        }

        let safeName = url.lastPathComponent.isEmpty
          ? "skin_\(Int(Date().timeIntervalSince1970)).ahputheme"
          : url.lastPathComponent
        let dest = dir.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))_\(safeName)")
        if fm.fileExists(atPath: dest.path) {
          try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: url, to: dest)
        let path = dest.path
        DispatchQueue.main.async { [weak self] in
          guard let self = self else { return }
          if self.dartConsumedInitial, let ch = self.channel {
            ch.invokeMethod("onIncomingSkinFile", arguments: path)
          } else {
            self.pendingSkinPath = path
          }
        }
      } catch {
        // 忽略无效外部文件
      }
    }
    return true
  }

  /// 记录并向已挂载的 Flutter 引擎分发路由跳转（冷启动前暂存，就绪后单次直发防双触发）。
  func handleIncomingRoute(_ route: String) {
    let trimmed = route.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      if self.dartConsumedInitial, let ch = self.channel {
        ch.invokeMethod("onNavigateRoute", arguments: trimmed)
      } else {
        self.pendingRoute = trimmed
      }
    }
  }

  // MARK: - UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .sound, .list])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let route = (response.notification.request.content.userInfo["route"] as? String) ?? "/apps/timetable"
    handleIncomingRoute(route)
    completionHandler()
  }

  // MARK: - MethodChannel Dispatcher

  private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]

    switch call.method {
    case "consumePendingRoute":
      dartConsumedInitial = true
      let route = pendingRoute
      pendingRoute = nil
      result(route)

    case "consumePendingSkinPath":
      dartConsumedInitial = true
      let path = pendingSkinPath
      pendingSkinPath = nil
      result(path)

    case "getWebViewCookies":
      let urlStr = (args?["url"] as? String) ?? ""
      getWebViewCookies(urlString: urlStr, result: result)

    case "setWebViewCookies":
      let rawCookies = (args?["cookies"] as? [[String: Any]]) ?? []
      setWebViewCookies(rawCookies: rawCookies, result: result)

    case "clearWebViewCookies":
      clearWebViewCookies(result: result)

    case "flushWebViewCookies":
      result(true)

    case "openExternalUrl":
      let urlStr = (args?["url"] as? String) ?? ""
      openExternalUrl(urlString: urlStr, result: result)

    case "getPlatformInfo":
      let bid = Bundle.main.bundleIdentifier ?? ""
      result([
        "platform": "ios",
        "osVersion": UIDevice.current.systemVersion,
        "model": UIDevice.current.model,
        "packageName": bid,
        "bundleId": bid,
        "widgetStore": AhpuSharedStore.diagnosticInfo(),
      ])

    case "getSystemProxy":
      result(querySystemProxy())

    case "nativeHttpGet":
      nativeHttpGet(args: args ?? [:], result: result)

    case "nativeDownloadFile":
      nativeDownloadFile(args: args ?? [:], result: result)

    case "requestNotificationPermission":
      requestNotificationPermission(result: result)

    case "openNotificationSettings":
      openNotificationSettings(result: result)

    case "syncReminders":
      let payloadJson = (args?["payloadJson"] as? String) ?? ""
      syncReminders(payloadJson: payloadJson, result: result)

    case "getAppIcon":
      DispatchQueue.main.async {
        let name = UIApplication.shared.alternateIconName
        result((name == nil || name!.isEmpty) ? "default" : name!)
      }

    case "setAppIcon":
      let key = (args?["key"] as? String) ?? "default"
      setAppIcon(key: key, result: result)

    case "pickSkinFile", "pickImageFile":
      // 交由 Flutter 侧 file_picker (UIDocumentPickerViewController / PHPicker) 处理
      result(["ok": false, "unsupported": true])

    case "getLiveUpdateCapability":
      Task { @MainActor in
        IosLiveActivityController.shared.getCapability { cap in
          result(cap)
        }
      }

    case "getLiveUpdateStatus":
      Task { @MainActor in
        IosLiveActivityController.shared.getStatus { status in
          result(status)
        }
      }

    case "restoreLiveUpdate":
      Task { @MainActor in
        IosLiveActivityController.shared.restoreAndSync { status in
          result(status)
        }
      }

    case "openLiveUpdateSettings":
      openNotificationSettings(result: result)

    case "previewLiveUpdate":
      let scenario = (args?["scenario"] as? String) ?? "class_upcoming"
      let useReal = (args?["useRealSchedule"] as? Bool) ?? false
      Task { @MainActor in
        IosLiveActivityController.shared.preview(scenario: scenario, useRealSchedule: useReal) { ok in
          result(ok)
        }
      }

    case "syncWidgets":
      let payloadJson = (args?["payloadJson"] as? String) ?? ""
      if !payloadJson.isEmpty {
        widgetSyncQueue.async {
          AhpuSharedStore.savePayload(payloadJson)
          WidgetCenter.shared.reloadTimelines(ofKind: "AhpuTimetableWidget")
          WidgetCenter.shared.reloadTimelines(ofKind: "AhpuWeekTimetableWidget")
          Task { @MainActor in
            IosLiveActivityController.shared.syncFromPayload(payloadJson)
            result(true)
          }
        }
      } else {
        result(false)
      }

    case "pinWidget":
      result("manual")

    case "openExactAlarmSettings",
         "openBatterySettings",
         "canRequestPackageInstalls",
         "openInstallUnknownAppsSettings",
         "installApk",
         "updateDownloadNotification":
      result(false)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - WKWebView HttpOnly Cookie Reader

  private func getWebViewCookies(urlString: String, result: @escaping FlutterResult) {
    guard let url = URL(string: urlString), let host = url.host?.lowercased(), !host.isEmpty else {
      result("")
      return
    }
    let isHttps = url.scheme?.lowercased() == "https"
    let reqPath = url.path.isEmpty ? "/" : url.path
    let now = Date()

    DispatchQueue.main.async {
      WKWebsiteDataStore.default().httpCookieStore.getAllCookies { wkCookies in
        var orderedNames: [String] = []
        var valueMap: [String: String] = [:]

        func collect(_ cookies: [HTTPCookie]) {
          // 按 path 长度升序插入，使更具体的长路径 Cookie 按 RFC 6265 优先覆盖短路径
          let sorted = cookies.sorted { $0.path.count < $1.path.count }
          for cookie in sorted {
            if let exp = cookie.expiresDate, exp <= now { continue }
            if cookie.isSecure && !isHttps { continue }
            if !Self.cookieDomainMatches(cookieDomain: cookie.domain, requestHost: host) { continue }
            if !Self.cookiePathMatches(cookiePath: cookie.path, requestPath: reqPath) { continue }
            if valueMap[cookie.name] == nil {
              orderedNames.append(cookie.name)
            }
            valueMap[cookie.name] = cookie.value
          }
        }

        collect(wkCookies)
        if let allShared = HTTPCookieStorage.shared.cookies {
          for cookie in allShared where valueMap[cookie.name] == nil {
            if let exp = cookie.expiresDate, exp <= now { continue }
            if cookie.isSecure && !isHttps { continue }
            if !Self.cookieDomainMatches(cookieDomain: cookie.domain, requestHost: host) { continue }
            if !Self.cookiePathMatches(cookiePath: cookie.path, requestPath: reqPath) { continue }
            orderedNames.append(cookie.name)
            valueMap[cookie.name] = cookie.value
          }
        }

        let header = orderedNames
          .compactMap { name -> String? in
            guard let val = valueMap[name] else { return nil }
            return "\(name)=\(val)"
          }
          .joined(separator: "; ")
        result(header)
      }
    }
  }

  /// 通过原生 WKHTTPCookieStore 与 HTTPCookieStorage 批量写入完整 HTTPCookie（支持 Secure/Domain/Path/Expires）。
  private func setWebViewCookies(rawCookies: [[String: Any]], result: @escaping FlutterResult) {
    if rawCookies.isEmpty {
      result(true)
      return
    }
    var built: [HTTPCookie] = []
    for item in rawCookies {
      guard let name = item["name"] as? String, !name.isEmpty,
            let value = item["value"] as? String,
            let rawDomain = item["domain"] as? String, !rawDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        continue
      }
      let domain = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines)
      let rawPath = (item["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let path = (rawPath == nil || rawPath!.isEmpty) ? "/" : rawPath!
      let secure = (item["secure"] as? Bool) ?? false

      var props: [HTTPCookiePropertyKey: Any] = [
        .name: name,
        .value: value,
        .domain: domain,
        .path: path,
      ]
      if secure {
        props[.secure] = "TRUE"
      }
      if let expMs = (item["expiresEpochMs"] as? NSNumber)?.doubleValue, expMs > 0 {
        props[.expires] = Date(timeIntervalSince1970: expMs / 1000.0)
      }
      if let cookie = HTTPCookie(properties: props) {
        built.append(cookie)
      }
    }

    if built.isEmpty {
      result(true)
      return
    }

    DispatchQueue.main.async {
      let wkStore = WKWebsiteDataStore.default().httpCookieStore
      let group = DispatchGroup()
      for cookie in built {
        HTTPCookieStorage.shared.setCookie(cookie)
        group.enter()
        wkStore.setCookie(cookie) {
          group.leave()
        }
      }
      group.notify(queue: .main) {
        result(true)
      }
    }
  }

  /// 完整清空 WKHTTPCookieStore 与 HTTPCookieStorage.shared，防止切换账号残留旧 CAS 票据。
  private func clearWebViewCookies(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      if let shared = HTTPCookieStorage.shared.cookies {
        for c in shared {
          HTTPCookieStorage.shared.deleteCookie(c)
        }
      }
      let wkStore = WKWebsiteDataStore.default().httpCookieStore
      wkStore.getAllCookies { cookies in
        let group = DispatchGroup()
        for cookie in cookies {
          group.enter()
          wkStore.delete(cookie) {
            group.leave()
          }
        }
        group.notify(queue: .main) {
          result(true)
        }
      }
    }
  }

  private static func cookieDomainMatches(cookieDomain: String, requestHost: String) -> Bool {
    let raw = cookieDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if raw.isEmpty { return false }
    let normalized = raw.hasPrefix(".") ? String(raw.dropFirst()) : raw
    if requestHost == normalized { return true }
    return requestHost.hasSuffix(".\(normalized)")
  }

  private static func cookiePathMatches(cookiePath: String, requestPath: String) -> Bool {
    let cPath = cookiePath.isEmpty ? "/" : cookiePath
    if cPath == "/" { return true }
    if requestPath == cPath { return true }
    let prefix = cPath.hasSuffix("/") ? cPath : "\(cPath)/"
    return requestPath.hasPrefix(prefix)
  }

  // MARK: - External URL & App Icon

  private func openExternalUrl(urlString: String, result: @escaping FlutterResult) {
    let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed),
          let scheme = url.scheme?.lowercased(),
          ["https", "http", "mqqapi", "mqqopensdkapi", "altstore", "sidestore"].contains(scheme) else {
      result(false)
      return
    }
    DispatchQueue.main.async {
      UIApplication.shared.open(url, options: [:]) { ok in
        result(ok)
      }
    }
  }

  private func setAppIcon(key: String, result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard UIApplication.shared.supportsAlternateIcons else {
        result(false)
        return
      }
      let target: String? = (key.isEmpty || key == "default") ? nil : key
      UIApplication.shared.setAlternateIconName(target) { error in
        result(error == nil)
      }
    }
  }

  // MARK: - System Proxy & Native URLSession HTTP / Download

  private func querySystemProxy() -> [String: Any] {
    var host = ""
    var port = 0
    var isPac = false

    if let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] {
      if let pacEnable = raw[kCFNetworkProxiesProxyAutoConfigEnable as String] as? Int, pacEnable == 1 {
        isPac = true
      }
      if let httpEnable = raw[kCFNetworkProxiesHTTPEnable as String] as? Int, httpEnable == 1 {
        host = (raw[kCFNetworkProxiesHTTPProxy as String] as? String) ?? ""
        port = (raw[kCFNetworkProxiesHTTPPort as String] as? Int) ?? 0
      } else if let httpsEnable = raw["HTTPSEnable"] as? Int, httpsEnable == 1 {
        host = (raw["HTTPSProxy"] as? String) ?? ""
        port = (raw["HTTPSPort"] as? Int) ?? 0
      }
      if host.lowercased() == "localhost" {
        host = "127.0.0.1"
      }
    }

    return [
      "host": host,
      "port": port,
      "hasVpn": hasActiveTunnelInterface(),
      "isPac": isPac,
    ]
  }

  private func hasActiveTunnelInterface() -> Bool {
    // 读取 CFNetworkCopySystemProxySettings()["__SCOPED__"] 区分真实活跃 VPN 隧道与系统常驻 utun/运营商 Wi-Fi 通话 ipsec0
    guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
          let scoped = settings["__SCOPED__"] as? [String: Any] else {
      return false
    }
    for key in scoped.keys {
      let lower = key.lowercased()
      if lower.contains("tap")
          || lower.contains("tun")
          || lower.contains("ppp")
          || lower.contains("utun") {
        return true
      }
    }
    return false
  }

  private final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      guard let nextUrl = request.url,
            let nextScheme = nextUrl.scheme?.lowercased(),
            nextScheme == "https" || nextScheme == "http" else {
        completionHandler(nil)
        return
      }
      // 阻止 HTTPS -> HTTP 协议降级重定向
      let origScheme = task.originalRequest?.url?.scheme?.lowercased() ?? ""
      if origScheme == "https" && nextScheme == "http" {
        completionHandler(nil)
        return
      }
      var sanitized = request
      let origHost = response.url?.host?.lowercased() ?? ""
      let nextHost = nextUrl.host?.lowercased() ?? ""
      if !origHost.isEmpty && origHost != nextHost {
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
      }
      completionHandler(sanitized)
    }
  }

  private func isPathInsideAllowedSandboxDirs(_ savePath: String) -> Bool {
    let fm = FileManager.default
    let targetPath = URL(fileURLWithPath: savePath).standardizedFileURL.resolvingSymlinksInPath().path
    let roots = [
      try? fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false),
      try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false),
      fm.temporaryDirectory,
    ].compactMap { $0?.standardizedFileURL.resolvingSymlinksInPath().path }
    return roots.contains { root in
      targetPath.hasPrefix(root + "/")
    }
  }

  private func nativeHttpGet(args: [String: Any], result: @escaping FlutterResult) {
    guard let urlStr = args["url"] as? String,
          let url = URL(string: urlStr),
          let scheme = url.scheme?.lowercased(),
          scheme == "https" || scheme == "http" else {
      result(["statusCode": 0, "body": "", "error": "invalid_url", "route": "ios_urlsession", "elapsedMs": 0])
      return
    }
    let timeoutMs = (args["timeoutMs"] as? NSNumber)?.doubleValue ?? 6000.0
    let timeoutSec = min(25.0, max(2.0, timeoutMs / 1000.0))
    let headers = (args["headers"] as? [String: String]) ?? [:]
    let proxyMode = ((args["proxyMode"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeoutSec
    config.timeoutIntervalForResource = timeoutSec * 1.5
    if proxyMode == "direct" {
      config.connectionProxyDictionary = [:]
    }
    let redirectDelegate = SafeRedirectDelegate()
    let session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)

    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSec)
    request.httpMethod = "GET"
    for (k, v) in headers {
      request.setValue(v, forHTTPHeaderField: k)
    }

    let started = Date()
    let task = session.dataTask(with: request) { data, response, error in
      let elapsedMs = Int(Date().timeIntervalSince(started) * 1000.0)
      defer { session.finishTasksAndInvalidate() }
      if let error = error {
        DispatchQueue.main.async {
          result([
            "statusCode": 0,
            "body": "",
            "error": error.localizedDescription,
            "route": proxyMode == "direct" ? "ios_direct" : "ios_urlsession",
            "elapsedMs": elapsedMs,
          ])
        }
        return
      }
      if let data = data, data.count > Self.maxHttpBodyBytes {
        DispatchQueue.main.async {
          result([
            "statusCode": 0,
            "body": "",
            "error": "response_too_large",
            "route": proxyMode == "direct" ? "ios_direct" : "ios_urlsession",
            "elapsedMs": elapsedMs,
          ])
        }
        return
      }
      let http = response as? HTTPURLResponse
      let status = http?.statusCode ?? 0
      let finalUrl = http?.url?.absoluteString ?? urlStr
      let body: String
      if let data = data {
        body = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
      } else {
        body = ""
      }
      DispatchQueue.main.async {
        result([
          "statusCode": status,
          "body": body,
          "finalUrl": finalUrl,
          "route": proxyMode == "direct" ? "ios_direct" : "ios_urlsession",
          "elapsedMs": elapsedMs,
        ])
      }
    }
    task.resume()
  }

  private func nativeDownloadFile(args: [String: Any], result: @escaping FlutterResult) {
    guard let urlStr = args["url"] as? String,
          let url = URL(string: urlStr),
          let scheme = url.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          let savePath = args["savePath"] as? String,
          !savePath.isEmpty,
          isPathInsideAllowedSandboxDirs(savePath) else {
      result(["ok": false, "bytes": 0, "route": "ios_urlsession", "error": "invalid_args"])
      return
    }
    let timeoutMs = (args["timeoutMs"] as? NSNumber)?.doubleValue ?? 120000.0
    let timeoutSec = min(300.0, max(5.0, timeoutMs / 1000.0))
    let headers = (args["headers"] as? [String: String]) ?? [:]

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = min(timeoutSec, 30.0)
    config.timeoutIntervalForResource = timeoutSec
    let redirectDelegate = SafeRedirectDelegate()
    let session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)

    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSec)
    request.httpMethod = "GET"
    for (k, v) in headers {
      request.setValue(v, forHTTPHeaderField: k)
    }

    let task = session.downloadTask(with: request) { tempUrl, response, error in
      defer { session.finishTasksAndInvalidate() }
      if let error = error {
        DispatchQueue.main.async {
          result(["ok": false, "bytes": 0, "route": "ios_urlsession", "error": error.localizedDescription])
        }
        return
      }
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        DispatchQueue.main.async {
          result(["ok": false, "bytes": 0, "route": "ios_urlsession", "error": "HTTP \(http.statusCode)"])
        }
        return
      }
      guard let tempUrl = tempUrl else {
        DispatchQueue.main.async {
          result(["ok": false, "bytes": 0, "route": "ios_urlsession", "error": "empty_temp_file"])
        }
        return
      }
      do {
        let fm = FileManager.default
        let tempAttrs = try fm.attributesOfItem(atPath: tempUrl.path)
        let tempSize = (tempAttrs[.size] as? NSNumber)?.int64Value ?? 0
        guard tempSize <= Self.maxDownloadBytes else {
          try? fm.removeItem(at: tempUrl)
          DispatchQueue.main.async {
            result(["ok": false, "bytes": 0, "route": "ios_urlsession", "error": "file_too_large"])
          }
          return
        }
        let destUrl = URL(fileURLWithPath: savePath)
        let parent = destUrl.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
          try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        if fm.fileExists(atPath: destUrl.path) {
          try fm.removeItem(at: destUrl)
        }
        try fm.moveItem(at: tempUrl, to: destUrl)
        let attrs = try fm.attributesOfItem(atPath: destUrl.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        DispatchQueue.main.async {
          result(["ok": true, "bytes": size, "route": "ios_urlsession"])
        }
      } catch {
        DispatchQueue.main.async {
          result(["ok": false, "bytes": 0, "route": "ios_urlsession", "error": error.localizedDescription])
        }
      }
    }
    task.resume()
  }

  // MARK: - Local Reminders (UNUserNotificationCenter)

  private func requestNotificationPermission(result: @escaping FlutterResult) {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
      DispatchQueue.main.async {
        result(granted)
      }
    }
  }

  private func openNotificationSettings(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      let targetStr: String
      if #available(iOS 16.0, *) {
        targetStr = UIApplication.openNotificationSettingsURLString
      } else {
        targetStr = UIApplication.openSettingsURLString
      }
      guard let url = URL(string: targetStr) else {
        result(false)
        return
      }
      UIApplication.shared.open(url, options: [:]) { ok in
        result(ok)
      }
    }
  }

  private func syncReminders(payloadJson: String, result: @escaping FlutterResult) {
    guard let data = payloadJson.data(using: .utf8),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      result(false)
      return
    }
    let enabled = (root["enabled"] as? Bool) ?? false
    let rawAlarms = (root["alarms"] as? [[String: Any]]) ?? []
    let center = UNUserNotificationCenter.current()

    reminderSyncQueue.async { [weak self] in
      guard let self = self else { return }
      self.reminderSyncGen += 1
      let myGen = self.reminderSyncGen
      let sem = DispatchSemaphore(value: 0)
      var pendingIds: [String] = []
      center.getPendingNotificationRequests { requests in
        pendingIds = requests.map(\.identifier).filter { $0.hasPrefix(Self.reminderPrefix) }
        sem.signal()
      }
      sem.wait()
      guard myGen == self.reminderSyncGen else {
        DispatchQueue.main.async { result(true) }
        return
      }
      if !pendingIds.isEmpty {
        center.removePendingNotificationRequests(withIdentifiers: pendingIds)
      }

      guard enabled else {
        DispatchQueue.main.async { result(true) }
        return
      }

      let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
      struct AlarmSpec {
        let id: Int
        let triggerAtMs: Int64
        let title: String
        let body: String
      }

      let upcoming = rawAlarms
        .compactMap { item -> AlarmSpec? in
          guard let triggerMs = (item["triggerAtMs"] as? NSNumber)?.int64Value,
                triggerMs > nowMs + 1000 else {
            return nil
          }
          let id = (item["id"] as? NSNumber)?.intValue ?? Int(triggerMs % 1_000_000)
          let title = (item["title"] as? String) ?? "上课提醒"
          let body = (item["body"] as? String) ?? ""
          return AlarmSpec(id: id, triggerAtMs: triggerMs, title: title, body: body)
        }
        .sorted { $0.triggerAtMs < $1.triggerAtMs }
        .prefix(Self.maxPendingReminders)

      let calendar = Calendar.current
      let group = DispatchGroup()
      for alarm in upcoming {
        let fireDate = Date(timeIntervalSince1970: TimeInterval(alarm.triggerAtMs) / 1000.0)
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
        let content = UNMutableNotificationContent()
        content.title = alarm.title
        content.body = alarm.body
        content.sound = .default
        content.userInfo = ["route": "/apps/timetable"]

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let req = UNNotificationRequest(
          identifier: "\(Self.reminderPrefix)\(alarm.id)_\(alarm.triggerAtMs)",
          content: content,
          trigger: trigger
        )
        group.enter()
        center.add(req) { _ in group.leave() }
      }

      group.wait()
      DispatchQueue.main.async {
        result(true)
      }
    }
  }
}
