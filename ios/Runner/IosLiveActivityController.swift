import Foundation
import UIKit
import UserNotifications

#if canImport(ActivityKit)
import ActivityKit
#endif

/// iOS 灵动岛与锁屏实时活动控制器（ActivityKit，iOS 16.2+）。
///
/// 遵循三态极简规范（仅课前提醒 / 考前提醒 / 低电费提醒，无进度条）：
/// - 优先级：`exam_upcoming` > `class_upcoming` > `low_electricity`；
/// - 零后台服务器依赖：前台刷新/同步课表时自动启动或更新实时活动，并借助 SwiftUI 原生
///   `Text(targetDate, style: .timer)` 在灵动岛与锁屏实时走秒，到达开课/开考时刻自动过期；
/// - 支持 30 秒真机预览（模拟三态或本人真实下节课）。
@MainActor
final class IosLiveActivityController {
  static let shared = IosLiveActivityController()

  private var previewEndTask: Task<Void, Never>?
  private var syncTask: Task<Void, Never>?
  private var activeTitleCache: String = ""
  private var activeKindCache: String = ""
  private var activeChipCache: String = ""
  private var previewActiveCache: Bool = false

  private init() {}

  // MARK: - Capability & Status

  func getCapability(completion: @escaping ([String: Any]) -> Void) {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      let notifEnabled = settings.authorizationStatus == .authorized ||
        settings.authorizationStatus == .provisional ||
        settings.authorizationStatus == .ephemeral

      var supports = false
      var canPost = false
      var sdkNum = 150
      #if canImport(ActivityKit)
      if #available(iOS 16.2, *) {
        supports = true
        canPost = ActivityAuthorizationInfo().areActivitiesEnabled
        sdkNum = 162
      }
      #endif

