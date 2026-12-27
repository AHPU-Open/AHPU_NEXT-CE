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

  private var channel: FlutterMethodChannel?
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
    if url.scheme?.lowercased() == "ahpunext" {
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

    let scoped = url.startAccessingSecurityScopedResource()
    defer {
      if scoped {
        url.stopAccessingSecurityScopedResource()
      }
    }

    do {
      let fm = FileManager.default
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
        self.pendingSkinPath = path
        self.channel?.invokeMethod("onIncomingSkinFile", arguments: path)
      }
      return true
    } catch {
      return false
    }
  }

  /// 记录并向已挂载的 Flutter 引擎分发路由跳转。
  func handleIncomingRoute(_ route: String) {
    let trimmed = route.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.pendingRoute = trimmed
      self.channel?.invokeMethod("onNavigateRoute", arguments: trimmed)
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
      let route = pendingRoute
      pendingRoute = nil
      result(route)

    case "consumePendingSkinPath":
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
      result([
        "platform": "ios",
        "osVersion": UIDevice.current.systemVersion,
        "model": UIDevice.current.model,
        "bundleId": Bundle.main.bundleIdentifier ?? "",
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
      IosLiveActivityController.shared.getCapability { cap in
        result(cap)
      }

    case "getLiveUpdateStatus":
      IosLiveActivityController.shared.getStatus { status in
        result(status)
      }

    case "restoreLiveUpdate":
      IosLiveActivityController.shared.restoreAndSync { status in
        result(status)
      }

    case "openLiveUpdateSettings":
      openNotificationSettings(result: result)

    case "previewLiveUpdate":
      let scenario = (args?["scenario"] as? String) ?? "class_upcoming"
      let useReal = (args?["useRealSchedule"] as? Bool) ?? false
      IosLiveActivityController.shared.preview(scenario: scenario, useRealSchedule: useReal) { ok in
        result(ok)
      }

    case "syncWidgets":
      let payloadJson = (args?["payloadJson"] as? String) ?? ""
      if !payloadJson.isEmpty {
        AhpuSharedStore.savePayload(payloadJson)
        WidgetCenter.shared.reloadTimelines(ofKind: "AhpuTimetableWidget")
        WidgetCenter.shared.reloadTimelines(ofKind: "AhpuWeekTimetableWidget")
        WidgetCenter.shared.reloadAllTimelines()
        IosLiveActivityController.shared.syncFromPayload(payloadJson)
        result(true)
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
          for cookie in cookies {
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
    guard let url = URL(string: trimmed) else {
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
    // 读取 CFNetworkCopySystemProxySettings()["__SCOPED__"] 区分真实活跃 VPN 隧道与系统常驻 utun0/1/2
    // （避免 iCloud 私密中继 / Wi-Fi 通话 / 接力导致无 VPN 时恒报 hasVpn = true）。
    guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any],
          let scoped = settings["__SCOPED__"] as? [String: Any] else {
      return false
    }
    for key in scoped.keys {
      let lower = key.lowercased()
      if lower.contains("tap")
          || lower.contains("tun")
          || lower.contains("ppp")
          || lower.contains("ipsec")
          || lower.contains("utun") {
        return true
      }
    }
    return false
  }

  private func nativeHttpGet(args: [String: Any], result: @escaping FlutterResult) {
    guard let urlStr = args["url"] as? String, let url = URL(string: urlStr) else {
      result(["statusCode": 0, "body": "", "error": "invalid_url", "route": "ios_urlsession", "elapsedMs": 0])
      return
    }
    let timeoutMs = (args["timeoutMs"] as? NSNumber)?.doubleValue ?? 6000.0
    let timeoutSec = max(2.0, timeoutMs / 1000.0)
    let headers = (args["headers"] as? [String: String]) ?? [:]

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeoutSec
    config.timeoutIntervalForResource = timeoutSec * 1.5
    let session = URLSession(configuration: config)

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
            "route": "ios_urlsession",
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
          "route": "ios_urlsession",
          "elapsedMs": elapsedMs,
        ])
      }
    }
    task.resume()
  }

  private func nativeDownloadFile(args: [String: Any], result: @escaping FlutterResult) {
    guard let urlStr = args["url"] as? String,
          let url = URL(string: urlStr),
          let savePath = args["savePath"] as? String,
          !savePath.isEmpty else {
      result(["ok": false, "bytes": 0, "route": "ios_urlsession", "error": "invalid_args"])
      return
    }
    let timeoutMs = (args["timeoutMs"] as? NSNumber)?.doubleValue ?? 120000.0
    let timeoutSec = max(10.0, timeoutMs / 1000.0)
    let headers = (args["headers"] as? [String: String]) ?? [:]

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = min(timeoutSec, 30.0)
    config.timeoutIntervalForResource = timeoutSec
    let session = URLSession(configuration: config)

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

    center.getPendingNotificationRequests { requests in
      let oldIds = requests.map(\.identifier).filter { $0.hasPrefix(Self.reminderPrefix) }
      if !oldIds.isEmpty {
        center.removePendingNotificationRequests(withIdentifiers: oldIds)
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

      group.notify(queue: .main) {
        result(true)
      }
    }
  }
}
