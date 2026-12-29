import Foundation

#if canImport(UIKit)
import ImageIO
import UIKit
#endif

#if canImport(ActivityKit)
import ActivityKit
#endif

/// AHPU Next 主 App 与 WidgetKit / ActivityKit 扩展共享存储层。
///
/// 关键兼容性设计：
/// 1. 优先读取 `Info.plist` 中的 `ALTAppGroups`（由 SideStore / AltStore / SideInstaller 重签时动态注入），
///    再回退至标准 `group.com.goesblank.ahpu-next`（付费开发者 / TrollStore / 模拟器），
///    最后安全降级到 `UserDefaults.standard`，彻底避免免费侧载下 `containerURL == nil` 导致的白屏或崩溃。
/// 2. 皮肤壁纸/贴纸/头像由主 App 预压缩后再写入共享容器（壁纸 ≤480px、贴纸 ≤120px、头像 ≤96px），
///    严守 WidgetKit 扩展 30 MB 内存红线。
enum AhpuSharedStore {
  static let defaultGroupId = "group.com.goesblank.ahpu-next"
  private static let payloadKey = "ahpu_widget_payload_json"
  private static let dismissedKey = "ahpu_live_dismissed_key"
  private static let payloadFilename = "ahpu_widget_payload.json"
  static let skinBgFilename = "ahpu_skin_bg.jpg"
  static let skinStickerFilename = "ahpu_skin_sticker.png"
  static let skinAvatarFilename = "ahpu_skin_avatar.png"

  private static func hostAppBundle() -> Bundle? {
    if Bundle.main.bundleURL.pathExtension.lowercased() == "appex" {
      let hostAppUrl = Bundle.main.bundleURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
      return Bundle(url: hostAppUrl)
    }
    return Bundle.main
  }

