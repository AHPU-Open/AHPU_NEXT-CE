import SwiftUI
import WidgetKit

// MARK: - Color & Background Helpers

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
    let entry = makeEntry(at: Date())
    completion(entry)
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<AhpuTimetableEntry>) -> Void) {
    let now = Date()
    let payload = AhpuWidgetPayload.parse(AhpuSharedStore.loadPayload())
    let bg = AhpuSharedStore.loadSharedImage(filename: AhpuSharedStore.skinBgFilename)
    let sticker = AhpuSharedStore.loadSharedImage(filename: AhpuSharedStore.skinStickerFilename)

    var dates: [Date] = [now]
    let cal = Calendar.current
    let startOfToday = cal.startOfDay(for: now)

    // 按今日所有课程/考试起止时刻生成精确切换点，下课后零延迟切换下一节/明日预览
    if let today = payload?.day(for: now) {
      var minuteMarks = Set<Int>()
      for c in today.courses {
        minuteMarks.insert(c.startMin)
        minuteMarks.insert(c.endMin)
      }
      for ex in today.exams {
        minuteMarks.insert(ex.startMin)
        minuteMarks.insert(ex.endMin)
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
      let rollover = tomorrowStart.addingTimeInterval(60)
      dates.append(rollover)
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
        .widgetURL(URL(string: "ahpunext://timetable"))
    }
    .configurationDisplayName("AHPU Next 课表")
    .description("实时课表、考试提醒、今明双栏与校园天气联动（支持自定义皮肤壁纸）。")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    .ahpuContentMarginsDisabled()
  }
}

// MARK: - SwiftUI Views

private struct AhpuTimetableWidgetView: View {
  @Environment(\.widgetFamily) var family
  @Environment(\.colorScheme) var systemScheme
  let entry: AhpuTimetableEntry

  private var isDark: Bool {
    guard let mode = entry.payload?.prefs.themeMode else { return systemScheme == .dark }
    if mode == "dark" { return true }
    if mode == "light" { return false }
    return systemScheme == .dark
  }

  private var accentColor: Color {
    Color(argb: entry.payload?.accentArgb ?? 0xFF0082EF)
  }

  private var primaryText: Color {
    isDark ? Color.white : Color(red: 0.08, green: 0.10, blue: 0.14)
  }

  private var secondaryText: Color {
    isDark ? Color.white.opacity(0.72) : Color(red: 0.35, green: 0.40, blue: 0.48)
  }

  private var cardBg: Color {
    let baseAlpha = min(max(entry.payload?.prefs.opacity ?? 0.92, 0.45), 1.0)
    if entry.skinBg != nil {
      return (isDark ? Color.black : Color.white).opacity(min(baseAlpha * 0.78, 0.82))
    }
    if isDark {
      return (entry.payload?.prefs.pureBlackDark == true)
        ? Color.black
        : Color(red: 0.11, green: 0.12, blue: 0.15)
    }
    return Color(red: 0.96, green: 0.97, blue: 0.99)
  }

  private var itemCardBg: Color {
    isDark ? Color.white.opacity(0.08) : Color.white.opacity(entry.skinBg != nil ? 0.72 : 0.92)
  }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Group {
        if let payload = entry.payload {
          switch family {
          case .systemSmall:
            smallContent(payload: payload)
          case .systemMedium:
            mediumContent(payload: payload)
          default:
            largeContent(payload: payload)
          }
        } else {
          emptyPlaceholder
        }
      }
      .padding(14)

