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
                        if let issue = workout.issue ?? workout.controller?.lastIssue { Text(issue).font(.caption) }
                        EstimatedTitleLabel("活动热量")
                        NoDataLabel()
                        StatusBadge(state: .unconfirmed)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            }
            .id(workout.revision)
            .foregroundStyle(SlashWODColor.textPrimary.color(for: .dark))
            .preferredColorScheme(.dark)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await workout.retryHealthWrites() } }
            }
        }
    }
}
