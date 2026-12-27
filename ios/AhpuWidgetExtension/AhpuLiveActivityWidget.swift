import SwiftUI
import WidgetKit

#if canImport(ActivityKit)
import ActivityKit

/// iOS 灵动岛与锁屏实时活动视图（iOS 16.2+）。
///
/// 严格遵循极简无进度条三态规范（课前提醒 / 考前提醒 / 低电费提醒），
/// 借助 SwiftUI 原生 `Text(targetDate, style: .timer)` 实现零耗电实时走秒倒计时。
@available(iOS 16.2, *)
struct AhpuLiveActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: AhpuLiveAttributes.self) { context in
      lockScreenView(state: context.state)
        .widgetURL(deepLink(for: context.state.kind))
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          HStack(spacing: 5) {
            Image(systemName: symbolName(for: context.state.kind))
              .font(.system(size: 14, weight: .semibold))
              .foregroundColor(Color(argb: context.state.accentArgb))
            Text(context.state.chipText)
              .font(.system(size: 12, weight: .bold))
              .foregroundColor(Color(argb: context.state.accentArgb))
          }
          .padding(.leading, 4)
        }
        DynamicIslandExpandedRegion(.trailing) {
          trailingBadge(state: context.state, compact: false)
            .padding(.trailing, 4)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading, spacing: 3) {
            Text(context.state.title)
              .font(.system(size: 15, weight: .bold))
              .foregroundColor(.white)
              .lineLimit(1)
            Text(context.state.subtitle)
              .font(.system(size: 12, weight: .medium))
              .foregroundColor(.white.opacity(0.82))
              .lineLimit(1)
            if !context.state.weatherLine.isEmpty {
              Text(context.state.weatherLine)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.65))
                .lineLimit(1)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 6)
          .padding(.bottom, 4)
        }
      } compactLeading: {
        Image(systemName: symbolName(for: context.state.kind))
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(Color(argb: context.state.accentArgb))
      } compactTrailing: {
        trailingBadge(state: context.state, compact: true)
      } minimal: {
        Image(systemName: symbolName(for: context.state.kind))
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(Color(argb: context.state.accentArgb))
      }
      .widgetURL(deepLink(for: context.state.kind))
      .keylineTint(Color(argb: context.state.accentArgb))
    }
  }

  @ViewBuilder
  private func lockScreenView(state: AhpuLiveAttributes.ContentState) -> some View {
    let accent = Color(argb: state.accentArgb)
    HStack(spacing: 12) {
      ZStack {
        RoundedRectangle(cornerRadius: 12)
          .fill(accent.opacity(0.16))
          .frame(width: 42, height: 42)
        Image(systemName: symbolName(for: state.kind))
          .font(.system(size: 18, weight: .semibold))
          .foregroundColor(accent)
      }

      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(state.chipText)
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(accent.opacity(0.14))
            .clipShape(Capsule())
          Text("AHPU Next")
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(.secondary)
        }
        Text(state.title)
          .font(.system(size: 15, weight: .bold))
          .foregroundColor(.primary)
          .lineLimit(1)
        Text(state.subtitle)
          .font(.system(size: 12, weight: .medium))
          .foregroundColor(.secondary)
          .lineLimit(1)
        if !state.weatherLine.isEmpty {
          Text(state.weatherLine)
            .font(.system(size: 11))
            .foregroundColor(.secondary.opacity(0.85))
            .lineLimit(1)
        }
      }

      Spacer(minLength: 4)

      trailingBadge(state: state, compact: false)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 13)
    .activityBackgroundTint(Color(UIColor.secondarySystemBackground).opacity(0.92))
    .activitySystemActionForegroundColor(accent)
  }

  @ViewBuilder
  private func trailingBadge(state: AhpuLiveAttributes.ContentState, compact: Bool) -> some View {
    let accent = Color(argb: state.accentArgb)
    if state.kind == "low_electricity" || state.targetEpochMs <= 0 {
      Text(state.badgeText)
        .font(.system(size: compact ? 11 : 13, weight: .bold))
        .foregroundColor(accent)
        .lineLimit(1)
    } else if compact && state.chipDisplayMode == "roomTime" && !state.shortRoomTime.isEmpty {
      Text(state.shortRoomTime)
        .font(.system(size: 11, weight: .bold, design: .rounded))
        .foregroundColor(accent)
        .lineLimit(1)
        .frame(maxWidth: 56, alignment: .trailing)
    } else {
      let targetDate = Date(timeIntervalSince1970: TimeInterval(state.targetEpochMs) / 1000.0)
      let minutesAway = targetDate.timeIntervalSinceNow / 60.0
      if compact && state.chipDisplayMode == "smart" && minutesAway > 60 && !state.shortRoomTime.isEmpty {
        Text(state.shortRoomTime)
          .font(.system(size: 11, weight: .bold, design: .rounded))
          .foregroundColor(accent)
          .lineLimit(1)
          .frame(maxWidth: 56, alignment: .trailing)
      } else {
        Text(targetDate, style: .timer)
          .font(.system(size: compact ? 12 : 16, weight: .bold, design: .rounded))
          .monospacedDigit()
          .foregroundColor(accent)
          .multilineTextAlignment(.trailing)
          .frame(maxWidth: compact ? 52 : 76, alignment: .trailing)
      }
    }
  }

  private func symbolName(for kind: String) -> String {
    switch kind {
    case "exam_upcoming":
      return "doc.text.fill"
    case "low_electricity":
      return "bolt.fill"
    default:
      return "calendar.badge.clock"
    }
  }

  private func deepLink(for kind: String) -> URL? {
    if kind == "low_electricity" {
      return URL(string: "ahpunext://electricity")
    }
    if kind == "exam_upcoming" {
      return URL(string: "ahpunext://exam")
    }
    return URL(string: "ahpunext://timetable")
  }
}
#endif
