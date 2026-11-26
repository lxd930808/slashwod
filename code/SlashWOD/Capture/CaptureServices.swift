import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODConnectivity
import SlashWODHealthKit
import SlashWODWorkout
import UIKit

/// App 生命周期内只有这一份仓储与录入协调器；T14/T18 接入时复用，不再创建另一份库。
@MainActor final class CaptureServices {
    let workoutMirror = PhoneWorkoutMirrorService()
    let liveWorkout = PhoneLiveWorkout()
    let soloWorkout: PhoneSoloWorkoutController
    private let workoutActivity = PhoneWorkoutLiveActivity()
    private let minuteCue = PhoneMinuteCue()
    private var mirrorContext: PhoneMirrorContext?
    private typealias PhoneMirrorContext = PhoneSessionAssociation.Context
    private let association: PhoneSessionAssociation
    let boxChannel: any BoxChannelGateway
    let coordinator: CaptureCoordinator
    let parseController: CaptureParseController
    let repository: LocalTrainingRepository
    let thumbnails: WhiteboardThumbnails
    let settings: SettingsCoordinator
    let abilityGateway: any AIGateway
    let health: HealthCoordinator
    let transport: WatchConnectivityPlanTransport
    let configurationNotice: String?
    let readiness: ReadinessCoordinator
    let cloudSync: CloudSyncCoordinator
    private var cloudUpdates: CloudAndWidgetUpdates?

    static var visualAuditScenario: String? {
        #if DEBUG && targetEnvironment(simulator)
        let value = ProcessInfo.processInfo.environment["SLASHWOD_VISUAL_AUDIT"]
        if ReadinessVisualAudit.scenarios.contains(value ?? "") { return value }
        return ["empty", "populated", "pending", "capture", "abilities", "abilities-ai", "energy", "live", "live-paused", "advice-failed", "parsing", "heart-load-detail", "heart-load-statistics", "heart-load-settings", "strength-detail", "strength-editor", "strength-statistics", "strength-ai-loading", "strength-ai-result", "strength-ai-failure"].contains(value ?? "") ? value : nil
        #else
        return nil
        #endif
    }

