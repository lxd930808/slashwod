import SlashWODCore
import SlashWODUI
import SwiftUI
import WatchKit

@main
struct SlashWODWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @WKApplicationDelegateAdaptor(WorkoutApplicationDelegate.self) private var delegate
    @State private var workout = WatchWorkoutRuntime.shared
    @State private var dismissedCompletion: SessionID?
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if workout.controller?.state.phase == .finished,
                           let id = workout.controller?.state.id, dismissedCompletion == id {
                            VStack(alignment: .leading, spacing: 12) {
                                Label("本次训练已完成", systemImage: "checkmark.circle").foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
                                Text("请在 iPhone 查看复盘或准备下一次训练。")
                                Button("检查新训练内容", action: workout.checkSync)
                                Button("查看本次完成摘要") { dismissedCompletion = nil }
                            }
                        } else {
                        WatchWorkoutView(presentation: workout.presentation,
                            command: { command in
                                run {
                                    if command == .switchPart { try await workout.switchPart() }
                                    else { try await workout.perform(command) }
                                }
                            },
                            start: { run { try await workout.start() } },
                            checkSync: workout.checkSync,
                            continueInterrupted: { run { try workout.continueInterrupted() } },
                            retrySave: workout.retryLocalSave,
                            requestAuthorization: { run { try await workout.authorize() } },
                            deferSave: workout.deferLocalSave,
                            done: { dismissedCompletion = workout.controller?.state.id })
                        }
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
                        if let issue = workout.issue ?? workout.controller?.lastIssue { ReviewNotice(issue) }
                        if let delivery = workout.continuationDelivery {
                            ContinuationDeliveryView(delivery: delivery, retry: workout.retryContinuationDelivery)
                        }
                        if let delivery = workout.healthDelivery { HealthStatusDeliveryView(delivery: delivery) }
                        if workout.controller == nil || workout.controller?.state.phase == .finished,
                           let delivery = workout.recordDelivery {
                            RecordDeliveryList(delivery: delivery, retry: workout.retryRecordDelivery)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 12)
                }
                .background(SlashWODColor.watchBackground.color(for: .dark).ignoresSafeArea())
            }
            .buttonStyle(AccessibleButtonStyle(minimum: 52))
            .monospacedDigit()
            .foregroundStyle(SlashWODColor.watchText.color(for: .dark))
            .preferredColorScheme(.dark)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await workout.ordinaryLaunch(); await workout.retryHealthWrites() } }
            }
        }
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await action() }
            catch { workout.report(error) }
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
