import Foundation
import SlashWODCore
import SlashWODSyncTestSupport
import SlashWODPersistenceTestSupport
import Testing

@Suite("T06 必须保证的行为") @MainActor
struct SyncRequirementTests {
    @Test("未确认不等于成功：发送与可达不能证明对端已暂停")
    func submittedCommandRemainsAwaitingUntilMatchingReceipt() async throws {
        let r = try SyncRig(); try r.connect()
        #expect(try r.sender.sendCommand(.pause, id: SyncFixture.id(10)) == .awaitingAcknowledgement(SyncFixture.id(10)))
        #expect(r.state.timing == .running)
        #expect(r.sender.remoteState?.timing == .running)
        try await r.mirror.deliver()
        #expect(r.sender.deliveries[SyncFixture.id(10)] == .confirmed(replyTo: SyncFixture.id(10), receipt: .applied))
        #expect(r.state.timing == .paused)
        // 回执证明命令执行，但完整镜像状态仍等待 T07 的状态更新。
        #expect(r.sender.remoteState?.timing == .running)
    }

    @Test("手机断连暂停/继续/结束：不排队、恢复后不执行", arguments: [SessionCommand.pause, .resume, .confirmEnd])
    func offlinePhoneCommandsAreNeverQueuedOrExecutedAfterReconnect(command: SessionCommand) async throws {
        let r = try SyncRig(); try r.connect()
        r.mirror.disconnect()
        r.sender.disconnectMirror(instance: SyncFixture.instance)
        r.commandReceiver.disconnectMirror(instance: SyncFixture.instance)
        let before = r.state
        let delivery = try r.sender.sendCommand(command, id: SyncFixture.id(11))
        let prompt = command == .confirmEnd ? "请在手表上结束训练" : "请在手表上操作"
        #expect(delivery == .failed(.explained(prompt)))
        #expect(r.mirror.submitted.isEmpty)
        #expect(r.mirror.inFlightCount == 0)
        #expect(r.mirror.queuedForReconnectCount == 0)
        r.mirror.reconnect()
        let new = DeterministicSyncTransport(channel: .mirror(instance: SyncFixture.secondInstance))
        r.wire(new)
        try r.sender.attachMirror(new)
        try r.commandReceiver.replaceMirror(instance: SyncFixture.secondInstance)
        try r.sender.alignMirror(instance: SyncFixture.secondInstance, state: r.state)
        try r.commandReceiver.alignMirror(instance: SyncFixture.secondInstance,
            sessionID: SyncFixture.session, planVersion: SyncFixture.version)
        #expect(new.submitted.isEmpty && new.inFlightCount == 0 && new.queuedForReconnectCount == 0)
        #expect(r.mirror.inFlightCount == 0 && r.mirror.delivered.isEmpty)
        #expect(r.state == before && r.applied.isEmpty)
    }

    @Test("过期指令：沿用 T02 disposition 拒绝会话/课表不符")
    func wrongSessionAndStaleVersionCannotExecute() async throws {
        let r = try SyncRig(); try r.connect()
        let wrong = try SyncFixture.packet(id: 12, session: SessionID(SyncFixture.uuid(99)))
        let stale = try SyncFixture.packet(id: 13, version: PlanVersionID(SyncFixture.uuid(99)))
        for packet in [wrong, stale] {
            let reply = try await r.commandReceiver.receive(packet) { r.apply($0) }
            guard case .receipt(_, .rejected) = reply?.message.payload else { Issue.record("应明确拒绝"); continue }
        }
        #expect(r.applied.isEmpty && r.state.timing == .running)
    }

    @Test("重复投递幂等：第二次到达不暂停第二次，重建接收器仍去重")
    func duplicateDeliveryAndReceiverRestartApplyOnlyOnce() async throws {
        let r = try SyncRig(); try r.connect()
        r.mirror.faults = [.duplicate]
        try r.sender.sendCommand(.pause, id: SyncFixture.id(14))
        try await r.mirror.deliver()
        #expect(r.mirror.delivered.count == 2 && r.applied == [.pause])
        let restarted = try SyncReceiver(channel: r.mirror.channel, sessionID: SyncFixture.session,
            planVersion: SyncFixture.version, store: FaultInjectingDocumentStore(disk: r.commandStore.disk))
        try restarted.alignMirror(instance: SyncFixture.instance, sessionID: SyncFixture.session, planVersion: SyncFixture.version)
        let again = try await restarted.receive(r.mirror.submitted[0]) { r.apply($0) }
        #expect(again?.message.payload == .receipt(replyTo: SyncFixture.id(14), result: .applied))
        #expect(r.applied == [.pause])
    }

    @Test("请求送达但回执丢失：保持待确认，既非成功也非失败")
    func lostReceiptStaysAwaitingEvenWhenRemoteEffectHappened() async throws {
        let r = try SyncRig(); try r.connect()
        r.mirror.faults = [.replyLost]
        try r.sender.sendCommand(.pause, id: SyncFixture.id(15))
        try await r.mirror.deliver()
        #expect(r.applied == [.pause] && r.state.timing == .paused)
        #expect(r.sender.deliveries[SyncFixture.id(15)] == .awaitingAcknowledgement(SyncFixture.id(15)))
        #expect(r.mirror.inFlightCount == 0 && r.mirror.queuedForReconnectCount == 0)
        r.mirror.disconnect(); r.mirror.reconnect()
        #expect(r.mirror.submitted.count == 1 && r.applied.count == 1)
        #expect(r.sender.deliveries[SyncFixture.id(15)] == .awaitingAcknowledgement(SyncFixture.id(15)))
    }