    init() throws {
        var root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("SlashWOD", isDirectory: true)
        #if DEBUG && targetEnvironment(simulator)
        if Self.visualAuditScenario != nil {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("SlashWOD-VisualAudit/\(UUID().uuidString)", isDirectory: true)
        }
        #endif
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let boxStore = root.appendingPathComponent("box-channel.json")
        let server = (Bundle.main.object(forInfoDictionaryKey: "SlashWODBoxServerURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.visualAuditScenario == nil, let server, let url = URL(string: server),
           let remote = try? URLSessionBoxChannelGateway(baseURL: url, storageURL: boxStore) {
            boxChannel = remote
        } else {
            boxChannel = LocalSeededBoxChannelGateway(storageURL: boxStore)
        }
        let initial = LocalData(trainings: [], deletedTrainings: [],
            abilities: try AbilityProfile(records: [], selections: [], deletedRecordIDs: []),
            personalProfile: PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
            preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [],
            aiConsent: AIConsent(courseParsing: false, abilityRecommendations: false, bodyInformation: false, providerModelTraining: false),
            displayPreferences: DisplayPreferences(weightUnit: .kg))
        association = try PhoneSessionAssociation(store: WorkoutFileStore(url: root.appendingPathComponent("phone-mirror-context.json")))
        let documentStore = try SwiftDataDocumentStore(url: root.appendingPathComponent("training.store"))
        #if DEBUG && targetEnvironment(simulator)
        if let scenario = Self.visualAuditScenario {
            try documentStore.replace(with: DocumentCodec.encode(PersistenceDocument(contents: VisualAuditFixture.data(scenario: scenario))), expecting: nil)
        }
        #endif
        let shardStore = FileHeartRateSampleShardStore(directory: root.appendingPathComponent("HeartRateShards", isDirectory: true))
        thumbnails = WhiteboardThumbnails(directory: root.appendingPathComponent("WhiteboardThumbnails", isDirectory: true))
        repository = try LocalTrainingRepository(store: documentStore, initialData: initial, heartRateLoadCalendar: .current,
            shardStore: shardStore, thumbnails: thumbnails)
        soloWorkout = try PhoneSoloWorkoutController(repository: repository,
            store: WorkoutJournalStore(store: WorkoutFileStore(url: root.appendingPathComponent("phone-solo-workout.json"))),
            strap: CoreBluetoothHeartRateManager(), system: PhoneHealthKitWorkoutSession())
        transport = WatchConnectivityPlanTransport()
        let planDelivery = try PlanDeliveryLedger(store: WorkoutFileStore(url: root.appendingPathComponent("plan-delivery.json")))
        let confirmationOrder = try PhonePlanConfirmationOrder(
            store: WorkoutFileStore(url: root.appendingPathComponent("plan-confirmation-order.json")))

        health = try HealthCoordinator(repository: repository, service: OwnerHealthDeletionService(transport: transport),
            journalStore: WorkoutFileStore(url: root.appendingPathComponent("health-journal.json")))
        let local = repository.snapshot().contents
        let recoveryService: (any RecoveryWordingService)?
        if Self.visualAuditScenario == nil, let configuration = try? BailianLocalConfiguration.bundled(),
           let prompts = try? PromptTemplate.bundled() {
            recoveryService = BailianRecoveryWordingService(configuration: configuration, prompts: prompts)
        } else { recoveryService = nil }
        let recoverySource: any RecoveryDataSource
        #if DEBUG && targetEnvironment(simulator)
        if let scenario = Self.visualAuditScenario {
            recoverySource = ReadinessAuditSource(scenario: ReadinessVisualAudit.scenarios.contains(scenario) ? scenario : "readiness-partial")
        } else { recoverySource = HealthKitRecoveryDataSource() }
        #else
        recoverySource = HealthKitRecoveryDataSource()
        #endif
        readiness = ReadinessCoordinator(source: recoverySource, service: recoveryService,
            at: Date(), calendar: .current)
        readiness.recalculate(records: local.trainings, at: Date(), calendar: .current)
        // 先关闭所有用途，随后由 T18 比对持久收据的服务/范围与本机授权。
        let provider = try? WorkoutParseProvider.bundled()
        let bailianService = AIServiceIdentity.bailian(model: BailianLocalConfiguration.modelName())
        let service = provider == .jev ? AIServiceIdentity.jev : bailianService
        let grant = AIConsentGrant(service: service, consent: initial.aiConsent)
        let base: any AIGateway
        let simulatedGateway: (any AIGateway)?
        #if DEBUG && targetEnvironment(simulator)
        simulatedGateway = VisualAuditFixture.strengthGateway(scenario: Self.visualAuditScenario ?? "", grant: grant)
        #else
        simulatedGateway = nil
        #endif
        if let simulatedGateway {
            base = simulatedGateway; configurationNotice = nil
        } else if (Self.visualAuditScenario == nil || Self.visualAuditScenario == "abilities-ai"),
           let provider, let prompts = try? PromptTemplate.bundled() {
            let bailian = try? BailianLocalConfiguration.bundled()
            let stagingDirectory = root.appendingPathComponent("BailianRequests", isDirectory: true)
            if provider == .jev {
                let jev = try? JevLocalConfiguration.bundled()
                base = JevDecisionGateway.makeWithBailian(enabled: false, grant: grant, prompts: prompts,
                    jev: jev, bailian: bailian, bailianStagingDirectory: Self.visualAuditScenario == nil ? stagingDirectory : nil)
                configurationNotice = jev == nil || bailian == nil ? "部分 AI 服务尚未配置，可先手动填写。" : nil
            } else if let bailian {
                if Self.visualAuditScenario == nil {
                    base = BailianAIGateway.makeBackground(enabled: false, grant: grant, prompts: prompts,
                        configuration: bailian, stagingDirectory: stagingDirectory)
                } else {
                    base = BailianAIGateway.make(enabled: false, grant: grant, prompts: prompts, configuration: bailian)
                }
                configurationNotice = nil
            } else {
                base = UnconfiguredAIGateway()
                configurationNotice = "AI 服务尚未配置，可先手动填写。"
            }
        } else {
            base = UnconfiguredAIGateway()
            configurationNotice = "AI 服务尚未配置，可先手动填写。"
        }
        let gateway = CaptureGatewayEvents(base)
        abilityGateway = gateway
        // P-05 未决：本次试用显式占位为丢弃在途，设置页可对比两种选项；不是产品默认。
        let trialRevocation: AIRecommendationRevocationHandling = .discardInFlight
        let advice = AdviceCoordinator(gateway: gateway, grant: grant, recommendationRevocation: trialRevocation,
            abilities: local.abilities, profile: local.personalProfile)
        let events = CaptureTransportEvents(transport)
        coordinator = CaptureCoordinator(repository: repository, files: try LocalDraftFiles(root: root.appendingPathComponent("Drafts")),
            gateway: gateway, transport: events, advice: advice, planDelivery: planDelivery, thumbnails: thumbnails)
        parseController = CaptureParseController(coordinator: coordinator, ocr: CaptureTextRecognition(),
            backgroundExecution: UIKitBackgroundExecution())
        gateway.didRevokeParsing = { [weak parseController, weak coordinator] in
            if parseController?.isParsing == true { parseController?.cancel() }
            if coordinator?.isAssociatingMovements == true { coordinator?.cancel() }
        }
        gateway.didDeliver = { [weak coordinator] in coordinator?.refreshConfirmedEffects() }
        events.didDeliver = { [weak coordinator] in coordinator?.refreshConfirmedEffects() }
        let association = self.association
        let restoreConnection: () throws -> Void = { [weak coordinator] in
            guard let coordinator, let plan = coordinator.pendingPlan,
                  coordinator.advice.pendingPlan?.id != plan.id || coordinator.advice.pendingPlan?.version != plan.version else { return }
            if let current = association.current, current.plan.id == plan.id, current.plan.version == plan.version,
               current.plan.content == plan.content, current.plan.enteredOn == plan.enteredOn {
                if planDelivery.session(for: plan) == nil { try confirmationOrder.resumePreparation(session: current.session, version: plan.version) }
                try coordinator.restorePendingConnection(sessionID: current.session)
            } else { try coordinator.restorePendingConnection() }
        }
        settings = try SettingsCoordinator(repository: repository,
            receiptStore: AIConsentReceiptFileStore(url: root.appendingPathComponent("ai-consent-receipt.json")),
            service: service, companionService: provider == .jev ? bailianService.service : nil, advice: advice, recommendationRevocation: trialRevocation,
            didChangeAdvice: { [weak coordinator] in coordinator?.refreshConfirmedEffects() },
            didImport: restoreConnection)
        settings.bindReadiness(readiness)
        let cloudIdentifier = Bundle.main.object(forInfoDictionaryKey: "SlashWODCloudKitContainer") as? String
        cloudSync = CloudSyncCoordinator(repository: repository,
            transport: CloudKitSyncTransport(containerIdentifier: cloudIdentifier),
            checkpointURL: root.appendingPathComponent("cloud-sync-checkpoint.json"),
            enabled: Self.visualAuditScenario == nil && UserDefaults.standard.bool(forKey: CloudAndWidgetUpdates.enabledKey),
            onMerge: { [weak coordinator, weak repository, weak readiness, weak settings] in
                guard let repository, let coordinator else { return }
                let merged = repository.snapshot().contents
                coordinator.advice.abilitiesConfirmed(merged.abilities)
                coordinator.refreshConfirmedEffects()
                readiness?.recalculate(records: merged.trainings, at: .now, calendar: .current)
                settings?.refreshRecoveryWording()
                do { try restoreConnection() }
                catch { coordinator.reportPreparationIssue("iCloud 已恢复待练课表，请重试连接手表。") }
            })
        soloWorkout.onStarted = { [weak coordinator] snapshot in try coordinator?.trainingDidStart(snapshot) }
        soloWorkout.onMinuteCue = { [minuteCue] in minuteCue.play() }
        soloWorkout.onActivityChange = { [weak self] snapshot in
            if let snapshot { self?.workoutActivity.update(snapshot) }
            else { self?.liveWorkout.publishActivity() }
        }
        liveWorkout.onActivityChange = { [weak self] snapshot in
            guard let self, !self.soloWorkout.isActive else { return }
            self.workoutActivity.update(snapshot)
        }
        #if DEBUG && targetEnvironment(simulator)
        if let scenario = Self.visualAuditScenario {
            if scenario.hasPrefix("strength-ai-") { try settings.setConsent(.abilityParsing, to: true) }
            if scenario == "capture" || scenario == "parsing" { try VisualAuditFixture.prepareImages(coordinator) }
            if scenario == "live" || scenario == "live-paused" { try VisualAuditFixture.prepareLive(liveWorkout, scenario: scenario, root: root) }
            return
        }
        #endif
        cloudUpdates = CloudAndWidgetUpdates(repository: repository, readiness: readiness, cloud: cloudSync)
        try restoreConnection()
        // 历史完整记录与当前待练课表独立；不得拿旧训练覆盖当前控制会话身份。
        var recordReceivers: [SessionID: SyncReceiver] = [:]
        transport.receiveHealthUpdate = { [repository] update in try update.receive(repository: repository) }
        transport.receiveRecord = { [weak self, repository] packet in
            guard case .record(let record) = packet.message.payload else { throw SyncError.wrongChannel }
            let receiver: SyncReceiver
            if let existing = recordReceivers[record.id] { receiver = existing }
            else {
                receiver = try SyncReceiver(channel: .preparation, sessionID: record.id,
                    planVersion: record.startSnapshot.planVersion,
                    store: WorkoutFileStore(url: root.appendingPathComponent("record-inbox-\(record.id.rawValue).json")))
                recordReceivers[record.id] = receiver
            }
            let reply = try receiver.receiveRecord(packet, repository: repository)
            // 断连期间已经结束：完整记录同样证明实际开练，补上准备槽生命周期。
            if let reply, case .receipt(_, .applied) = reply.message.payload,
               self?.association.current?.session == record.id {
                try self?.receiveTrainingStart(record.startSnapshot, session: record.id)
            }
            return reply
        }
        // 已确认的发送身份独立持久化，重开 App 不用新随机身份替换活动训练。
        workoutMirror.onBinding = { [liveWorkout] binding, sender in liveWorkout.attach(binding, coordinator: sender) }
        if let current = association.current { try configureMirror(current, root: root) }
        var continuationReceivers: [SessionID: SyncReceiver] = [:]
        transport.receiveContinuation = { [weak self] packet in
            guard let self, packet.channel == .preparation, packet.sequence > 0,
                  case .continuation(let notice) = packet.message.payload,
                  packet.message.sessionID == notice.session, packet.message.planVersion == notice.plan.version else { throw SyncError.identityMismatch }
            let receiver: SyncReceiver
            if let existing = continuationReceivers[notice.session] { receiver = existing }
            else {
                receiver = try SyncReceiver(channel: .preparation, sessionID: notice.session,
                    planVersion: notice.plan.version,
                    store: WorkoutFileStore(url: root.appendingPathComponent("continuation-inbox-\(notice.session.rawValue).json")))
                continuationReceivers[notice.session] = receiver
            }
            try notice.validate()
            if association.current?.session == notice.previous.id {
                try self.receiveTrainingStart(notice.previous.startSnapshot, session: notice.previous.id)
            }
            return try receiver.receiveContinuation(packet, association: association, preservePrevious: { record in
                let previousPacket = SyncPacket(channel: .preparation, sequence: packet.sequence,
                    message: try DeviceMessage(id: packet.message.id, sessionID: record.id,
                        planVersion: record.startSnapshot.planVersion, payload: .record(record)))
                guard let receipt = try self.transport.receiveRecord?(previousPacket),
                      case .receipt(_, .applied) = receipt.message.payload else { throw PersistenceError.storageUnavailable }
            }, configure: { context in
                if self.mirrorContext != context { try self.configureMirror(context, root: root) }
            })
        }
        transport.preparePlanTransfer = { [weak self, repository] packet in
            guard let self, case .plan(let plan) = packet.message.payload else { throw SyncError.identityMismatch }
            let contents = repository.snapshot().contents
            let maximum = LiveHeartRateZone.reference(profile: contents.personalProfile,
                records: contents.trainings, at: Date(), calendar: .current)
            let transfer = try confirmationOrder.transfer(packet, currentPlan: contents.preparation.pendingPlan,
                maximumHeartRate: maximum)
            let context = PhoneMirrorContext(plan: plan, session: packet.message.sessionID)
            if !self.liveWorkout.isActive && (self.mirrorContext?.session != context.session || self.mirrorContext?.plan.version != plan.version) {
                try association.establish(context)
                try self.configureMirror(context, root: root)
            }
            return transfer
        }
        events.didDeliver = { [weak self] in
            self?.coordinator.refreshConfirmedEffects()
            self?.configureAcknowledgedPreparation(root: root)
        }
        transport.receivePlanReceipt = { [weak self] packet in
            self?.coordinator.receivePlanReceipt(packet)
            self?.configureAcknowledgedPreparation(root: root)
        }
        transport.activate()
    }
    func startWorkoutOnWatch(_ plan: ConfirmedPlan) async -> Bool {
        guard !soloWorkout.isActive, !soloWorkout.busy, !liveWorkout.isActive,
              let sender = coordinator.sync, sender.plan.id == plan.id, sender.plan.version == plan.version,
              mirrorContext?.session == sender.sessionID else { return false }
        return await transport.startWorkoutOnWatch(session: sender.sessionID, plan: plan)
    }

    var maximumHeartRate: HeartRateValue? {
        let contents = repository.snapshot().contents
        return LiveHeartRateZone.reference(profile: contents.personalProfile, records: contents.trainings, at: .now, calendar: .current)
    }

    func workoutSceneDidChange(active: Bool) {
        soloWorkout.sceneDidChange(active: active)
        cloudUpdates?.sceneDidChange(active: active)
        if active && !soloWorkout.isActive { liveWorkout.publishActivity() }
    }

    func setCloudSyncEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: CloudAndWidgetUpdates.enabledKey)
        cloudSync.setEnabled(enabled)
    }

