import Foundation
import AppIntents
import Observation
import SlashWODCore
import SlashWODConnectivity
import SlashWODHealthKit
import SlashWODWorkout
import SlashWODPersistence
import SlashWODUI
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
    private var preparationReceiver: SyncReceiver?
    private var startID: SessionID?
    private var heartbeat: Task<Void, Never>?
    private let directory = URL.applicationSupportDirectory.appending(path: "WorkoutDevice", directoryHint: .isDirectory)

    private init() {
        do {
            try openHealthRepository()
            let slot = try loadSlot()
            startID = slot?.id
            let store = try journalStore(id: slot?.id)
            if let journal = try store.load() {
                let restored = try journal.replay()
                if let slot, let actualID = restored.id, actualID != slot.id { throw WorkoutDeviceError.identityMismatch }
                try install(plan: journal.plan, store: store)
                startID = slot?.id ?? controller?.state.id
            } else if slot != nil { throw WorkoutDeviceError.invalidJournal }
        } catch { issue = "无法读取训练恢复资料：\(error)" }
        preparation.receiveHealthDeletion = { [weak self] id, expected in
            guard let self, let health = self.health, let repository = self.repository else {
                return .awaitingConfirmation(workout: expected)
            }
            try await health.deleteTraining(id, expected: expected)
            return repository.snapshot().contents.deletedTrainings.first { $0.id == id }?.healthDeletion ?? .awaitingConfirmation(workout: expected)
        }
        preparation.reportIssue = { [weak self] _ in self?.issue = "消息接收或持久化失败，未确认同步。" }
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
    private struct Slot: Codable {
        let version: Int
        let id: SessionID
        init(id: SessionID) { version = 1; self.id = id }
    }
    private func loadSlot() throws -> Slot? {
        let store = try WorkoutFileStore(url: directory.appending(path: "current-session.json"))
        guard let raw = try store.read() else { return nil }
        let slot = try JSONDecoder().decode(Slot.self, from: raw)
        guard slot.version == 1 else { throw WorkoutDeviceError.invalidJournal }
        return slot
    }
    private func saveSlot(_ id: SessionID) throws {
        let store = try WorkoutFileStore(url: directory.appending(path: "current-session.json"))
        try store.replace(with: JSONEncoder().encode(Slot(id: id)), expecting: store.read())
    }
    private func journalStore(id: SessionID? = nil) throws -> WorkoutJournalStore {
        let name = id.map { "session-\($0.rawValue).json" } ?? "active.json"
        return try WorkoutJournalStore(store: WorkoutFileStore(url: directory.appending(path: name)))
    }
    var presentation: WatchWorkoutPresentation {
        _ = revision // T07 onChange 驱动 Observation；不以 .id 每秒重建导航和焦点。
        return WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: startID != nil
            && preparationReceiver?.acceptedPlan == controller?.state.plan)
    }
    /// 调用方必须先从业务确认当前 session/version；此处不从来包推断当前身份。
    func configurePreparation(from receiver: SyncReceiver) throws {
        guard receiver.channel == .preparation else { throw SyncError.wrongChannel }
        guard controller == nil || controller?.state.phase == .ready || controller?.state.phase == .finished else {
            throw WorkoutDeviceError.busy
        }
        preparationReceiver = receiver
        preparation.receivePlan = { [weak self] packet in
            guard let self else { return nil }
            guard self.controller == nil || self.controller?.state.phase == .ready || self.controller?.state.phase == .finished else {
                throw WorkoutDeviceError.busy
            }
            let receipt = try await receiver.receive(packet) { _ in .rejected(.explained("准备通道不执行训练控制")) }
            if receiver.acceptedPlan != nil { try self.prepare(from: receiver) }
            return receipt
        }
        if receiver.acceptedPlan != nil { try prepare(from: receiver) }
        preparation.activate()
    }
    /// T11 仅在课表回执持久化后，使用当前准备接收器调用。
    func prepare(from receiver: SyncReceiver) throws {
        guard receiver.channel == .preparation, let plan = receiver.acceptedPlan else { throw SessionRejection.planNotConfirmed }
        if let controller {
            guard (controller.state.phase == .ready || controller.state.phase == .finished), !controller.requiresRecovery else { throw WorkoutDeviceError.busy }
            if controller.state.phase == .finished {
                try controller.preserveCompletion()
                guard try controller.completedRecord()?.localSave == .saved else { throw PersistenceError.storageUnavailable }
            }
        }
        let store = try journalStore(id: receiver.context.sessionID)
        if let existing = try store.load(), existing.plan != plan { throw WorkoutDeviceError.identityMismatch }
        preparationReceiver = nil // 换槽失败时阻止旧控制器冒充新准备身份。
        try store.save(try store.load() ?? WorkoutJournal(plan: plan))
        try saveSlot(receiver.context.sessionID)
        startID = receiver.context.sessionID
        try install(plan: plan, store: store)
        preparationReceiver = receiver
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
        revision += 1
    }
    private func bindMirror(_ channel: HealthKitMirrorChannel) {
        guard let controller, let coordinator, let receiver else { return }
        mirror?.disconnect()
        mirror = WorkoutMirrorBinding(wire: channel, coordinator: coordinator, receiver: receiver, watchController: controller)
    }
    func start() async throws {
        guard let controller, let startID, presentation.canStart else { throw SessionRejection.planNotConfirmed }
        try await controller.start(id: startID, at: Date())
        startHeartbeat()
        do { try await NextTrainingPartIntent().donate() }
        catch { issue = "Action 按钮暂不可用，请使用屏幕切换。" }
    }
    func switchPart() async throws {
        try await perform(.switchPart)
    }
    func perform(_ command: WatchWorkoutCommand) async throws {
        guard let controller else { throw SessionRejection.notStarted }
        try await command.perform(on: controller, at: Date())
        revision += 1
        mirror?.publishWatchSnapshot()
    }
    func authorize() async throws {
        guard let controller else { throw SessionRejection.planNotConfirmed }
        let result = try await controller.requestAuthorization()
        issue = result.guidance; revision += 1
    }
    func checkSync() {
        preparation.activate()
        do {
            if let preparationReceiver, preparationReceiver.acceptedPlan != nil {
                try prepare(from: preparationReceiver)
                issue = nil
            } else { issue = "训练内容未同步，请在 iPhone 核对当前课表并重新同步。" }
        } catch { report(error) }
    }
    func continueInterrupted() throws {
        guard let previous = controller else { throw SessionRejection.noInterruptedSession }
        let verifiedReceiver = preparationReceiver
        let plan = try WorkoutContinuation.plan(from: previous, acceptedPlan: verifiedReceiver?.acceptedPlan, at: Date())
        try previous.preserveCompletion()
        guard try previous.completedRecord()?.localSave == .saved else { throw PersistenceError.storageUnavailable }
        retainCompletedRecords()
        let id = SessionID(UUID())
        let store = try journalStore(id: id)
        guard try store.load() == nil else { throw SessionRejection.reusedSessionID }
        preparationReceiver = nil
        try store.save(WorkoutJournal(plan: plan))
        try saveSlot(id) // 指针最后提交；旧日志和旧完成记录都保留，不覆盖 active.json。
        heartbeat?.cancel(); mirror?.disconnect(); mirror = nil
        startID = id
        try install(plan: plan, store: store)
        preparationReceiver = verifiedReceiver
        issue = plan.watchSync == .notRequested ? "沿用课表尚未核实同步，不能开始。" : "将开始新的独立记录，原中断记录已保留。"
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
