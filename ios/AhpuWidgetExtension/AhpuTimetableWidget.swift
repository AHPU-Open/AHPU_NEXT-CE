import SwiftUI
import WidgetKit

// MARK: - Color & WidgetKit Compatibility Helpers

extension Color {
  init(argb: Int64) {
    let a = Double((argb >> 24) & 0xFF) / 255.0
    let r = Double((argb >> 16) & 0xFF) / 255.0
    let g = Double((argb >> 8) & 0xFF) / 255.0
    let b = Double(argb & 0xFF) / 255.0
    self.init(.sRGB, red: r, green: g, blue: b, opacity: a > 0 ? a : 1.0)
  }
}

extension View {
  @ViewBuilder
  func ahpuWidgetBackground<Background: View>(@ViewBuilder _ bg: () -> Background) -> some View {
    if #available(iOS 17.0, *) {
      containerBackground(for: .widget) { bg() }
    } else {
      background(bg())
    }
  }
}

extension WidgetConfiguration {
  func ahpuContentMarginsDisabled() -> some WidgetConfiguration {
    if #available(iOS 17.0, *) {
      return contentMarginsDisabled()
    } else {
      return self
    }
  }
}

// MARK: - Shared Widget Theme & Skin Root (Reused by Timetable & Week Widgets)

struct AhpuWidgetTheme {
  let isDark: Bool
  let accent: Color
  let primaryText: Color
  let secondaryText: Color
  let tertiaryText: Color
  let cardBg: Color
  let itemBg: Color
  let subtleBg: Color
  let divider: Color
  let hasSkinBg: Bool
  let skinScrimAlpha: Double
  let syncPalette: Bool
  let paletteArgbs: [Int64]

  static func resolve(
    payload: AhpuWidgetPayload?,
    systemScheme: ColorScheme,
    hasSkinBg: Bool
  ) -> AhpuWidgetTheme {
    let mode = payload?.prefs.themeMode ?? "system"
    let isDark: Bool
    if mode == "dark" {
      isDark = true
    } else if mode == "light" {
      isDark = false
    } else {
      isDark = (systemScheme == .dark)
    }

    let accent = Color(argb: payload?.accentArgb ?? 0xFF0082EF)
    let opacity = min(max(payload?.prefs.opacity ?? 0.94, 0.45), 1.0)
    let pureBlack = payload?.prefs.pureBlackDark ?? false

    let cardBg: Color
    if hasSkinBg {
      cardBg = (isDark ? Color.black : Color.white).opacity(min(opacity * 0.72, 0.80))
    } else if isDark {
      cardBg = pureBlack
        ? Color.black.opacity(opacity)
        : Color(red: 0.10, green: 0.11, blue: 0.14).opacity(opacity)
    } else {
      cardBg = Color(red: 0.96, green: 0.97, blue: 0.99).opacity(opacity)
    }

    let itemBg: Color
    if isDark {
      itemBg = Color.white.opacity(hasSkinBg ? 0.13 : 0.08)
    } else {
      itemBg = Color.white.opacity(hasSkinBg ? 0.74 : 0.92)
    }

    let subtleBg: Color = isDark
      ? Color.white.opacity(0.06)
      : Color.black.opacity(0.045)

    return AhpuWidgetTheme(
      isDark: isDark,
      accent: accent,
      primaryText: isDark ? Color.white : Color(red: 0.08, green: 0.10, blue: 0.14),
      secondaryText: isDark ? Color.white.opacity(0.74) : Color(red: 0.34, green: 0.39, blue: 0.48),
      tertiaryText: isDark ? Color.white.opacity(0.52) : Color(red: 0.50, green: 0.55, blue: 0.63),
      cardBg: cardBg,
      itemBg: itemBg,
      subtleBg: subtleBg,
      divider: isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08),
      hasSkinBg: hasSkinBg,
      skinScrimAlpha: max(payload?.skinScrimAlpha ?? 0.22, 0.18),
      syncPalette: payload?.prefs.syncPalette ?? true,
      paletteArgbs: payload?.paletteArgbs ?? []
    )
  }

  func courseColor(_ course: AhpuWidgetCourse) -> Color {
    if syncPalette && !paletteArgbs.isEmpty {
      let idx = abs(course.colorIndex) % paletteArgbs.count
      return Color(argb: paletteArgbs[idx])
    }
    return accent
  }
}

struct AhpuWidgetSkinRoot<Content: View>: View {
  let theme: AhpuWidgetTheme
  let skinBg: UIImage?
  let skinSticker: UIImage?
  let stickerSize: CGFloat
  let padding: CGFloat
  @ViewBuilder let content: () -> Content

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      content()
        .padding(padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

      if let sticker = skinSticker {
        Image(uiImage: sticker)
          .resizable()
          .scaledToFit()
          .frame(width: stickerSize, height: stickerSize)
          .opacity(0.92)
          .padding(6)
      }
    }
    .ahpuWidgetBackground {
      ZStack {
        theme.cardBg
        if let bg = skinBg {
          Image(uiImage: bg)
            .resizable()
            .scaledToFill()
          Color(theme.isDark ? .black : .white)
            .opacity(theme.skinScrimAlpha)
        }
      }
    }
  }
}

