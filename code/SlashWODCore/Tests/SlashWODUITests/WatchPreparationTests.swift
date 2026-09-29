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
    private var transferredSessions: [PlanVersionID: SessionID] = [:]
    private var installedSessions: [ObjectIdentifier: SessionID] = [:]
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
        let transfer = try phone.transfer(packet(plan), currentPlan: plan)
        transferredSessions[plan.version] = transfer.packet.message.sessionID
        return transfer
    }
    func controller(_ plan: ConfirmedPlan) throws -> WorkoutController {
        let controller = try WorkoutController(plan: plan, device: FakeWorkoutDevice(),
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init())))
        installedSessions[ObjectIdentifier(controller)] = transferredSessions[plan.version]
        return controller
    }
    func screen(_ controller: WorkoutController?, feedback: WatchWorkoutFeedback? = nil) -> WatchWorkoutPresentation.Screen {
        presentation(controller, feedback: feedback).screen
    }
    func presentation(_ controller: WorkoutController?, feedback: WatchWorkoutFeedback? = nil) -> WatchWorkoutPresentation {
        WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: watch.matches(controller?.state.plan),
            isSynchronizing: feedback?.isSynchronizing ?? false,
            hasNewerPreparation: WatchWorkoutPresentation.hasNewerPreparation(
                currentSession: watch.current?.packet.message.sessionID,
                preparedSession: controller.flatMap { installedSessions[ObjectIdentifier($0)] }),
            preparationFailed: feedback?.preparationFailed ?? false)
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
    @Test("新修订已落盘而旧控制器尚未替换时，显示同步中")
    func newRevisionAwaitingInstallationShowsSyncing() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        _ = try await r.watch.receive(r.transfer(r.plan("旧版")))
        let oldController = try r.controller(#require(r.watch.acceptedPlan))
        _ = try await r.watch.receive(r.transfer(r.plan("新版")))
        #expect(r.screen(oldController) == .syncing)
        #expect(try r.screen(r.controller(#require(r.watch.acceptedPlan))) == .start)
    }

    @Test("接收前及接收与安装之间不能开始；准备成功只清理开始同步提示")
    func receivingAndInstallingKeepStartUnavailable() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let feedback = WatchWorkoutFeedback()
        feedback.report(SessionRejection.planNotConfirmed, category: .start)
        let retained: [WatchWorkoutFeedback.Category] = [.storage, .health, .recovery, .continuation]
        for category in retained { feedback[category] = "其他问题仍需处理" }
        _ = try await r.watch.receive(r.transfer(r.plan("旧版")))
        var controller = try r.controller(#require(r.watch.acceptedPlan))
        let gate = PreparationGate()
        let task = Task { @MainActor in
            try await feedback.synchronize {
                // 此时旧身份仍一致；UI 必须在第一个 await 之前就禁用开始。
                #expect(r.screen(controller, feedback: feedback) == .syncing)
                #expect(!r.presentation(controller, feedback: feedback).canStart)
                let receipt = try await r.watch.receive(r.transfer(r.plan("新版")))
                await gate.hold()
                controller = try r.controller(#require(r.watch.acceptedPlan))
                return receipt
            }
        }
        await gate.waitUntilHeld()
        #expect(r.screen(controller, feedback: feedback) == .syncing)
        #expect(!r.presentation(controller, feedback: feedback).canStart)
        #expect(feedback[.start] == WatchWorkoutError.updatingPlan)
        gate.resume()
        #expect(try await task.value != nil)
        #expect(r.screen(controller, feedback: feedback) == .start)
        #expect(!feedback.isSynchronizing && !feedback.preparationFailed)
        #expect(feedback[.preparation] == nil && feedback[.start] == nil)
        for category in retained { #expect(feedback[category] == "其他问题仍需处理") }
    }

    @Test("新身份落盘后接收失败退出同步中，重试清除同步错误且保留独立保存问题")
    func failedPreparationCanRetryWithoutClearingStorageIssue() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let feedback = WatchWorkoutFeedback()
        feedback[.storage] = "另一次训练保存尚未完成"
        let inbox = FaultInjectingDocumentStore(disk: .init(), writes: [.fail])
        r.watch = try WatchPlanPreparation(store: r.file("retry-watch.json"), inboxStore: { _ in inbox })
        let transfer = try r.transfer(r.plan())
        await #expect(throws: PersistenceError.storageUnavailable) {
            try await feedback.synchronize { try await r.watch.receive(transfer) }
        }
        #expect(r.watch.current == transfer && r.watch.acceptedPlan == nil)
        #expect(r.screen(nil, feedback: feedback) == .blocked)
        #expect(!feedback.isSynchronizing && feedback.preparationFailed)
        #expect(feedback[.preparation]?.contains("检查同步") == true)
        #expect(feedback[.storage] == "另一次训练保存尚未完成")
        var controller: WorkoutController?
        try await feedback.synchronize {
            _ = try await r.watch.receive(transfer)
            controller = try r.controller(#require(r.watch.acceptedPlan))
        }
        #expect(r.screen(controller, feedback: feedback) == .start)
        #expect(feedback[.preparation] == nil && feedback[.storage] != nil)
    }

    @Test("课表已接收但安装失败也退出等待，重试安装成功后恢复开始")
    func installationFailureRequiresRetry() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        let feedback = WatchWorkoutFeedback()
        let transfer = try r.transfer(r.plan())
        await #expect(throws: WorkoutDeviceError.identityMismatch) {
            try await feedback.synchronize {
                _ = try await r.watch.receive(transfer)
                throw WorkoutDeviceError.identityMismatch
            }
        }
        #expect(r.watch.acceptedPlan != nil)
        #expect(r.screen(nil, feedback: feedback) == .blocked)
        #expect(feedback[.preparation]?.contains("检查同步") == true)
        var controller: WorkoutController?
        try await feedback.synchronize { controller = try r.controller(#require(r.watch.acceptedPlan)) }
        #expect(r.screen(controller, feedback: feedback) == .start)
    }

    @Test("准备身份仍一致时同步失败，不撤销既有开始资格")
    func failedAttachmentDoesNotInvalidateConfirmedCourse() async throws {
        let r = try PreparationRig(); defer { r.cleanup() }
        _ = try await r.watch.receive(r.transfer(r.plan()))
        let controller = try r.controller(#require(r.watch.acceptedPlan))
        let feedback = WatchWorkoutFeedback()
        await #expect(throws: PersistenceError.storageUnavailable) {
            try await feedback.synchronize { throw PersistenceError.storageUnavailable }
        }
        #expect(r.presentation(controller, feedback: feedback).canStart)
        #expect(feedback[.preparation] != nil)
        #expect(feedback[.storage] == nil)
        try await feedback.synchronize {}
        #expect(feedback.notices.isEmpty)
    }

    @Test("重入同步的一个操作完成后，另一个仍在处理时不能开始")
    func overlappingPreparationKeepsWaitingUntilBothFinish() async throws {
        let feedback = WatchWorkoutFeedback()
        let gate = PreparationGate()
        let first = Task { try await feedback.synchronize { await gate.hold() } }
        await gate.waitUntilHeld()
        try await feedback.synchronize {}
        #expect(feedback.isSynchronizing)
        gate.resume()
        try await first.value
        #expect(!feedback.isSynchronizing)
    }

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
        #expect(r.screen(staleController) == .syncing)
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

    @Test("同一准备会话的校验不匹配保持 WBlocked，不假装正在同步")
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

@MainActor private final class PreparationGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    func hold() async {
        await withCheckedContinuation {
            continuation = $0
            observer?.resume(); observer = nil
        }
    }
    func waitUntilHeld() async {
        if continuation != nil { return }
        await withCheckedContinuation { observer = $0 }
    }
    func resume() { continuation?.resume(); continuation = nil }
}
