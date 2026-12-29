import SwiftUI
import WidgetKit

/// iOS 本周课表总览小组件（对标 Android 4×6，支持 iPhone 4×4 与 iPad 8×4）。
///
/// 完整复刻小组件工坊 `weekStyle` 双样式：
/// - `bentoRows`：周一至周日 Bento 日程行清单（高亮今日、标注考试红标与课程摘要）；
/// - `colorGrid`：彩色周课表网格（周一~周五/周日多列彩色色块，一眼看清全周满课与空课）。
///
/// 与 `AhpuTimetableWidget` 共享同一个 `AhpuWidgetExtension.appex`，不占用额外 App ID。
/// 专为本周总览小组件设计的极简 2-entry Provider（当前 + 次日 00:01，`.atEnd` 策略），
/// 相比复用单日 15-entry Provider 降低约 7 倍扩展归档峰值内存，严守 30 MB 红线。
struct AhpuWeekTimetableProvider: TimelineProvider {
  func placeholder(in context: Context) -> AhpuTimetableEntry {
    AhpuTimetableEntry(date: Date(), payload: nil, skinBg: nil, skinSticker: nil)
  }

  func getSnapshot(in context: Context, completion: @escaping (AhpuTimetableEntry) -> Void) {
    completion(makeEntry(at: Date()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<AhpuTimetableEntry>) -> Void) {
    let now = Date()
    let cal = Calendar.current
    let payload = AhpuWidgetPayload.parse(AhpuSharedStore.loadPayload())
    let bg = AhpuSharedStore.loadSharedImage(filename: AhpuSharedStore.skinBgFilename)
    let sticker = AhpuSharedStore.loadSharedImage(filename: AhpuSharedStore.skinStickerFilename)
    var dates: [Date] = [now]
    if let tomorrowStart = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) {
      dates.append(tomorrowStart.addingTimeInterval(60))
    }
    let entries = dates.map { d in
      AhpuTimetableEntry(date: d, payload: payload, skinBg: bg, skinSticker: sticker)
    }
    completion(Timeline(entries: entries, policy: .atEnd))
  }

  private func makeEntry(at date: Date) -> AhpuTimetableEntry {
    AhpuTimetableEntry(
      date: date,
      payload: AhpuWidgetPayload.parse(AhpuSharedStore.loadPayload()),
      skinBg: AhpuSharedStore.loadSharedImage(filename: AhpuSharedStore.skinBgFilename),
      skinSticker: AhpuSharedStore.loadSharedImage(filename: AhpuSharedStore.skinStickerFilename)
    )
  }
}

struct AhpuWeekTimetableWidget: Widget {
  let kind: String = "AhpuWeekTimetableWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: AhpuWeekTimetableProvider()) { entry in
      AhpuWeekTimetableWidgetView(entry: entry)
        .widgetURL(URL(string: "\(AhpuSharedStore.urlScheme)://timetable"))
    }
    .configurationDisplayName("\(AhpuSharedStore.appDisplayName) 本周总览")
    .description("全周课程 Bento 清单与彩色周网格视图（支持 iPhone 大号与 iPad 超大号小组件）。")
    .supportedFamilies(supportedWeekFamilies())
    .ahpuContentMarginsDisabled()
  }

  private func supportedWeekFamilies() -> [WidgetFamily] {
    #if os(iOS)
    if #available(iOS 15.0, *) {
      return [.systemLarge, .systemExtraLarge]
    }
    #endif
    return [.systemLarge]
  }
}

private struct AhpuWeekTimetableWidgetView: View {
  @Environment(\.widgetFamily) var family
  @Environment(\.colorScheme) var systemScheme
  let entry: AhpuTimetableEntry

  var body: some View {
    let theme = AhpuWidgetTheme.resolve(
      payload: entry.payload,
      systemScheme: systemScheme,
      hasSkinBg: entry.skinBg != nil
    )

    AhpuWidgetSkinRoot(
      theme: theme,
      skinBg: entry.skinBg,
      skinSticker: entry.skinSticker,
      stickerSize: 38,
      padding: 13
    ) {
      if let payload = entry.payload {
        let state = AhpuWidgetRuntimeState.resolve(payload: payload, at: entry.date)
        let isStaleWeek = state.isStaleCrossDay ||
          (!payload.weekDays.isEmpty && !payload.weekDays.contains { $0.isoDate == state.todayIso })
        if isStaleWeek {
          staleWeekPlaceholder(payload: payload, theme: theme)
        } else {
          VStack(alignment: .leading, spacing: 7) {
            weekHeader(payload: payload, state: state, theme: theme)
            if payload.prefs.normalizedWeekStyle == "colorGrid" {
              colorGridBody(payload: payload, state: state, theme: theme)
            } else {
              bentoRowsBody(payload: payload, state: state, theme: theme)
            }
          }
        }
      } else {
        emptyWeekPlaceholder(theme: theme)
      }
    }
  }