// MARK: - Timeline Entry & Provider

struct AhpuTimetableEntry: TimelineEntry {
  let date: Date
  let payload: AhpuWidgetPayload?
  let skinBg: UIImage?
  let skinSticker: UIImage?
}

struct AhpuTimetableProvider: TimelineProvider {
  func placeholder(in context: Context) -> AhpuTimetableEntry {
    AhpuTimetableEntry(date: Date(), payload: nil, skinBg: nil, skinSticker: nil)
  }

  func getSnapshot(in context: Context, completion: @escaping (AhpuTimetableEntry) -> Void) {
    completion(makeEntry(at: Date()))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<AhpuTimetableEntry>) -> Void) {
    let now = Date()
    let payload = AhpuWidgetPayload.parse(AhpuSharedStore.loadPayload())
    let bg = AhpuSharedStore.loadSharedImage(filename: AhpuSharedStore.skinBgFilename)
    let sticker = AhpuSharedStore.loadSharedImage(filename: AhpuSharedStore.skinStickerFilename)

    var dates: [Date] = [now]
    let cal = Calendar.current
    let startOfToday = cal.startOfDay(for: now)

    // 按今日所有课程/考试起止时刻生成精确刷新节点，下课瞬间零延迟翻页
    if let payload = payload {
      let rt = AhpuWidgetRuntimeState.resolve(payload: payload, at: now, calendar: cal)
      var minuteMarks = Set<Int>()
      for c in rt.allTodayCourses {
        minuteMarks.insert(c.startMinutes)
        minuteMarks.insert(c.endMinutes)
      }
      for ex in rt.allTodayExams {
        if ex.startMinutes > 0 { minuteMarks.insert(ex.startMinutes) }
        if ex.endMinutes > 0 { minuteMarks.insert(ex.endMinutes) }
      }
      for m in minuteMarks.sorted() {
        let markDate = startOfToday.addingTimeInterval(TimeInterval(m * 60))
        if markDate > now {
          dates.append(markDate)
        }
      }
    }

    // 跨天零点 00:01 自动翻页至次日离线课表
    if let tomorrowStart = cal.date(byAdding: .day, value: 1, to: startOfToday) {
      dates.append(tomorrowStart.addingTimeInterval(60))
    }

    let entries = dates.map { d in
      AhpuTimetableEntry(date: d, payload: payload, skinBg: bg, skinSticker: sticker)
    }
    let nextReload = cal.date(byAdding: .hour, value: 4, to: now) ?? now.addingTimeInterval(14400)
    completion(Timeline(entries: entries, policy: .after(nextReload)))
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

// MARK: - Widget Definition

struct AhpuTimetableWidget: Widget {
  let kind: String = "AhpuTimetableWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: AhpuTimetableProvider()) { entry in
      AhpuTimetableWidgetView(entry: entry)
        .widgetURL(URL(string: "\(AhpuSharedStore.urlScheme)://timetable"))
    }
    .configurationDisplayName("\(AhpuSharedStore.appDisplayName) 课表")
    .description("支持 2×2 双风格、4×2/4×4 焦点时间轴 / 今明双栏 / 极简清单、考试倒计时、校园天气与皮肤壁纸。")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    .ahpuContentMarginsDisabled()
  }
}

// MARK: - Main View

