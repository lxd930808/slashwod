import Foundation
import Testing
import SlashWODCore
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport

@MainActor struct WorkoutMirrorTests {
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
        // The raw HK send succeeded, but no remote execution/receipt occurred.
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
        #expect(freshWire.submitted.count == 1) // hello only; never replay old pause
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
