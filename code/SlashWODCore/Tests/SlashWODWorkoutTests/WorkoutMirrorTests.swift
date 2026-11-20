import Foundation
import Testing
import SlashWODCore
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport

@MainActor struct WorkoutMirrorTests {
    @Test func snapshotPublicationVerifiesEachCheckpointOnce() async throws {
        let r = try WorkoutRig()
        try await r.start()
        let nonce = WFixture.uuid(30)
        let watchWire = FakeWorkoutMirrorChannel()
        let coordinator = try SyncCoordinator(plan: WFixture.plan(), sessionID: WFixture.id,
            preparation: DeterministicSyncTransport(channel: .preparation))
        let receiver = try SyncReceiver(channel: .mirror(instance: nonce), sessionID: WFixture.id,
            planVersion: WFixture.version, store: FaultInjectingDocumentStore(disk: .init()))
        let watch = WorkoutMirrorBinding(wire: watchWire, coordinator: coordinator, receiver: receiver,
            watchController: r.controller, clock: { r.now })
        let recent = try HeartRateSample(timestamp: WFixture.at(2), beatsPerMinute: 140)
        r.device.emit(.heartRate(recent))
        r.device.emit(.heartRate(try HeartRateSample(timestamp: WFixture.at(1), beatsPerMinute: 130)))
        var changes = 0
        r.controller.onChange = { changes += 1 }
        let writes = r.storage.attempts.count

        r.prove(3)
        watchWire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.hello(instance: nonce)))
        #expect(r.storage.attempts.count == writes + 1)
        #expect(changes == 1)
        let snapshot = try JSONDecoder().decode(WorkoutMirrorFrame.self, from: #require(watchWire.submitted.last))
        guard case .snapshot(_, _, _, let heartRate, _) = snapshot else {
            Issue.record("握手后未收到训练快照")
            return
        }
        #expect(heartRate == recent)

        r.prove(4)
        try r.controller.checkpoint(at: r.now)
        watch.publishWatchSnapshot(checkpointIfNeeded: false)
        #expect(r.storage.attempts.count == writes + 2)
        #expect(changes == 2)

        r.prove(5)
        watch.publishWatchSnapshot()
        #expect(r.storage.attempts.count == writes + 3)
        #expect(changes == 3)
        #expect(r.controller.state.reliableThrough == WFixture.at(5))
    }

    func makePhone(wire: FakeWorkoutMirrorChannel, nonce: UUID) throws -> (WorkoutMirrorBinding, SyncCoordinator) {
        let coordinator = try SyncCoordinator(plan: WFixture.plan(), sessionID: WFixture.id,
            preparation: DeterministicSyncTransport(channel: .preparation))
        let receiver = try SyncReceiver(channel: .mirror(instance: nonce), sessionID: WFixture.id,
            planVersion: WFixture.version, store: FaultInjectingDocumentStore(disk: .init()))
        let binding = WorkoutMirrorBinding(wire: wire, coordinator: coordinator, receiver: receiver)
        binding.beginPhoneHandshake(instance: nonce)
        return (binding, coordinator)
    }
    @Test func mirrorHandshakeAlignsT06AndSendSuccessIsNotReceipt() async throws {
        let r = try WorkoutRig(); try await r.start(); r.prove(10)
        let nonce = WFixture.uuid(30)
        let phoneWire = FakeWorkoutMirrorChannel(), watchWire = FakeWorkoutMirrorChannel()
        let (phone, sender) = try makePhone(wire: phoneWire, nonce: nonce)
        let watchSender = try SyncCoordinator(plan: WFixture.plan(), sessionID: WFixture.id,
            preparation: DeterministicSyncTransport(channel: .preparation))
        let watchReceiver = try SyncReceiver(channel: .mirror(instance: WFixture.uuid(31)), sessionID: WFixture.id,
            planVersion: WFixture.version, store: FaultInjectingDocumentStore(disk: .init()))
        let watch = WorkoutMirrorBinding(wire: watchWire, coordinator: watchSender, receiver: watchReceiver,
                                        watchController: r.controller, clock: { r.now })
        watchWire.deliver(try #require(phoneWire.submitted.last))
        phoneWire.deliver(try #require(watchWire.submitted.last))
        #expect(sender.mirrorDataStatus == .aligned)
        #expect(watchSender.mirrorDataStatus == .aligned)
        let id = MessageID(WFixture.uuid(32))
        #expect(try sender.sendCommand(.pause, id: id) == .awaitingAcknowledgement(id))
        // HealthKit 底层发送已成功，但远端尚未执行，也没有回执。
        #expect(sender.deliveries[id] == .awaitingAcknowledgement(id))
        phone.markDataNotUpdated()
        #expect(sender.mirrorDataStatus == .notUpdated)
        watch.disconnect()
    }
    @Test func newInstanceRetiresOldDeliveryAndRejectsOldSnapshot() async throws {
        let r = try WorkoutRig(); try await r.start()
        let wire = FakeWorkoutMirrorChannel(), first = WFixture.uuid(40), second = WFixture.uuid(41)
        let (binding, sender) = try makePhone(wire: wire, nonce: first)
        wire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: first, revision: 1,
            journal: r.controller.journal, lastHeartRate: nil)))
        let id = MessageID(WFixture.uuid(42))
        _ = try sender.sendCommand(.pause, id: id)
        wire.disconnect()
        #expect(sender.mirrorDataStatus == .disconnected)
        #expect(sender.retiredDeliveries[id] == .awaitingAcknowledgement(id))
        let freshWire = FakeWorkoutMirrorChannel()
        let receiver = try SyncReceiver(channel: .mirror(instance: second), sessionID: WFixture.id,
            planVersion: WFixture.version, store: FaultInjectingDocumentStore(disk: .init()))
        let fresh = WorkoutMirrorBinding(wire: freshWire, coordinator: sender, receiver: receiver)
        fresh.beginPhoneHandshake(instance: second)
        freshWire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: first, revision: 2,
            journal: r.controller.journal, lastHeartRate: nil)))
        #expect(sender.remoteState == nil)
        freshWire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: second, revision: 1,
            journal: r.controller.journal, lastHeartRate: nil)))
        #expect(sender.mirrorDataStatus == .aligned)
        #expect(freshWire.submitted.count == 1) // 仅握手消息；不重放旧暂停命令
        let oldReply = SyncPacket(channel: .mirror(instance: first), sequence: 1,
            message: try DeviceMessage(id: id, sessionID: WFixture.id, planVersion: WFixture.version,
                payload: .receipt(replyTo: id, result: .applied)))
        wire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.packet(oldReply)))
        #expect(sender.retiredDeliveries[id] == .awaitingAcknowledgement(id))
        binding.disconnect(); fresh.disconnect()
    }
    @Test func wrongIdentitySnapshotCannotAlign() async throws {
        let r = try WorkoutRig(); try await r.controller.start(id: SessionID(WFixture.uuid(99)), at: WFixture.at(0))
        let wire = FakeWorkoutMirrorChannel(), nonce = WFixture.uuid(50)
        let (binding, sender) = try makePhone(wire: wire, nonce: nonce)
        wire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: nonce, revision: 1,
            journal: r.controller.journal, lastHeartRate: nil)))
        #expect(sender.mirrorDataStatus != .aligned)
        #expect(sender.remoteState == nil)
        #expect(binding.lastIssue != nil)
    }
    @Test func disconnectedTransportHasNoOfflineQueue() throws {
        let wire = FakeWorkoutMirrorChannel(), nonce = WFixture.uuid(60)
        wire.disconnect()
        let transport = WorkoutMirrorTransport(instance: nonce, wire: wire)
        let packet = SyncPacket(channel: transport.channel, sequence: 1,
            message: try DeviceMessage(id: MessageID(WFixture.uuid(61)), sessionID: WFixture.id,
                planVersion: WFixture.version, payload: .command(.confirmEnd)))
        var result: SyncTransportResult?
        transport.send(packet) { result = $0 }
        if case .notSent = result {} else { Issue.record("离线必须明确未发送") }
        #expect(wire.submitted.isEmpty)
        wire.isReachable = true
        #expect(wire.submitted.isEmpty)
    }
}

