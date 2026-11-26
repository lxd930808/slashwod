import SlashWODCore
import SlashWODUI
import SwiftUI
import WatchKit

@main
struct SlashWODWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @WKApplicationDelegateAdaptor(WorkoutApplicationDelegate.self) private var delegate
    @State private var workout = WatchWorkoutRuntime.shared
    @State private var completionToShow: SessionID?
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                let presentation = workout.presentation
                let disposition = workout.completionDisposition
                Group {
                    if presentation.usesLivePages {
                        workoutScreen(presentation, disposition: disposition, liveNotices: notices)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                workoutScreen(presentation, disposition: disposition)
                                statusViews
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 12)
                        }
                    }
                }
                .background(SlashWODColor.watchBackground.color(for: .dark).ignoresSafeArea())
            }
            .buttonStyle(AccessibleButtonStyle(minimum: 52))
            .monospacedDigit()
            .foregroundStyle(SlashWODColor.watchText.color(for: .dark))
            .preferredColorScheme(.dark)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await workout.ordinaryLaunch() } }
                else { workout.flushPendingJournal() }
            }
            .onOpenURL { url in
                guard url == WidgetDashboardSnapshot.watchStartURL else { return }
                completionToShow = nil
                Task { await workout.ordinaryLaunch() }
            }
            .onChange(of: workout.controller?.state.phase) { oldPhase, newPhase in
                completionToShow = WatchCompletionNavigation.visibleCompletion(
                    current: completionToShow, from: oldPhase, to: newPhase,
                    sessionID: workout.controller?.state.id,
                    interrupted: workout.controller?.state.completion?.conclusion.isInterrupted == true)
            }
        }
    }
    private var notices: [String] {
        workout.feedback.notices + [workout.independentRecordingNotice,
            WatchWorkoutError.controllerNotice(workout.controller?.lastIssue)].compactMap { $0 }
    }

    private func workoutScreen(_ presentation: WatchWorkoutPresentation, disposition: WatchCompletionDisposition,
                               liveNotices: [String] = []) -> some View {
        WatchWorkoutView(presentation: presentation,
            command: { command in
                run {
                    if command == .switchPart { try await workout.switchPart() }
                    else { try await workout.perform(command) }
                }
            },
            start: { run(category: .start) { try await workout.start(usesCountdown: false) } },
            checkSync: workout.checkSync,
            continueInterrupted: { run { try workout.continueInterrupted() } },
            retrySave: workout.retryLocalSave,
            requestAuthorization: { run { try await workout.authorize() } },
            deferSave: workout.deferLocalSave,
            done: {
                completionToShow = nil
                workout.restoreCourseAfterFreeWorkout()
            },
            showsUnsyncedHome: presentation.showsUnsyncedHome(completionToShow: completionToShow, disposition: disposition),
            completionDisposition: disposition,
            finishedReview: workout.finishedReview,
            startWithCountdown: { enabled in run(category: .start) { try await workout.start(usesCountdown: enabled) } },
            startFree: { run(category: .start) { try await workout.startFree() } },
            liveNotices: liveNotices)
            .equatable()
    }

    @ViewBuilder private var statusViews: some View {
        ForEach(workout.pendingSaves, id: \.id) { record in
            NavigationLink("待处理保存 · \(record.startedAt.formatted(date: .abbreviated, time: .shortened))") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("训练已停止，本地保存尚未完成。")
                        Text("结束于 \(record.recordedThrough.formatted())")
                        Button("重试保存") { workout.retryPendingSave(record.id) }
                    }.padding()
                }
            }.accessibilityIdentifier("Watch.pendingSave")
        }
        ForEach(Array(notices.enumerated()), id: \.offset) { _, notice in ReviewNotice(notice) }
        if let delivery = workout.continuationDelivery {
            ContinuationDeliveryView(delivery: delivery, retry: workout.retryContinuationDelivery)
        }
        if let delivery = workout.healthDelivery { HealthStatusDeliveryView(delivery: delivery) }
        if let delivery = workout.recordDelivery {
            RecordDeliveryList(delivery: delivery, retry: workout.retryRecordDelivery)
        }
    }

    private func run(category: WatchWorkoutFeedback.Category = .operation, _ action: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await action() }
            catch { workout.report(error, category: category) }
        }
    }
}

private struct RecordDeliveryList: View {
    @ObservedObject var delivery: TrainingRecordDelivery
    let retry: (SessionID) -> Void
    var body: some View {
        if !delivery.pendingItems.isEmpty {
            NavigationLink {
                List {
                    if delivery.pendingItems.isEmpty { Text("训练记录已同步到手机") }
                    ForEach(delivery.pendingItems) { item in
                        Section {
                            Text(item.record.startedAt, format: .dateTime.month().day().hour().minute())
                            RecordSyncStatusLabel(item.status)
                            Button("重试同步到手机") { retry(item.id) }
                                .buttonStyle(.automatic)
                        }
                    }
                    if let issue = delivery.issue { Text(issue) }
                }.navigationTitle("待同步训练")
            } label: {
                Label("待同步训练 · \(delivery.pendingItems.count)", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.automatic)
            .accessibilityIdentifier("Watch.pendingRecordDelivery")
        }
        if let issue = delivery.issue { ReviewNotice(issue) }
    }
}

private struct HealthStatusDeliveryView: View {
    @ObservedObject var delivery: HealthStatusDelivery
    var body: some View {
        if delivery.pendingCount > 0 {
            Text("健康已保存，手机状态尚待同步：\(delivery.pendingCount) 项")
            Button("重试健康状态同步") { Task { await delivery.retry() } }
        }
        if let issue = delivery.issue { ReviewNotice(issue) }
    }
}

private struct ContinuationDeliveryView: View {
    @ObservedObject var delivery: ContinuationDelivery
    let retry: () -> Void
    var body: some View {
        if delivery.pendingCount > 0 {
            Text("续练身份尚未同步到手机")
            Button("重试续练身份同步", action: retry)
        }
        if let issue = delivery.issue { ReviewNotice(issue) }
    }
}