  /// 当前风味（官方版 / 社区版 CE）对应的 URL Scheme（优先读 Info.plist `CFBundleURLTypes`）。
  static var urlScheme: String {
    if let urlTypes = hostAppBundle()?.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] {
      for item in urlTypes {
        if let schemes = item["CFBundleURLSchemes"] as? [String],
           let first = schemes.first?.trimmingCharacters(in: .whitespacesAndNewlines),
           !first.isEmpty {
          return first
        }
      }
    }
    return "ahpunext"
  }

  /// 当前风味展示名（如 `AHPU Next` 或 `AHPU Next CE`）。
  static var appDisplayName: String {
    if let name = hostAppBundle()?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String {
      let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    return "AHPU Next"
  }

  /// 收集全部候选 App Group ID：
  /// 1. 当前 Bundle（主 App 或扩展自身）的 `ALTAppGroups`；
  /// 2. 若运行在 `.appex` 扩展内，同步读取宿主 `Runner.app` 的 `ALTAppGroups`
  ///    （SideStore / AltStore / SideInstaller 重签时可能仅改写主 App 的 Info.plist）；
  /// 3. 仅当未声明任何 `ALTAppGroups` 时回落默认 `group.com.goesblank.ahpu-next`（防 CE 污染本体容器）。
  static func candidateAppGroupIds() -> [String] {
    var candidates: [String] = []
    func appendGroups(from bundle: Bundle?) {
      guard let groups = bundle?.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] else {
        return
      }
      for raw in groups {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !candidates.contains(trimmed) {
          candidates.append(trimmed)
        }
      }
    }

    appendGroups(from: Bundle.main)

    // 扩展位于 Runner.app/PlugIns/AhpuWidgetExtension.appex，回溯两级读取宿主 App Info.plist
    if Bundle.main.bundleURL.pathExtension.lowercased() == "appex" {
      appendGroups(from: hostAppBundle())
    }

    if candidates.isEmpty {
      candidates.append(defaultGroupId)
    }
    return candidates
  }

  static func activeAppGroupId() -> String? {
    for gid in candidateAppGroupIds() {
      if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: gid) != nil {
        return gid
      }
    }
    return nil
  }

  static func containerURL() -> URL? {
    guard let gid = activeAppGroupId() else { return nil }
    return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: gid)
  }

  static func defaults() -> UserDefaults {
    if let gid = activeAppGroupId(), let suite = UserDefaults(suiteName: gid) {
      return suite
    }
    for gid in candidateAppGroupIds() {
      if let suite = UserDefaults(suiteName: gid) {
        return suite
      }
    }
    return UserDefaults.standard
  }

  static func savePayload(_ json: String) {
    // 1) 写入共享容器文件（跨进程零 cfprefsd 缓存延迟）
    if let dir = containerURL() {
      let file = dir.appendingPathComponent(payloadFilename)
      try? json.data(using: .utf8)?.write(to: file, options: .atomic)
    }
    // 2) 仅写入当前有效 App Group suite（或首选候选）与本进程标准存储，避免 CE 跨风味污染与 cfprefsd 报错
    if let targetGid = activeAppGroupId() ?? candidateAppGroupIds().first,
       let suite = UserDefaults(suiteName: targetGid) {
      suite.set(json, forKey: payloadKey)
    }
    UserDefaults.standard.set(json, forKey: payloadKey)
    #if canImport(UIKit)
    syncSkinVisualAssets(fromPayloadJson: json)
    #endif
  }

  static func loadPayload() -> String? {
    // 1) 优先读取共享容器 JSON 文件
    if let dir = containerURL() {
      let file = dir.appendingPathComponent(payloadFilename)
      if let data = try? Data(contentsOf: file),
         let text = String(data: data, encoding: .utf8),
         !text.isEmpty {
        return text
      }
    }
    // 2) 依次检索全部候选 App Group UserDefaults suite
    for gid in candidateAppGroupIds() {
      if let suite = UserDefaults(suiteName: gid),
         let text = suite.string(forKey: payloadKey),
         !text.isEmpty {
        return text
      }
    }
    // 3) 兜底回退当前进程标准存储
    if let text = UserDefaults.standard.string(forKey: payloadKey), !text.isEmpty {
      return text
    }
    return nil
  }

  static func diagnosticInfo() -> [String: Any] {
    let active = activeAppGroupId()
    let dir = containerURL()
    let fileExists = dir.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(payloadFilename).path) } ?? false
    let payload = loadPayload()
    return [
      "activeGroupId": active ?? "",
      "candidates": candidateAppGroupIds(),
      "hasContainer": dir != nil,
      "hasPayloadFile": fileExists,
      "hasPayload": payload != nil,
      "payloadBytes": payload?.utf8.count ?? 0,
    ]
  }

  static func getDismissedEventKey() -> String {
    defaults().string(forKey: dismissedKey) ?? ""
  }

  static func setDismissedEventKey(_ key: String) {
    if key.isEmpty {
      defaults().removeObject(forKey: dismissedKey)
    } else {
      defaults().set(key, forKey: dismissedKey)
    }
  }

  #if canImport(UIKit)
  static func loadSharedImage(filename: String) -> UIImage? {
    guard let dir = containerURL() else { return nil }
    let file = dir.appendingPathComponent(filename)
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return UIImage(contentsOfFile: file.path)
  }

  private static var cachedAssetSignatures: [String: String] = [:]

  private static func syncSkinVisualAssets(fromPayloadJson json: String) {
    guard let dir = containerURL(),
          let data = json.data(using: .utf8),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return
    }
    let skin = (root["skin"] as? [String: Any]) ?? [:]
    let bgPath = (skin["backgroundPath"] as? String) ?? ""
    let stickerPath = (skin["stickerPath"] as? String) ?? ""

    writeScaledAsset(sourcePath: bgPath, dest: dir.appendingPathComponent(skinBgFilename), maxSide: 480, asJpeg: true)
    writeScaledAsset(sourcePath: stickerPath, dest: dir.appendingPathComponent(skinStickerFilename), maxSide: 120, asJpeg: false)
  }

  private static func writeScaledAsset(sourcePath: String, dest: URL, maxSide: CGFloat, asJpeg: Bool) {
    let fm = FileManager.default
    let trimmed = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, fm.fileExists(atPath: trimmed) else {
      cachedAssetSignatures.removeValue(forKey: dest.lastPathComponent)
      try? fm.removeItem(at: dest)
      return
    }
    // 按 (path, size, mtime) 签名跳过未变化的重复重编码，消除热同步 I/O 抖动
    let attrs = try? fm.attributesOfItem(atPath: trimmed)
    let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let sig = "\(trimmed)|\(fileSize)|\(Int64(mtime))"
    if cachedAssetSignatures[dest.lastPathComponent] == sig && fm.fileExists(atPath: dest.path) {
      return
    }

    // 使用 ImageIO 直接解码缩略图，峰值内存从 48 MB（4K RGBA）压降至 ~1.5 MB
    let srcUrl = URL(fileURLWithPath: trimmed)
    guard let imgSource = CGImageSourceCreateWithURL(srcUrl as CFURL, nil) else {
      return
    }
    let thumbOpts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Int(maxSide),
    ]
    guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(imgSource, 0, thumbOpts as CFDictionary) else {
      return
    }
    let thumbImage = UIImage(cgImage: cgThumb)
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1.0
    format.opaque = asJpeg
    if #available(iOS 12.0, *) {
      format.preferredRange = .standard
    }
    let targetSize = CGSize(width: max(1, CGFloat(cgThumb.width)), height: max(1, CGFloat(cgThumb.height)))
    let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
      thumbImage.draw(in: CGRect(origin: .zero, size: targetSize))
    }
    let outData = asJpeg ? rendered.jpegData(compressionQuality: 0.82) : rendered.pngData()
    if let outData = outData {
      if (try? outData.write(to: dest, options: .atomic)) != nil {
        cachedAssetSignatures[dest.lastPathComponent] = sig
      }
    }
  }
  #endif
}