@MainActor struct G02PhoneLiveTests {
    @Test("G02 iPhone 训练页无阶段切换入口；结束两步确认与取消保持原状态")
    func phoneControlsExcludeStageSwitchAndEndRequiresConfirmation() async throws {
        let rig = try WorkoutRig(); try await rig.start(); rig.prove(10)
        try rig.controller.checkpoint(at: WFixture.at(10))
        let wire = FakeWorkoutMirrorChannel(), nonce = UUID()
        let (binding, sender) = try WorkoutMirrorTests().makePhone(wire: wire, nonce: nonce)
        let model = PhoneLiveWorkout(); model.attach(binding, coordinator: sender)
        wire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: nonce, revision: 1,
            journal: rig.controller.journal, lastHeartRate: nil)))
        #expect(model.controls == [.pause, .requestEnd])
        #expect(PhoneLiveWorkout.Control.allCases == [.pause, .resume, .requestEnd])
        let count = wire.submitted.count
        model.perform(.requestEnd)
        #expect(model.endConfirmation)
        #expect(wire.submitted.count == count)
        model.cancelEnd()
        #expect(model.state?.timing == .running)
        #expect(wire.submitted.count == count)
        model.perform(.requestEnd); model.confirmEnd()
        #expect(wire.submitted.count == count + 1)
        let frame = try JSONDecoder().decode(WorkoutMirrorFrame.self, from: #require(wire.submitted.last))
        if case .packet(let packet) = frame { #expect(packet.message.payload == .command(.confirmEnd)) }
        else { Issue.record("第二步必须发送 confirmEnd") }
        #expect(model.state?.phase == .active) // 不乐观结束。
    }
    @Test("G02 断连暂停/结束不排队，重连只握手不自动执行；心率保留时间并标未更新")
    func phoneDisconnectedCommandsNeverReplay() async throws {
        let rig = try WorkoutRig(); try await rig.start(); rig.prove(10)
        try rig.controller.checkpoint(at: WFixture.at(10))
        let wire = FakeWorkoutMirrorChannel(), nonce = UUID()
        let (binding, sender) = try WorkoutMirrorTests().makePhone(wire: wire, nonce: nonce)
        let model = PhoneLiveWorkout(); model.attach(binding, coordinator: sender)
        let sample = try HeartRateSample(timestamp: WFixture.at(9), beatsPerMinute: 123)
        wire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: nonce, revision: 1,
            journal: rig.controller.journal, lastHeartRate: sample)))
        #expect(model.heartRate == sample)
        wire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: nonce, revision: 2,
            journal: rig.controller.journal, lastHeartRate: sample)))
        #expect(model.heartRateNotice == "心率未更新")
        binding.markDataNotUpdated()
        #expect(model.heartRateNotice == "心率未更新")
        model.perform(.requestEnd)
        wire.disconnect()
        let before = wire.submitted.count
        model.perform(.pause); model.confirmEnd(); model.perform(.requestEnd)
        #expect(wire.submitted.count == before)
        #expect(model.notice?.contains("手表") == true)
        #expect(model.heartRateNotice.contains("未更新"))
        let fresh = FakeWorkoutMirrorChannel(), freshNonce = UUID()
        let receiver = try SyncReceiver(channel: .mirror(instance: freshNonce), sessionID: WFixture.id,
            planVersion: WFixture.version, store: FaultInjectingDocumentStore(disk: .init()))
        let next = WorkoutMirrorBinding(wire: fresh, coordinator: sender, receiver: receiver)
        model.attach(next, coordinator: sender); next.beginPhoneHandshake(instance: freshNonce)
        fresh.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: freshNonce, revision: 1,
            journal: rig.controller.journal, lastHeartRate: sample)))
        #expect(fresh.submitted.count == 1)
        #expect(model.state?.timing == .running)
        #expect(!model.endConfirmation)
    }
    @Test("G02 暂停镜像允许继续，取消结束不解除暂停")
    func pausedPhoneCancelsEndWithoutResume() async throws {
        let rig = try WorkoutRig(); try await rig.start(); rig.prove(10)
        try await rig.controller.pause(at: WFixture.at(10))
        let wire = FakeWorkoutMirrorChannel(), nonce = UUID()
        let (binding, sender) = try WorkoutMirrorTests().makePhone(wire: wire, nonce: nonce)
        let model = PhoneLiveWorkout(); model.attach(binding, coordinator: sender)
        wire.deliver(try JSONEncoder().encode(WorkoutMirrorFrame.snapshot(instance: nonce, revision: 1,
            journal: rig.controller.journal, lastHeartRate: nil)))
        #expect(model.controls == [.resume, .requestEnd])
        model.perform(.requestEnd); model.cancelEnd()
        #expect(model.state?.timing == .paused)
        #expect(wire.submitted.count == 1)
        model.perform(.resume)
        #expect(wire.submitted.count == 2)
        #expect(model.state?.timing == .paused)
    }
}
