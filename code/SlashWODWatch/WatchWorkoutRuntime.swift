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
    private var health: HealthCoordinator?
    private(set) var recordDelivery: TrainingRecordDelivery?
    private var repository: LocalTrainingRepository?
    private var mirror: WorkoutMirrorBinding?
    private var coordinator: SyncCoordinator?
    private var receiver: SyncReceiver?
    private var startID: SessionID?
    private var heartbeat: Task<Void, Never>?
    private let directory = URL.applicationSupportDirectory.appending(path: "WorkoutDevice", directoryHint: .isDirectory)

    private init() {
        do {
            try openHealthRepository()
            let store = try journalStore()
            if let journal = try store.load() {
                try install(plan: journal.plan, store: store)
                startID = controller?.state.id
            }
        } catch { issue = "无法读取训练恢复资料：\(error)" }
        preparation.receiveHealthDeletion = { [weak self] id, expected in
            guard let self, let health = self.health, let repository = self.repository else {
                return .awaitingConfirmation(workout: expected)
            }
            try await health.deleteTraining(id, expected: expected)
            return repository.snapshot().contents.deletedTrainings.first { $0.id == id }?.healthDeletion ?? .awaitingConfirmation(workout: expected)
        }
        preparation.activate()
        device.onMirrorChannel = { [weak self] channel in self?.bindMirror(channel) }
    }
    private func openHealthRepository() throws {
        let initial = LocalData(trainings: [], deletedTrainings: [],
            abilities: try AbilityProfile(records: [], selections: [], deletedRecordIDs: []),
            personalProfile: PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
            preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [],
            aiConsent: AIConsent(courseParsing: false, abilityRecommendations: false, bodyInformation: false, providerModelTraining: false),
            displayPreferences: DisplayPreferences(weightUnit: .kg))
        let repository = try LocalTrainingRepository(store: SwiftDataDocumentStore(url: directory.appending(path: "trainings.store")),
                                                     initialData: initial)
        self.repository = repository
        let delivery = try TrainingRecordDelivery(store: WorkoutFileStore(url: directory.appending(path: "record-delivery.json")),
                                                  transport: preparation)
        delivery.onConfirmed = { [weak repository] id in try repository?.confirmPhoneDelivery(id) }
        recordDelivery = delivery
        let health = try HealthCoordinator(repository: repository, service: HealthKitHealthService(),
            journalStore: WorkoutFileStore(url: directory.appending(path: "health-journal.json")))
        self.health = health
    }
    private func journalStore() throws -> WorkoutJournalStore {
        try WorkoutJournalStore(store: WorkoutFileStore(url: directory.appending(path: "active.json")))
    }
    /// T11 仅在课表回执持久化后，使用当前准备接收器调用。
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
        if repository == nil { try openHealthRepository() }
        guard let repository else { throw PersistenceError.storageUnavailable }
        let next = try WorkoutController(plan: plan, device: device, store: store, repository: repository)
        next.onLocalCompletion = { [weak self] id in
            do { try await self?.health?.localTrainingEnded(id) }
            catch { self?.issue = "App 记录已保留，健康保存尚未确认：\(error)" }
            self?.retainCompletedRecords()
        }
        next.onChange = { [weak self] in
            self?.revision += 1
            // 中断路径不一定调用 completeEnd；本地保存后同样进入交付入口。
            if self?.controller?.state.completion?.conclusion.isInterrupted == true { self?.retainCompletedRecords() }
        }
        controller = next
        Task { [weak self] in await self?.retryHealthWrites() }
        if let id = next.state.id ?? startID {
            coordinator = try SyncCoordinator(plan: plan, sessionID: id, preparation: preparation)
            receiver = try SyncReceiver(channel: .mirror(instance: UUID()), sessionID: id, planVersion: plan.version,
                store: WorkoutFileStore(url: directory.appending(path: "mirror-inbox.json")))
        }
    }
    func retryHealthWrites() async {
        do {
            // 只接纳本机训练日志产生的完成身份，不扫描导入记录。
            if let id = controller?.state.id, controller?.state.phase == .finished {
                try await health?.localTrainingEnded(id)
            }
            try await health?.retryRecoverableWrites()
        } catch { issue = "健康保存尚未确认：\(error)" }
        retainCompletedRecords()
    }
    private func retainCompletedRecords() {
        guard let repository, let recordDelivery else { return }
        do {
            // 重启也从所有本地已保存记录补齐入账，不能只保留最新一次 journal。
            for record in repository.snapshot().contents.trainings where record.localSave == .saved {
                if try recordDelivery.retain(record) { try recordDelivery.retry(record.id) }
            }
        } catch { issue = "训练记录仍保留，未同步到手机：\(error)" }
    }
    func retryRecordDelivery(_ id: SessionID) {
        do { try recordDelivery?.retry(id) }
        catch { issue = "记录交付仍待确认，稍后可重试：\(error)" }
    }
    func retryLocalSave() {
        do { try controller?.preserveCompletion(); retainCompletedRecords() }
        catch { issue = "本地保存尚未完成，训练恢复资料仍保留：\(error)" }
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
                // 仍调用系统恢复接口；没有本地身份时不能宣称恢复成功。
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
    // D-04：不接入手机开始所需的 handleWorkoutConfiguration／startWatchApp 流程。
}
