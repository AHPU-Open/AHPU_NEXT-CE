import Foundation
import UIKit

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

  static func activeAppGroupId() -> String? {
    var candidates: [String] = []
    if let altGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
      for g in altGroups where !g.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        candidates.append(g.trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }
    if !candidates.contains(defaultGroupId) {
      candidates.append(defaultGroupId)
    }
    for gid in candidates {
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
    return UserDefaults.standard
  }

  static func savePayload(_ json: String) {
    defaults().set(json, forKey: payloadKey)
    if let dir = containerURL() {
      let file = dir.appendingPathComponent(payloadFilename)
      try? json.data(using: .utf8)?.write(to: file, options: .atomic)
    }
    syncSkinVisualAssets(fromPayloadJson: json)
  }

  static func loadPayload() -> String? {
    if let dir = containerURL() {
      let file = dir.appendingPathComponent(payloadFilename)
      if let data = try? Data(contentsOf: file),
         let text = String(data: data, encoding: .utf8),
         !text.isEmpty {
        return text
      }
    }
    return defaults().string(forKey: payloadKey)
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

  static func loadSharedImage(filename: String) -> UIImage? {
    guard let dir = containerURL() else { return nil }
    let file = dir.appendingPathComponent(filename)
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return UIImage(contentsOfFile: file.path)
  }

  private static func syncSkinVisualAssets(fromPayloadJson json: String) {
    guard let dir = containerURL(),
          let data = json.data(using: .utf8),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return
    }
    let skin = (root["skin"] as? [String: Any]) ?? [:]
    let bgPath = (skin["backgroundPath"] as? String) ?? ""
    let stickerPath = (skin["stickerPath"] as? String) ?? ""
    let avatarPath = (skin["liveAvatarPath"] as? String) ?? ""

    writeScaledAsset(sourcePath: bgPath, dest: dir.appendingPathComponent(skinBgFilename), maxSide: 480, asJpeg: true)
    writeScaledAsset(sourcePath: stickerPath, dest: dir.appendingPathComponent(skinStickerFilename), maxSide: 120, asJpeg: false)
    writeScaledAsset(sourcePath: avatarPath, dest: dir.appendingPathComponent(skinAvatarFilename), maxSide: 96, asJpeg: false)
  }

  private static func writeScaledAsset(sourcePath: String, dest: URL, maxSide: CGFloat, asJpeg: Bool) {
    let fm = FileManager.default
    let trimmed = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, fm.fileExists(atPath: trimmed), let src = UIImage(contentsOfFile: trimmed) else {
      try? fm.removeItem(at: dest)
      return
    }
    let w = src.size.width
    let h = src.size.height
    guard w > 0, h > 0 else { return }
    let scale = min(1.0, maxSide / max(w, h))
    let targetSize = CGSize(width: max(1, floor(w * scale)), height: max(1, floor(h * scale)))
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1.0
    format.opaque = asJpeg
    let rendered = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
      src.draw(in: CGRect(origin: .zero, size: targetSize))
    }
    let outData = asJpeg ? rendered.jpegData(compressionQuality: 0.82) : rendered.pngData()
    if let outData = outData {
      try? outData.write(to: dest, options: .atomic)
    }
  }
}

// MARK: - Shared Payload Models (Parsed from widget_sync.dart JSON)

struct AhpuWidgetCourse: Hashable {
  let name: String
  let room: String
  let teacher: String
  let nodeText: String
  let timeRange: String
  let startMin: Int
  let endMin: Int
  let colorIndex: Int
  let isEndingCourse: Bool
}

struct AhpuWidgetExam: Hashable {
  let courseName: String
  let room: String
  let seat: String
  let timeRange: String
  let startMin: Int
  let endMin: Int
  let daysRemaining: Int
}

struct AhpuWidgetDay: Hashable {
  let isoDate: String
  let label: String
  let dateText: String
  let courses: [AhpuWidgetCourse]
  let exams: [AhpuWidgetExam]
}