// MARK: - Shared Payload Models (100% Aligned with lib/app/widget_sync.dart)

struct AhpuWidgetCourse: Hashable {
  let name: String
  let room: String
  let teacher: String
  let startNode: Int
  let endNode: Int
  let startTime: String
  let endTime: String
  let timeRange: String
  let startMinutes: Int
  let endMinutes: Int
  let colorIndex: Int
  let isEndingCourse: Bool

  /// 兼容旧调用点别名
  var startMin: Int { startMinutes }
  var endMin: Int { endMinutes }

  var nodeText: String {
    guard startNode > 0 && endNode > 0 else { return "" }
    return startNode == endNode ? "第\(startNode)节" : "第\(startNode)-\(endNode)节"
  }

  var compactNodeText: String {
    guard startNode > 0 && endNode > 0 else { return "" }
    return startNode == endNode ? "\(startNode)节" : "\(startNode)-\(endNode)节"
  }

  var displayStartTime: String {
    if !startTime.isEmpty { return startTime }
    return String(format: "%02d:%02d", startMinutes / 60, startMinutes % 60)
  }

  var displayEndTime: String {
    if !endTime.isEmpty { return endTime }
    return String(format: "%02d:%02d", endMinutes / 60, endMinutes % 60)
  }

  var displayTimeRange: String {
    if !timeRange.isEmpty { return timeRange }
    return "\(displayStartTime)-\(displayEndTime)"
  }
}

struct AhpuWidgetExam: Hashable {
  let courseName: String
  let dateText: String
  let daysLeft: Int
  let room: String
  let seat: String
  let timeRange: String
  let startMinutes: Int
  let endMinutes: Int

  var startMin: Int { startMinutes }
  var endMin: Int { endMinutes }
  var daysRemaining: Int { daysLeft }

  func withAdjustedDaysLeft(_ newDays: Int) -> AhpuWidgetExam {
    AhpuWidgetExam(
      courseName: courseName,
      dateText: dateText,
      daysLeft: newDays,
      room: room,
      seat: seat,
      timeRange: timeRange,
      startMinutes: startMinutes,
      endMinutes: endMinutes
    )
  }
}

struct AhpuWidgetDay: Hashable {
  let isoDate: String
  let dayOfWeek: Int
  let label: String
  let dateText: String
  let isToday: Bool
  let courses: [AhpuWidgetCourse]
  let exams: [AhpuWidgetExam]
}

struct AhpuWidgetPrefs {
  let layoutMode: String
  let dualColumn: Bool
  let compactStyle: String
  let weekStyle: String
  let themeMode: String
  let pureBlackDark: Bool
  let opacity: Double
  let syncPalette: Bool
  let showTomorrow: Bool
  let showWeather: Bool
  let showTeacher: Bool
  let showRoom: Bool
  let showNodes: Bool
  let showRemaining: Bool
  let liveUpdatesEnabled: Bool
  let liveUpdatesLeadMinutes: Int
  let liveUpdatesShowExam: Bool
  let liveElectricityEnabled: Bool
  let liveElectricityThresholdYuan: Double
  let liveChipDisplayMode: String
  let liveShowNextClassHint: Bool
  let liveElectricityQuietNight: Bool

  var normalizedLayoutMode: String {
    switch layoutMode {
    case "focusTimeline", "dualColumn", "agendaList":
      return layoutMode
    default:
      return dualColumn ? "dualColumn" : "focusTimeline"
    }
  }

  var normalizedCompactStyle: String {
    compactStyle == "compactStack" ? "compactStack" : "focusTime"
  }

  var normalizedWeekStyle: String {
    weekStyle == "colorGrid" ? "colorGrid" : "bentoRows"
  }

  var normalizedChipDisplayMode: String {
    switch liveChipDisplayMode {
    case "countdown", "roomTime":
      return liveChipDisplayMode
    default:
      return "smart"
    }
  }
}

struct AhpuWidgetWeather {
  let enabled: Bool
  let tempText: String
  let condLabel: String
  let tomorrowText: String
  let campusShort: String
  let tip: String
  let isSevere: Bool
}

struct AhpuWidgetElectricity {
  let available: Bool
  let balanceYuan: Double
  let buildingName: String
  let roomLabel: String
}

struct AhpuWidgetPayload {
  let generatedAt: String
  let payloadDate: String
  let tomorrowDate: String
  let termCode: String
  let week: Int
  let weekLabel: String
  let todayTitle: String
  let todayShortTitle: String
  let todayCompactDate: String
  let tomorrowTitle: String
  let tomorrowShortTitle: String
  let tomorrowCompactDate: String
  let tomorrowHasEarlyEight: Bool
  let nextDayTitle: String
  let nextDayHasEarlyEight: Bool
  let accentArgb: Int64
  let paletteArgbs: [Int64]
  let skinId: String
  let skinScrimAlpha: Double
  let prefs: AhpuWidgetPrefs
  let weather: AhpuWidgetWeather
  let electricity: AhpuWidgetElectricity
  let today: [AhpuWidgetCourse]
  let tomorrow: [AhpuWidgetCourse]
  let nextDayCourses: [AhpuWidgetCourse]
  let todayExams: [AhpuWidgetExam]
  let tomorrowExams: [AhpuWidgetExam]
  let upcomingExams: [AhpuWidgetExam]
  let weekDays: [AhpuWidgetDay]
  let upcomingDays: [AhpuWidgetDay]

