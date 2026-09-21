import SlashWODCore
import SlashWODUI
import SwiftUI
import WatchKit

@main
struct SlashWODWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @WKApplicationDelegateAdaptor(WorkoutApplicationDelegate.self) private var delegate
    @State private var workout = WatchWorkoutRuntime.shared
    var body: some Scene {
        WindowGroup {
            ZStack {
                SlashWODColor.background.color(for: .dark)
                    .ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("SlashWOD")
                            .font(.headline)
                        Text("功能准备中")
                        // T14 提供完整训练界面；保留与 Action 按钮并列的屏幕入口。
                        if let controller = workout.controller, controller.state.phase == .active {
                            Button("切换下一阶段") {
                                Task {
                                    do { try await workout.switchPart() }
                                    catch { workout.report(error) }
                                }
                            }
                            .id(workout.revision)
                        }
                        if workout.controller?.state.phase == .finished {
                            Button("重试本地保存") { workout.retryLocalSave() }
                        }
                        if let delivery = workout.recordDelivery {
                            RecordDeliveryList(delivery: delivery, retry: workout.retryRecordDelivery)
                        }
                        if let issue = workout.issue ?? workout.controller?.lastIssue { ReviewNotice(issue) }
                        EstimatedTitleLabel("活动热量")
                        NoDataLabel()
                        StatusBadge(state: .unconfirmed)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            }
            .buttonStyle(AccessibleButtonStyle(minimum: 52))
            .monospacedDigit()
            .foregroundStyle(SlashWODColor.textPrimary.color(for: .dark))
            .preferredColorScheme(.dark)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await workout.retryHealthWrites() } }
            }
        }
    }
}

private struct RecordDeliveryList: View {
    @ObservedObject var delivery: TrainingRecordDelivery
    let retry: (SessionID) -> Void
    var body: some View {
        ForEach(delivery.items) { item in
            WatchRecordDeliveryView(record: item.record, status: item.status) { retry(item.id) }
        }
        if let issue = delivery.issue { ReviewNotice(issue) }
    }
}