  @ViewBuilder
  private func weekHeader(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme
  ) -> some View {
    let weekPrefix = payload.weekLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? (payload.week > 0 ? "第\(payload.week)周" : "本周")
      : payload.weekLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    HStack(spacing: 6) {
      Text("\(weekPrefix) · 本周课表")
        .font(.system(size: 12.5, weight: .bold))
        .foregroundColor(theme.accent)
        .lineLimit(1)
      Spacer(minLength: 4)
      if payload.prefs.showWeather && payload.weather.enabled && !payload.weather.tempText.isEmpty {
        Text("\(payload.weather.condLabel) \(payload.weather.tempText)")
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundColor(theme.secondaryText)
      }
    }
  }

  // MARK: - Style 1: Bento Rows (周一~周日紧凑日程条)

  @ViewBuilder
  private func bentoRowsBody(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme
  ) -> some View {
    let days = resolvedWeekDays(payload: payload)
    let hasWeekendCourses = days.suffix(2).contains { !$0.courses.isEmpty || !$0.exams.isEmpty }
    let visibleDays = hasWeekendCourses ? days : Array(days.prefix(5))

    VStack(spacing: hasWeekendCourses ? 4.5 : 6.5) {
      ForEach(Array(visibleDays.enumerated()), id: \.offset) { _, day in
        let isToday = (day.isoDate == state.todayIso) || (state.dayOffset == 0 && day.isToday)
        bentoDayRow(day: day, isToday: isToday, payload: payload, theme: theme)
      }
    }
    Spacer(minLength: 0)
  }