  static func parse(_ json: String?) -> AhpuWidgetPayload? {
    guard let json = json,
          let data = json.data(using: .utf8),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return nil
    }

    let prefsDict = (root["prefs"] as? [String: Any]) ?? [:]
    let dualCol = (prefsDict["dualColumn"] as? Bool) ?? false
    let rawLayout = (prefsDict["layoutMode"] as? String) ?? (dualCol ? "dualColumn" : "focusTimeline")
    let prefs = AhpuWidgetPrefs(
      layoutMode: rawLayout,
      dualColumn: dualCol || rawLayout == "dualColumn",
      compactStyle: (prefsDict["compactStyle"] as? String) ?? "focusTime",
      weekStyle: (prefsDict["weekStyle"] as? String) ?? "bentoRows",
      themeMode: (prefsDict["themeMode"] as? String) ?? "system",
      pureBlackDark: (prefsDict["pureBlackDark"] as? Bool) ?? false,
      opacity: (prefsDict["opacity"] as? NSNumber)?.doubleValue ?? 0.94,
      syncPalette: (prefsDict["syncPalette"] as? Bool) ?? true,
      showTomorrow: (prefsDict["showTomorrow"] as? Bool) ?? true,
      showWeather: (prefsDict["showWeather"] as? Bool) ?? true,
      showTeacher: (prefsDict["showTeacher"] as? Bool) ?? false,
      showRoom: (prefsDict["showRoom"] as? Bool) ?? true,
      showNodes: (prefsDict["showNodes"] as? Bool) ?? true,
      showRemaining: (prefsDict["showRemaining"] as? Bool) ?? true,
      liveUpdatesEnabled: (prefsDict["liveUpdatesEnabled"] as? Bool) ?? false,
      liveUpdatesLeadMinutes: (prefsDict["liveUpdatesLeadMinutes"] as? NSNumber)?.intValue ?? 20,
      liveUpdatesShowExam: (prefsDict["liveUpdatesShowExam"] as? Bool) ?? true,
      liveElectricityEnabled: (prefsDict["liveElectricityEnabled"] as? Bool) ?? true,
      liveElectricityThresholdYuan: (prefsDict["liveElectricityThresholdYuan"] as? NSNumber)?.doubleValue ?? 20.0,
      liveChipDisplayMode: (prefsDict["liveChipDisplayMode"] as? String) ?? "smart",
      liveShowNextClassHint: (prefsDict["liveShowNextClassHint"] as? Bool) ?? true,
      liveElectricityQuietNight: (prefsDict["liveElectricityQuietNight"] as? Bool) ?? true
    )

    let wDict = (root["weather"] as? [String: Any]) ?? [:]
    let weather = AhpuWidgetWeather(
      enabled: (wDict["enabled"] as? Bool) ?? false,
      tempText: (wDict["tempText"] as? String) ?? "",
      condLabel: (wDict["condLabel"] as? String) ?? "",
      tomorrowText: (wDict["tomorrowText"] as? String) ?? "",
      campusShort: (wDict["campusShort"] as? String) ?? "",
      tip: (wDict["tip"] as? String) ?? "",
      isSevere: (wDict["isSevere"] as? Bool) ?? false
    )

    let eDict = (root["electricity"] as? [String: Any]) ?? [:]
    let elecBalance = (eDict["balanceYuan"] as? NSNumber)?.doubleValue ?? 0.0
    let electricity = AhpuWidgetElectricity(
      available: (eDict["hasData"] as? Bool) ?? false,
      balanceYuan: elecBalance,
      buildingName: (eDict["buildingName"] as? String) ?? "",
      roomLabel: (eDict["roomLabel"] as? String) ?? (eDict["buildingName"] as? String) ?? ""
    )

    let skinDict = (root["skin"] as? [String: Any]) ?? [:]
    let todayCourses = ((root["today"] as? [[String: Any]]) ?? []).map(parseCourse).sorted { $0.startMinutes < $1.startMinutes }
    let tomorrowCourses = ((root["tomorrow"] as? [[String: Any]]) ?? []).map(parseCourse).sorted { $0.startMinutes < $1.startMinutes }
    let nextDayCourses = ((root["nextDayCourses"] as? [[String: Any]]) ?? []).map(parseCourse).sorted { $0.startMinutes < $1.startMinutes }
    let todayExams = ((root["todayExams"] as? [[String: Any]]) ?? []).map(parseExam).sorted { $0.startMinutes < $1.startMinutes }
    let tomorrowExams = ((root["tomorrowExams"] as? [[String: Any]]) ?? []).map(parseExam).sorted { $0.startMinutes < $1.startMinutes }
    let upcomingExams = ((root["upcomingExams"] as? [[String: Any]]) ?? []).map(parseExam)

