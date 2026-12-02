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
import WidgetKit

private struct WatchRestFeedback: WorkoutRestFeedback {
    func restTimerDidExpire() { WKInterfaceDevice.current().play(.notification) }
}

@MainActor @Observable
final class WatchWorkoutRuntime {
    static let shared = WatchWorkoutRuntime()
    private(set) var controller: WorkoutController?
    let feedback = WatchWorkoutFeedback()
    private(set) var revision = 0
    private(set) var finishedReview: TrainingReview?
    private(set) var pendingSaves: [TrainingRecord] = []
    private var finishedReviewID: SessionID?
    private let device = HealthKitWorkoutDevice()
    private let preparation = WatchConnectivityPlanTransport()
    private var health: HealthCoordinator?
    private(set) var recordDelivery: TrainingRecordDelivery?
    private(set) var healthDelivery: HealthStatusDelivery?
    private(set) var continuationDelivery: ContinuationDelivery?
    private var continuations: [InterruptedContinuation] = []
    private var retainedHealthWorkouts: [SessionID: HealthWorkoutID] = [:]
    private var repository: LocalTrainingRepository?
    private var mirror: WorkoutMirrorBinding?
    private var coordinator: SyncCoordinator?
    private var receiver: SyncReceiver?
    private var preparationReceiver: SyncReceiver?
    private var pendingPreparation: WatchPlanPreparation?
    private let recoveryDispatch = WorkoutRecoveryDispatch()
    private var startID: SessionID?
    private var preparedFromSessionID: SessionID?
    private var heartbeat: Task<Void, Never>?
    private var maximumHeartRate: HeartRateValue?
    @ObservationIgnored private var stageFeedbackCursor = LiveStageFeedbackCursor()
    private var storageReady = false
    private var widgetPlan: ConfirmedPlan?
    private var widgetSnapshotDay: CalendarDay?
    private var widgetRecordIDs: Set<SessionID>?
    private let widgetStore = WidgetSnapshotStore.shared()
    private var wasAbleToReceiveBackgroundPlan = false
    private var launching = false
    private var lastAuthorization: WorkoutAuthorization?
    private var requestingAuthorization = false
    private var starting = false
    private var startCountdown: Int?
    private let directory = URL.applicationSupportDirectory.appending(path: "WorkoutDevice", directoryHint: .isDirectory)