  @ViewBuilder
  private func bentoDayRow(
    day: AhpuWidgetDay,
    isToday: Bool,
    payload: AhpuWidgetPayload,
    theme: AhpuWidgetTheme
  ) -> some View {
    let crimson = Color(red: 0.88, green: 0.11, blue: 0.28)
    HStack(spacing: 7) {
      VStack(spacing: 0.5) {
        Text(day.label)
          .font(.system(size: 10.5, weight: .bold))
          .foregroundColor(isToday ? .white : theme.primaryText)
        Text(day.dateText)
          .font(.system(size: 8.5, weight: .medium))
          .foregroundColor(isToday ? .white.opacity(0.86) : theme.tertiaryText)
      }
      .frame(width: 34, height: 30)
      .background(isToday ? theme.accent : theme.subtleBg)
      .clipShape(RoundedRectangle(cornerRadius: 7))

      if day.courses.isEmpty && day.exams.isEmpty {
        Text("全天无课")
          .font(.system(size: 10.5))
          .foregroundColor(theme.tertiaryText)
        Spacer(minLength: 0)
      } else {
        HStack(spacing: 4) {
          if let exam = day.exams.first {
            Text("考·\(exam.courseName)")
              .font(.system(size: 10, weight: .bold))
              .foregroundColor(.white)
              .lineLimit(1)
              .padding(.horizontal, 6)
              .padding(.vertical, 4)
              .background(crimson)
              .clipShape(RoundedRectangle(cornerRadius: 6))
          }
          let maxChips = family == .systemExtraLarge ? 4 : (day.exams.isEmpty ? 3 : 2)
          ForEach(Array(day.courses.prefix(maxChips).enumerated()), id: \.offset) { _, c in
            let col = theme.courseColor(c)
            HStack(spacing: 3) {
              Circle()
                .fill(col)
                .frame(width: 5, height: 5)
              Text(c.name)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(theme.primaryText)
                .lineLimit(1)
              if family == .systemExtraLarge && payload.prefs.showRoom && !c.room.isEmpty {
                Text(c.room)
                  .font(.system(size: 9))
                  .foregroundColor(theme.secondaryText)
                  .lineLimit(1)
              }
            }
            .padding(.horizontal, 5.5)
            .padding(.vertical, 4)
            .background(col.opacity(theme.isDark ? 0.22 : 0.12))
            .clipShape(RoundedRectangle(cornerRadius: 6))
          }
          let hiddenCount = max(0, day.courses.count - maxChips)
          if hiddenCount > 0 {
            Text("+\(hiddenCount)")
              .font(.system(size: 9.5, weight: .bold))
              .foregroundColor(theme.secondaryText)
          }
        }
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 4)
    .background(isToday ? theme.accent.opacity(theme.isDark ? 0.16 : 0.08) : theme.itemBg)
    .clipShape(RoundedRectangle(cornerRadius: 9))
  }

  // MARK: - Style 2: Color Grid (彩色周课表网格)

  @ViewBuilder
  private func colorGridBody(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme
  ) -> some View {
    let days = resolvedWeekDays(payload: payload)
    let hasWeekendCourses = days.suffix(2).contains { !$0.courses.isEmpty || !$0.exams.isEmpty }
    let visibleDays = hasWeekendCourses ? days : Array(days.prefix(5))
    let crimson = Color(red: 0.88, green: 0.11, blue: 0.28)

    HStack(alignment: .top, spacing: 5) {
      ForEach(Array(visibleDays.enumerated()), id: \.offset) { _, day in
        let isToday = (day.isoDate == state.todayIso) || (state.dayOffset == 0 && day.isToday)
        VStack(spacing: 4) {
          VStack(spacing: 0.5) {
            Text(day.label.replacingOccurrences(of: "周", with: ""))
              .font(.system(size: 10.5, weight: .bold))
              .foregroundColor(isToday ? .white : theme.primaryText)
            Text(day.dateText)
              .font(.system(size: 8.5, weight: .medium))
              .foregroundColor(isToday ? .white.opacity(0.85) : theme.tertiaryText)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 3.5)
          .background(isToday ? theme.accent : theme.subtleBg)
          .clipShape(RoundedRectangle(cornerRadius: 6))

          if let ex = day.exams.first {
            VStack(alignment: .leading, spacing: 1) {
              Text("考 \(ex.courseName)")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(2)
              if !ex.room.isEmpty {
                Text(ex.room)
                  .font(.system(size: 8))
                  .foregroundColor(.white.opacity(0.85))
                  .lineLimit(1)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
            .background(crimson)
            .clipShape(RoundedRectangle(cornerRadius: 6))
          }

          if day.courses.isEmpty && day.exams.isEmpty {
            Spacer(minLength: 4)
            Text("—")
              .font(.system(size: 10))
              .foregroundColor(theme.tertiaryText)
            Spacer(minLength: 4)
          } else {
            let maxBlocks = day.exams.isEmpty ? 5 : 4
            ForEach(Array(day.courses.prefix(maxBlocks).enumerated()), id: \.offset) { _, c in
              let col = theme.courseColor(c)
              VStack(alignment: .leading, spacing: 1) {
                Text(c.name)
                  .font(.system(size: 9, weight: .bold))
                  .foregroundColor(theme.primaryText)
                  .lineLimit(2)
                if payload.prefs.showRoom && !c.room.isEmpty {
                  Text(c.room)
                    .font(.system(size: 7.5))
                    .foregroundColor(theme.secondaryText)
                    .lineLimit(1)
                } else {
                  Text(c.displayStartTime)
                    .font(.system(size: 7.5, design: .rounded))
                    .foregroundColor(theme.secondaryText)
                    .lineLimit(1)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 4)
              .padding(.vertical, 4)
              .background(col.opacity(theme.isDark ? 0.28 : 0.16))
              .overlay(
                RoundedRectangle(cornerRadius: 6)
                  .stroke(col.opacity(0.45), lineWidth: 0.6)
              )
              .clipShape(RoundedRectangle(cornerRadius: 6))
            }
          }
          Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
    }
  }

  private func resolvedWeekDays(payload: AhpuWidgetPayload) -> [AhpuWidgetDay] {
    if !payload.weekDays.isEmpty { return payload.weekDays }
    return payload.upcomingDays
  }

  @ViewBuilder
  private func staleWeekPlaceholder(payload: AhpuWidgetPayload, theme: AhpuWidgetTheme) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("AHPU Next · 本周课表")
        .font(.system(size: 13, weight: .bold))
        .foregroundColor(theme.accent)
      Spacer()
      Text("本周课表已跨周")
        .font(.system(size: 15, weight: .bold))
        .foregroundColor(theme.primaryText)
      Text("点击打开 App 自动同步最新教学周课表")
        .font(.system(size: 11.5))
        .foregroundColor(theme.secondaryText)
      Spacer()
    }
  }

  @ViewBuilder
  private func emptyWeekPlaceholder(theme: AhpuWidgetTheme) -> some View {
    let hasGroup = AhpuSharedStore.activeAppGroupId() != nil
    VStack(alignment: .leading, spacing: 6) {
      Text("AHPU Next · 本周总览")
        .font(.system(size: 13, weight: .bold))
        .foregroundColor(theme.accent)
      Spacer()
      Text(hasGroup ? "打开 App 同步课表" : "小组件共享容器未就绪")
        .font(.system(size: 14, weight: .semibold))
        .foregroundColor(theme.primaryText)
      Text(
        hasGroup
          ? "支持 Bento 日程行与彩色周网格两种本周视图"
          : "请确认使用带 App Group 签名的完整版安装包（模拟器需保留 entitlements 签名）"
      )
      .font(.system(size: 11))
      .foregroundColor(theme.secondaryText)
      .lineLimit(3)
      Spacer()
    }
  }
}