struct AhpuWidgetPrefs {
  let dualColumn: Bool
  let themeMode: String
  let pureBlackDark: Bool
  let opacity: Double
  let showTomorrow: Bool
  let showWeather: Bool
  let showRoom: Bool
  let showNodes: Bool
  let liveUpdatesEnabled: Bool
  let liveUpdatesLeadMinutes: Int
  let liveUpdatesShowExam: Bool
  let liveElectricityEnabled: Bool
  let liveElectricityThresholdYuan: Double
  let liveElectricityQuietNight: Bool
}

struct AhpuWidgetWeather {
  let enabled: Bool
  let tempText: String
  let condLabel: String
  let tomorrowText: String
  let tip: String
  let isSevere: Bool
}

struct AhpuWidgetElectricity {
  let available: Bool
  let balanceYuan: Double
  let buildingName: String
}

struct AhpuWidgetPayload {
  let payloadDate: String
  let week: Int
  let weekLabel: String
  let accentArgb: Int64
  let paletteArgbs: [Int64]
  let skinId: String
  let skinScrimAlpha: Double
  let prefs: AhpuWidgetPrefs
  let weather: AhpuWidgetWeather
  let electricity: AhpuWidgetElectricity
  let upcomingDays: [AhpuWidgetDay]

  static func parse(_ json: String?) -> AhpuWidgetPayload? {
    guard let json = json,
          let data = json.data(using: .utf8),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return nil
    }

    let prefsDict = (root["prefs"] as? [String: Any]) ?? [:]
    let prefs = AhpuWidgetPrefs(
      dualColumn: (prefsDict["dualColumn"] as? Bool) ?? false,
      themeMode: (prefsDict["themeMode"] as? String) ?? "system",
      pureBlackDark: (prefsDict["pureBlackDark"] as? Bool) ?? false,
      opacity: (prefsDict["opacity"] as? NSNumber)?.doubleValue ?? 0.94,
      showTomorrow: (prefsDict["showTomorrow"] as? Bool) ?? true,
      showWeather: (prefsDict["showWeather"] as? Bool) ?? true,
      showRoom: (prefsDict["showRoom"] as? Bool) ?? true,
      showNodes: (prefsDict["showNodes"] as? Bool) ?? true,
      liveUpdatesEnabled: (prefsDict["liveUpdatesEnabled"] as? Bool) ?? false,
      liveUpdatesLeadMinutes: (prefsDict["liveUpdatesLeadMinutes"] as? NSNumber)?.intValue ?? 20,
      liveUpdatesShowExam: (prefsDict["liveUpdatesShowExam"] as? Bool) ?? true,
      liveElectricityEnabled: (prefsDict["liveElectricityEnabled"] as? Bool) ?? true,
      liveElectricityThresholdYuan: (prefsDict["liveElectricityThresholdYuan"] as? NSNumber)?.doubleValue ?? 20.0,
      liveElectricityQuietNight: (prefsDict["liveElectricityQuietNight"] as? Bool) ?? true
    )

    let wDict = (root["weather"] as? [String: Any]) ?? [:]
    let weather = AhpuWidgetWeather(
      enabled: (wDict["enabled"] as? Bool) ?? false,
      tempText: (wDict["tempText"] as? String) ?? "",
      condLabel: (wDict["condLabel"] as? String) ?? "",
      tomorrowText: (wDict["tomorrowText"] as? String) ?? "",
      tip: (wDict["tip"] as? String) ?? "",
      isSevere: (wDict["isSevere"] as? Bool) ?? false
    )

    let eDict = (root["electricity"] as? [String: Any]) ?? [:]
    let elecBalance = (eDict["balanceYuan"] as? NSNumber)?.doubleValue ?? -1.0
    let electricity = AhpuWidgetElectricity(
      available: (eDict["hasData"] as? Bool) ?? (elecBalance >= 0),
      balanceYuan: elecBalance,
      buildingName: (eDict["buildingName"] as? String) ?? (eDict["roomLabel"] as? String) ?? ""
    )