    let weekDays = ((root["weekDays"] as? [[String: Any]]) ?? []).map(parseDay)
    let upcomingDays = ((root["upcomingDays"] as? [[String: Any]]) ?? []).map(parseDay)

    let paletteNums = (root["paletteArgbs"] as? [NSNumber]) ?? []
    let palette = paletteNums.map(\.int64Value)

    return AhpuWidgetPayload(
      generatedAt: (root["generatedAt"] as? String) ?? "",
      payloadDate: (root["payloadDate"] as? String) ?? "",
      tomorrowDate: (root["tomorrowDate"] as? String) ?? "",
      termCode: (root["termCode"] as? String) ?? "",
      week: (root["week"] as? NSNumber)?.intValue ?? 1,
      weekLabel: (root["weekLabel"] as? String) ?? "",
      todayTitle: (root["todayTitle"] as? String) ?? "",
      todayShortTitle: (root["todayShortTitle"] as? String) ?? "",
      todayCompactDate: (root["todayCompactDate"] as? String) ?? "",
      tomorrowTitle: (root["tomorrowTitle"] as? String) ?? "",
      tomorrowShortTitle: (root["tomorrowShortTitle"] as? String) ?? "",
      tomorrowCompactDate: (root["tomorrowCompactDate"] as? String) ?? "",
      tomorrowHasEarlyEight: (root["tomorrowHasEarlyEight"] as? Bool) ?? false,
      nextDayTitle: (root["nextDayTitle"] as? String) ?? "",
      nextDayHasEarlyEight: (root["nextDayHasEarlyEight"] as? Bool) ?? false,
      accentArgb: (root["accentArgb"] as? NSNumber)?.int64Value ?? 0xFF0082EF,
      paletteArgbs: palette,
      skinId: (skinDict["skinId"] as? String) ?? "",
      skinScrimAlpha: (skinDict["scrimAlpha"] as? NSNumber)?.doubleValue ?? 0.0,
      prefs: prefs,
      weather: weather,
      electricity: electricity,
      today: todayCourses,
      tomorrow: tomorrowCourses,
      nextDayCourses: nextDayCourses,
      todayExams: todayExams,
      tomorrowExams: tomorrowExams,
      upcomingExams: upcomingExams,
      weekDays: weekDays,
      upcomingDays: upcomingDays
    )
  }

  private static func parseDay(_ d: [String: Any]) -> AhpuWidgetDay {
    let courses = ((d["courses"] as? [[String: Any]]) ?? []).map(parseCourse).sorted { $0.startMinutes < $1.startMinutes }
    let exams = ((d["exams"] as? [[String: Any]]) ?? []).map(parseExam).sorted { $0.startMinutes < $1.startMinutes }
    return AhpuWidgetDay(
      isoDate: (d["isoDate"] as? String) ?? "",
      dayOfWeek: (d["dayOfWeek"] as? NSNumber)?.intValue ?? 1,
      label: (d["label"] as? String) ?? "",
      dateText: (d["dateText"] as? String) ?? "",
      isToday: (d["isToday"] as? Bool) ?? false,
      courses: courses,
      exams: exams
    )
  }

  private static func parseCourse(_ raw: [String: Any]) -> AhpuWidgetCourse {
    let startTime = (raw["startTime"] as? String) ?? ""
    let endTime = (raw["endTime"] as? String) ?? ""
    let timeRange = (raw["timeRange"] as? String) ?? ""
    let startMin = (raw["startMinutes"] as? NSNumber)?.intValue
      ?? (raw["startMin"] as? NSNumber)?.intValue
      ?? parseHHMM(startTime)
      ?? parseRangeStart(timeRange)
      ?? 480
    let endMin = (raw["endMinutes"] as? NSNumber)?.intValue
      ?? (raw["endMin"] as? NSNumber)?.intValue
      ?? parseHHMM(endTime)
      ?? parseRangeEnd(timeRange)
      ?? (startMin + 100)

    return AhpuWidgetCourse(
      name: (raw["name"] as? String) ?? "",
      room: (raw["room"] as? String) ?? "",
      teacher: (raw["teacher"] as? String) ?? "",
      startNode: (raw["startNode"] as? NSNumber)?.intValue ?? 0,
      endNode: (raw["endNode"] as? NSNumber)?.intValue ?? 0,
      startTime: startTime,
      endTime: endTime,
      timeRange: timeRange,
      startMinutes: startMin,
      endMinutes: endMin,
      colorIndex: (raw["colorIndex"] as? NSNumber)?.intValue ?? 0,
      isEndingCourse: (raw["isEndingCourse"] as? Bool) ?? false
    )
  }

  private static func parseExam(_ raw: [String: Any]) -> AhpuWidgetExam {
    let timeRange = (raw["timeRange"] as? String) ?? ""
    let startMin = (raw["startMinutes"] as? NSNumber)?.intValue
      ?? (raw["startMin"] as? NSNumber)?.intValue
      ?? parseRangeStart(timeRange)
      ?? 0
    let endMin = (raw["endMinutes"] as? NSNumber)?.intValue
      ?? (raw["endMin"] as? NSNumber)?.intValue
      ?? parseRangeEnd(timeRange)
      ?? 0
    let daysLeft = (raw["daysLeft"] as? NSNumber)?.intValue
      ?? (raw["daysRemaining"] as? NSNumber)?.intValue
      ?? 0
    return AhpuWidgetExam(
      courseName: (raw["courseName"] as? String) ?? (raw["name"] as? String) ?? "",
      dateText: (raw["dateText"] as? String) ?? "",
      daysLeft: daysLeft,
      room: (raw["room"] as? String) ?? "",
      seat: (raw["seat"] as? String) ?? "",
      timeRange: timeRange,
      startMinutes: startMin,
      endMinutes: endMin
    )
  }

  private static func parseHHMM(_ raw: String) -> Int? {
    let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
    guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
    return h * 60 + m
  }

  private static func parseRangeStart(_ range: String) -> Int? {
    let parts = range.split(separator: "-")
    guard let first = parts.first else { return nil }
    return parseHHMM(String(first))
  }

  private static func parseRangeEnd(_ range: String) -> Int? {
    let parts = range.split(separator: "-")
    guard parts.count >= 2 else { return nil }
    return parseHHMM(String(parts[1]))
  }

  static func isoDateString(for date: Date, calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 2026, c.month ?? 1, c.day ?? 1)
  }

  static func parseIsoDate(_ iso: String, calendar: Calendar = .current) -> Date? {
    let parts = iso.split(separator: "-")
    guard parts.count == 3,
          let y = Int(parts[0]),
          let m = Int(parts[1]),
          let d = Int(parts[2]) else {
      return nil
    }
    var comps = DateComponents()
    comps.year = y
    comps.month = m
    comps.day = d
    return calendar.date(from: comps)
  }

  static func chineseWeekdayLabel(for date: Date, calendar: Calendar = .current) -> String {
    let wd = calendar.component(.weekday, from: date) // 1=Sun, 2=Mon..7=Sat
    switch wd {
    case 2: return "周一"
    case 3: return "周二"
    case 4: return "周三"
    case 5: return "周四"
    case 6: return "周五"
    case 7: return "周六"
    default: return "周日"
    }
  }

  func day(for date: Date, calendar: Calendar = .current) -> AhpuWidgetDay? {
    let key = Self.isoDateString(for: date, calendar: calendar)
    if let found = upcomingDays.first(where: { $0.isoDate == key }) {
      return found
    }
    if key == payloadDate {
      return AhpuWidgetDay(
        isoDate: key,
        dayOfWeek: ((calendar.component(.weekday, from: date) + 5) % 7) + 1,
        label: Self.chineseWeekdayLabel(for: date, calendar: calendar),
        dateText: todayCompactDate,
        isToday: true,
        courses: today,
        exams: todayExams
      )
    }
    if key == tomorrowDate {
      return AhpuWidgetDay(
        isoDate: key,
        dayOfWeek: ((calendar.component(.weekday, from: date) + 5) % 7) + 1,
        label: Self.chineseWeekdayLabel(for: date, calendar: calendar),
        dateText: tomorrowCompactDate,
        isToday: false,
        courses: tomorrow,
        exams: tomorrowExams
      )
    }
    return nil
  }

  func nextDayWithSchedule(after date: Date, calendar: Calendar = .current) -> AhpuWidgetDay? {
    let key = Self.isoDateString(for: date, calendar: calendar)
    return upcomingDays.first { $0.isoDate > key && (!$0.courses.isEmpty || !$0.exams.isEmpty) }
  }
}

