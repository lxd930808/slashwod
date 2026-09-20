import Foundation
import SlashWODCore
import SlashWODSyncTestSupport
import SlashWODPersistenceTestSupport
import Testing

@Suite("T06 故障与防错边界") @MainActor
struct SyncBoundaryTests {
    @Test("确定未送达不留队列，重新连通后无自动执行")
    func definitelyNotDeliveredIsNotQueuedOrReplayed() async throws {
        let r = try SyncRig(); try r.connect()
        r.mirror.faults = [.notDelivered]
        #expect(try r.sender.sendCommand(.pause, id: SyncFixture.id(30)) == .failed(.explained("请在手表上操作")))
        #expect(r.mirror.inFlightCount == 0 && r.mirror.queuedForReconnectCount == 0)
        r.mirror.disconnect(); r.mirror.reconnect()
        #expect(r.mirror.inFlightCount == 0 && r.mirror.submitted.count == 1)
        #expect(r.mirror.delivered.isEmpty && r.applied.isEmpty)
    }

    @Test("发出途中断连：未确认不变成失败，传输销毁在途包，恢复不执行")
    func disconnectDiscardsInFlightPacketsWithoutResolvingUnknownOutcome() throws {
        let r = try SyncRig(); try r.connect()
        try r.sender.sendCommand(.confirmEnd, id: SyncFixture.id(31))
        r.mirror.disconnect()
        #expect(r.mirror.discardedOnDisconnect == 1)
        #expect(r.mirror.inFlightCount == 0 && r.mirror.queuedForReconnectCount == 0)
        #expect(r.sender.deliveries[SyncFixture.id(31)] == .awaitingAcknowledgement(SyncFixture.id(31)))
        r.mirror.reconnect()
        #expect(r.mirror.inFlightCount == 0 && r.mirror.submitted.count == 1)
        #expect(r.applied.isEmpty && r.state.phase == .active)
    }

    @Test("乱序恢复先于暂停：不能把晚到旧暂停执行成最新状态")
    func reorderedCommandsRejectLateOlderEffect() async throws {
        let r = try SyncRig(); try r.connect()
        try r.sender.sendCommand(.pause, id: SyncFixture.id(32))
        try r.sender.sendCommand(.resume, id: SyncFixture.id(33))
        try await r.mirror.deliver(at: 1) // running 上的 resume 经 T03 拒绝
        try await r.mirror.deliver(at: 0) // 旧 pause 不得随后执行
        #expect(r.applied.isEmpty && r.state.timing == .running)
        for id in [32, 33] {
            guard case .confirmed(_, .rejected) = r.sender.deliveries[SyncFixture.id(id)] else {
                Issue.record("必须收到明确拒绝回执"); continue
            }
        }
    }

    @Test("多种错误回执不得确认请求，只有完整关联的回执有效")
    func receiptsRequireIDSessionVersionInstanceAndSequence() throws {
        let r = try SyncRig(); try r.connect()
        try r.sender.sendCommand(.pause, id: SyncFixture.id(34))
        let request = r.mirror.submitted[0]
        let invalid = [
            try SyncFixture.reply(request, replyTo: SyncFixture.id(35)),
            try SyncFixture.reply(request, version: PlanVersionID(SyncFixture.uuid(35))),
            try SyncFixture.reply(request, session: SessionID(SyncFixture.uuid(35))),
            try SyncFixture.reply(request, channel: .mirror(instance: SyncFixture.secondInstance)),
            try SyncFixture.reply(request, sequence: request.sequence + 1), request
        ]
        for packet in invalid {
            r.mirror.injectReply(packet)
            #expect(r.sender.deliveries[SyncFixture.id(34)] == .awaitingAcknowledgement(SyncFixture.id(34)))
        }
        r.mirror.injectReply(try SyncFixture.reply(request, result: .rejected(.unknown)))
        #expect(r.sender.deliveries[SyncFixture.id(34)] == .confirmed(replyTo: SyncFixture.id(34), receipt: .rejected(.unknown)))
        r.mirror.injectReply(try SyncFixture.reply(request))
        #expect(r.sender.deliveries[SyncFixture.id(34)] == .confirmed(replyTo: SyncFixture.id(34), receipt: .rejected(.unknown)))
    }

    @Test("课表接收成功但回执丢失，手机仍未同步；手表可按已持久收到的课表独立开始")
    func lostPlanReceiptCannotMarkPhoneReady() async throws {
        let r = try SyncRig()
        r.preparation.faults = [.replyLost]
        try r.sender.sendPlan(id: SyncFixture.id(36))
        try await r.preparation.deliver()
        #expect(r.sender.plan.watchSync == .awaitingAcknowledgement(SyncFixture.id(36)))
        #expect(r.planReceiver.acceptedPlan?.watchSync == .acknowledged(version: SyncFixture.version))
        #expect(r.preparation.inFlightCount == 0)
    }

    @Test("课表与回执同一事务：写入失败不得就绪，重复同步不产生第二次写入")
    func planAndReceiptCommitAtomicallyAndDuplicatesDoNotWriteAgain() async throws {
        let r = try SyncRig()
        r.planStore.writes = [.partialWrite]
        try r.sender.sendPlan(id: SyncFixture.id(37))
        await #expect(throws: PersistenceError.storageUnavailable) { try await r.preparation.deliver() }
        #expect(r.planReceiver.acceptedPlan == nil && r.planStore.disk.bytes == nil)
        #expect(r.sender.plan.watchSync == .awaitingAcknowledgement(SyncFixture.id(37)))
        // 这里只手动模拟相同包的再次到达，没有自动重试逻辑。
        let packet = r.preparation.submitted[0]
        let first = try await r.planReceiver.receive(packet) { _ in nil }
        let writes = r.planStore.attempts.count
        let second = try await r.planReceiver.receive(packet) { _ in nil }
        #expect(first == second && r.planStore.attempts.count == writes)
    }