      if let sticker = entry.skinSticker {
        Image(uiImage: sticker)
          .resizable()
          .scaledToFit()
          .frame(width: family == .systemSmall ? 34 : 44, height: family == .systemSmall ? 34 : 44)
          .opacity(0.92)
          .padding(6)
      }
    }
    .ahpuWidgetBackground {
      ZStack {
        cardBg
        if let bg = entry.skinBg {
          Image(uiImage: bg)
            .resizable()
            .scaledToFill()
          Color(isDark ? .black : .white)
            .opacity(max(entry.payload?.skinScrimAlpha ?? 0.22, 0.18))
        }
      }
    }
  }

  // MARK: - Schedule Resolution Helpers

  private func nowMinute(_ date: Date) -> Int {
    let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
    return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
  }

  private func activeCourses(in day: AhpuWidgetDay?, at date: Date) -> [AhpuWidgetCourse] {
    guard let day = day else { return [] }
    let cur = nowMinute(date)
    return day.courses.filter { $0.endMin > cur }
  }

  private func activeExams(in day: AhpuWidgetDay?, at date: Date) -> [AhpuWidgetExam] {
    guard let day = day else { return [] }
    let cur = nowMinute(date)
    return day.exams.filter { $0.endMin > cur }
  }

  private func courseAccent(_ c: AhpuWidgetCourse, payload: AhpuWidgetPayload) -> Color {
    if !payload.paletteArgbs.isEmpty {
      let idx = abs(c.colorIndex) % payload.paletteArgbs.count
      return Color(argb: payload.paletteArgbs[idx])
    }
    return accentColor
  }

  // MARK: - 2x2 Small Widget

  @ViewBuilder
  private func smallContent(payload: AhpuWidgetPayload) -> some View {
    let today = payload.day(for: entry.date)
    let remCourses = activeCourses(in: today, at: entry.date)
    let remExams = activeExams(in: today, at: entry.date)
    let tomorrowDate = Calendar.current.date(byAdding: .day, value: 1, to: entry.date) ?? entry.date
    let tomorrow = payload.day(for: tomorrowDate)
    let showTomorrow = payload.prefs.showTomorrow && remCourses.isEmpty && remExams.isEmpty

    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 4) {
        Text(showTomorrow ? "明日预告" : (today?.label ?? "今日课表"))
          .font(.system(size: 12, weight: .bold))
          .foregroundColor(accentColor)
        Spacer(minLength: 2)
        if payload.weather.enabled && !payload.weather.tempText.isEmpty {
          Text(payload.weather.tempText)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(secondaryText)
        }
      }

      if let exam = remExams.first {
        Spacer(minLength: 2)
        Text("考试")
          .font(.system(size: 10, weight: .bold))
          .foregroundColor(.white)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.red)
          .clipShape(Capsule())
        Text(exam.courseName)
          .font(.system(size: 14, weight: .bold))
          .foregroundColor(primaryText)
          .lineLimit(2)
        Text("\(exam.timeRange) \(exam.room)")
          .font(.system(size: 11))
          .foregroundColor(secondaryText)
          .lineLimit(1)
      } else if let nextC = remCourses.first {
        let curMin = nowMinute(entry.date)
        let ongoing = nextC.startMin <= curMin
        Spacer(minLength: 2)
        Text(ongoing ? "上课中" : "下一节")
          .font(.system(size: 10, weight: .bold))
          .foregroundColor(ongoing ? .white : accentColor)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(ongoing ? accentColor : accentColor.opacity(0.14))
          .clipShape(Capsule())
        Text(nextC.name)
          .font(.system(size: 14, weight: .bold))
          .foregroundColor(primaryText)
          .lineLimit(2)
        if payload.prefs.showRoom && !nextC.room.isEmpty {
          Text(nextC.room)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(secondaryText)
            .lineLimit(1)
        }
        Text(nextC.timeRange)
          .font(.system(size: 11))
          .foregroundColor(secondaryText)
          .lineLimit(1)
      } else if showTomorrow, let tmFirst = tomorrow?.courses.first {
        let earlyEight = tmFirst.startMin <= 500
        Spacer(minLength: 2)
        if earlyEight {
          Text("明日早八")
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.orange)
            .clipShape(Capsule())
        }
        Text(tmFirst.name)
          .font(.system(size: 14, weight: .bold))
          .foregroundColor(primaryText)
          .lineLimit(2)
        Text("\(tmFirst.timeRange) \(tmFirst.room)")
          .font(.system(size: 11))
          .foregroundColor(secondaryText)
          .lineLimit(1)
      } else {
        Spacer()
        Text("今日已无课")
          .font(.system(size: 14, weight: .bold))
          .foregroundColor(primaryText)
        Text("好好休息，保持节奏")
          .font(.system(size: 11))
          .foregroundColor(secondaryText)
        Spacer()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  // MARK: - 4x2 Medium Widget (Single Column or Dual Today+Tomorrow)

  @ViewBuilder
  private func mediumContent(payload: AhpuWidgetPayload) -> some View {
    let today = payload.day(for: entry.date)
    let tomorrowDate = Calendar.current.date(byAdding: .day, value: 1, to: entry.date) ?? entry.date
    let tomorrow = payload.day(for: tomorrowDate)

    if payload.prefs.dualColumn {
      HStack(alignment: .top, spacing: 10) {
        dayColumn(
          title: "今天 \(today?.dateText ?? "")",
          day: today,
          onlyRemaining: true,
          maxRows: 3,
          payload: payload
        )
        Divider().opacity(0.35)
        dayColumn(
          title: "明天 \(tomorrow?.dateText ?? "")",
          day: tomorrow,
          onlyRemaining: false,
          maxRows: 3,
          payload: payload
        )
      }
    } else {
      let remCourses = activeCourses(in: today, at: entry.date)
      let remExams = activeExams(in: today, at: entry.date)
      let showTomorrow = payload.prefs.showTomorrow && remCourses.isEmpty && remExams.isEmpty
      let displayDay = showTomorrow ? tomorrow : today

      VStack(alignment: .leading, spacing: 7) {
        HStack {
          Text(showTomorrow ? "明日预告 · \(displayDay?.dateText ?? "")" : "今日课表 · 第\(payload.week)周")
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(accentColor)
          Spacer()
          if payload.weather.enabled && !payload.weather.tempText.isEmpty {
            Text("\(payload.weather.condLabel) \(payload.weather.tempText)")
              .font(.system(size: 11, weight: .medium))
              .foregroundColor(secondaryText)
          }
        }

        if let list = (showTomorrow ? displayDay?.courses : remCourses), !list.isEmpty {
          ForEach(Array(list.prefix(3).enumerated()), id: \.offset) { _, c in
            courseRow(course: c, payload: payload, compact: false)
          }
        } else if !remExams.isEmpty {
          ForEach(Array(remExams.prefix(2).enumerated()), id: \.offset) { _, ex in
            examRow(exam: ex)
          }
        } else {
          Spacer()
          Text(showTomorrow ? "明日也无课程安排" : "今日课程已全部结束")
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(primaryText)
          if payload.weather.enabled && !payload.weather.tip.isEmpty {
            Text(payload.weather.tip)
              .font(.system(size: 11))
              .foregroundColor(secondaryText)
              .lineLimit(1)
          }
          Spacer()
        }
      }
    }
  }

  // MARK: - 4x4 Large Widget

  @ViewBuilder
  private func largeContent(payload: AhpuWidgetPayload) -> some View {
    let today = payload.day(for: entry.date)
    let tomorrowDate = Calendar.current.date(byAdding: .day, value: 1, to: entry.date) ?? entry.date
    let tomorrow = payload.day(for: tomorrowDate)
    let remCourses = activeCourses(in: today, at: entry.date)
    let remExams = activeExams(in: today, at: entry.date)

    VStack(alignment: .leading, spacing: 8) {
      HStack {
        VStack(alignment: .leading, spacing: 1) {
          Text("AHPU Next · 第 \(payload.week) 周")
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(accentColor)
          Text("\(today?.dateText ?? "") \(today?.label ?? "")")
            .font(.system(size: 11))
            .foregroundColor(secondaryText)
        }
        Spacer()
        if payload.weather.enabled && !payload.weather.tempText.isEmpty {
          Text("\(payload.weather.condLabel) \(payload.weather.tempText)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(primaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(itemCardBg)
            .clipShape(Capsule())
        }
      }

      if !remExams.isEmpty {
        ForEach(Array(remExams.prefix(2).enumerated()), id: \.offset) { _, ex in
          examRow(exam: ex)
        }
      }

      if !remCourses.isEmpty {
        ForEach(Array(remCourses.prefix(5).enumerated()), id: \.offset) { _, c in
          courseRow(course: c, payload: payload, compact: false)
        }
      } else {
        Text("今日剩余课程已清空")
          .font(.system(size: 13, weight: .semibold))
          .foregroundColor(primaryText)
          .padding(.vertical, 4)
      }

      if payload.prefs.showTomorrow, let tm = tomorrow, !tm.courses.isEmpty {
        Divider().opacity(0.35)
        Text("明日预告（\(tm.courses.count) 节）")
          .font(.system(size: 11, weight: .bold))
          .foregroundColor(secondaryText)
        ForEach(Array(tm.courses.prefix(2).enumerated()), id: \.offset) { _, c in
          courseRow(course: c, payload: payload, compact: true)
        }
      }

      Spacer(minLength: 0)
    }
  }

  // MARK: - Subviews

  @ViewBuilder
  private func dayColumn(
    title: String,
    day: AhpuWidgetDay?,
    onlyRemaining: Bool,
    maxRows: Int,
    payload: AhpuWidgetPayload
  ) -> some View {
    let courses = onlyRemaining ? activeCourses(in: day, at: entry.date) : (day?.courses ?? [])
    VStack(alignment: .leading, spacing: 5) {
      Text(title)
        .font(.system(size: 11, weight: .bold))
        .foregroundColor(onlyRemaining ? accentColor : secondaryText)
      if courses.isEmpty {
        Spacer(minLength: 4)
        Text("无课")
          .font(.system(size: 12, weight: .medium))
          .foregroundColor(secondaryText)
        Spacer()
      } else {
        ForEach(Array(courses.prefix(maxRows).enumerated()), id: \.offset) { _, c in
          courseRow(course: c, payload: payload, compact: true)
        }
        Spacer(minLength: 0)
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  @ViewBuilder
  private func courseRow(course: AhpuWidgetCourse, payload: AhpuWidgetPayload, compact: Bool) -> some View {
    HStack(spacing: 6) {
      RoundedRectangle(cornerRadius: 2)
        .fill(courseAccent(course, payload: payload))
        .frame(width: 3, height: compact ? 24 : 28)
      VStack(alignment: .leading, spacing: 1) {
        Text(course.name)
          .font(.system(size: compact ? 11 : 12, weight: .semibold))
          .foregroundColor(primaryText)
          .lineLimit(1)
        HStack(spacing: 4) {
          Text(course.timeRange)
          if payload.prefs.showRoom && !course.room.isEmpty {
            Text("· \(course.room)")
          }
        }
        .font(.system(size: 10))
        .foregroundColor(secondaryText)
        .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, compact ? 3 : 4)
    .background(itemCardBg)
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder
  private func examRow(exam: AhpuWidgetExam) -> some View {
    HStack(spacing: 6) {
      RoundedRectangle(cornerRadius: 2)
        .fill(Color.red)
        .frame(width: 3, height: 28)
      VStack(alignment: .leading, spacing: 1) {
        Text("考 · \(exam.courseName)")
          .font(.system(size: 12, weight: .bold))
          .foregroundColor(primaryText)
          .lineLimit(1)
        Text("\(exam.timeRange) · \(exam.room)\(exam.seat.isEmpty ? "" : " 座\(exam.seat)")")
          .font(.system(size: 10))
          .foregroundColor(.red.opacity(0.9))
          .lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 4)
    .background(Color.red.opacity(isDark ? 0.18 : 0.09))
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  private var emptyPlaceholder: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("AHPU Next")
        .font(.system(size: 13, weight: .bold))
        .foregroundColor(accentColor)
      Spacer()
      Text("打开 App 同步课表")
        .font(.system(size: 13, weight: .semibold))
        .foregroundColor(primaryText)
      Text("同步后自动展示今日课表、考试与天气")
        .font(.system(size: 11))
        .foregroundColor(secondaryText)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}
