import SwiftUI
import WidgetKit

@main
struct AhpuWidgetBundle: WidgetBundle {
  @WidgetBundleBuilder
  var body: some Widget {
    AhpuTimetableWidget()
    #if canImport(ActivityKit)
    if #available(iOS 16.2, *) {
      AhpuLiveActivityWidget()
    }
    #endif
  }
}