    private init() {
        do {
            try openHealthRepository()
            let slot = try loadSlot()
            continuations = slot?.continuations ?? []
            startID = slot?.id
            preparedFromSessionID = slot?.preparationSession
            let store = try journalStore(id: slot?.id)
            if let journal = try store.load() {
                let restored = try journal.replay()
                if let slot, let actualID = restored.id, actualID != slot.id { throw WorkoutDeviceError.identityMismatch }
                try install(plan: journal.plan, store: store)
                startID = slot?.id ?? controller?.state.id
            } else if slot != nil { throw WorkoutDeviceError.invalidJournal }
            storageReady = true
        } catch { feedback[.recovery] = "无法读取训练恢复资料：\(WatchWorkoutError.message(error))" }
        wasAbleToReceiveBackgroundPlan = canReceiveBackgroundPlan
        lastAuthorization = device.authorization()
        do {
            let root = directory
            pendingPreparation = try WatchPlanPreparation(
                store: WorkoutFileStore(url: root.appending(path: "current-preparation.json")),
                inboxStore: { transfer in
                    try WorkoutFileStore(url: root.appending(path: "preparation-\(transfer.source)-\(transfer.revision).json"))
                })
            preparationReceiver = pendingPreparation?.receiver
        } catch { feedback[.recovery] = "无法读取当前待练身份，不能开始：\(WatchWorkoutError.message(error))" }
        preparation.canReceivePlan = { [weak self] in self?.canReceiveBackgroundPlan == true }
        preparation.receivePlan = { [weak self] transfer in
            guard let self, self.storageReady, let pendingPreparation = self.pendingPreparation else { throw SyncError.invalidInbox }
            if pendingPreparation.isObsolete(transfer) { return nil }
            guard self.canReceiveBackgroundPlan else {
                throw WorkoutDeviceError.busy
            }
            if self.controller?.state.phase == .ready, pendingPreparation.current == transfer, self.hasInstalledPreparation {
                return try await pendingPreparation.receive(transfer)
            }
            defer { self.revision += 1 }
            if let controller = self.controller, controller.state.phase == .finished,
               controller.state.plan?.version == transfer.packet.message.planVersion,
               transfer.packet.message.sessionID != self.preparationReceiver?.context.sessionID {
                throw SessionRejection.planNotConfirmed
            }
            if let controller = self.controller, controller.state.phase != .ready, !controller.state.isFreeWorkout,
               let version = controller.state.plan?.version {
                try pendingPreparation.markConsumed(version)
            }
            return try await self.feedback.synchronize {
                guard let receipt = try await pendingPreparation.receive(transfer) else { return nil }
                guard let receiver = pendingPreparation.receiver else { throw SyncError.invalidInbox }
                try self.prepare(from: receiver)
                return receipt
            }
        }
        preparation.receiveFreeWorkoutStart = { [weak self] session, plan in
            guard let self else { return false }
            if self.startID == session {
                return self.controller?.state.phase == .active && self.controller?.state.plan?.id == plan.id
                    && self.controller?.state.plan?.version == plan.version
            }
            guard self.presentation.canStartFree else { return false }
            do {
                try await self.startFree(mirroring: plan, session: session)
                return self.controller?.state.phase == .active && self.controller?.state.id == session
            } catch {
                self.report(error, category: .start)
                return false
            }
        }
        preparation.receiveWorkoutStart = { [weak self] session, planID, version in
            guard let self, let controller = self.controller, self.startID == session,
                  controller.state.plan?.id == planID, controller.state.plan?.version == version else { return false }
            if controller.state.phase == .active { return controller.state.id == session }
            guard self.hasInstalledPreparation, self.presentation.canStart else { return false }
            do {
                try await self.start()
                return controller.state.phase == .active && controller.state.id == session
            } catch {
                self.report(error, category: .start)
                return false
            }
        }
        preparation.receiveHealthDeletion = { [weak self] id, expected in
            guard let self, let health = self.health, let repository = self.repository else {
                return .awaitingConfirmation(workout: expected)
            }
            defer { self.refreshPendingSaves() }
            try await health.deleteTraining(id, expected: expected)
            return repository.snapshot().contents.deletedTrainings.first { $0.id == id }?.healthDeletion ?? .awaitingConfirmation(workout: expected)
        }
        preparation.onReachabilityChange = { [weak self] in self?.revision += 1 }
        preparation.reportIssue = { [weak self] _ in self?.feedback[.preparation] = "消息接收或持久化失败，未确认同步。请点“检查同步”重试。" }
        retryContinuationDelivery()
        preparation.activate()
        device.onMirrorChannel = { [weak self] channel in self?.bindMirror(channel) }
        Task { [weak self] in await self?.ordinaryLaunch() }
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
        refreshPendingSaves()
        let delivery = try TrainingRecordDelivery(store: WorkoutFileStore(url: directory.appending(path: "record-delivery.json")),
                                                  transport: preparation)
        delivery.onConfirmed = { [weak self, weak repository] id in
            guard let repository else { throw PersistenceError.storageUnavailable }
            // 手机删除已同步到 Watch 的身份只消费回执，不恢复本地训练。
            if !repository.snapshot().contents.deletedTrainings.contains(where: { $0.id == id }) {
                try repository.confirmPhoneDelivery(id)
            }
            Task { [weak self] in await self?.healthDelivery?.retry() }
        }
        healthDelivery = try HealthStatusDelivery(store: WorkoutFileStore(url: directory.appending(path: "health-status-delivery.json")), transport: preparation)
        retainedHealthWorkouts.removeAll()
        continuationDelivery = try ContinuationDelivery(store: WorkoutFileStore(url: directory.appending(path: "continuation-delivery.json")), transport: preparation)
        preparation.onReachable = { [weak self] in
            self?.retryContinuationDelivery()
            self?.retainCompletedRecords()
            Task { await self?.healthDelivery?.retry(); await self?.preparation.retryReceivedPlanContext() }
        }
        recordDelivery = delivery
        let health = try HealthCoordinator(repository: repository, service: HealthKitHealthService(),
            journalStore: WorkoutFileStore(url: directory.appending(path: "health-journal.json")))
        self.health = health
    }
    private struct Slot: Codable {
        let version: Int
        let id: SessionID
        // 续练使用新训练 ID，但仍须记录它依赖的那次配对准备身份。
        // 旧格式缺字段时为 nil，不能作为已核对的新绑定使用。
        let preparationSession: SessionID?
        let continuations: [InterruptedContinuation]?
        init(id: SessionID, preparationSession: SessionID?, continuations: [InterruptedContinuation]) {
            version = 1; self.id = id; self.preparationSession = preparationSession
            self.continuations = continuations
        }
    }
    private func loadSlot() throws -> Slot? {
        let store = try WorkoutFileStore(url: directory.appending(path: "current-session.json"))
        guard let raw = try store.read() else { return nil }
        let slot = try JSONDecoder().decode(Slot.self, from: raw)
        guard slot.version == 1 else { throw WorkoutDeviceError.invalidJournal }
        return slot
    }
    private func saveSlot(_ id: SessionID, preparationSession: SessionID?, notices: [InterruptedContinuation]? = nil) throws {
        let store = try WorkoutFileStore(url: directory.appending(path: "current-session.json"))
        try store.replace(with: JSONEncoder().encode(Slot(id: id, preparationSession: preparationSession, continuations: notices ?? continuations)), expecting: store.read())
    }
    private func journalStore(id: SessionID? = nil) throws -> WorkoutJournalStore {
        let name = id.map { "session-\($0.rawValue).json" } ?? "active.json"
        return try WorkoutJournalStore(store: WorkoutFileStore(url: directory.appending(path: name)))
    }
    var presentation: WatchWorkoutPresentation {
        _ = revision // T07 onChange 驱动 Observation；不以 .id 每秒重建导航和焦点。
        return WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: startID != nil
            && preparedFromSessionID != nil
            && preparedFromSessionID == pendingPreparation?.current?.packet.message.sessionID
            && pendingPreparation?.confirmsCourse(controller?.state.plan) == true
            && preparationReceiver?.context.sessionID == preparedFromSessionID,
            isSynchronizing: feedback.isSynchronizing,
            hasNewerPreparation: storageReady && WatchWorkoutPresentation.hasNewerPreparation(
                currentSession: pendingPreparation?.current?.packet.message.sessionID,
                preparedSession: preparedFromSessionID),
            preparationFailed: feedback.preparationFailed,
            permitsFreeWorkout: storageReady && !requestingAuthorization,
            authorization: lastAuthorization, isStarting: starting, startCountdown: startCountdown,
            maximumHeartRate: pendingPreparation?.current?.maximumHeartRate ?? maximumHeartRate)
    }
    var independentRecordingNotice: String? {
        _ = revision
        guard controller?.state.phase == .active, mirror?.isReachable != true, !preparation.isReachable else { return nil }
        return "手表独立守护记录中，靠近 iPhone 后自动合并。"
    }

    private func refreshWorkoutWidget(force: Bool = false) {
        guard storageReady, let widgetStore, let repository else { return }
        let plan = controller?.state.phase == .ready && hasInstalledPreparation ? controller?.state.plan : nil
        let trainings = repository.snapshot().contents.trainings
        let savedIDs = Set(trainings.filter { $0.localSave == .saved }.map(\.id))
        let calendar = Calendar.current
        let now = Date.now
        let day = calendar.dateComponents([.year, .month, .day], from: now)
        guard let year = day.year, let month = day.month, let dayOfMonth = day.day,
              let today = try? CalendarDay(year: year, month: month, day: dayOfMonth),
              force || widgetPlan != plan || widgetSnapshotDay != today || widgetRecordIDs != savedIDs else { return }
        guard let snapshot = try? WidgetDashboardSnapshot(records: trainings, pendingPlan: plan,
                readiness: nil, at: now, calendar: calendar), let changed = try? widgetStore.save(snapshot) else { return }
        widgetPlan = plan
        widgetSnapshotDay = today
        widgetRecordIDs = savedIDs
        if changed { WidgetCenter.shared.reloadAllTimelines() }
    }

    var completionDisposition: WatchCompletionDisposition {
        guard let controller, controller.state.phase == .finished, let id = controller.state.id else { return .unresolved }
        return .resolve(localSave: controller.completionSaveStatus,
                        deleted: repository?.snapshot().contents.deletedTrainings.contains(where: { $0.id == id }) == true)
    }
    private func refreshFinishedReview() {
        guard let controller, controller.state.phase == .finished, let id = controller.state.id else {
            finishedReviewID = nil; finishedReview = nil; return
        }
        guard finishedReviewID != id else { return }
        finishedReviewID = id
        refreshPendingSaves()
        do {
            finishedReview = try controller.completedRecord().flatMap { try TrainingStatistics.review(for: $0, calendar: .current) }
        } catch {
            finishedReview = nil
            feedback[.storage] = "完成摘要暂不可用；训练保存状态请查看下方提示。"
        }
    }
    private var canReceiveBackgroundPlan: Bool {
        storageReady && !starting && controller?.requiresRecovery != true && controller?.isPerformingOperation != true
            && (controller == nil || controller?.canUpdatePreparedPlan == true || controller?.state.phase == .finished)
    }
    private var hasInstalledPreparation: Bool {
        guard let currentSession = pendingPreparation?.current?.packet.message.sessionID else { return false }
        return startID != nil && preparedFromSessionID == currentSession
            && preparationReceiver?.context.sessionID == currentSession
            && pendingPreparation?.matches(controller?.state.plan) == true
            && !feedback.preparationFailed
    }
    /// T11 仅在课表回执持久化后，使用当前准备接收器调用。
    func prepare(from receiver: SyncReceiver) throws {
        guard !starting, receiver.channel == .preparation, let plan = receiver.acceptedPlan,
              pendingPreparation?.matches(plan) == true,
              pendingPreparation?.current?.packet.message.sessionID == receiver.context.sessionID else {
            throw SessionRejection.planNotConfirmed
        }
        defer { refreshWorkoutWidget() }
        if let controller {
            guard (controller.state.phase == .ready || controller.state.phase == .finished),
                  !controller.requiresRecovery, !controller.isPerformingOperation else { throw WorkoutDeviceError.busy }
            // 重启或重复收包不能把显式续练的新 journal 指针退回原中断会话。
            if controller.state.plan == plan, startID != nil,
               preparedFromSessionID == receiver.context.sessionID {
                preparationReceiver = receiver
                feedback.preparationSucceeded()
                return
            }
            if controller.state.phase == .ready, controller.state.plan?.id == plan.id,
               controller.state.plan?.version == plan.version, preparedFromSessionID == receiver.context.sessionID {
                try controller.updatePreparedPlan(plan)
                preparationReceiver = receiver
                feedback.preparationSucceeded()
                return
            }
            if controller.state.phase == .finished {
                guard let repository else { throw PersistenceError.storageUnavailable }
                defer { refreshPendingSaves() }
                do { try WatchCompletionReplacement.prepare(controller, repository: repository) }
                catch { feedback.report(error, category: .storage); throw error }
            }
        }
        // 续练 Slot 已提交但控制器安装失败时仍恢复新日志，不能退回中断来源。
        let targetID = preparedFromSessionID == receiver.context.sessionID ? (startID ?? receiver.context.sessionID) : receiver.context.sessionID
        let store = try journalStore(id: targetID)
        let journal: WorkoutJournal
        if let existing = try store.load() {
            journal = existing.plan == plan ? existing : try existing.updatingPreparedPlan(plan)
        } else {
            journal = WorkoutJournal(plan: plan)
        }
        preparationReceiver = nil // 换槽失败时阻止旧控制器冒充新准备身份。
        try store.save(journal)
        try saveSlot(targetID, preparationSession: receiver.context.sessionID)
        startID = targetID
        preparedFromSessionID = receiver.context.sessionID
        try install(plan: plan, store: store)
        preparationReceiver = receiver
        feedback.preparationSucceeded()
    }
    private func install(plan: ConfirmedPlan, store: WorkoutJournalStore) throws {
        if repository == nil { try openHealthRepository() }
        guard let repository else { throw PersistenceError.storageUnavailable }
        let next = try WorkoutController(plan: plan, device: device, store: store, repository: repository,
            routinePersistInterval: 5, restFeedback: WatchRestFeedback())
        next.onLocalCompletion = { [weak self] id in
            self?.refreshWorkoutWidget(force: true)
            self?.retainCompletedRecords() // 本地已保存即可交付，不等待健康写入或完成页按钮。
            do { try await self?.health?.localTrainingEnded(id) }
            catch { self?.feedback[.health] = "App 记录已保留，健康保存尚未确认：\(WatchWorkoutError.message(error))" }
            self?.retainCompletedRecords()
        }
        next.onChange = { [weak self, weak next] in
            guard let self, let next, self.controller === next else { return }
            self.updateStageFeedback(next)
            self.refreshFinishedReview()
            self.refreshWorkoutWidget()
            self.revision += 1
            let wasAble = self.wasAbleToReceiveBackgroundPlan
            let canReceive = self.canReceiveBackgroundPlan
            self.wasAbleToReceiveBackgroundPlan = canReceive
            if !wasAble && canReceive {
                Task { [weak self] in await self?.preparation.retryReceivedPlanContext() }
            }
            // 中断路径不一定调用 completeEnd；本地保存后同样进入交付入口。
            if self.controller?.state.completion?.conclusion.isInterrupted == true { self.retainCompletedRecords() }
        }
        controller = next
        stageFeedbackCursor = LiveStageFeedbackCursor()
        let contents = repository.snapshot().contents
        maximumHeartRate = LiveHeartRateZone.reference(profile: contents.personalProfile,
            records: contents.trainings, at: Date(), calendar: .current)
        wasAbleToReceiveBackgroundPlan = canReceiveBackgroundPlan
        finishedReviewID = nil
        refreshFinishedReview()
        if storageReady { Task { [weak self] in await self?.retryHealthWrites() } }
        if !plan.isFreeWorkout || plan.watchSync == .acknowledged(version: plan.version),
           let id = next.state.id ?? startID {
            coordinator = try SyncCoordinator(plan: plan, sessionID: id, preparation: preparation)
            receiver = try SyncReceiver(channel: .mirror(instance: UUID()), sessionID: id, planVersion: plan.version,
                store: WorkoutFileStore(url: directory.appending(path: "mirror-inbox.json")))
        } else {
            coordinator = nil
            receiver = nil
        }
    }
    private func retryHealthWrites() async {
        do {
            // 只接纳本机训练日志产生的完成身份，不扫描导入记录。
            if let id = controller?.state.id, controller?.state.phase == .finished {
                try await health?.localTrainingEnded(id)
            }
            try await health?.retryRecoverableWrites()
        } catch { feedback[.health] = "健康保存尚未确认：\(WatchWorkoutError.message(error))" }
        retainCompletedRecords()
    }
    private func retainCompletedRecords() {
        guard let repository, let recordDelivery else { return }
        let saved = repository.snapshot().contents.trainings.filter { $0.localSave == .saved }
        let retainedIDs = Set(recordDelivery.items.map(\.id))
        let unretained = saved.filter { !retainedIDs.contains($0.id) }
        let canRetry = preparation.isReachable && recordDelivery.items.contains { $0.status != .acknowledged }
        if !unretained.isEmpty || canRetry {
            // 重启也从所有本地已保存记录补齐入账，不能只保留最新一次 journal。
            do { try recordDelivery.retryPending(retaining: unretained) }
            catch { feedback[.delivery] = "训练记录仍保留，未同步到手机：\(WatchWorkoutError.message(error))" }
        }
        guard healthDelivery != nil else { return }
        do {
            for record in saved {
                guard case .saved(let workout) = record.healthWrite, retainedHealthWorkouts[record.id] != workout else { continue }
                try healthDelivery?.retain(record)
                retainedHealthWorkouts[record.id] = workout
            }
        } catch { feedback[.delivery] = "训练记录仍保留，未同步到手机：\(WatchWorkoutError.message(error))" }
        if let healthDelivery, healthDelivery.pendingCount > 0 { Task { await healthDelivery.retry() } }
    }
    func retryRecordDelivery(_ id: SessionID) {
        do { try recordDelivery?.retry(id) }
        catch { feedback[.delivery] = "记录交付仍待确认，稍后可重试：\(WatchWorkoutError.message(error))" }
    }
    private func refreshPendingSaves() {
        pendingSaves = repository?.pendingTrainings() ?? []
    }
    func deferLocalSave() {
        do { try controller?.deferCompletion(); feedback[.storage] = "已移入待处理保存，可在下方入口重试。" }
        catch { feedback[.storage] = "稍后处理未能持久保存，请保留此页并重试；训练已停止。" }
        refreshPendingSaves()
        revision += 1
    }
    func retryPendingSave(_ id: SessionID) {
        do {
            _ = try repository?.retry(id: id)
            Task { [weak self] in
                do { try await self?.health?.localTrainingEnded(id) }
                catch { self?.report(error) }
                self?.retainCompletedRecords(); self?.revision += 1
            }
        } catch { report(error) }
        refreshPendingSaves()
        revision += 1
    }
    func retryLocalSave() {
        do {
            try controller?.preserveCompletion()
            if let id = controller?.state.id { retryPendingSave(id) }
            retainCompletedRecords()
        }
        catch { feedback[.storage] = "本地保存尚未完成，训练恢复资料仍保留：\(WatchWorkoutError.message(error))" }
        refreshPendingSaves()
        revision += 1
    }
    private func bindMirror(_ channel: HealthKitMirrorChannel) {
        guard let controller, let coordinator, let receiver else { return }
        mirror?.disconnect()
        let binding = WorkoutMirrorBinding(wire: channel, coordinator: coordinator, receiver: receiver, watchController: controller)
        binding.onChange = { [weak self] in self?.revision += 1 }
        mirror = binding
    }
    func start(usesCountdown: Bool = false) async throws {
        let preparation = presentation
        guard !starting, !requestingAuthorization, !preparation.isProcessing else { return }
        guard preparation.canStart, let controller, let startID else { throw SessionRejection.planNotConfirmed }
        guard controller.authorization == .available else { throw WorkoutDeviceError.authorization(controller.authorization) }
        starting = true
        defer { finishStarting() }
        if controller.state.plan?.content.stages?.isEmpty == false,
           controller.state.selectedStartStageID == nil, let stageID = preparation.selectedStageID {
            try await controller.selectStartStage(stageID, at: Date())
        }
        if usesCountdown {
            for seconds in (1...3).reversed() {
                startCountdown = seconds
                WKInterfaceDevice.current().play(.click)
                try await Task.sleep(for: .seconds(1))
            }
            startCountdown = nil
        }
        try await begin(controller, id: startID)
    }
    func startFree(mirroring remotePlan: ConfirmedPlan? = nil, session remoteSession: SessionID? = nil) async throws {
        guard presentation.canStartFree, !requestingAuthorization else { return }
        guard device.authorization() == .available else { throw WorkoutDeviceError.authorization(device.authorization()) }
        starting = true
        defer { finishStarting() }
        if remotePlan == nil, let controller, let startID, controller.state.phase == .ready, controller.state.isFreeWorkout {
            try await begin(controller, id: startID)
            return
        }
        guard let repository else { throw PersistenceError.storageUnavailable }
        if let controller, controller.state.phase == .finished {
            try WatchCompletionReplacement.prepare(controller, repository: repository)
            retainCompletedRecords()
            if !controller.state.isFreeWorkout, let version = controller.state.plan?.version {
                try pendingPreparation?.markConsumed(version)
            }
        }
        let id = remoteSession ?? SessionID(UUID())
        let plan = try remotePlan ?? ConfirmedPlan.freeWorkout(on: CalendarDay(date: Date(), calendar: .current))
        let store = try journalStore(id: id)
        try store.save(WorkoutJournal(plan: plan))
        try saveSlot(id, preparationSession: nil)
        startID = id
        preparedFromSessionID = nil
        preparationReceiver = nil
        mirror?.disconnect()
        mirror = nil
        coordinator = nil
        receiver = nil
        do { try install(plan: plan, store: store) }
        catch {
            controller = nil; coordinator = nil; receiver = nil
            throw error
        }
        guard let controller else { throw WorkoutDeviceError.invalidJournal }
        try await begin(controller, id: id)
    }
    private func finishStarting() {
        starting = false
        startCountdown = nil
        wasAbleToReceiveBackgroundPlan = canReceiveBackgroundPlan
        if canReceiveBackgroundPlan {
            Task { [weak self] in await self?.preparation.retryReceivedPlanContext() }
        }
    }
    private func begin(_ controller: WorkoutController, id: SessionID) async throws {
        try await feedback.start {
            try await controller.start(id: id, at: Date())
        }
        startHeartbeat()
        do { try await NextTrainingPartIntent().donate() }
        catch { feedback[.operation] = "Action 按钮暂不可用，请使用屏幕切换。" }
    }
    func switchPart() async throws {
        try await perform(.switchPart)
    }
    func perform(_ command: WatchWorkoutCommand) async throws {
        guard let controller else { throw SessionRejection.notStarted }
        guard !starting || controller.state.phase == .active else { return }
        let previousRevision = revision
        try await feedback.perform { try await command.perform(on: controller, at: Date()) }
        if command == .countRound || command == .undoLastRound { feedback[.round] = nil }
        feedback.clearResolvedAuthorization(controller.authorization)
        if revision == previousRevision { revision += 1 }
        switch command {
        case .startRestTimer, .cancelRestTimer: break
        default: mirror?.publishWatchSnapshot(checkpointIfNeeded: false)
        }
    }
    func authorize() async throws {
        guard !requestingAuthorization, !starting else { return }
        requestingAuthorization = true
        defer { requestingAuthorization = false }
        let authorization = device.authorization()
        let result = authorization == .workoutWriteNotDetermined ? try await device.requestAuthorization() : authorization
        lastAuthorization = result
        feedback[.authorization] = result.guidance; revision += 1
    }
    func checkSync() {
        retainCompletedRecords()
        retryContinuationDelivery()
        preparation.activate()
        Task { [weak self] in await self?.preparation.retryReceivedPlanContext(); await self?.restorePreparation() }
    }
    func restoreCourseAfterFreeWorkout() {
        guard controller?.state.isFreeWorkout == true, let pendingPreparation, let current = pendingPreparation.current,
              !pendingPreparation.isObsolete(current) else { return }
        Task { [weak self] in await self?.restorePreparation() }
    }
    private func restorePreparation() async {
        guard canReceiveBackgroundPlan, !hasInstalledPreparation else { return }
        do {
            guard let pendingPreparation, let current = pendingPreparation.current,
                  !pendingPreparation.isObsolete(current) else {
                feedback[.preparation] = "等待 iPhone 课表；已发出的课表将在连接恢复后送达。"; return
            }
            try await feedback.synchronize {
                // 身份已落盘而 T06 收件箱尚未提交时，从持久当前版本完成幂等接收。
                if pendingPreparation.acceptedPlan == nil { _ = try await pendingPreparation.receive(current) }
                guard let receiver = pendingPreparation.receiver else { throw SyncError.invalidInbox }
                try prepare(from: receiver)
            }
            revision += 1
        } catch { revision += 1 } // synchronize 已按类别记录失败，并退出等待状态。
    }
    func ordinaryLaunch() async {
        controller?.checkRestTimer()
        let authorization = device.authorization()
        if authorization != lastAuthorization {
            lastAuthorization = authorization
            revision += 1 // 从系统设置返回时重读权限；不自动开始。
        }
        if feedback[.authorization] != nil { feedback.clearResolvedAuthorization(authorization) }
        guard !launching else { return }
        launching = true
        defer { launching = false; refreshWorkoutWidget(force: true) }
        retainCompletedRecords() // 启动／回到前台均补发，包括已有新课表的情况。
        if recoveryDispatch.ordinaryLaunch(controller) == .awaitingSystemEvidence {
            feedback[.recovery] = "训练状态待核对：尚未收到系统恢复结果，不能判定训练已中断。"
        } else { await preparation.retryReceivedPlanContext(); await restorePreparation() }
        await retryHealthWrites()
    }
    func continueInterrupted() throws {
        guard let previous = controller else { throw SessionRejection.noInterruptedSession }
        let verifiedReceiver = pendingPreparation?.confirmsCourse(previous.state.plan) == true ? preparationReceiver : nil
        let id = SessionID(UUID())
        let notice = try WorkoutContinuation.prepare(from: previous, currentSession: startID,
            acceptedPlan: verifiedReceiver == nil ? nil : previous.state.plan, session: id, at: Date())
        let plan = notice.plan
        retainCompletedRecords()
        let notices = continuations + [notice]
        let store = try journalStore(id: id)
        guard try store.load() == nil else { throw SessionRejection.reusedSessionID }
        preparationReceiver = nil
        try store.save(WorkoutJournal(plan: plan))
        try saveSlot(id, preparationSession: verifiedReceiver?.context.sessionID, notices: notices) // 身份通知与新指针一起提交。
        continuations = notices
        preparedFromSessionID = verifiedReceiver?.context.sessionID
        heartbeat?.cancel(); mirror?.disconnect(); mirror = nil
        startID = id
        do { try install(plan: plan, store: store) }
        catch {
            controller = nil; coordinator = nil; receiver = nil
            throw error // 已提交的 Slot 保留新身份；检查同步／重启从同一日志恢复。
        }
        preparationReceiver = verifiedReceiver
        feedback[.continuation] = "将开始新的独立记录，原中断记录已保留。"
        retryContinuationDelivery()
    }
    func retryContinuationDelivery() {
        do {
            // Slot 是创建事实来源；若创建后出站账本写入失败，重启仍可补齐同一身份。
            for notice in continuations { try continuationDelivery?.retain(notice) }
            try continuationDelivery?.retry()
        } catch { feedback[.continuation] = "续练身份尚未同步到手机，已保留，请重试：\(WatchWorkoutError.message(error))" }
    }
    func recoverFromSystemCallback() async {
        do {
            guard let controller else {
                // 仍调用系统恢复接口；没有本地身份时不能宣称恢复成功。
                _ = try await device.recover(matching: TrainingSessionState(), at: Date())
                device.abandon(); feedback[.recovery] = "缺少本地会话关联，不能确认恢复。"; return
            }
            try await recoveryDispatch.systemCallback(controller, at: Date())
            feedback[.recovery] = nil
            if controller.state.phase == .active {
                startHeartbeat()
                do { try await NextTrainingPartIntent().donate() }
                catch { feedback[.operation] = "训练已恢复；Action 按钮暂不可用，请使用屏幕切换。" }
            }
        } catch { feedback[.recovery] = "训练恢复未确认：\(WatchWorkoutError.message(error))" }
    }
    func flushPendingJournal() {
        try? controller?.flushPendingJournal()
    }
    private func updateStageFeedback(_ controller: WorkoutController) {
        switch stageFeedbackCursor.update(using: controller.state, canPlay: !controller.requiresRecovery) {
        case .intervalStart: WKInterfaceDevice.current().play(.start)
        case .tabataRest: WKInterfaceDevice.current().play(.stop)
        case .finished: WKInterfaceDevice.current().play(.notification)
        case .finalCountdown, .capWarning: WKInterfaceDevice.current().play(.directionDown)
        case nil: break
        }
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let controller, controller.state.phase == .active else { return }
                controller.checkRestTimer()
                guard !controller.isPerformingOperation, !controller.requiresRecovery else { continue }
                do {
                    try controller.checkpoint(at: Date())
                    self.mirror?.publishWatchSnapshot(checkpointIfNeeded: false)
                }
                catch { self.feedback[.recovery] = "训练计时证据尚未确认：\(self.device.timingEvidenceIssue ?? WatchWorkoutError.message(error))" }
            }
        }
    }
    func report(_ error: any Error, category: WatchWorkoutFeedback.Category = .operation) {
        feedback.report(error, category: category)
    }
}

final class WorkoutApplicationDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() {
        Task { @MainActor in await WatchWorkoutRuntime.shared.recoverFromSystemCallback() }
    }
}
