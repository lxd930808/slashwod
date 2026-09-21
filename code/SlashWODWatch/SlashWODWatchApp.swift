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
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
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
                            requestAuthorization: { run { try await workout.authorize() } })
                        if let issue = workout.issue ?? workout.controller?.lastIssue { ReviewNotice(issue) }
                        if workout.controller == nil || workout.controller?.state.phase == .finished,
                           let delivery = workout.recordDelivery {
                            RecordDeliveryList(delivery: delivery, retry: workout.retryRecordDelivery)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 12)
                }
                .background(SlashWODColor.background.color(for: .dark).ignoresSafeArea())
            }
            .buttonStyle(AccessibleButtonStyle(minimum: 52))
            .monospacedDigit()
            .foregroundStyle(SlashWODColor.textPrimary.color(for: .dark))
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