// MARK: - Unified Runtime State Machine (1:1 Parity with Android resolveWidgetRuntimeState)

struct AhpuWidgetRuntimeState {
  let nowDate: Date
  let nowMinutes: Int
  let todayIso: String
  let dayOffset: Int
  let isStaleCrossDay: Bool

  let todayTitle: String
  let todayShortTitle: String
  let todayCompactDate: String
  let tomorrowTitle: String
  let tomorrowCompactDate: String

  let allTodayCourses: [AhpuWidgetCourse]
  let activeTodayCourses: [AhpuWidgetCourse]
  let finishedTodayCount: Int

  let allTodayExams: [AhpuWidgetExam]
  let activeTodayExams: [AhpuWidgetExam]

  let tomorrowCourses: [AhpuWidgetCourse]
  let tomorrowExams: [AhpuWidgetExam]
  let tomorrowHasEarlyEight: Bool

  let nextDayTitle: String
  let nextDayCourses: [AhpuWidgetCourse]
  let nextDayHasEarlyEight: Bool

  let upcomingExams: [AhpuWidgetExam]
  let weatherTip: String
  let weatherIsSevere: Bool

  var allTodayFinished: Bool {
    activeTodayCourses.isEmpty && activeTodayExams.isEmpty
  }

  var hasPreviewTarget: Bool {
    !tomorrowCourses.isEmpty || !tomorrowExams.isEmpty || !nextDayCourses.isEmpty
  }