    @Test("预留写失败绝不执行命令；结果写失败/重启后不得再次执行或冒报成功")
    func failedReservationAndLostResultNeverReplaySideEffects() async throws {
        let r = try SyncRig(); try r.connect()
        let first = try SyncFixture.packet(id: 38)
        r.commandStore.writes = [.fail]
        await #expect(throws: PersistenceError.storageUnavailable) {
            try await r.commandReceiver.receive(first) { r.apply($0) }
        }
        #expect(r.applied.isEmpty)
        r.commandStore.writes = [.succeed, .partialWrite]
        await #expect(throws: PersistenceError.storageUnavailable) {
            try await r.commandReceiver.receive(first) { r.apply($0) }
        }
        #expect(r.applied == [.pause])
        let restarted = try SyncReceiver(channel: r.mirror.channel, sessionID: SyncFixture.session,
            planVersion: SyncFixture.version, store: FaultInjectingDocumentStore(disk: r.commandStore.disk))
        try restarted.alignMirror(instance: SyncFixture.instance, sessionID: SyncFixture.session, planVersion: SyncFixture.version)
        let unknown = try await restarted.receive(first) { r.apply($0) }
        #expect(unknown == nil && r.applied == [.pause])
    }

    @Test("重复结束只产生一次结束结论")
    func duplicateEndKeepsOriginalCompletionAndNoSecondTraining() async throws {
        let r = try SyncRig(); try r.connect()
        r.mirror.faults = [.duplicate]
        try r.sender.sendCommand(.confirmEnd, id: SyncFixture.id(39))
        try await r.mirror.deliver()
        let completion = r.state.completion
        #expect(r.applied == [.confirmEnd] && r.state.phase == .finished)
        let repeatReply = try await r.commandReceiver.receive(r.mirror.submitted[0]) { r.apply($0) }
        #expect(repeatReply?.message.payload == .receipt(replyTo: SyncFixture.id(39), result: .applied))
        #expect(r.state.completion == completion && r.applied.count == 1)
    }

    @Test("通道分工：WC 上的训练指令、镜像上的课表不能执行")
    func wrongChannelPayloadsNeverExecute() async throws {
        let r = try SyncRig(); try r.connect()
        let command = try SyncFixture.packet(id: 40)
        let inWC = SyncPacket(channel: .preparation, sequence: 1, message: command.message)
        let plan = try SyncFixture.plan()
        let inMirror = SyncPacket(channel: r.mirror.channel, sequence: 2,
            message: try DeviceMessage(id: SyncFixture.id(41), sessionID: SyncFixture.session,
                                       planVersion: SyncFixture.version, payload: .plan(plan)))
        for (receiver, packet) in [(r.planReceiver, inWC), (r.commandReceiver, inMirror)] {
            let response = try await receiver.receive(packet) { r.apply($0) }
            guard case .receipt(_, .rejected) = response?.message.payload else { Issue.record("应拒绝错误通道"); continue }
        }
        #expect(r.applied.isEmpty && r.planReceiver.acceptedPlan == nil)
        #expect(throws: SyncError.wrongChannel) { try r.sender.sendPlan(id: SyncFixture.id(42)) }
    }

    @Test("数据断连/未更新明确区分，不以旧状态或旧实例恢复实时标记")
    func disconnectedOrStaleMirrorDataCannotLookCurrent() throws {
        let r = try SyncRig(); try r.connect()
        r.sender.markMirrorDataNotUpdated(instance: SyncFixture.instance)
        #expect(r.sender.mirrorDataStatus == .notUpdated)
        r.sender.disconnectMirror(instance: SyncFixture.instance)
        #expect(r.sender.mirrorDataStatus == .disconnected && r.sender.remoteState == nil)
        r.sender.markMirrorDataNotUpdated(instance: SyncFixture.instance)
        #expect(r.sender.mirrorDataStatus == .disconnected)
    }

    @Test("替换待练版本不能由旧槽冒充，传入历史 acknowledged 也必须重同步")
    func preparationIdentityIsExplicitAndHistoricalAcknowledgementIsNotTrusted() throws {
        let r = try SyncRig()
        let coordinator = try SyncCoordinator(plan: SyncFixture.acknowledgedPlan(),
            sessionID: SyncFixture.session, preparation: r.preparation)
        #expect(coordinator.plan.watchSync == .notRequested)
        try coordinator.sendPlan(id: SyncFixture.id(43))
        #expect(throws: SyncError.reusedMessageID) { try coordinator.sendPlan(id: SyncFixture.id(43)) }
    }

    @Test("传输包编码往返保留冻结消息与代次，不支持版本的账本拒绝打开")
    func packetRoundTripAndUnsupportedInboxAreExplicit() throws {
        let packet = try SyncFixture.packet(id: 44)
        #expect(try JSONDecoder().decode(SyncPacket.self, from: JSONEncoder().encode(packet)) == packet)
        let disk = FaultInjectingDocumentStore.Disk(bytes: Data(#"{"version":99}"#.utf8))
        #expect(throws: SyncError.unsupportedInboxVersion(99)) {
            try SyncReceiver(channel: .preparation, sessionID: SyncFixture.session,
                             planVersion: SyncFixture.version, store: FaultInjectingDocumentStore(disk: disk))
        }
    }
}
