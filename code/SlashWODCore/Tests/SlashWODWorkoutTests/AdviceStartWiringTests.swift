import Foundation
import Testing
@testable import SlashWODCore
import SlashWODConnectivity
import SlashWODUI
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport

/// 故意无视 cancel 仍交付，确保冻结由 T12 保证，而不是替身吞掉晚到结果。
@MainActor private final class LateAdviceGateway: AIGateway {
    var isEnabled = true
    var callbacks: [(Result<ValidatedAdvice, AIGatewayFailure>) -> Void] = []
    var inputs: [AIAdviceInput] = []
    var cancelled: [AIRequestID] = []
    var didDeliver: (() -> Void)?
    func setEnabled(_ value: Bool) { isEnabled = value }
    func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling) {}
    func parseAbilities(sources: [AbilityTextSource], receive: @escaping @MainActor (Result<AbilityParseResult, AIGatewayFailure>) -> Void) -> AIRequestID {
        receive(.failure(.missingConfiguration)); return AIRequestID()
    }
    func parseStrengthLog(_ input: StrengthLogParseInput, receive: @escaping @MainActor (Result<[ParsedStrengthLogRow], AIGatewayFailure>) -> Void) -> AIRequestID {
        receive(.failure(.missingConfiguration)); return AIRequestID()
    }
    func cancel(_ id: AIRequestID) { cancelled.append(id) }
    func parse(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID { AIRequestID() }
    func recommend(_ input: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID {
        inputs.append(input); callbacks.append(receive); return AIRequestID()
    }
    func complete(_ index: Int, text: String = "虚构建议") throws {
        let input = inputs[index]
        let recommendations = RecommendationSet(items: [PersonalRecommendation(part: .strengthAndSkill, text: text,
            basis: try RecommendationBasis(usedMaterials: [.course(version: input.version, part: .strengthAndSkill,
                section: input.content.strengthAndSkill), .ability(input.abilities.records[0])]))],
            insufficient: [], freshness: .current, generation: .completed)
        callbacks[index](.success(ValidatedAdvice(recommendations: recommendations, unavailableBodyFields: [], originalContent: input.content)))
        didDeliver?()
    }
}

@MainActor private final class PlanEvents: DeviceSyncTransport {
    let base: DeterministicSyncTransport
    var prepare: ((SyncPacket) throws -> Void)?
    var didDeliver: (() -> Void)?
    init(_ base: DeterministicSyncTransport) { self.base = base }
    var channel: SyncChannel { base.channel }
    var isReachable: Bool { base.isReachable }
    func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        do { try prepare?(packet) }
        catch { completion(.notSent(.unknown)); return }
        base.send(packet) { [weak self] result in completion(result); self?.didDeliver?() }
    }
}