  var previewSectionTitle: String {
    if !tomorrowCourses.isEmpty || !tomorrowExams.isEmpty {
      return tomorrowCompactDate.isEmpty ? "明日预告" : "明天 \(tomorrowCompactDate)"
    }
    if !nextDayCourses.isEmpty && !nextDayTitle.isEmpty {
      return nextDayTitle
    }
    return "明日无课"
  }

  var previewCourses: [AhpuWidgetCourse] {
    if !tomorrowCourses.isEmpty { return tomorrowCourses }
    return nextDayCourses
  }

  var previewHasEarlyEight: Bool {
    if !tomorrowCourses.isEmpty { return tomorrowHasEarlyEight }
    return nextDayHasEarlyEight
  }

  var nextFutureExam: AhpuWidgetExam? {
    upcomingExams.first { $0.daysLeft > 0 }
  }

  static func resolve(
    payload: AhpuWidgetPayload,
    at date: Date,
    calendar: Calendar = .current
  ) -> AhpuWidgetRuntimeState {
    let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    let todayIso = AhpuWidgetPayload.isoDateString(for: date, calendar: calendar)
    let tomorrowDate = calendar.date(byAdding: .day, value: 1, to: date) ?? date
    let tomorrowIso = AhpuWidgetPayload.isoDateString(for: tomorrowDate, calendar: calendar)

    let dayOffset: Int
    if let pDate = AhpuWidgetPayload.parseIsoDate(payload.payloadDate, calendar: calendar) {
      let startP = calendar.startOfDay(for: pDate)
      let startNow = calendar.startOfDay(for: date)
      dayOffset = calendar.dateComponents([.day], from: startP, to: startNow).day ?? 0
    } else {
      dayOffset = 0
    }

    let todayLabel = AhpuWidgetPayload.chineseWeekdayLabel(for: date, calendar: calendar)
    let tomorrowLabel = AhpuWidgetPayload.chineseWeekdayLabel(for: tomorrowDate, calendar: calendar)
    let mNow = comps.month ?? 1
    let dNow = comps.day ?? 1
    let tComps = calendar.dateComponents([.month, .day], from: tomorrowDate)
    let mTmr = tComps.month ?? 1
    let dTmr = tComps.day ?? 1

    let exactSameDay = (payload.payloadDate == todayIso)
    let matchedTodayDay = payload.upcomingDays.first { $0.isoDate == todayIso }
    let matchedTomorrowDay = payload.upcomingDays.first { $0.isoDate == tomorrowIso }

    let isStale = !exactSameDay && matchedTodayDay == nil

    let resolvedTodayCourses: [AhpuWidgetCourse]
    let resolvedTodayExams: [AhpuWidgetExam]
    let resolvedTomorrowCourses: [AhpuWidgetCourse]
    let resolvedTomorrowExams: [AhpuWidgetExam]
    let resolvedTomorrowEarlyEight: Bool
    let resolvedNextTitle: String
    let resolvedNextCourses: [AhpuWidgetCourse]
    let resolvedNextEarlyEight: Bool

    if exactSameDay {
      resolvedTodayCourses = payload.today.isEmpty ? (matchedTodayDay?.courses ?? []) : payload.today
      resolvedTodayExams = payload.todayExams.isEmpty ? (matchedTodayDay?.exams ?? []) : payload.todayExams
      resolvedTomorrowCourses = payload.tomorrow.isEmpty ? (matchedTomorrowDay?.courses ?? []) : payload.tomorrow
      resolvedTomorrowExams = payload.tomorrowExams.isEmpty ? (matchedTomorrowDay?.exams ?? []) : payload.tomorrowExams
      resolvedTomorrowEarlyEight = payload.tomorrowHasEarlyEight
        || ((resolvedTomorrowCourses.first?.startMinutes ?? 999) <= 500)
      resolvedNextTitle = payload.nextDayTitle
      resolvedNextCourses = payload.nextDayCourses
      resolvedNextEarlyEight = payload.nextDayHasEarlyEight
    } else if let td = matchedTodayDay {
      resolvedTodayCourses = td.courses
      resolvedTodayExams = td.exams
      resolvedTomorrowCourses = matchedTomorrowDay?.courses ?? []
      resolvedTomorrowExams = matchedTomorrowDay?.exams ?? []
      resolvedTomorrowEarlyEight = (resolvedTomorrowCourses.first?.startMinutes ?? 999) <= 500

      if resolvedTomorrowCourses.isEmpty,
         let rollover = payload.upcomingDays.first(where: { $0.isoDate > tomorrowIso && !$0.courses.isEmpty }) {
        resolvedNextTitle = "\(rollover.label) \(rollover.dateText)"
        resolvedNextCourses = rollover.courses
        resolvedNextEarlyEight = (rollover.courses.first?.startMinutes ?? 999) <= 500
      } else {
        resolvedNextTitle = ""
        resolvedNextCourses = []
        resolvedNextEarlyEight = false
      }
    } else {
      resolvedTodayCourses = []
      resolvedTodayExams = []
      resolvedTomorrowCourses = []
      resolvedTomorrowExams = []
      resolvedTomorrowEarlyEight = false
      resolvedNextTitle = ""
      resolvedNextCourses = []
      resolvedNextEarlyEight = false
    }

    let activeCourses = resolvedTodayCourses.filter { $0.endMinutes > nowMin }
    let finishedCount = max(0, resolvedTodayCourses.count - activeCourses.count)
    let activeExams = resolvedTodayExams.filter { $0.endMinutes <= 0 || $0.endMinutes > nowMin }

    let shift = max(0, dayOffset)
    let adjustedUpcoming = payload.upcomingExams.compactMap { ex -> AhpuWidgetExam? in
      let left = ex.daysLeft - shift
      if left < 0 { return nil }
      if left == 0 && ex.endMinutes > 0 && ex.endMinutes <= nowMin { return nil }
      return ex.withAdjustedDaysLeft(left)
    }

    let todayTitle = exactSameDay && !payload.todayTitle.isEmpty
      ? payload.todayTitle
      : "今天 \(mNow).\(dNow) \(todayLabel)"
    let todayShort = exactSameDay && !payload.todayShortTitle.isEmpty
      ? payload.todayShortTitle
      : "\(mNow)月\(dNow)日 \(todayLabel)"
    let todayCompact = exactSameDay && !payload.todayCompactDate.isEmpty
      ? payload.todayCompactDate
      : "\(mNow).\(dNow)"
    let tmrTitle = exactSameDay && !payload.tomorrowTitle.isEmpty
      ? payload.tomorrowTitle
      : "明天 \(mTmr).\(dTmr) \(tomorrowLabel)"
    let tmrCompact = exactSameDay && !payload.tomorrowCompactDate.isEmpty
      ? payload.tomorrowCompactDate
      : "\(mTmr).\(dTmr)"

    let tip = (exactSameDay && payload.prefs.showWeather && payload.weather.enabled)
      ? payload.weather.tip
      : ""

    return AhpuWidgetRuntimeState(
      nowDate: date,
      nowMinutes: nowMin,
      todayIso: todayIso,
      dayOffset: dayOffset,
      isStaleCrossDay: isStale,
      todayTitle: todayTitle,
      todayShortTitle: todayShort,
      todayCompactDate: todayCompact,
      tomorrowTitle: tmrTitle,
      tomorrowCompactDate: tmrCompact,
      allTodayCourses: resolvedTodayCourses,
      activeTodayCourses: activeCourses,
      finishedTodayCount: finishedCount,
      allTodayExams: resolvedTodayExams,
      activeTodayExams: activeExams,
      tomorrowCourses: resolvedTomorrowCourses,
      tomorrowExams: resolvedTomorrowExams,
      tomorrowHasEarlyEight: resolvedTomorrowEarlyEight,
      nextDayTitle: resolvedNextTitle,
      nextDayCourses: resolvedNextCourses,
      nextDayHasEarlyEight: resolvedNextEarlyEight,
      upcomingExams: adjustedUpcoming,
      weatherTip: tip,
      weatherIsSevere: exactSameDay && payload.weather.isSevere
    )
  }
}

// MARK: - ActivityKit Live Activity Attributes (iOS 16.2+)

#if canImport(ActivityKit)
@available(iOS 16.2, *)
struct AhpuLiveAttributes: ActivityAttributes {
  public struct ContentState: Codable, Hashable {
    /// 三态极简：`class_upcoming` | `exam_upcoming` | `low_electricity`（无进度条）
    var kind: String
    var title: String
    var subtitle: String
    var weatherLine: String
    /// 灵动岛紧凑态短文案（严控 ≤4 字）
    var chipText: String
    var badgeText: String
    /// 灵动岛短文案模式：`smart` | `countdown` | `roomTime`
    var chipDisplayMode: String
    /// 紧凑态短教室/时间文案（`roomTime` 模式优先展示）
    var shortRoomTime: String
    /// 课程/考试开始时刻毫秒时间戳（0 表示无倒计时，如低电费）
    var targetEpochMs: Int64
    var accentArgb: Int64
  }

  var eventKey: String
  var isPreview: Bool
}
#endif