private struct AhpuTimetableWidgetView: View {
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
      stickerSize: family == .systemSmall ? 32 : 42,
      padding: family == .systemSmall ? 12 : 14
    ) {
      if let payload = entry.payload {
        let state = AhpuWidgetRuntimeState.resolve(payload: payload, at: entry.date)
        if state.isStaleCrossDay {
          staleCrossDayView(payload: payload, theme: theme)
        } else {
          switch family {
          case .systemSmall:
            smallContent(payload: payload, state: state, theme: theme)
          case .systemMedium:
            mediumContent(payload: payload, state: state, theme: theme)
          default:
            largeContent(payload: payload, state: state, theme: theme)
          }
        }
      } else {
        emptyPlaceholder(theme: theme)
      }
    }
  }

  // MARK: - 2x2 Small Widget (focusTime / compactStack)

  @ViewBuilder
  private func smallContent(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme
  ) -> some View {
    let showPreview = payload.prefs.showTomorrow && state.allTodayFinished
    if payload.prefs.normalizedCompactStyle == "compactStack" {
      smallCompactStack(payload: payload, state: state, theme: theme, showPreview: showPreview)
    } else {
      smallFocusTime(payload: payload, state: state, theme: theme, showPreview: showPreview)
    }
  }

  @ViewBuilder
  private func smallFocusTime(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme,
    showPreview: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 4) {
        Text(showPreview ? state.previewSectionTitle : state.todayCompactDate)
          .font(.system(size: 11, weight: .bold))
          .foregroundColor(theme.accent)
          .lineLimit(1)
        Spacer(minLength: 2)
        if payload.prefs.showRemaining && !state.activeTodayCourses.isEmpty {
          Text("剩\(state.activeTodayCourses.count)节")
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(theme.accent)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(theme.accent.opacity(0.14))
            .clipShape(Capsule())
        } else if payload.prefs.showWeather && payload.weather.enabled && !payload.weather.tempText.isEmpty {
          Text(payload.weather.tempText)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(theme.secondaryText)
        }
      }

      if let exam = state.activeTodayExams.first {
        Spacer(minLength: 2)
        HStack(spacing: 4) {
          pillTag("考试", fg: .white, bg: Color(red: 0.88, green: 0.11, blue: 0.28))
          if !exam.seat.isEmpty {
            pillTag("座\(exam.seat)", fg: Color(red: 0.88, green: 0.11, blue: 0.28), bg: Color.red.opacity(0.14))
          }
        }
        Text(exam.timeRange.isEmpty ? "今日考试" : exam.timeRange)
          .font(.system(size: 18, weight: .bold, design: .rounded))
          .monospacedDigit()
          .foregroundColor(Color(red: 0.88, green: 0.11, blue: 0.28))
          .lineLimit(1)
        Text(exam.courseName)
          .font(.system(size: 13, weight: .bold))
          .foregroundColor(theme.primaryText)
          .lineLimit(2)
        if !exam.room.isEmpty {
          Text(exam.room)
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(theme.secondaryText)
            .lineLimit(1)
        }
      } else if let nextC = state.activeTodayCourses.first {
        let ongoing = nextC.startMinutes <= state.nowMinutes
        let barColor = theme.courseColor(nextC)
        Spacer(minLength: 2)
        HStack(spacing: 4) {
          pillTag(
            ongoing ? "上课中" : "下一节",
            fg: ongoing ? .white : barColor,
            bg: ongoing ? barColor : barColor.opacity(0.15)
          )
          if nextC.isEndingCourse {
            pillTag("结课", fg: Color.orange, bg: Color.orange.opacity(0.16))
          }
        }
        Text(nextC.displayStartTime)
          .font(.system(size: 24, weight: .heavy, design: .rounded))
          .monospacedDigit()
          .foregroundColor(theme.primaryText)
          .lineLimit(1)
        Text(nextC.name)
          .font(.system(size: 13, weight: .bold))
          .foregroundColor(theme.primaryText)
          .lineLimit(1)
        Text(courseMetaLine(nextC, prefs: payload.prefs, includeTime: false))
          .font(.system(size: 10, weight: .medium))
          .foregroundColor(theme.secondaryText)
          .lineLimit(1)
      } else if showPreview, let first = state.previewCourses.first {
        Spacer(minLength: 2)
        HStack(spacing: 4) {
          if state.previewHasEarlyEight {
            pillTag("早八预警", fg: .white, bg: Color.orange)
          } else {
            pillTag("下日预告", fg: theme.accent, bg: theme.accent.opacity(0.14))
          }
        }
        Text(first.displayStartTime)
          .font(.system(size: 22, weight: .heavy, design: .rounded))
          .monospacedDigit()
          .foregroundColor(theme.primaryText)
          .lineLimit(1)
        Text(first.name)
          .font(.system(size: 13, weight: .bold))
          .foregroundColor(theme.primaryText)
          .lineLimit(1)
        Text(courseMetaLine(first, prefs: payload.prefs, includeTime: false))
          .font(.system(size: 10))
          .foregroundColor(theme.secondaryText)
          .lineLimit(1)
      } else {
        Spacer()
        Text("今日已上完")
          .font(.system(size: 15, weight: .bold))
          .foregroundColor(theme.primaryText)
        if let futureEx = state.nextFutureExam {
          Text("考 · \(futureEx.courseName) 剩\(futureEx.daysLeft)天")
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(Color(red: 0.88, green: 0.11, blue: 0.28))
            .lineLimit(2)
        } else {
          Text("近期无课，保持好节奏")
            .font(.system(size: 10))
            .foregroundColor(theme.secondaryText)
        }
        Spacer()
      }
    }
  }

  @ViewBuilder
  private func smallCompactStack(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme,
    showPreview: Bool
  ) -> some View {
    let items: [AhpuWidgetCourse] = showPreview ? state.previewCourses : state.activeTodayCourses
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 4) {
        Text(showPreview ? state.previewSectionTitle : state.todayCompactDate)
          .font(.system(size: 11, weight: .bold))
          .foregroundColor(theme.accent)
          .lineLimit(1)
        Spacer(minLength: 2)
        if showPreview && state.previewHasEarlyEight {
          pillTag("早八", fg: .white, bg: Color.orange)
        } else if !showPreview && payload.prefs.showRemaining && !state.activeTodayCourses.isEmpty {
          Text("剩\(state.activeTodayCourses.count)")
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(theme.accent)
        } else if payload.prefs.showWeather && payload.weather.enabled && !payload.weather.tempText.isEmpty {
          Text(payload.weather.tempText)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(theme.secondaryText)
        }
      }

      if let exam = state.activeTodayExams.first {
        compactExamCard(exam: exam, theme: theme)
      }

      if !items.isEmpty {
        let cap = state.activeTodayExams.isEmpty ? 2 : 1
        ForEach(Array(items.prefix(cap).enumerated()), id: \.offset) { _, c in
          compactCourseCard(course: c, payload: payload, theme: theme, ongoing: !showPreview && c.startMinutes <= state.nowMinutes)
        }
      } else if state.activeTodayExams.isEmpty {
        Spacer()
        Text(showPreview ? "明日也无课" : "今日已无课")
          .font(.system(size: 13, weight: .bold))
          .foregroundColor(theme.primaryText)
        if let futureEx = state.nextFutureExam {
          Text("距\(futureEx.courseName)考试 \(futureEx.daysLeft) 天")
            .font(.system(size: 10))
            .foregroundColor(Color(red: 0.88, green: 0.11, blue: 0.28))
            .lineLimit(2)
        }
        Spacer()
      }
      Spacer(minLength: 0)
    }
  }

  // MARK: - 4x2 Medium Widget (focusTimeline / dualColumn / agendaList)

  @ViewBuilder
  private func mediumContent(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme
  ) -> some View {
    switch payload.prefs.normalizedLayoutMode {
    case "dualColumn":
      dualColumnView(payload: payload, state: state, theme: theme, maxRows: 3, showExamTeaser: false)
    case "agendaList":
      agendaListView(payload: payload, state: state, theme: theme, maxRows: 3, isLarge: false)
    default:
      focusTimelineView(payload: payload, state: state, theme: theme, maxRows: 2, isLarge: false)
    }
  }

  // MARK: - 4x4 Large Widget (focusTimeline / dualColumn / agendaList + Teasers)

  @ViewBuilder
  private func largeContent(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme
  ) -> some View {
    switch payload.prefs.normalizedLayoutMode {
    case "dualColumn":
      dualColumnView(payload: payload, state: state, theme: theme, maxRows: 5, showExamTeaser: true)
    case "agendaList":
      agendaListView(payload: payload, state: state, theme: theme, maxRows: 6, isLarge: true)
    default:
      focusTimelineView(payload: payload, state: state, theme: theme, maxRows: 4, isLarge: true)
    }
  }

  // MARK: - Layout A: Focus Timeline (焦点时间轴)

  @ViewBuilder
  private func focusTimelineView(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme,
    maxRows: Int,
    isLarge: Bool
  ) -> some View {
    let showPreview = payload.prefs.showTomorrow && state.allTodayFinished
    let displayCourses = showPreview ? state.previewCourses : state.activeTodayCourses

    VStack(alignment: .leading, spacing: isLarge ? 7 : 6) {
      widgetHeader(
        title: showPreview ? "明日预告 · \(state.previewSectionTitle)" : "第\(payload.week)周 · \(state.todayShortTitle)",
        remainingCount: showPreview ? 0 : state.activeTodayCourses.count,
        earlyEight: showPreview && state.previewHasEarlyEight,
        payload: payload,
        theme: theme
      )

      if !state.weatherTip.isEmpty {
        weatherTipBanner(tip: state.weatherTip, isSevere: state.weatherIsSevere, theme: theme)
      }

      if !showPreview && !state.activeTodayExams.isEmpty {
        ForEach(Array(state.activeTodayExams.prefix(isLarge ? 2 : 1).enumerated()), id: \.offset) { _, ex in
          examRow(exam: ex, theme: theme)
        }
      }

      if !displayCourses.isEmpty {
        let cap = max(1, maxRows - (showPreview ? 0 : min(state.activeTodayExams.count, isLarge ? 2 : 1)))
        let sliced = Array(displayCourses.prefix(cap))
        VStack(alignment: .leading, spacing: isLarge ? 6 : 5) {
          ForEach(Array(sliced.enumerated()), id: \.offset) { idx, c in
            timelineCourseRow(
              course: c,
              payload: payload,
              theme: theme,
              ongoing: !showPreview && c.startMinutes <= state.nowMinutes,
              isLast: idx == sliced.count - 1
            )
          }
        }
      } else if state.activeTodayExams.isEmpty {
        Spacer(minLength: 4)
        VStack(alignment: .leading, spacing: 3) {
          Text(showPreview ? "明日及近期均无课" : "今日课程已全部结束")
            .font(.system(size: 14, weight: .bold))
            .foregroundColor(theme.primaryText)
          Text(state.finishedTodayCount > 0 ? "今日已完成 \(state.finishedTodayCount) 节课，辛苦了" : "难得的空闲时光，好好充个电")
            .font(.system(size: 11))
            .foregroundColor(theme.secondaryText)
        }
        Spacer(minLength: 4)
      }

      Spacer(minLength: 0)

      if isLarge {
        if !showPreview && payload.prefs.showTomorrow && state.hasPreviewTarget {
          tomorrowTeaserBar(payload: payload, state: state, theme: theme)
        }
        if let futureEx = state.nextFutureExam {
          upcomingExamTeaserBar(exam: futureEx, theme: theme)
        }
      }
    }
  }

  // MARK: - Layout B: Dual Column (今明双栏并排)

  @ViewBuilder
  private func dualColumnView(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme,
    maxRows: Int,
    showExamTeaser: Bool
  ) -> some View {
    let rightTitle: String = !state.tomorrowCourses.isEmpty || !state.tomorrowExams.isEmpty
      ? "明天 \(state.tomorrowCompactDate)"
      : (!state.nextDayCourses.isEmpty && !state.nextDayTitle.isEmpty ? state.nextDayTitle : "明天 \(state.tomorrowCompactDate)")
    let rightCourses = !state.tomorrowCourses.isEmpty ? state.tomorrowCourses : state.nextDayCourses
    let rightEarlyEight = !state.tomorrowCourses.isEmpty ? state.tomorrowHasEarlyEight : state.nextDayHasEarlyEight

    VStack(alignment: .leading, spacing: showExamTeaser ? 7 : 5) {
      if showExamTeaser && !state.weatherTip.isEmpty {
        weatherTipBanner(tip: state.weatherTip, isSevere: state.weatherIsSevere, theme: theme)
      }

      HStack(alignment: .top, spacing: 10) {
        // 左栏：今天剩余
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 4) {
            Text("今天 \(state.todayCompactDate)")
              .font(.system(size: 11, weight: .bold))
              .foregroundColor(theme.accent)
              .lineLimit(1)
            Spacer(minLength: 2)
            if payload.prefs.showRemaining && !state.activeTodayCourses.isEmpty {
              Text("剩\(state.activeTodayCourses.count)")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(theme.accent)
            } else if payload.prefs.showWeather && payload.weather.enabled && !payload.weather.tempText.isEmpty {
              Text(payload.weather.tempText)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(theme.secondaryText)
            }
          }

          if !state.activeTodayExams.isEmpty {
            ForEach(Array(state.activeTodayExams.prefix(1).enumerated()), id: \.offset) { _, ex in
              compactExamCard(exam: ex, theme: theme)
            }
          }

          if !state.activeTodayCourses.isEmpty {
            let cap = max(1, maxRows - (state.activeTodayExams.isEmpty ? 0 : 1))
            ForEach(Array(state.activeTodayCourses.prefix(cap).enumerated()), id: \.offset) { _, c in
              compactCourseCard(
                course: c,
                payload: payload,
                theme: theme,
                ongoing: c.startMinutes <= state.nowMinutes
              )
            }
          } else if state.activeTodayExams.isEmpty {
            Spacer(minLength: 4)
            Text(state.finishedTodayCount > 0 ? "今日已上完" : "今日无课")
              .font(.system(size: 12, weight: .semibold))
              .foregroundColor(theme.secondaryText)
            Spacer(minLength: 4)
          }
          Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)

        Rectangle()
          .fill(theme.divider)
          .frame(width: 1)

        // 右栏：明天（或顺延下个有课日）
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 4) {
            Text(rightTitle)
              .font(.system(size: 11, weight: .bold))
              .foregroundColor(theme.secondaryText)
              .lineLimit(1)
            Spacer(minLength: 2)
            if rightEarlyEight {
              pillTag("早八", fg: .white, bg: Color.orange)
            } else if payload.prefs.showWeather && payload.weather.enabled && !payload.weather.tomorrowText.isEmpty {
              Text(payload.weather.tomorrowText)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(theme.tertiaryText)
                .lineLimit(1)
            }
          }

          if !state.tomorrowExams.isEmpty {
            ForEach(Array(state.tomorrowExams.prefix(1).enumerated()), id: \.offset) { _, ex in
              compactExamCard(exam: ex, theme: theme)
            }
          }

          if !rightCourses.isEmpty {
            let cap = max(1, maxRows - (state.tomorrowExams.isEmpty ? 0 : 1))
            ForEach(Array(rightCourses.prefix(cap).enumerated()), id: \.offset) { _, c in
              compactCourseCard(course: c, payload: payload, theme: theme, ongoing: false)
            }
          } else if state.tomorrowExams.isEmpty {
            Spacer(minLength: 4)
            Text("无课安排")
              .font(.system(size: 12, weight: .medium))
              .foregroundColor(theme.secondaryText)
            Spacer(minLength: 4)
          }
          Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
      }

      if showExamTeaser, let futureEx = state.nextFutureExam {
        upcomingExamTeaserBar(exam: futureEx, theme: theme)
      }
    }
  }

  // MARK: - Layout C: Agenda List (极简清单)

  @ViewBuilder
  private func agendaListView(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme,
    maxRows: Int,
    isLarge: Bool
  ) -> some View {
    let showPreview = payload.prefs.showTomorrow && state.allTodayFinished
    let displayCourses = showPreview ? state.previewCourses : state.activeTodayCourses

    VStack(alignment: .leading, spacing: isLarge ? 6 : 5) {
      widgetHeader(
        title: showPreview ? "明日 · \(state.previewSectionTitle)" : "第\(payload.week)周 · \(state.todayShortTitle)",
        remainingCount: showPreview ? 0 : state.activeTodayCourses.count,
        earlyEight: showPreview && state.previewHasEarlyEight,
        payload: payload,
        theme: theme
      )

      if isLarge && !state.weatherTip.isEmpty {
        weatherTipBanner(tip: state.weatherTip, isSevere: state.weatherIsSevere, theme: theme)
      }

      if !showPreview && !state.activeTodayExams.isEmpty {
        ForEach(Array(state.activeTodayExams.prefix(1).enumerated()), id: \.offset) { _, ex in
          examRow(exam: ex, theme: theme)
        }
      }

      if !displayCourses.isEmpty {
        let cap = max(1, maxRows - (!showPreview && !state.activeTodayExams.isEmpty ? 1 : 0))
        ForEach(Array(displayCourses.prefix(cap).enumerated()), id: \.offset) { _, c in
          agendaRow(
            course: c,
            payload: payload,
            theme: theme,
            ongoing: !showPreview && c.startMinutes <= state.nowMinutes
          )
        }
      } else if state.activeTodayExams.isEmpty {
        Spacer(minLength: 4)
        Text(showPreview ? "明日无课" : "今日剩余课程已清空")
          .font(.system(size: 13, weight: .semibold))
          .foregroundColor(theme.primaryText)
        Spacer(minLength: 4)
      }

      Spacer(minLength: 0)

      if isLarge {
        if !showPreview && payload.prefs.showTomorrow && state.hasPreviewTarget {
          tomorrowTeaserBar(payload: payload, state: state, theme: theme)
        }
        if let futureEx = state.nextFutureExam {
          upcomingExamTeaserBar(exam: futureEx, theme: theme)
        }
      }
    }
  }

  // MARK: - Reusable Subcomponents

  @ViewBuilder
  private func widgetHeader(
    title: String,
    remainingCount: Int,
    earlyEight: Bool,
    payload: AhpuWidgetPayload,
    theme: AhpuWidgetTheme
  ) -> some View {
    HStack(spacing: 6) {
      Text(title)
        .font(.system(size: 12, weight: .bold))
        .foregroundColor(theme.accent)
        .lineLimit(1)
      if earlyEight {
        pillTag("早八", fg: .white, bg: Color.orange)
      } else if payload.prefs.showRemaining && remainingCount > 0 {
        pillTag("剩\(remainingCount)节", fg: theme.accent, bg: theme.accent.opacity(0.14))
      }
      Spacer(minLength: 4)
      if payload.prefs.showWeather && payload.weather.enabled && !payload.weather.tempText.isEmpty {
        Text("\(payload.weather.condLabel) \(payload.weather.tempText)")
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundColor(theme.secondaryText)
          .lineLimit(1)
      }
    }
  }

  @ViewBuilder
  private func timelineCourseRow(
    course: AhpuWidgetCourse,
    payload: AhpuWidgetPayload,
    theme: AhpuWidgetTheme,
    ongoing: Bool,
    isLast: Bool
  ) -> some View {
    let accent = theme.courseColor(course)
    HStack(alignment: .center, spacing: 8) {
      VStack(spacing: 2) {
        Text(course.displayStartTime)
          .font(.system(size: 11, weight: .bold, design: .rounded))
          .monospacedDigit()
          .foregroundColor(ongoing ? accent : theme.primaryText)
        Text(course.displayEndTime)
          .font(.system(size: 9.5, weight: .medium, design: .rounded))
          .monospacedDigit()
          .foregroundColor(theme.tertiaryText)
      }
      .frame(width: 38, alignment: .trailing)

      VStack(spacing: 2) {
        Circle()
          .fill(ongoing ? accent : accent.opacity(0.65))
          .frame(width: ongoing ? 8 : 6, height: ongoing ? 8 : 6)
        if !isLast {
          Rectangle()
            .fill(accent.opacity(0.28))
            .frame(width: 1.5, height: 18)
        }
      }
      .frame(width: 10)

      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            Text(course.name)
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundColor(theme.primaryText)
              .lineLimit(1)
            if ongoing {
              pillTag("进行中", fg: .white, bg: accent)
            }
            if course.isEndingCourse {
              pillTag("结课", fg: Color.orange, bg: Color.orange.opacity(0.16))
            }
          }
          Text(courseMetaLine(course, prefs: payload.prefs, includeTime: false))
            .font(.system(size: 10))
            .foregroundColor(theme.secondaryText)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(ongoing ? accent.opacity(theme.isDark ? 0.22 : 0.11) : theme.itemBg)
      .clipShape(RoundedRectangle(cornerRadius: 9))
    }
  }

  @ViewBuilder
  private func agendaRow(
    course: AhpuWidgetCourse,
    payload: AhpuWidgetPayload,
    theme: AhpuWidgetTheme,
    ongoing: Bool
  ) -> some View {
    let accent = theme.courseColor(course)
    HStack(spacing: 7) {
      RoundedRectangle(cornerRadius: 2)
        .fill(accent)
        .frame(width: 3, height: 24)
      Text(course.displayStartTime)
        .font(.system(size: 11, weight: .bold, design: .rounded))
        .monospacedDigit()
        .foregroundColor(ongoing ? accent : theme.secondaryText)
        .frame(width: 36, alignment: .leading)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 4) {
          Text(course.name)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(theme.primaryText)
            .lineLimit(1)
          if course.isEndingCourse {
            pillTag("结课", fg: Color.orange, bg: Color.orange.opacity(0.16))
          }
        }
        Text(courseMetaLine(course, prefs: payload.prefs, includeTime: false))
          .font(.system(size: 9.5))
          .foregroundColor(theme.secondaryText)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 4)
    .background(ongoing ? accent.opacity(theme.isDark ? 0.20 : 0.10) : theme.itemBg)
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder
  private func compactCourseCard(
    course: AhpuWidgetCourse,
    payload: AhpuWidgetPayload,
    theme: AhpuWidgetTheme,
    ongoing: Bool
  ) -> some View {
    let accent = theme.courseColor(course)
    HStack(spacing: 5) {
      RoundedRectangle(cornerRadius: 1.5)
        .fill(accent)
        .frame(width: 3, height: 24)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 3) {
          Text(course.name)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(theme.primaryText)
            .lineLimit(1)
          if course.isEndingCourse {
            Text("结")
              .font(.system(size: 8.5, weight: .bold))
              .foregroundColor(.orange)
          }
        }
        Text(courseMetaLine(course, prefs: payload.prefs, includeTime: true, short: true))
          .font(.system(size: 9.5))
          .foregroundColor(theme.secondaryText)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 3.5)
    .background(ongoing ? accent.opacity(theme.isDark ? 0.22 : 0.11) : theme.itemBg)
    .clipShape(RoundedRectangle(cornerRadius: 7))
  }

  @ViewBuilder
  private func examRow(exam: AhpuWidgetExam, theme: AhpuWidgetTheme) -> some View {
    let crimson = Color(red: 0.88, green: 0.11, blue: 0.28)
    HStack(spacing: 7) {
      RoundedRectangle(cornerRadius: 2)
        .fill(crimson)
        .frame(width: 3, height: 28)
      VStack(alignment: .leading, spacing: 1) {
        Text("考 · \(exam.courseName)")
          .font(.system(size: 12, weight: .bold))
          .foregroundColor(theme.primaryText)
          .lineLimit(1)
        Text("\(exam.timeRange) · \(exam.room)\(exam.seat.isEmpty ? "" : " 座\(exam.seat)")")
          .font(.system(size: 10, weight: .medium))
          .foregroundColor(crimson)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 4.5)
    .background(crimson.opacity(theme.isDark ? 0.20 : 0.09))
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder
  private func compactExamCard(exam: AhpuWidgetExam, theme: AhpuWidgetTheme) -> some View {
    let crimson = Color(red: 0.88, green: 0.11, blue: 0.28)
    HStack(spacing: 5) {
      RoundedRectangle(cornerRadius: 1.5)
        .fill(crimson)
        .frame(width: 3, height: 24)
      VStack(alignment: .leading, spacing: 1) {
        Text("考 · \(exam.courseName)")
          .font(.system(size: 11, weight: .bold))
          .foregroundColor(crimson)
          .lineLimit(1)
        Text("\(exam.timeRange) \(exam.room)")
          .font(.system(size: 9.5))
          .foregroundColor(theme.secondaryText)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 3.5)
    .background(crimson.opacity(theme.isDark ? 0.22 : 0.10))
    .clipShape(RoundedRectangle(cornerRadius: 7))
  }

  @ViewBuilder
  private func weatherTipBanner(tip: String, isSevere: Bool, theme: AhpuWidgetTheme) -> some View {
    let tint = isSevere ? Color.orange : theme.accent
    HStack(spacing: 5) {
      Image(systemName: isSevere ? "exclamationmark.triangle.fill" : "cloud.rain.fill")
        .font(.system(size: 10, weight: .semibold))
        .foregroundColor(tint)
      Text(tip)
        .font(.system(size: 10, weight: .medium))
        .foregroundColor(theme.primaryText)
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(tint.opacity(theme.isDark ? 0.20 : 0.10))
    .clipShape(RoundedRectangle(cornerRadius: 7))
  }

  @ViewBuilder
  private func tomorrowTeaserBar(
    payload: AhpuWidgetPayload,
    state: AhpuWidgetRuntimeState,
    theme: AhpuWidgetTheme
  ) -> some View {
    HStack(spacing: 6) {
      Text(state.previewSectionTitle)
        .font(.system(size: 10.5, weight: .bold))
        .foregroundColor(theme.secondaryText)
      if state.previewHasEarlyEight {
        pillTag("早八", fg: .white, bg: Color.orange)
      }
      if let first = state.previewCourses.first {
        Text("\(first.displayStartTime) \(first.name)")
          .font(.system(size: 10.5, weight: .medium))
          .foregroundColor(theme.primaryText)
          .lineLimit(1)
      }
      Spacer(minLength: 2)
      Text("共\(state.previewCourses.count)节")
        .font(.system(size: 10, weight: .semibold))
        .foregroundColor(theme.tertiaryText)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(theme.subtleBg)
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder
  private func upcomingExamTeaserBar(exam: AhpuWidgetExam, theme: AhpuWidgetTheme) -> some View {
    let crimson = Color(red: 0.88, green: 0.11, blue: 0.28)
    HStack(spacing: 5) {
      pillTag("考", fg: .white, bg: crimson)
      Text(exam.courseName)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundColor(theme.primaryText)
        .lineLimit(1)
      Spacer(minLength: 4)
      Text("\(exam.dateText) · 剩\(exam.daysLeft)天")
        .font(.system(size: 10, weight: .bold))
        .foregroundColor(crimson)
        .lineLimit(1)
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4.5)
    .background(crimson.opacity(theme.isDark ? 0.18 : 0.08))
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder
  private func pillTag(_ text: String, fg: Color, bg: Color) -> some View {
    Text(text)
      .font(.system(size: 9, weight: .bold))
      .foregroundColor(fg)
      .padding(.horizontal, 5)
      .padding(.vertical, 1.5)
      .background(bg)
      .clipShape(Capsule())
  }

  private func courseMetaLine(
    _ c: AhpuWidgetCourse,
    prefs: AhpuWidgetPrefs,
    includeTime: Bool,
    short: Bool = false
  ) -> String {
    var parts: [String] = []
    if includeTime {
      parts.append(short ? c.displayStartTime : c.displayTimeRange)
    }
    if prefs.showRoom && !c.room.isEmpty {
      parts.append(c.room)
    }
    if prefs.showNodes && !c.nodeText.isEmpty {
      parts.append(short ? c.compactNodeText : c.nodeText)
    }
    if prefs.showTeacher && !c.teacher.isEmpty && !short {
      parts.append(c.teacher)
    }
    if parts.isEmpty {
      return c.displayTimeRange
    }
    return parts.joined(separator: " · ")
  }

  @ViewBuilder
  private func staleCrossDayView(payload: AhpuWidgetPayload, theme: AhpuWidgetTheme) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("AHPU Next · 第\(payload.week)周")
        .font(.system(size: 12, weight: .bold))
        .foregroundColor(theme.accent)
      Spacer()
      Text("离线课表已跨周")
        .font(.system(size: 14, weight: .bold))
        .foregroundColor(theme.primaryText)
      Text("轻点打开 AHPU Next 即可自动刷新最新课表与考试安排")
        .font(.system(size: 11))
        .foregroundColor(theme.secondaryText)
        .lineLimit(2)
      Spacer()
    }
  }

  @ViewBuilder
  private func emptyPlaceholder(theme: AhpuWidgetTheme) -> some View {
    let hasGroup = AhpuSharedStore.activeAppGroupId() != nil
    VStack(alignment: .leading, spacing: 6) {
      Text("AHPU Next")
        .font(.system(size: 13, weight: .bold))
        .foregroundColor(theme.accent)
      Spacer()
      Text(hasGroup ? "打开 App 同步课表" : "小组件共享容器未就绪")
        .font(.system(size: 13, weight: .semibold))
        .foregroundColor(theme.primaryText)
      Text(
        hasGroup
          ? "打开一次 App 后自动展示课表、考试与校园天气"
          : "请确认使用带 App Group 签名的完整版安装包（模拟器需保留 entitlements 签名）"
      )
      .font(.system(size: 11))
      .foregroundColor(theme.secondaryText)
      .lineLimit(3)
      Spacer()
    }
  }
}