    private func configureAcknowledgedPreparation(root: URL) {
        guard let plan = coordinator.pendingPlan, let sender = coordinator.sync,
              sender.plan.id == plan.id, sender.plan.version == plan.version,
              plan.watchSync == .acknowledged(version: plan.version) else { return }
        let context = PhoneMirrorContext(plan: plan, session: sender.sessionID)
        guard mirrorContext?.session != context.session || mirrorContext?.plan.version != plan.version else { return }
        do { try association.establish(context); try configureMirror(context, root: root) }
        catch { coordinator.reportPreparationIssue("课表已同步，手机训练连接准备失败，请重试同步。") }
    }
    private func receiveTrainingStart(_ snapshot: TrainingStartSnapshot, session: SessionID) throws {
        try association.trainingDidStart(snapshot, session: session) { [coordinator] snapshot in
            try coordinator.trainingDidStart(snapshot)
        }
    }
    private func configureMirror(_ context: PhoneMirrorContext, root: URL) throws {
        let sender = try SyncCoordinator(plan: context.plan, sessionID: context.session, preparation: transport)
        let receiver = try SyncReceiver(channel: .mirror(instance: UUID()), sessionID: context.session,
            planVersion: context.plan.version,
            store: WorkoutFileStore(url: root.appendingPathComponent("phone-mirror-inbox-\(context.session.rawValue).json")))
        sender.onRemoteState = { [weak self] state in
            guard let snapshot = state.snapshot, let session = state.id else { throw SyncError.identityMismatch }
            try self?.receiveTrainingStart(snapshot, session: session)
        }
        mirrorContext = context
        workoutMirror.configure(coordinator: sender, receiver: receiver)
    }
}