    let skinDict = (root["skin"] as? [String: Any]) ?? [:]
    let rawUpcoming = (root["upcomingDays"] as? [[String: Any]]) ?? []
    let days = rawUpcoming.map { d -> AhpuWidgetDay in
      let courses = ((d["courses"] as? [[String: Any]]) ?? []).map { parseCourse($0) }
      let exams = ((d["exams"] as? [[String: Any]]) ?? []).map { parseExam($0) }
      return AhpuWidgetDay(
        isoDate: (d["isoDate"] as? String) ?? "",
        label: (d["label"] as? String) ?? "",
        dateText: (d["dateText"] as? String) ?? "",
        courses: courses.sorted { $0.startMin < $1.startMin },
        exams: exams.sorted { $0.startMin < $1.startMin }
      )
    }

    let paletteNums = (root["paletteArgbs"] as? [NSNumber]) ?? []
    let palette = paletteNums.map(\.int64Value)

    return AhpuWidgetPayload(
      payloadDate: (root["payloadDate"] as? String) ?? "",
      week: (root["week"] as? NSNumber)?.intValue ?? 1,
      weekLabel: (root["weekLabel"] as? String) ?? "",
      accentArgb: (root["accentArgb"] as? NSNumber)?.int64Value ?? 0xFF0082EF,
      paletteArgbs: palette,
      skinId: (skinDict["skinId"] as? String) ?? "",
      skinScrimAlpha: (skinDict["scrimAlpha"] as? NSNumber)?.doubleValue ?? 0.0,
      prefs: prefs,
      weather: weather,
      electricity: electricity,
      upcomingDays: days
    )
  }

  private static func parseCourse(_ raw: [String: Any]) -> AhpuWidgetCourse {
    AhpuWidgetCourse(
      name: (raw["name"] as? String) ?? "",
      room: (raw["room"] as? String) ?? "",
      teacher: (raw["teacher"] as? String) ?? "",
      nodeText: (raw["nodeText"] as? String) ?? "",
      timeRange: (raw["timeRange"] as? String) ?? "",
      startMin: (raw["startMin"] as? NSNumber)?.intValue ?? 480,
      endMin: (raw["endMin"] as? NSNumber)?.intValue ?? 580,
      colorIndex: (raw["colorIndex"] as? NSNumber)?.intValue ?? 0,
      isEndingCourse: (raw["isEndingCourse"] as? Bool) ?? false
    )
  }

  private static func parseExam(_ raw: [String: Any]) -> AhpuWidgetExam {
    AhpuWidgetExam(
      courseName: (raw["courseName"] as? String) ?? (raw["name"] as? String) ?? "",
      room: (raw["room"] as? String) ?? "",
      seat: (raw["seat"] as? String) ?? "",
      timeRange: (raw["timeRange"] as? String) ?? "",
      startMin: (raw["startMin"] as? NSNumber)?.intValue ?? 540,
      endMin: (raw["endMin"] as? NSNumber)?.intValue ?? 660,
      daysRemaining: (raw["daysRemaining"] as? NSNumber)?.intValue ?? 0
    )
  }

  static func isoDateString(for date: Date) -> String {
    let cal = Calendar.current
    let c = cal.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 2026, c.month ?? 1, c.day ?? 1)
  }

  func day(for date: Date) -> AhpuWidgetDay? {
    let key = Self.isoDateString(for: date)
    return upcomingDays.first { $0.isoDate == key }
  }

  func nextDayWithSchedule(after date: Date) -> AhpuWidgetDay? {
    let key = Self.isoDateString(for: date)
    return upcomingDays.first { $0.isoDate > key && (!$0.courses.isEmpty || !$0.exams.isEmpty) }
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
    /// 课程/考试开始时刻毫秒时间戳（0 表示无倒计时，如低电费）
    var targetEpochMs: Int64
    var accentArgb: Int64
  }

  var eventKey: String
  var isPreview: Bool
}
#endif