    @Test("每次镜像重连重新对齐，不沿用旧实例未决操作或旧回执")
    func newMirrorInstanceRequiresAlignmentAndRetiresOldPendingOperations() async throws {
        let r = try SyncRig(); try r.connect()
        r.mirror.faults = [.hold]
        try r.sender.sendCommand(.pause, id: SyncFixture.id(16))
        let oldPacket = r.mirror.submitted[0]
        let new = DeterministicSyncTransport(channel: .mirror(instance: SyncFixture.secondInstance))
        r.wire(new)
        try r.sender.attachMirror(new)
        try r.commandReceiver.replaceMirror(instance: SyncFixture.secondInstance)
        #expect(r.sender.remoteState == nil && r.sender.mirrorDataStatus == .awaitingAlignment)
        #expect(r.sender.deliveries[SyncFixture.id(16)] == nil)
        #expect(r.sender.retiredDeliveries[SyncFixture.id(16)] == .awaitingAcknowledgement(SyncFixture.id(16)))
        #expect(throws: SyncError.alignmentRequired) { try r.sender.sendCommand(.pause, id: SyncFixture.id(17)) }
        r.mirror.injectReply(try SyncFixture.reply(oldPacket))
        try await r.mirror.deliver() // 旧实例晚到请求也不得执行
        #expect(r.applied.isEmpty)
        #expect(r.sender.retiredDeliveries[SyncFixture.id(16)] == .awaitingAcknowledgement(SyncFixture.id(16)))
        #expect(throws: SyncError.alignmentRequired) { try r.sender.alignMirror(instance: SyncFixture.instance, state: r.state) }
        try r.sender.alignMirror(instance: SyncFixture.secondInstance, state: r.state)
        try r.commandReceiver.alignMirror(instance: SyncFixture.secondInstance,
            sessionID: SyncFixture.session, planVersion: SyncFixture.version)
        #expect(new.submitted.isEmpty && new.inFlightCount == 0 && new.queuedForReconnectCount == 0)
        #expect(r.applied.isEmpty && r.state.timing == .running)
        #expect(throws: SyncError.reusedMirrorInstance) { try r.sender.attachMirror(r.mirror) }
    }

    @Test("旧课表回执不能证明新版已同步")
    func oldPlanReceiptNeverAcknowledgesReplacement() async throws {
        let r = try SyncRig()
        try r.sender.sendPlan(id: SyncFixture.id(18))
        let nextVersion = PlanVersionID(SyncFixture.uuid(77))
        try r.sender.replacePlan(SyncFixture.plan(version: nextVersion))
        try r.planReceiver.expectPreparation(sessionID: SyncFixture.session, planVersion: nextVersion)
        try r.sender.sendPlan(id: SyncFixture.id(19))
        r.preparation.injectReply(try SyncFixture.reply(r.preparation.submitted[0]))
        #expect(r.sender.plan.watchSync == .awaitingAcknowledgement(SyncFixture.id(19)))
        #expect(r.planReceiver.acceptedPlan == nil)
        try await r.preparation.deliver(at: 1)
        #expect(r.sender.plan.watchSync == .acknowledged(version: nextVersion))
        try await r.preparation.deliver()
        #expect(r.planReceiver.acceptedPlan?.version == nextVersion)
        #expect(r.sender.plan.watchSync == .acknowledged(version: nextVersion))
    }

    @Test("同步前置：未确认送达前手机和手表均不能开始")
    func neitherDeviceCanStartBeforePlanReceipt() async throws {
        let r = try SyncRig()
        try r.sender.sendPlan(id: SyncFixture.id(20))
        for source in [SessionControlSource.watch, .phone(watchReachable: true)] {
            #expect(throws: SessionRejection.planNotSynced(.awaitingAcknowledgement(SyncFixture.id(20)))) {
                try TrainingSessionStateMachine.reduce(TrainingSessionState(plan: r.sender.plan),
                    event: .command(.start(id: SyncFixture.session, authorization: .ready), source: source), at: SyncFixture.at(1))
            }
            #expect(throws: SessionRejection.planNotConfirmed) {
                try TrainingSessionStateMachine.reduce(TrainingSessionState(plan: r.planReceiver.acceptedPlan),
                    event: .command(.start(id: SyncFixture.session, authorization: .ready), source: source), at: SyncFixture.at(1))
            }
        }
        try await r.preparation.deliver()
        let watch = try #require(r.planReceiver.acceptedPlan)
        #expect(r.sender.plan.watchSync == .acknowledged(version: SyncFixture.version))
        let started = try TrainingSessionStateMachine.reduce(TrainingSessionState(plan: watch),
            event: .command(.start(id: SyncFixture.session, authorization: .ready), source: .watch), at: SyncFixture.at(1))
        #expect(started.state.phase == .active)
    }
}