/// 原协议的组合根装饰器；先让原协调器核实结果，再保存其事实，不抢先解释网络回执。
@MainActor private final class CaptureTransportEvents: DeviceSyncTransport {
    let base: any DeviceSyncTransport
    var didDeliver: (() -> Void)?
    init(_ base: any DeviceSyncTransport) { self.base = base }
    var channel: SyncChannel { base.channel }
    var isReachable: Bool { base.isReachable }
    var supportsBackgroundPlans: Bool { base.supportsBackgroundPlans }
    func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        base.send(packet) { [weak self] result in completion(result); self?.didDeliver?() }
    }
}
@MainActor private final class CaptureGatewayEvents: AIGateway {
    let base: any AIGateway
    var didDeliver: (() -> Void)?
    var didRevokeParsing: (() -> Void)?
    init(_ base: any AIGateway) { self.base = base }
    var isEnabled: Bool { base.isEnabled }
    var canParseImages: Bool { base.canParseImages }
    func setEnabled(_ enabled: Bool) {
        if !enabled { didRevokeParsing?() }
        base.setEnabled(enabled)
    }
    func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling) {
        let couldUpload = base.canParseImages
        base.updateConsent(grant, recommendationRevocation: recommendationRevocation)
        if !grant.consent.courseParsing || (couldUpload && !base.canParseImages) { didRevokeParsing?() }
    }
    func cancel(_ id: AIRequestID) { base.cancel(id) }
    func parse(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parse(sources: sources, targetDay: nil, receive: receive)
    }
    func parse(sources: [WorkoutSource], targetDay: CalendarDay?,
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        BackgroundURLSessionEvents.withResponseDelivery {
            base.parse(sources: sources, targetDay: targetDay) { [weak self] value in receive(value); self?.didDeliver?() }
        }
    }
    func parseMultimodal(images: [Data], fallbackSources: [WorkoutSource],
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parseMultimodal(images: images, fallbackSources: fallbackSources, targetDay: nil, receive: receive)
    }
    func parseMultimodal(images: [Data], fallbackSources: [WorkoutSource], targetDay: CalendarDay?,
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        BackgroundURLSessionEvents.withResponseDelivery {
            base.parseMultimodal(images: images, fallbackSources: fallbackSources, targetDay: targetDay) { [weak self] value in
                receive(value)
                self?.didDeliver?()
            }
        }
    }
    func parseAbilities(sources: [AbilityTextSource], receive: @escaping @MainActor (Result<AbilityParseResult, AIGatewayFailure>) -> Void) -> AIRequestID {
        BackgroundURLSessionEvents.withResponseDelivery {
            base.parseAbilities(sources: sources) { [weak self] value in receive(value); self?.didDeliver?() }
        }
    }
    func parseStrengthLog(_ input: StrengthLogParseInput, receive: @escaping @MainActor (Result<[ParsedStrengthLogRow], AIGatewayFailure>) -> Void) -> AIRequestID {
        BackgroundURLSessionEvents.withResponseDelivery { base.parseStrengthLog(input, receive: receive) }
    }
    func recommend(_ input: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID {
        BackgroundURLSessionEvents.withResponseDelivery {
            base.recommend(input) { [weak self] value in receive(value); self?.didDeliver?() }
        }
    }
}

