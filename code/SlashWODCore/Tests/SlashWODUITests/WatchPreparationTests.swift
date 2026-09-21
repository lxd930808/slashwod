import Foundation
import SlashWODCore
import SlashWODConnectivity
import SlashWODUI
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SlashWODPersistenceTestSupport
import Testing

@MainActor private final class PreparationRig {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let planID = PlanID(UUID())
    var phone: PhonePlanConfirmationOrder!
    var watch: WatchPlanPreparation!
    init() throws { try restart() }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
    func file(_ name: String) throws -> WorkoutFileStore { try WorkoutFileStore(url: root.appending(path: name)) }
    func restart() throws {
        phone = try PhonePlanConfirmationOrder(store: file("phone.json"))
        let root = root
        watch = try WatchPlanPreparation(store: file("watch.json"), inboxStore: { transfer in
            try WorkoutFileStore(url: root.appending(path: "inbox-\(transfer.source)-\(transfer.revision).json"))
        })
    }
    func plan(_ text: String = "虚构训练 5 × 5") throws -> ConfirmedPlan {
        let empty = TrainingSection(text: "", unitStatus: .notApplicable)
        return try ConfirmedPlan(id: planID, version: PlanVersionID(UUID()),
            enteredOn: CalendarDay(year: 2026, month: 9, day: 21),
            content: TrainingContent(strengthAndSkill: TrainingSection(text: text, unitStatus: .unspecified),
                wod: empty, conditioning: empty), watchSync: .notRequested,
            recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested))
    }
    func packet(_ plan: ConfirmedPlan, session: SessionID = SessionID(UUID())) throws -> SyncPacket {
        SyncPacket(channel: .preparation, sequence: 1,
            message: try DeviceMessage(id: MessageID(UUID()), sessionID: session, planVersion: plan.version, payload: .plan(plan)))
    }
    func transfer(_ plan: ConfirmedPlan) throws -> ConfirmedPlanTransfer {
        try phone.transfer(packet(plan), currentPlan: plan)
    }
    func controller(_ plan: ConfirmedPlan) throws -> WorkoutController {
        try WorkoutController(plan: plan, device: FakeWorkoutDevice(),
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init())))
    }
    func screen(_ controller: WorkoutController?) -> WatchWorkoutPresentation.Screen {
        WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: watch.matches(controller?.state.plan)).screen
    }
}

@MainActor private final class PreparationTransport: DeviceSyncTransport {
    let channel = SyncChannel.preparation
    var isReachable = true
    var packet: SyncPacket?
    var reply: (@MainActor @Sendable (SyncTransportResult) -> Void)?
    func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        self.packet = packet; reply = completion
    }
}

@MainActor struct WatchPreparationTests {
    @Test("首次收到配对伴侣的已确认课表，持久接收后 WBlocked 转 WStart")
    func confirmedPlanEstablishesStartIdentity() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        #expect(r.screen(nil) == .blocked)
        let transfer = try r.transfer(r.plan())
        let receipt = try await r.watch.receive(transfer)
        #expect(receipt?.message.planVersion == transfer.packet.message.planVersion)
        #expect(r.watch.current?.packet.message.sessionID == transfer.packet.message.sessionID)
        let controller = try r.controller(#require(r.watch.acceptedPlan))
        #expect(r.screen(controller) == .start)
    }

    @Test("从未到达过 Watch 的旧版本晚到也不能改写当前身份，已接收旧版亦不能复活", arguments: [false, true])
    func lateOldVersionNeverReplacesCurrent(deliverOldFirst: Bool) async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let old = try r.transfer(r.plan("旧版"))
        if deliverOldFirst { _ = try await r.watch.receive(old) }
        let newest = try r.transfer(r.plan("新版"))
        _ = try await r.watch.receive(newest)
        try r.restart()
        await #expect(throws: SyncError.identityMismatch) { try await r.watch.receive(old) }
        #expect(r.watch.current == newest)
        #expect(r.watch.acceptedPlan?.version == newest.packet.message.planVersion)
        let staleController = try r.controller(try #require(old.planForTest))
        #expect(r.screen(staleController) == .blocked)
        #expect(try r.screen(r.controller(#require(r.watch.acceptedPlan))) == .start)
    }

