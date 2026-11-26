import SwiftUI
import WidgetKit

@main
struct SlashWODWidgets: WidgetBundle {
    var body: some Widget {
        HomeDashboardWidget()
        LockReadinessWidget()
        LockMonthWidget()
        LockCourseWidget()
        WorkoutLiveActivityWidget()
    }
}