@MainActor private final class AdviceStartRig {
    let storage = FaultInjectingDocumentStore(disk: .init())
    let repository: LocalTrainingRepository
    let watchRepository: LocalTrainingRepository
    let gateway = LateAdviceGateway()
    let transport = DeterministicSyncTransport(channel: .preparation)
    let flow: CaptureCoordinator
    let events: PlanEvents
    var transfers: [MessageID: ConfirmedPlanTransfer] = [:]
    let advice: AdviceCoordinator
    let associationStore = FaultInjectingDocumentStore(disk: .init())
    let association: PhoneSessionAssociation
    let order: PhonePlanConfirmationOrder
    let watch: WatchPlanPreparation
    let watchDisk = FaultInjectingDocumentStore(disk: .init())
    let journalStore: WorkoutJournalStore
    let device = FakeWorkoutDevice()
    var controller: WorkoutController?
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let movement: CatalogMovement
    var plan: ConfirmedPlan { flow.pendingPlan! }
    init() throws {
        movement = try #require(MovementCatalog().search("前蹲").first)
        repository = try LocalTrainingRepository(store: storage, initialData: WFixture.initial)
        watchRepository = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: .init()), initialData: WFixture.initial)
        association = try PhoneSessionAssociation(store: associationStore)
        order = try PhonePlanConfirmationOrder(store: FaultInjectingDocumentStore(disk: .init()))
        var inboxes: [UInt64: FaultInjectingDocumentStore] = [:]
        watch = try WatchPlanPreparation(store: FaultInjectingDocumentStore(disk: .init()), inboxStore: { transfer in
            if let inbox = inboxes[transfer.revision] { return inbox }
            let inbox = FaultInjectingDocumentStore(disk: .init()); inboxes[transfer.revision] = inbox
            return inbox
        })
        journalStore = try WorkoutJournalStore(store: watchDisk)
        let grant = AIConsentGrant(service: .bailian, consent: AIConsent(courseParsing: true,
            abilityRecommendations: true, bodyInformation: false, providerModelTraining: false))
        let record = try AbilityRecord(id: AbilityRecordID(UUID()), movement: movement.definition,
            performance: .strength(.repetitions(weight: Weight(value: 80, unit: .kg), count: RepetitionCount(5))),
            performedOn: nil, enteredOn: WFixture.plan().enteredOn)
        let abilities = try AbilityProfile(records: [record], selections: [AbilitySelection(key: record.key, current: .selected(record.id))], deletedRecordIDs: [])
        advice = AdviceCoordinator(gateway: gateway, grant: grant, recommendationRevocation: .discardInFlight,
            abilities: abilities, profile: WFixture.initial.personalProfile)
        events = PlanEvents(transport)
        flow = CaptureCoordinator(repository: repository, files: try LocalDraftFiles(root: root),
            gateway: gateway, transport: events, advice: advice)
        gateway.didDeliver = { [weak flow] in flow?.refreshConfirmedEffects() }
        events.didDeliver = { [weak flow] in flow?.refreshConfirmedEffects() }
        events.prepare = { [unowned self] packet in
            self.transfers[packet.message.id] = try self.order.transfer(packet, currentPlan: self.flow.pendingPlan)
        }
        transport.receiver = { [unowned self] packet in
            let transfer = try #require(self.transfers[packet.message.id])
            if let controller = self.controller, !controller.canUpdatePreparedPlan { throw WorkoutDeviceError.busy }
            let reply = try await self.watch.receive(transfer)
            let plan = try #require(self.watch.acceptedPlan)
            if let controller = self.controller { try controller.updatePreparedPlan(plan) }
            else { self.controller = try WorkoutController(plan: plan, device: self.device, store: self.journalStore, repository: self.watchRepository) }
            return reply
        }
    }
    func confirm() throws {
        try flow.begin(on: WFixture.plan().enteredOn)
        try flow.edit(.strengthAndSkill, text: "前蹲 60 kg")
        try flow.edit(.wod, text: "跳绳")
        try flow.linkMovement(movement.id, part: .strengthAndSkill, original: "前蹲 60 kg")
        _ = try flow.confirm()
        try association.establish(.init(plan: plan, session: flow.sync!.sessionID))
        #expect(gateway.inputs.count == 1)
    }
    func deliver(at index: Int = 0) async throws { try await transport.deliver(at: index); flow.refreshConfirmedEffects() }
    func refreshAbility() throws {
        let old = gateway.inputs[0].abilities.records[0]
        let record = try AbilityRecord(id: old.id, movement: old.movement,
            performance: .strength(.repetitions(weight: Weight(value: 90, unit: .kg), count: RepetitionCount(5))),
            performedOn: nil, enteredOn: old.enteredOn)
        advice.abilitiesConfirmed(try AbilityProfile(records: [record], selections: [.init(key: record.key, current: .selected(record.id))], deletedRecordIDs: []))
        flow.refreshConfirmedEffects()
    }
    func freeze(_ snapshot: TrainingStartSnapshot, session: SessionID) throws {
        try association.trainingDidStart(snapshot, session: session) { try flow.trainingDidStart($0) }
    }
    func phoneMirror(session: SessionID, plan: ConfirmedPlan) throws -> (WorkoutMirrorBinding, FakeWorkoutMirrorChannel, UUID) {
        let wire = FakeWorkoutMirrorChannel(), nonce = UUID()
        let sender = try SyncCoordinator(plan: plan, sessionID: session, preparation: transport)
        sender.onRemoteState = { [unowned self] state in try self.freeze(#require(state.snapshot), session: #require(state.id)) }
        let receiver = try SyncReceiver(channel: .mirror(instance: nonce), sessionID: session, planVersion: plan.version,
            store: FaultInjectingDocumentStore(disk: .init()))
        let binding = WorkoutMirrorBinding(wire: wire, coordinator: sender, receiver: receiver)
        binding.beginPhoneHandshake(instance: nonce)
        return (binding, wire, nonce)
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

@MainActor struct AdviceStartWiringTests {
    @Test("建议晚生成／刷新经配对 T06 到 Watch；待回执仍可开练，起始选择保留")
    func recommendationsReachWatchWithoutRevokingCourseReadiness() async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm(); try await r.deliver()
        let version = r.plan.version
        let controller = try #require(r.controller)
        try await controller.selectStart(.wod, at: WFixture.at(0))
        try r.gateway.complete(0)
        #expect(r.plan.watchSync == .acknowledged(version: version))
        #expect(r.flow.recommendationsSync != .acknowledged(version: version))
        #expect(WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: r.watch.confirmsCourse(controller.state.plan)).canStart)
        #expect(controller.state.plan?.watchSync == .acknowledged(version: version))
        try await r.deliver()
        #expect(r.watch.acceptedPlan?.recommendations.items.first?.text == "虚构建议")
        #expect(controller.state.selectedStart == .wod)
        #expect(r.flow.recommendationsSync == .acknowledged(version: version))
        try r.refreshAbility()
        #expect(r.plan.watchSync == .acknowledged(version: version))
        try r.gateway.complete(1, text: "新版建议")
        try await r.deliver(at: 1) // 完成更新先到，generating 旧包后到。
        try await r.deliver()
        #expect(r.watch.acceptedPlan?.recommendations.items.first?.text == "新版建议")
        #expect(controller.state.plan == r.watch.acceptedPlan)
        #expect(r.flow.recommendationsSync == .acknowledged(version: version))
        let reopened = try WorkoutController(plan: #require(r.watch.acceptedPlan), device: r.device,
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: r.watchDisk.disk)))
        #expect(reopened.state.selectedStart == .wod)
        try await reopened.start(id: r.flow.sync!.sessionID, at: WFixture.at(1))
        #expect(reopened.state.snapshot?.recommendations.items.first?.text == "新版建议")
    }

    @Test("建议同步失败／丢回执／错版本回执不冒报；已同步课表保持可开练")
    func recommendationDeliveryFailuresDoNotRevokeCourseReceipt() async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm(); try await r.deliver()
        r.transport.faults = [.replyLost]
        try r.gateway.complete(0)
        let sent = try #require(r.transport.submitted.last)
        let wrong = SyncPacket(channel: sent.channel, sequence: sent.sequence,
            message: try DeviceMessage(id: MessageID(UUID()), sessionID: sent.message.sessionID,
                planVersion: PlanVersionID(UUID()), payload: .receipt(replyTo: sent.message.id, result: .applied)))
        r.transport.injectReply(wrong)
        #expect(r.flow.sync?.recommendationsSync == .awaitingAcknowledgement(sent.message.id))
        try await r.deliver()
        #expect(r.flow.recommendationsSync == .awaitingAcknowledgement(sent.message.id))
        r.transport.disconnect(); try r.flow.retrySync()
        #expect(r.plan.watchSync == .acknowledged(version: r.plan.version))
        #expect(r.flow.recommendationsSync != .acknowledged(version: r.plan.version))
        r.transport.reconnect(); try r.flow.retrySync(); try await r.deliver()
        #expect(r.flow.recommendationsSync == .acknowledged(version: r.plan.version))
        #expect(r.watch.matches(r.controller?.state.plan))
    }

    @Test("未同步版本不会因建议生成而获得已同步；旧版本回执不能确认新内容")
    func adviceCannotAcknowledgeUnsyncedContent() async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm()
        try r.gateway.complete(0)
        #expect(r.plan.watchSync != .acknowledged(version: r.plan.version))
        try await r.deliver(at: 1)
        #expect(r.plan.watchSync == .acknowledged(version: r.plan.version))
        let version = r.plan.version
        try r.flow.begin(on: r.plan.enteredOn, editing: true)
        try r.flow.edit(.wod, text: "新的课表内容")
        _ = try r.flow.confirm()
        #expect(r.plan.version != version)
        try await r.deliver() // 老版最初的无建议包／回执
        #expect(r.plan.watchSync != .acknowledged(version: r.plan.version))
    }

    @Test("Watch 实际开练经 T06 镜像清待练、失效请求；晚到结果和重复快照不写回", arguments: [false, true])
    func actualWatchStartFreezesPhoneAndDiscardsLateAdvice(saveFails: Bool) async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm(); try await r.deliver()
        let plan = r.plan, session = r.flow.sync!.sessionID
        let controller = try #require(r.controller)
        let (binding, wire, nonce) = try r.phoneMirror(session: session, plan: plan)
        let ready = try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: nonce, revision: 1, journal: controller.journal, lastHeartRate: nil))
        wire.deliver(ready)
        #expect(r.flow.pendingPlan != nil && r.gateway.cancelled.isEmpty)
        try await controller.start(id: session, at: WFixture.at(1))
        let started = controller.journal
        let packet = try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: nonce, revision: 2, journal: started, lastHeartRate: nil))
        if saveFails { r.storage.writes = [.fail] }
        wire.deliver(packet)
        #expect(r.advice.pendingPlan == nil && r.gateway.cancelled.count == 1)
        if saveFails {
            #expect(r.flow.pendingPlan != nil && r.flow.failure != nil)
            wire.deliver(packet) // 上次失败不能吃掉该 revision；同快照可重试保存。
        }
        #expect(r.flow.pendingPlan == nil && r.flow.sync == nil)
        try r.gateway.complete(0, text: "不该写入的晚到建议")
        #expect(r.flow.pendingPlan == nil && r.advice.pendingPlan == nil)
        #expect(controller.journal == started)
        wire.deliver(packet)
        r.advice.setEnabled(false); r.advice.setEnabled(true)
        #expect(r.gateway.inputs.count == 1)
        let reopened = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: r.storage.disk), initialData: WFixture.initial)
        #expect(reopened.snapshot().contents.preparation.pendingPlan == nil)
        #expect(reopened.snapshot().contents.retiredPlans.filter { $0.id == plan.id && $0.reason == .used }.count == 1)
        #expect(binding.lastIssue != nil) // ready 快照被拒，但未冻结待练。
    }

    @Test("更新待回执时仍能开始旧课表；开练后入站建议不得改冻结日志")
    func startWinsOverPendingRecommendationDelivery() async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm(); try await r.deliver()
        let session = r.flow.sync!.sessionID
        try r.gateway.complete(0)
        let controller = try #require(r.controller)
        try await controller.start(id: session, at: WFixture.at(0))
        #expect(controller.state.phase == .active)
        let frozen = controller.journal
        await #expect(throws: WorkoutDeviceError.busy) { try await r.deliver() }
        #expect(controller.journal == frozen && frozen.plan.recommendations.items.isEmpty)
        #expect(r.plan.watchSync == .acknowledged(version: r.plan.version))
        #expect(r.flow.recommendationsSync != .acknowledged(version: r.plan.version))
        try r.freeze(#require(controller.state.snapshot), session: session)
        #expect(r.association.current?.plan.recommendations == frozen.plan.recommendations)
    }
    @Test("离线开练直到完整记录／续练通知才获知，仍清待练并冻结；建议不破坏续练身份", arguments: [false, true])
    func offlineCompletionAndContinuationAlsoFreezePending(continuation: Bool) async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm(); try await r.deliver()
        try r.gateway.complete(0); try await r.deliver()
        try r.refreshAbility() // 刷新在途，但 Watch 沿用刚才已收到的建议。
        let session = r.flow.sync!.sessionID, controller = try #require(r.controller)
        try await controller.start(id: session, at: WFixture.at(0))
        r.device.proof = WorkoutEvidence(identity: WorkoutIdentity(id: session, version: r.plan.version, startedAt: WFixture.at(0)), timing: controller.state.timing, through: WFixture.at(5))
        try controller.checkpoint(at: WFixture.at(5))
        r.device.proof = nil; r.device.emit(.failed(.anotherWorkoutStarted))
        try controller.preserveCompletion()
        let record = try #require(try controller.completedRecord())
        let recordReceiver = try SyncReceiver(channel: .preparation, sessionID: session,
            planVersion: record.startSnapshot.planVersion, store: FaultInjectingDocumentStore(disk: .init()))
        func receiveRecord(_ record: TrainingRecord) throws {
            let packet = SyncPacket(channel: .preparation, sequence: 1, message: try DeviceMessage(id: MessageID(UUID()),
                sessionID: session, planVersion: record.startSnapshot.planVersion, payload: .record(record)))
            _ = try recordReceiver.receiveRecord(packet, repository: r.repository)
            try r.freeze(record.startSnapshot, session: session)
        }
        if continuation {
            let notice = try InterruptedContinuation(previous: record, session: SessionID(UUID()), plan: controller.journal.plan)
            let packet = SyncPacket(channel: .preparation, sequence: 1, message: try DeviceMessage(id: MessageID(UUID()),
                sessionID: notice.session, planVersion: notice.plan.version, payload: .continuation(notice)))
            let receiver = try SyncReceiver(channel: .preparation, sessionID: notice.session,
                planVersion: notice.plan.version, store: FaultInjectingDocumentStore(disk: .init()))
            try r.freeze(notice.previous.startSnapshot, session: session)
            _ = try receiver.receiveContinuation(packet, association: r.association, preservePrevious: receiveRecord, configure: { _ in })
            #expect(r.association.current?.session == notice.session)
            #expect(r.association.current?.plan.recommendations == record.startSnapshot.recommendations)
        } else { try receiveRecord(record) }
        #expect(r.flow.pendingPlan == nil && r.advice.pendingPlan == nil)
        #expect(r.gateway.cancelled.count == 1)
        try r.gateway.complete(1, text: "离线晚到的新建议")
        #expect(r.repository.snapshot().contents.preparation.pendingPlan == nil)
        #expect(try r.repository.durableRecord(id: session)?.startSnapshot == record.startSnapshot)
        let reopened = try PhoneSessionAssociation(store: FaultInjectingDocumentStore(disk: r.associationStore.disk))
        #expect(reopened.current?.plan.recommendations == record.startSnapshot.recommendations)
    }

    @Test("错误开练身份不能清槽；旧训练通知不会清除下一份待练内容")
    func wrongOrPreviousTrainingCannotClearNewPending() async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm(); try await r.deliver()
        let old = r.plan, session = r.flow.sync!.sessionID
        try await r.controller!.start(id: session, at: WFixture.at(0))
        let snapshot = try #require(r.controller?.state.snapshot)
        #expect(throws: SyncError.identityMismatch) { try r.freeze(snapshot, session: SessionID(UUID())) }
        #expect(r.flow.pendingPlan != nil && r.gateway.cancelled.isEmpty)
        try r.flow.begin(on: old.enteredOn)
        try r.flow.edit(.wod, text: "下一份训练")
        _ = try r.flow.confirm()
        let next = r.plan
        try r.freeze(snapshot, session: session)
        #expect(r.flow.pendingPlan == next && r.advice.pendingPlan?.id == next.id)
        #expect(!r.repository.snapshot().contents.retiredPlans.contains { $0.id == next.id && $0.reason == .used })
    }

    @Test("组合根接入实际建议回调、T06 对齐、完整记录和续练；Watch 调用未开练附件更新")
    func productionEntrypointsAreWired() throws {
        let code = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let phone = try String(contentsOf: code.appendingPathComponent("SlashWOD/Capture/CaptureServices.swift"), encoding: .utf8)
        let watch = try String(contentsOf: code.appendingPathComponent("SlashWODWatch/WatchWorkoutRuntime.swift"), encoding: .utf8)
        for hook in ["gateway.didDeliver =", "events.didDeliver =", "sender.onRemoteState =", "try coordinator.trainingDidStart(snapshot)",
                     "receiveTrainingStart(record.startSnapshot", "receiveTrainingStart(notice.previous.startSnapshot",
                     "confirmationOrder.resumePreparation(session:", "restorePendingConnection(sessionID: current.session)"] {
            #expect(phone.contains(hook))
        }
        #expect(watch.contains("try controller.updatePreparedPlan(plan)"))
        #expect(watch.contains("guard self.canReceiveBackgroundPlan else"))
        #expect(watch.contains("controller?.canUpdatePreparedPlan == true"))
        #expect(watch.contains("controller?.isPerformingOperation != true"))
    }

    @Test("建议到达后 Watch 日志安装失败，保留原课表可开练；主动重试后安装最新建议")
    func failedAdviceInstallationKeepsPreparedCourseUsable() async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm(); try await r.deliver()
        let old = try #require(r.controller?.state.plan)
        try r.gateway.complete(0)
        r.watchDisk.writes = [.fail]
        await #expect(throws: PersistenceError.storageUnavailable) { try await r.deliver() }
        #expect(r.controller?.state.plan == old)
        #expect(r.watch.acceptedPlan?.recommendations.items.count == 1)
        #expect(WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: r.watch.confirmsCourse(old)).canStart)
        #expect(r.plan.watchSync == .acknowledged(version: r.plan.version))
        #expect(r.flow.recommendationsSync != .acknowledged(version: r.plan.version))
        try r.flow.retrySync(); try await r.deliver()
        #expect(r.watch.matches(r.controller?.state.plan))
        #expect(r.flow.recommendationsSync == .acknowledged(version: r.plan.version))
    }

    @Test("首包回执晚于建议更新请求：匹配内容回执即可开练，附件仍待本次回执")
    func initialCourseReceiptDoesNotWaitForAdviceReceipt() async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm()
        try r.gateway.complete(0)
        let latest = try #require(r.transport.submitted.last)
        #expect(r.plan.watchSync != .acknowledged(version: r.plan.version))
        try await r.deliver() // 无建议的首包现在才得到真实回执。
        #expect(r.plan.watchSync == .acknowledged(version: r.plan.version))
        #expect(r.flow.recommendationsSync == .awaitingAcknowledgement(latest.message.id))
        let presentation = WatchWorkoutPresentation(controller: r.controller,
            hasPreparedIdentity: r.watch.confirmsCourse(r.controller?.state.plan))
        #expect(presentation.canStart)
        r.transport.disconnect()
        #expect(r.plan.watchSync == .acknowledged(version: r.plan.version))
        #expect(r.flow.recommendationsSync != .acknowledged(version: r.plan.version))
        try await r.controller!.start(id: r.flow.sync!.sessionID, at: WFixture.at(0))
        #expect(r.controller?.state.phase == .active)
    }

    @Test("手机重启保留待练会话身份；新传输批次隔离旧包，重试后仍接受 Watch 开练快照", arguments: [false, true])
    func phoneRestartKeepsSessionAndAdvancesExistingTransferRevision(watchAlreadyStarted: Bool) async throws {
        let r = try AdviceStartRig(); defer { r.cleanup() }; try r.confirm(); try await r.deliver()
        try r.gateway.complete(0); try await r.deliver()
        let old = try #require(r.transfers[r.transport.submitted.last!.message.id])
        let session = r.flow.sync!.sessionID, plan = r.plan
        if watchAlreadyStarted { try await r.controller!.start(id: session, at: WFixture.at(0)) }
        let grant = AIConsentGrant(service: .bailian, consent: AIConsent(courseParsing: true, abilityRecommendations: true,
            bodyInformation: false, providerModelTraining: false))
        let advice = AdviceCoordinator(gateway: r.gateway, grant: grant, recommendationRevocation: .discardInFlight,
            abilities: r.gateway.inputs[0].abilities, profile: WFixture.initial.personalProfile)
        let flow = CaptureCoordinator(repository: r.repository, files: try LocalDraftFiles(root: r.root),
            gateway: r.gateway, transport: r.events, advice: advice)
        r.events.didDeliver = { [weak flow] in flow?.refreshConfirmedEffects() }
        r.gateway.didDeliver = { [weak flow] in flow?.refreshConfirmedEffects() }
        try r.order.resumePreparation(session: session, version: plan.version)
        try flow.restorePendingConnection(sessionID: session)
        #expect(flow.sync?.sessionID == session)
        try flow.retrySync()
        let transfer = try #require(r.transfers[r.transport.submitted.last!.message.id])
        #expect(transfer.revision > old.revision && transfer.packet.sequence == 1)
        if watchAlreadyStarted {
            await #expect(throws: WorkoutDeviceError.busy) { try await r.deliver() }
        } else {
            try await r.deliver()
            await #expect(throws: SyncError.identityMismatch) { try await r.watch.receive(old) }
            try await r.controller!.start(id: session, at: WFixture.at(0))
        }
        let watchPlan = try #require(r.watch.acceptedPlan)
        #expect(watchPlan.content == plan.content && watchPlan.recommendations == plan.recommendations)
        let wire = FakeWorkoutMirrorChannel(), nonce = UUID()
        let sender = try SyncCoordinator(plan: plan, sessionID: session, preparation: r.transport)
        sender.onRemoteState = { state in
            try r.association.trainingDidStart(#require(state.snapshot), session: #require(state.id)) {
                try flow.trainingDidStart($0)
            }
        }
        let binding = WorkoutMirrorBinding(wire: wire, coordinator: sender,
            receiver: try SyncReceiver(channel: .mirror(instance: nonce), sessionID: session, planVersion: plan.version,
                store: FaultInjectingDocumentStore(disk: .init())))
        binding.beginPhoneHandshake(instance: nonce)
        wire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: nonce, revision: 1,
            journal: r.controller!.journal, lastHeartRate: nil)))
        #expect(flow.pendingPlan == nil && advice.pendingPlan == nil)
        #expect(sender.remoteState?.id == session && binding.lastIssue == nil)
    }

}
