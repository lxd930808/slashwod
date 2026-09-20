import Foundation
import AppIntents
import Observation
import SlashWODCore
import SlashWODConnectivity
import SlashWODHealthKit
import SlashWODWorkout
import SlashWODPersistence
import WatchKit

@MainActor @Observable
final class WatchWorkoutRuntime {
    static let shared = WatchWorkoutRuntime()
    private(set) var controller: WorkoutController?
    private(set) var issue: String?
    private(set) var revision = 0
    private let device = HealthKitWorkoutDevice()
    private let preparation = WatchConnectivityPlanTransport()
    private var mirror: WorkoutMirrorBinding?
    private var coordinator: SyncCoordinator?
    private var receiver: SyncReceiver?
    private var startID: SessionID?
    private var heartbeat: Task<Void, Never>?
    private let directory = URL.applicationSupportDirectory.appending(path: "WorkoutDevice", directoryHint: .isDirectory)

    private init() {
        do {
            let store = try journalStore()
            if let journal = try store.load() {
                try install(plan: journal.plan, store: store)
                startID = controller?.state.id
            }
        } catch { issue = "无法读取训练恢复资料：\(error)" }
        device.onMirrorChannel = { [weak self] channel in self?.bindMirror(channel) }
    }
    private func journalStore() throws -> WorkoutJournalStore {
        try WorkoutJournalStore(store: WorkoutFileStore(url: directory.appending(path: "active.json")))
    }
    /// T11 calls this only with its CURRENT preparation receiver after durable plan receipt.
    func prepare(from receiver: SyncReceiver) throws {
        guard receiver.channel == .preparation, let plan = receiver.acceptedPlan else { throw SessionRejection.planNotConfirmed }
        if let controller {
            guard controller.state.phase == .ready, !controller.requiresRecovery else { throw WorkoutDeviceError.busy }
            guard controller.state.plan == plan else { throw WorkoutDeviceError.identityMismatch }
        }
        startID = receiver.context.sessionID
        try install(plan: plan, store: journalStore())
    }
    private func install(plan: ConfirmedPlan, store: WorkoutJournalStore) throws {
        let initial = LocalData(trainings: [], deletedTrainings: [],
            abilities: try AbilityProfile(records: [], selections: [], deletedRecordIDs: []),
            personalProfile: PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
            preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [],
            aiConsent: AIConsent(courseParsing: false, abilityRecommendations: false, bodyInformation: false, providerModelTraining: false),
            displayPreferences: DisplayPreferences(weightUnit: .kg))
        let repository = try LocalTrainingRepository(store: SwiftDataDocumentStore(url: directory.appending(path: "trainings.store")),
                                                     initialData: initial)
        let next = try WorkoutController(plan: plan, device: device, store: store, repository: repository)
        next.onChange = { [weak self] in self?.revision += 1 }
        controller = next
        if let id = next.state.id ?? startID {
            coordinator = try SyncCoordinator(plan: plan, sessionID: id, preparation: preparation)
            receiver = try SyncReceiver(channel: .mirror(instance: UUID()), sessionID: id, planVersion: plan.version,
                store: WorkoutFileStore(url: directory.appending(path: "mirror-inbox.json")))
        }
    }
    private func bindMirror(_ channel: HealthKitMirrorChannel) {
        guard let controller, let coordinator, let receiver else { return }
        mirror?.disconnect()
        mirror = WorkoutMirrorBinding(wire: channel, coordinator: coordinator, receiver: receiver, watchController: controller)
    }
    func start() async throws {
        guard let controller, let startID else { throw SessionRejection.planNotConfirmed }
        try await controller.start(id: startID, at: Date())
        startHeartbeat()
        do { try await NextTrainingPartIntent().donate() }
        catch { issue = "Action 按钮暂不可用，请使用屏幕切换。" }
    }
    func switchPart() async throws {
        guard let controller else { throw SessionRejection.notStarted }
        try await controller.switchToNextPart(at: Date())
        mirror?.publishWatchSnapshot()
    }
    func recoverFromSystemCallback() async {
        do {
            guard let controller else {
                // Still invoke the system recovery API; no local identity => cannot claim recovery.
                _ = try await device.recover(matching: TrainingSessionState(), at: Date())
                device.abandon(); issue = "缺少本地会话关联，不能确认恢复。"; return
            }
            try await controller.handleActiveWorkoutRecovery(at: Date())
            if controller.state.phase == .active {
                startHeartbeat()
                do { try await NextTrainingPartIntent().donate() }
                catch { issue = "训练已恢复；Action 按钮暂不可用，请使用屏幕切换。" }
            }
        } catch { issue = "训练恢复未确认：\(error)" }
    }
    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let controller, controller.state.phase == .active else { return }
                do { try controller.checkpoint(at: Date()) }
                catch { self.issue = "训练计时证据尚未确认：\(error)" }
                self.mirror?.publishWatchSnapshot()
            }
        }
    }
    func report(_ error: any Error) {
        if case WorkoutDeviceError.authorization(let status) = error { issue = status.guidance }
        else { issue = String(describing: error) }
    }
}

final class WorkoutApplicationDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() {
        Task { @MainActor in await WatchWorkoutRuntime.shared.recoverFromSystemCallback() }
    }
    // D-04: deliberately no handleWorkoutConfiguration/startWatchApp flow for phone start.
}