@MainActor private final class UIKitBackgroundExecution: BackgroundExecutionProvider {
    func beginTask(named name: String, onExpire: @escaping @MainActor () -> Void) -> any BackgroundExecutionTask {
        UIKitBackgroundTask(id: UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: onExpire))
    }
}

@MainActor private final class UIKitBackgroundTask: BackgroundExecutionTask {
    private var id: UIBackgroundTaskIdentifier
    init(id: UIBackgroundTaskIdentifier) { self.id = id }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// 未配置服务时立即给出真实失败，不用永远挂起的测试网关冒充服务。
@MainActor private final class UnconfiguredAIGateway: AIGateway {
    private let fake = FakeAIGateway(enabled: false, grant: AIConsentGrant(service: .bailian, consent: SettingsCoordinator.noConsent))
    var isEnabled: Bool { fake.gateway.isEnabled }
    func setEnabled(_ enabled: Bool) { fake.gateway.setEnabled(enabled) }
    func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling) {
        fake.gateway.updateConsent(grant, recommendationRevocation: recommendationRevocation)
    }
    func cancel(_ id: AIRequestID) { fake.gateway.cancel(id) }
    func parse(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        // 利用协议生成请求身份，立即取消；不提交到假后端。
        let id = fake.gateway.parse(sources: sources) { _ in }
        fake.gateway.cancel(id)
        receive(.failure(.missingConfiguration)); return id
    }
    func parseAbilities(sources: [AbilityTextSource], receive: @escaping @MainActor (Result<AbilityParseResult, AIGatewayFailure>) -> Void) -> AIRequestID {
        let id = fake.gateway.parseAbilities(sources: sources) { _ in }
        fake.gateway.cancel(id)
        receive(.failure(.missingConfiguration)); return id
    }
    func parseStrengthLog(_ input: StrengthLogParseInput, receive: @escaping @MainActor (Result<[ParsedStrengthLogRow], AIGatewayFailure>) -> Void) -> AIRequestID {
        let id = fake.gateway.parseStrengthLog(input) { _ in }
        fake.gateway.cancel(id)
        receive(.failure(.missingConfiguration)); return id
    }
    func recommend(_ input: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID {
        let id = fake.gateway.recommend(input) { _ in }
        fake.gateway.cancel(id)
        receive(.failure(.missingConfiguration)); return id
    }
}