      DispatchQueue.main.async {
        completion([
          "sdkInt": sdkNum,
          "supportsPromoted": supports,
          "canPostPromoted": canPost,
          "notificationsEnabled": notifEnabled,
          "canScheduleExactAlarms": true,
        ])
      }
    }
  }

  func getStatus(completion: @escaping ([String: Any]) -> Void) {
    getCapability { cap in
      let payload = AhpuWidgetPayload.parse(AhpuSharedStore.loadPayload())
      let enabled = payload?.prefs.liveUpdatesEnabled ?? false
      let dismissed = !AhpuSharedStore.getDismissedEventKey().isEmpty

      var hasActiveActivity = false
      var currentTitle = ""
      var currentKind = ""
      var currentChip = ""
      var isPreview = false

      #if canImport(ActivityKit)
      if #available(iOS 16.2, *) {
        if let act = Activity<AhpuLiveAttributes>.activities.first {
          hasActiveActivity = true
          currentTitle = act.content.state.title
          currentKind = act.content.state.kind
          currentChip = act.content.state.chipText
          isPreview = act.attributes.isPreview
        }
      }
      #endif
      self.activeTitleCache = currentTitle
      self.activeKindCache = currentKind
      self.activeChipCache = currentChip
      self.previewActiveCache = isPreview && hasActiveActivity

      let statusStr: String
      if isPreview && hasActiveActivity {
        statusStr = "preview"
      } else if !enabled {
        statusStr = "disabled"
      } else if hasActiveActivity {
        statusStr = "active"
      } else if dismissed {
        statusStr = "dismissed"
      } else {
        statusStr = "idle"
      }

      let nextInfo = payload.flatMap { self.findNextTriggerSummary(payload: $0, now: Date()) }

      completion([
        "status": statusStr,
        "enabled": enabled,
        "activeKind": currentKind,
        "activeTitle": currentTitle,
        "activeChip": currentChip,
        "dismissed": dismissed,
        "previewActive": isPreview && hasActiveActivity,
        "nextTickEpochMs": nextInfo?.epochMs ?? 0,
        "nextTriggerText": nextInfo?.label ?? "",
        "hasPayload": payload != nil,
        "sdkInt": cap["sdkInt"] ?? 150,
        "notificationsEnabled": cap["notificationsEnabled"] ?? true,
        "supportsPromoted": cap["supportsPromoted"] ?? false,
        "canPostPromoted": cap["canPostPromoted"] ?? false,
        "canScheduleExactAlarms": true,
      ])
    }
  }

  // MARK: - Sync & Restore

  func syncFromPayload(_ payloadJson: String?) {
    #if canImport(ActivityKit)
    guard #available(iOS 16.2, *) else { return }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
    let prevTask = syncTask
    syncTask = Task { @MainActor in
      await prevTask?.value
      await performSyncFromPayload(payloadJson)
    }
    #endif
  }

  #if canImport(ActivityKit)
  @available(iOS 16.2, *)
  private func performSyncFromPayload(_ payloadJson: String?) async {
    guard let payload = AhpuWidgetPayload.parse(payloadJson ?? AhpuSharedStore.loadPayload()) else {
      return
    }
    guard payload.prefs.liveUpdatesEnabled else {
      await endAllNonPreviewActivities()
      return
    }
    if let candidate = evaluateCandidate(payload: payload, now: Date()) {
      if AhpuSharedStore.getDismissedEventKey() == candidate.eventKey {
        await endAllNonPreviewActivities()
        return
      }
      await upsertActivity(eventKey: candidate.eventKey, state: candidate.state, isPreview: false)
    } else {
      await endAllNonPreviewActivities()
    }
  }
  #endif

  func restoreAndSync(completion: @escaping ([String: Any]) -> Void) {
    AhpuSharedStore.setDismissedEventKey("")
    #if canImport(ActivityKit)
    if #available(iOS 16.2, *), ActivityAuthorizationInfo().areActivitiesEnabled {
      let prevTask = syncTask
      syncTask = Task { @MainActor in
        await prevTask?.value
        await performSyncFromPayload(AhpuSharedStore.loadPayload())
        self.getStatus(completion: completion)
      }
      return
    }
    #endif
    self.getStatus(completion: completion)
  }

  // MARK: - 30s Real-Device Live Preview

  func preview(scenario: String, useRealSchedule: Bool, completion: @escaping (Bool) -> Void) {
    #if canImport(ActivityKit)
    guard #available(iOS 16.2, *) else {
      completion(false)
      return
    }
    guard ActivityAuthorizationInfo().areActivitiesEnabled else {
      completion(false)
      return
    }

    let payload = AhpuWidgetPayload.parse(AhpuSharedStore.loadPayload())
    let accent = payload?.accentArgb ?? 0xFF0082EF
    let chipMode = payload?.prefs.normalizedChipDisplayMode ?? "smart"
    let now = Date()

    var state: AhpuLiveAttributes.ContentState?
    if useRealSchedule, let payload = payload {
      state = buildRealNextPreviewState(payload: payload, now: now)
    }
    if state == nil {
      state = buildMockPreviewState(scenario: scenario, accentArgb: accent, chipDisplayMode: chipMode, now: now)
    }
    guard let finalState = state else {
      completion(false)
      return
    }

    Task {
      let ok = await upsertActivity(
        eventKey: "preview_\(scenario)_\(Int(now.timeIntervalSince1970))",
        state: finalState,
        isPreview: true
      )
      if ok {
        previewEndTask?.cancel()
        previewEndTask = Task {
          try? await Task.sleep(nanoseconds: 30_000_000_000)
          guard !Task.isCancelled else { return }
          await endPreviewActivities()
          self.syncFromPayload(AhpuSharedStore.loadPayload())
        }
      }
      await MainActor.run {
        completion(ok)
      }
    }
    #else
    completion(false)
    #endif
  }

  // MARK: - Evaluation Logic (Exam > Class > Low Electricity)

  #if canImport(ActivityKit)
  @available(iOS 16.2, *)
  private func evaluateCandidate(
    payload: AhpuWidgetPayload,
    now: Date
  ) -> (eventKey: String, state: AhpuLiveAttributes.ContentState)? {
    let cal = Calendar.current
    let comps = cal.dateComponents([.hour, .minute], from: now)
    let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    let lead = max(5, min(90, payload.prefs.liveUpdatesLeadMinutes))
    let chipMode = payload.prefs.normalizedChipDisplayMode
    let today = payload.day(for: now)
    let dayStart = cal.startOfDay(for: now)
    let weatherLine = buildWeatherLine(payload.weather)

    // 1) 考前提醒（最高优先级）
    if payload.prefs.liveUpdatesShowExam, let today = today {
      let examLead = max(lead, 60)
      if let exam = today.exams.first(where: { $0.startMinutes > nowMin && ($0.startMinutes - nowMin) <= examLead }) {
        let targetDate = dayStart.addingTimeInterval(TimeInterval(exam.startMinutes * 60))
        let seatPart = exam.seat.isEmpty ? "" : " · 座位 \(exam.seat)"
        let loc = exam.room.isEmpty ? "请查看考场安排" : "考场：\(exam.room)\(seatPart)"
        let shortRoom = compactShortRoom(exam.room, fallback: String(format: "%02d:%02d", exam.startMinutes / 60, exam.startMinutes % 60))
        let state = AhpuLiveAttributes.ContentState(
          kind: "exam_upcoming",
          title: "考前 · \(exam.courseName)",
          subtitle: loc,
          weatherLine: weatherLine,
          chipText: "考前",
          badgeText: exam.room.isEmpty ? "考试" : exam.room,
          chipDisplayMode: chipMode,
          shortRoomTime: shortRoom,
          targetEpochMs: Int64(targetDate.timeIntervalSince1970 * 1000.0),
          accentArgb: 0xFFE11D48
        )
        return ("exam_\(today.isoDate)_\(exam.courseName)_\(exam.startMinutes)", state)
      }
    }

    // 2) 课前提醒
    if let today = today {
      if let course = today.courses.first(where: { $0.startMinutes > nowMin && ($0.startMinutes - nowMin) <= lead }) {
        let targetDate = dayStart.addingTimeInterval(TimeInterval(course.startMinutes * 60))
        let title = course.room.isEmpty ? course.name : "\(course.room) · \(course.name)"
        let nodePart = course.nodeText.isEmpty ? "" : "（\(course.nodeText)）"
        let startStr = course.displayStartTime
        let shortRoom = compactShortRoom(course.room, fallback: startStr)
        let state = AhpuLiveAttributes.ContentState(
          kind: "class_upcoming",
          title: title,
          subtitle: "\(startStr) 上课\(nodePart)",
          weatherLine: weatherLine,
          chipText: "课前",
          badgeText: course.room.isEmpty ? "上课" : course.room,
          chipDisplayMode: chipMode,
          shortRoomTime: shortRoom,
          targetEpochMs: Int64(targetDate.timeIntervalSince1970 * 1000.0),
          accentArgb: payload.accentArgb
        )
        return ("class_\(today.isoDate)_\(course.name)_\(course.startMinutes)", state)
      }
    }

    // 3) 低电费提醒（受夜间免打扰 22:30-07:30 约束）
    if payload.prefs.liveElectricityEnabled, payload.electricity.available {
      let inQuietHours = payload.prefs.liveElectricityQuietNight && (nowMin >= 22 * 60 + 30 || nowMin < 7 * 60 + 30)
      if !inQuietHours && payload.electricity.balanceYuan < payload.prefs.liveElectricityThresholdYuan {
        let balStr = String(format: "%.2f", payload.electricity.balanceYuan)
        let thrStr = String(format: "%.0f", payload.prefs.liveElectricityThresholdYuan)
        let bld = payload.electricity.roomLabel.isEmpty ? "宿舍电费不足" : "\(payload.electricity.roomLabel) 电费不足"
        let state = AhpuLiveAttributes.ContentState(
          kind: "low_electricity",
          title: bld,
          subtitle: "当前余额 \(balStr) 元 · 低于 \(thrStr) 元阈值",
          weatherLine: "请及时充值，避免宿舍断电",
          chipText: "低电费",
          badgeText: "\(balStr)元",
          chipDisplayMode: chipMode,
          shortRoomTime: "\(balStr)元",
          targetEpochMs: 0,
          accentArgb: 0xFFD97706
        )
        let bucket = Int(floor(payload.electricity.balanceYuan / 5.0))
        return ("elec_\(AhpuWidgetPayload.isoDateString(for: now))_\(bucket)", state)
      }
    }

    return nil
  }

  @available(iOS 16.2, *)
  private func buildRealNextPreviewState(
    payload: AhpuWidgetPayload,
    now: Date
  ) -> AhpuLiveAttributes.ContentState? {
    let cal = Calendar.current
    let comps = cal.dateComponents([.hour, .minute], from: now)
    let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    let weatherLine = buildWeatherLine(payload.weather)
    let chipMode = payload.prefs.normalizedChipDisplayMode

    if let today = payload.day(for: now),
       let nextCourse = today.courses.first(where: { $0.startMinutes > nowMin }) {
      let target = cal.startOfDay(for: now).addingTimeInterval(TimeInterval(nextCourse.startMinutes * 60))
      let title = nextCourse.room.isEmpty ? nextCourse.name : "\(nextCourse.room) · \(nextCourse.name)"
      let startStr = nextCourse.displayStartTime
      let nodePart = nextCourse.nodeText.isEmpty ? "" : "（\(nextCourse.nodeText)）"
      let shortRoom = compactShortRoom(nextCourse.room, fallback: startStr)
      return AhpuLiveAttributes.ContentState(
        kind: "class_upcoming",
        title: title,
        subtitle: "\(startStr) 上课\(nodePart)",
        weatherLine: weatherLine,
        chipText: "课前",
        badgeText: nextCourse.room.isEmpty ? "下节" : nextCourse.room,
        chipDisplayMode: chipMode,
        shortRoomTime: shortRoom,
        targetEpochMs: Int64(target.timeIntervalSince1970 * 1000.0),
        accentArgb: payload.accentArgb
      )
    }

    if let nextDay = payload.nextDayWithSchedule(after: now), let first = nextDay.courses.first {
      let target = now.addingTimeInterval(15 * 60)
      let title = first.room.isEmpty ? first.name : "\(first.room) · \(first.name)"
      let shortRoom = compactShortRoom(first.room, fallback: first.displayStartTime)
      return AhpuLiveAttributes.ContentState(
        kind: "class_upcoming",
        title: title,
        subtitle: "\(nextDay.label) \(first.displayTimeRange)（预览）",
        weatherLine: weatherLine,
        chipText: "课前",
        badgeText: first.room.isEmpty ? nextDay.label : first.room,
        chipDisplayMode: chipMode,
        shortRoomTime: shortRoom,
        targetEpochMs: Int64(target.timeIntervalSince1970 * 1000.0),
        accentArgb: payload.accentArgb
      )
    }
    return nil
  }

  @available(iOS 16.2, *)
  private func buildMockPreviewState(
    scenario: String,
    accentArgb: Int64,
    chipDisplayMode: String,
    now: Date
  ) -> AhpuLiveAttributes.ContentState {
    switch scenario {
    case "exam_upcoming":
      let target = now.addingTimeInterval(45 * 60)
      return AhpuLiveAttributes.ContentState(
        kind: "exam_upcoming",
        title: "考前 · 高等数学 A",
        subtitle: "考场：2教305 · 座位 18 号",
        weatherLine: "请带好学生证与准考证",
        chipText: "考前",
        badgeText: "2教305",
        chipDisplayMode: chipDisplayMode,
        shortRoomTime: "2教305",
        targetEpochMs: Int64(target.timeIntervalSince1970 * 1000.0),
        accentArgb: 0xFFE11D48
      )
    case "low_electricity":
      return AhpuLiveAttributes.ContentState(
        kind: "low_electricity",
        title: "男生 12 栋 · 宿舍电费不足",
        subtitle: "当前余额 8.50 元 · 低于 20 元阈值",
        weatherLine: "请及时充值，避免宿舍断电",
        chipText: "低电费",
        badgeText: "8.5元",
        chipDisplayMode: chipDisplayMode,
        shortRoomTime: "8.5元",
        targetEpochMs: 0,
        accentArgb: 0xFFD97706
      )
    default:
      let target = now.addingTimeInterval(15 * 60)
      return AhpuLiveAttributes.ContentState(
        kind: "class_upcoming",
        title: "2教305 · 高等数学 A",
        subtitle: "14:00 上课（第 5-6 节）",
        weatherLine: "阴 18°C · 芜湖校本部",
        chipText: "课前",
        badgeText: "2教305",
        chipDisplayMode: chipDisplayMode,
        shortRoomTime: "2教305",
        targetEpochMs: Int64(target.timeIntervalSince1970 * 1000.0),
        accentArgb: accentArgb
      )
    }
  }

  private func compactShortRoom(_ room: String, fallback: String) -> String {
    let trimmed = room.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return fallback }
    if trimmed.count <= 6 { return trimmed }
    return String(trimmed.prefix(6))
  }

  @available(iOS 16.2, *)
  @discardableResult
  private func upsertActivity(
    eventKey: String,
    state: AhpuLiveAttributes.ContentState,
    isPreview: Bool
  ) async -> Bool {
    let staleDate: Date? = state.targetEpochMs > 0
      ? Date(timeIntervalSince1970: TimeInterval(state.targetEpochMs) / 1000.0)
      : Date().addingTimeInterval(isPreview ? 35 : 3600)
    let content = ActivityContent(state: state, staleDate: staleDate)

    // 先清理旧活动，避免灵动岛同时堆叠多条
    for act in Activity<AhpuLiveAttributes>.activities {
      if act.attributes.eventKey == eventKey && act.attributes.isPreview == isPreview {
        await act.update(content)
        activeTitleCache = state.title
        activeKindCache = state.kind
        activeChipCache = state.chipText
        previewActiveCache = isPreview
        return true
      } else {
        await act.end(nil, dismissalPolicy: .immediate)
      }
    }

    do {
      let attrs = AhpuLiveAttributes(eventKey: eventKey, isPreview: isPreview)
      _ = try Activity<AhpuLiveAttributes>.request(
        attributes: attrs,
        content: content,
        pushType: nil
      )
      activeTitleCache = state.title
      activeKindCache = state.kind
      activeChipCache = state.chipText
      previewActiveCache = isPreview
      return true
    } catch {
      return false
    }
  }

  @available(iOS 16.2, *)
  private func endAllNonPreviewActivities() async {
    for act in Activity<AhpuLiveAttributes>.activities where !act.attributes.isPreview {
      await act.end(nil, dismissalPolicy: .immediate)
    }
    if !previewActiveCache {
      activeTitleCache = ""
      activeKindCache = ""
      activeChipCache = ""
    }
  }

  @available(iOS 16.2, *)
  private func endPreviewActivities() async {
    for act in Activity<AhpuLiveAttributes>.activities where act.attributes.isPreview {
      await act.end(nil, dismissalPolicy: .immediate)
    }
    previewActiveCache = false
  }
  #endif

  private func buildWeatherLine(_ w: AhpuWidgetWeather) -> String {
    guard w.enabled else { return "" }
    if !w.tip.isEmpty { return w.tip }
    let joined = [w.condLabel, w.tempText].filter { !$0.isEmpty }.joined(separator: " ")
    return joined
  }

  private func findNextTriggerSummary(
    payload: AhpuWidgetPayload,
    now: Date
  ) -> (epochMs: Int64, label: String)? {
    let cal = Calendar.current
    let comps = cal.dateComponents([.hour, .minute], from: now)
    let nowMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    let lead = max(5, min(90, payload.prefs.liveUpdatesLeadMinutes))

    if let today = payload.day(for: now) {
      var candidates: [(triggerMin: Int, label: String)] = []
      if payload.prefs.liveUpdatesShowExam {
        for ex in today.exams where ex.startMin > nowMin {
          let triggerMin = max(0, ex.startMin - 60)
          if triggerMin > nowMin {
            let hhmm = String(format: "%02d:%02d", triggerMin / 60, triggerMin % 60)
            candidates.append((triggerMin, "今日 \(hhmm) · 考前 \(ex.courseName)"))
          }
        }
      }
      for c in today.courses where c.startMin > nowMin {
        let triggerMin = max(0, c.startMin - lead)
        if triggerMin > nowMin {
          let hhmm = String(format: "%02d:%02d", triggerMin / 60, triggerMin % 60)
          candidates.append((triggerMin, "今日 \(hhmm) · \(c.name)"))
        }
      }
      if let earliest = candidates.min(by: { $0.triggerMin < $1.triggerMin }) {
        let fireDate = cal.startOfDay(for: now).addingTimeInterval(TimeInterval(earliest.triggerMin * 60))
        return (Int64(fireDate.timeIntervalSince1970 * 1000.0), earliest.label)
      }
    }
    if let nextDay = payload.nextDayWithSchedule(after: now) {
      if let first = nextDay.courses.first {
        let hhmm = String(format: "%02d:%02d", first.startMin / 60, first.startMin % 60)
        return (0, "\(nextDay.label) \(hhmm) · \(first.name)")
      }
      if let firstEx = nextDay.exams.first {
        let hhmm = String(format: "%02d:%02d", firstEx.startMin / 60, firstEx.startMin % 60)
        return (0, "\(nextDay.label) \(hhmm) · 考前 \(firstEx.courseName)")
      }
    }
    return nil
  }
}