    @Test("两端重启从实际文件恢复当前待练身份及确认顺序，不依赖原对象")
    func restartRestoresDurableIdentity() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let plan = try r.plan()
        let first = try r.transfer(plan)
        _ = try await r.watch.receive(first)
        let accepted = try #require(r.watch.acceptedPlan)
        try r.restart()
        #expect(r.watch.acceptedPlan == accepted)
        #expect(r.watch.receiver?.context.sessionID == first.packet.message.sessionID)
        #expect(try r.screen(r.controller(accepted)) == .start)
        // T11 手机重启会重新分配拟用 session；同版本的新会话顺序也跨重启递增。
        let rebinding = try r.transfer(plan)
        #expect(rebinding.source == first.source && rebinding.revision > first.revision)
        _ = try await r.watch.receive(rebinding)
        await #expect(throws: SyncError.identityMismatch) { try await r.watch.receive(first) }
    }

    @Test("T06 预期版本不匹配或当前身份缺失时保持 WBlocked")
    func mismatchedVersionRemainsBlocked() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let transfer = try r.transfer(r.plan())
        _ = try await r.watch.receive(transfer)
        let controller = try r.controller(#require(r.watch.acceptedPlan))
        try r.watch.receiver?.expectPreparation(sessionID: transfer.packet.message.sessionID, planVersion: PlanVersionID(UUID()))
        #expect(r.watch.acceptedPlan == nil)
        #expect(r.screen(controller) == .blocked)
        #expect(WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: false).screen == .blocked)
    }

    @Test("当前身份落盘失败不回执；身份已写而 T06 接收写入失败时重启可安全续接")
    func writeFailuresNeverAcknowledgeOrUseOldIdentity() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let currentStore = FaultInjectingDocumentStore(disk: .init(), writes: [.fail])
        let inbox = FaultInjectingDocumentStore(disk: .init(), writes: [.fail])
        var watch = try WatchPlanPreparation(store: currentStore, inboxStore: { _ in inbox })
        let transfer = try r.transfer(r.plan())
        await #expect(throws: PersistenceError.storageUnavailable) { try await watch.receive(transfer) }
        #expect(watch.current == nil && watch.acceptedPlan == nil)
        await #expect(throws: PersistenceError.storageUnavailable) { try await watch.receive(transfer) }
        #expect(watch.current == transfer && watch.acceptedPlan == nil)
        watch = try WatchPlanPreparation(store: FaultInjectingDocumentStore(disk: currentStore.disk),
            inboxStore: { _ in FaultInjectingDocumentStore(disk: inbox.disk) })
        #expect(watch.acceptedPlan == nil)
        let receipt = try await watch.receive(#require(watch.current))
        #expect(receipt?.message.planVersion == transfer.packet.message.planVersion)
        #expect(watch.acceptedPlan?.version == transfer.packet.message.planVersion)
    }

    @Test("当前新版已落盘但收件箱失败时，旧版准备控制器不能继续显示 WStart")
    func partiallyReceivedNewVersionBlocksOldController() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let inbox = FaultInjectingDocumentStore(disk: .init())
        let watch = try WatchPlanPreparation(store: r.file("fault-watch.json"), inboxStore: { _ in inbox })
        _ = try await watch.receive(r.transfer(r.plan("旧版")))
        let oldController = try r.controller(#require(watch.acceptedPlan))
        inbox.writes = [.fail]
        let newer = try r.transfer(r.plan("新版"))
        await #expect(throws: PersistenceError.storageUnavailable) { try await watch.receive(newer) }
        #expect(watch.current == newer)
        #expect(!watch.matches(oldController.state.plan))
        #expect(WatchWorkoutPresentation(controller: oldController, hasPreparedIdentity: watch.matches(oldController.state.plan)).screen == .blocked)
    }

    @Test("回执携带正确版本；iPhone 仅将同版本匹配回执显示已同步")
    func receiptAcknowledgesOnlyMatchingPhoneVersion() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let transport = PreparationTransport()
        let plan = try r.plan()
        let sender = try SyncCoordinator(plan: plan, sessionID: SessionID(UUID()), preparation: transport)
        let message = MessageID(UUID())
        try sender.sendPlan(id: message)
        let transfer = try r.phone.transfer(#require(transport.packet), currentPlan: plan)
        let receipt = try #require(await r.watch.receive(transfer))
        let wrong = SyncPacket(channel: receipt.channel, sequence: receipt.sequence,
            message: try DeviceMessage(id: receipt.message.id, sessionID: receipt.message.sessionID,
                planVersion: PlanVersionID(UUID()), payload: receipt.message.payload))
        transport.reply?(.reply(wrong))
        #expect(sender.plan.watchSync == .awaitingAcknowledgement(message))
        transport.reply?(.reply(receipt))
        #expect(sender.plan.watchSync == .acknowledged(version: plan.version))
        let updated = try r.plan("新版")
        try sender.replacePlan(updated)
        try sender.sendPlan(id: MessageID(UUID()))
        transport.reply?(.reply(receipt))
        #expect(sender.plan.watchSync != .acknowledged(version: updated.version))
        let latest = try r.phone.transfer(#require(transport.packet), currentPlan: updated)
        transport.reply?(.reply(try #require(await r.watch.receive(latest))))
        #expect(sender.plan.watchSync == .acknowledged(version: updated.version))
    }

    @Test("回执丢失后同版本主动重试幂等，手机状态标签变化不制造身份冲突")
    func retryUsesSameOrderAndVersion() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let transport = PreparationTransport()
        let plan = try r.plan()
        let sender = try SyncCoordinator(plan: plan, sessionID: SessionID(UUID()), preparation: transport)
        try sender.sendPlan(id: MessageID(UUID()))
        let first = try r.phone.transfer(#require(transport.packet), currentPlan: plan)
        _ = try await r.watch.receive(first)
        try sender.sendPlan(id: MessageID(UUID()))
        let second = try r.phone.transfer(#require(transport.packet), currentPlan: plan)
        #expect(first.revision == second.revision)
        transport.reply?(.reply(try #require(await r.watch.receive(second))))
        #expect(sender.plan.watchSync == .acknowledged(version: plan.version))
    }

    @Test("手机拒绝非当前与已退役版本，不给旧备份或任意包创建更高顺序")
    func phoneCannotRestampRetiredVersion() throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let old = try r.plan("旧版"), newest = try r.plan("新版")
        _ = try r.transfer(old); _ = try r.transfer(newest)
        try r.restart()
        #expect(throws: SyncError.identityMismatch) { try r.phone.transfer(r.packet(old), currentPlan: newest) }
        #expect(throws: SyncError.identityMismatch) { try r.phone.transfer(r.packet(old), currentPlan: old) }
    }

    @Test("真实组合根连到持久确认入口，普通启动与系统恢复分别调度")
    func productionWiringUsesDurablePreparation() throws {
        let code = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let watch = try String(contentsOf: code.appending(path: "SlashWODWatch/WatchWorkoutRuntime.swift"), encoding: .utf8)
        let phone = try String(contentsOf: code.appending(path: "SlashWOD/Capture/CaptureServices.swift"), encoding: .utf8)
        #expect(watch.contains("pendingPreparation = try WatchPlanPreparation("))
        #expect(watch.contains("pendingPreparation.receive(transfer)"))
        #expect(watch.contains("recoveryDispatch.ordinaryLaunch(controller)"))
        #expect(watch.contains("recoveryDispatch.systemCallback(controller"))
        #expect(phone.contains("transport.preparePlanTransfer ="))
        #expect(phone.contains("repository.snapshot().contents.preparation.pendingPlan"))
    }
}

private extension ConfirmedPlanTransfer {
    var planForTest: ConfirmedPlan? {
        guard case .plan(let plan) = packet.message.payload else { return nil }
        return try? ConfirmedPlan(id: plan.id, version: plan.version, enteredOn: plan.enteredOn,
            content: plan.content, watchSync: .acknowledged(version: plan.version), recommendations: plan.recommendations)
    }
}
