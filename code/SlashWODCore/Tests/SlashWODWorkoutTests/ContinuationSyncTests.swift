import Foundation
import Testing
import SlashWODCore
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport

@MainActor private final class ContinuationPhone {
    let disk = FaultInjectingDocumentStore.Disk()
    let repositoryDisk = FaultInjectingDocumentStore.Disk()
    let storage: FaultInjectingDocumentStore
    var association: PhoneSessionAssociation
    var repository: LocalTrainingRepository
    var receiverDisks: [SessionID: FaultInjectingDocumentStore.Disk] = [:]
    var recordDisks: [SessionID: FaultInjectingDocumentStore.Disk] = [:]
    var configured: PhoneSessionAssociation.Context?
    var configureFails = false
    init() throws {
        storage = FaultInjectingDocumentStore(disk: disk)
        association = try PhoneSessionAssociation(store: storage)
        repository = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: repositoryDisk), initialData: WFixture.initial)
        try association.establish(.init(plan: WFixture.plan(), session: WFixture.id))
    }
    func receiveRecord(_ packet: SyncPacket) throws -> SyncPacket? {
        let id = packet.message.sessionID
        let disk = recordDisks[id] ?? .init(); recordDisks[id] = disk
        return try SyncReceiver(channel: .preparation, sessionID: id, planVersion: packet.message.planVersion,
            store: FaultInjectingDocumentStore(disk: disk)).receiveRecord(packet, repository: repository)
    }
    func receive(_ packet: SyncPacket) throws -> SyncPacket? {
        if case .record = packet.message.payload { return try receiveRecord(packet) }
        let id = packet.message.sessionID
        let disk = receiverDisks[id] ?? .init(); receiverDisks[id] = disk
        let receiver = try SyncReceiver(channel: .preparation, sessionID: id, planVersion: packet.message.planVersion,
            store: FaultInjectingDocumentStore(disk: disk))
        return try receiver.receiveContinuation(packet, association: association, preservePrevious: { record in
            let previous = SyncPacket(channel: .preparation, sequence: packet.sequence,
                message: try DeviceMessage(id: packet.message.id, sessionID: record.id,
                    planVersion: record.startSnapshot.planVersion, payload: .record(record)))
            guard let reply = try self.receiveRecord(previous), case .receipt(_, .applied) = reply.message.payload else {
                throw PersistenceError.storageUnavailable
            }
        }, configure: { context in
            if self.configureFails { throw PersistenceError.storageUnavailable }
            self.configured = context
        })
    }
    func restart() throws {
        association = try PhoneSessionAssociation(store: FaultInjectingDocumentStore(disk: disk))
        repository = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: repositoryDisk), initialData: WFixture.initial)
        configured = association.current
    }
}

@MainActor struct ContinuationSyncTests {
    private func interrupted() async throws -> WorkoutRig {
        let r = try WorkoutRig(); try await r.start()
        r.device.emit(.heartRate(try HeartRateSample(timestamp: WFixture.at(5), beatsPerMinute: 130)))
        r.prove(10); try await r.controller.advance(to: .wod, at: WFixture.at(10))
        r.prove(20); try await r.controller.countRound(at: WFixture.at(20))
        r.prove(30); try r.controller.checkpoint(at: WFixture.at(30))
        r.now = WFixture.at(90); r.device.proof = nil
        r.device.emit(.failed(.anotherWorkoutStarted))
        try r.controller.preserveCompletion()
        return r
    }
    private func notice(_ r: WorkoutRig, id: Int = 501) throws -> InterruptedContinuation {
        try WorkoutContinuation.prepare(from: r.controller, currentSession: WFixture.id,
            acceptedPlan: WFixture.plan(), session: SessionID(WFixture.uuid(id)), at: WFixture.at(100))
    }
    @Test("AC-12：续练身份经 T06 确认，镜像对齐并回传新记录；旧记录独立可回看", arguments: [false, true])
    func continuationIdentityEnablesMirrorAndRecordWithoutCopyingProcessData(mirrorArrivesFirst: Bool) async throws {
        let old = try await interrupted(), phone = try ContinuationPhone()
        let notice = try notice(old)
        let transport = DeterministicSyncTransport(channel: .preparation)
        transport.receiver = { try phone.receive($0) }
        let delivery = try ContinuationDelivery(store: FaultInjectingDocumentStore(disk: .init()), transport: transport)
        try delivery.retain(notice); try delivery.retry()
        #expect(delivery.pendingCount == 1)
        if !mirrorArrivesFirst { try await transport.deliver() }
        let device = FakeWorkoutDevice()
        let store = try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init()))
        let next = try WorkoutController(plan: notice.plan, device: device, store: store, repository: old.repository,
            clock: { WFixture.at(120) })
        #expect(next.state.phase == .ready && next.state.id == nil)
        #expect(next.state.rounds.isEmpty)
        #expect(next.journal.heartRate.isEmpty && next.journal.energy.isEmpty)
        #expect(next.state.closedSegments.isEmpty && next.state.pauses.isEmpty)
        #expect(device.effects.isEmpty) // 接收通知／建立关联不能自动开始。
        try await next.selectStart(.wod, at: WFixture.at(99))
        try await next.start(id: notice.session, at: WFixture.at(100))
        device.proof = WorkoutEvidence(identity: WorkoutIdentity(id: notice.session, version: notice.plan.version,
            startedAt: WFixture.at(100)), timing: .running, through: WFixture.at(120))
        let phoneWire = FakeWorkoutMirrorChannel(), watchWire = FakeWorkoutMirrorChannel()
        let watchSender = try SyncCoordinator(plan: notice.plan, sessionID: notice.session, preparation: transport)
        let watchMirror = try WorkoutMirrorBinding(wire: watchWire, coordinator: watchSender,
            receiver: SyncReceiver(channel: .mirror(instance: UUID()), sessionID: notice.session, planVersion: notice.plan.version,
                store: FaultInjectingDocumentStore(disk: .init())), watchController: next, clock: { WFixture.at(120) })
        if mirrorArrivesFirst {
            let staleSender = try SyncCoordinator(plan: notice.plan, sessionID: WFixture.id, preparation: transport)
            let stale = try WorkoutMirrorBinding(wire: phoneWire, coordinator: staleSender,
                receiver: SyncReceiver(channel: .mirror(instance: UUID()), sessionID: WFixture.id, planVersion: notice.plan.version,
                    store: FaultInjectingDocumentStore(disk: .init())))
            stale.beginPhoneHandshake()
            watchWire.deliver(try #require(phoneWire.submitted.last))
            phoneWire.deliver(try #require(watchWire.submitted.last))
            #expect(staleSender.remoteState == nil) // 陌生新身份仍必须拒绝，不能从快照推断关联。
            stale.disconnect()
            try await transport.deliver()
        }
        #expect(delivery.pendingCount == 0 && phone.configured?.session == notice.session)
        let phoneSender = try SyncCoordinator(plan: notice.plan, sessionID: #require(phone.configured?.session), preparation: transport)
        let phoneMirror = try WorkoutMirrorBinding(wire: phoneWire, coordinator: phoneSender,
            receiver: SyncReceiver(channel: .mirror(instance: UUID()), sessionID: notice.session, planVersion: notice.plan.version,
                store: FaultInjectingDocumentStore(disk: .init())))
        phoneMirror.beginPhoneHandshake()
        watchWire.deliver(try #require(phoneWire.submitted.last))
        phoneWire.deliver(try #require(watchWire.submitted.last))
        #expect(phoneSender.mirrorDataStatus == .aligned)
        #expect(phoneSender.remoteState?.id == notice.session)
        try await next.requestEnd(at: WFixture.at(120)); try await next.confirmEnd(at: WFixture.at(120))
        let record = try #require(try next.completedRecord())
        let records = try TrainingRecordDelivery(store: FaultInjectingDocumentStore(disk: .init()), transport: transport)
        try records.retain(record); try records.retry(record.id); try await transport.deliver()
        #expect(records.items.first?.status == .acknowledged)
        try phone.restart()
        let saved = try #require(try phone.repository.durableRecord(id: notice.session))
        let previous = try #require(try phone.repository.durableRecord(id: notice.previous.id))
        #expect(saved.startedAt == WFixture.at(100) && saved.recordedThrough == WFixture.at(120))
        #expect(saved.heartRate.samples.isEmpty && saved.pauses.isEmpty)
        #expect(saved.segments.count == 1 && saved.segments.first?.part == .wod)
        #expect(saved.segments.reduce(0) { $0 + $1.totalDuration(excluding: saved.pauses) } == 20)
        #expect(previous.rounds == [TrainingRound(part: .wod, timestamp: WFixture.at(20))])
        #expect(saved.rounds == nil)
        #expect(previous.heartRate.samples.count == 1 && previous.segments.count == 2)
        #expect(previous.recordedThrough == WFixture.at(30) && previous.conclusion.isInterrupted)
        #expect(previous.conclusion.healthWrite == .notApplicable)
        #expect(try old.repository.durableRecord(id: notice.previous.id)?.segments == previous.segments)
        watchMirror.disconnect(); phoneMirror.disconnect()
    }
    @Test("回执丢失、断连及重启保留待确认，重复通知不倒退手机身份")
    func lostReceiptRestartAndDuplicateRemainHonest() async throws {
        let old = try await interrupted(), phone = try ContinuationPhone(), notice = try notice(old)
        let transport = DeterministicSyncTransport(channel: .preparation)
        transport.receiver = { try phone.receive($0) }
        let disk = FaultInjectingDocumentStore.Disk()
        var delivery = try ContinuationDelivery(store: FaultInjectingDocumentStore(disk: disk), transport: transport)
        try delivery.retain(notice)
        transport.disconnect(); try delivery.retry()
        #expect(delivery.pendingCount == 1 && transport.submitted.isEmpty)
        transport.reconnect(); transport.faults = [.replyLost]
        try delivery.retry(); try await transport.deliver()
        #expect(phone.association.current?.session == notice.session && delivery.pendingCount == 1)
        try phone.restart()
        delivery = try ContinuationDelivery(store: FaultInjectingDocumentStore(disk: disk), transport: transport)
        #expect(delivery.pendingCount == 1)
        transport.faults = [.duplicate]; try delivery.retry(); try await transport.deliver()
        #expect(delivery.pendingCount == 0)
        #expect(phone.repository.snapshot().contents.trainings.count == 1)
        let newer = PhoneSessionAssociation.Context(plan: try WFixture.plan(), session: SessionID(WFixture.uuid(599)))
        try phone.association.establish(newer); phone.configured = newer
        _ = try phone.receive(#require(transport.submitted.first))
        #expect(phone.configured == newer && phone.association.current == newer)
        #expect(throws: SyncError.identityMismatch) {
            try phone.association.establish(.init(plan: WFixture.plan(), session: notice.previous.id))
        }
    }
    @Test("只允许当前中断的直接续练，拒绝历史、重复另开、未同步和正常结束")
    func arbitraryHistoryAndUnsyncedPlanCannotCreateContinuation() async throws {
        let old = try await interrupted(), phone = try ContinuationPhone(), notice = try notice(old)
        try phone.association.establish(.init(plan: WFixture.plan(), session: SessionID(WFixture.uuid(599))))
        #expect(throws: SyncError.identityMismatch) { try phone.association.accept(notice) { _ in Issue.record("不能保存任意历史") } }
        #expect(throws: SessionRejection.noInterruptedSession) {
            try WorkoutContinuation.prepare(from: old.controller, currentSession: SessionID(WFixture.uuid(599)),
                acceptedPlan: WFixture.plan(), session: notice.session, at: WFixture.at(100))
        }
        #expect(throws: SessionRejection.planNotConfirmed) {
            try WorkoutContinuation.prepare(from: old.controller, currentSession: WFixture.id,
                acceptedPlan: nil, session: notice.session, at: WFixture.at(100))
        }
        let currentPhone = try ContinuationPhone()
        try currentPhone.association.accept(notice) { _ in }
        #expect(throws: SyncError.identityMismatch) { try currentPhone.association.accept(self.notice(old, id: 502)) { _ in } }
        let unverified = try WorkoutContinuation.plan(from: old.controller, acceptedPlan: nil, at: WFixture.at(100))
        #expect(throws: SyncError.identityMismatch) {
            try InterruptedContinuation(previous: notice.previous, session: notice.session, plan: unverified)
        }
        let normal = try WorkoutRig(); try await normal.start(); normal.prove(20)
        try await normal.controller.requestEnd(at: WFixture.at(20)); try await normal.controller.confirmEnd(at: WFixture.at(20))
        #expect(throws: SessionRejection.noInterruptedSession) {
            try WorkoutContinuation.plan(from: normal.controller, acceptedPlan: WFixture.plan(), at: WFixture.at(30))
        }
    }
    @Test("旧记录或关联落盘失败不回成功，落盘后绑定失败可幂等补完", arguments: [0, 1, 2])
    func persistenceAndConfigurationFailureCanRetryWithoutFalseAcknowledgement(stage: Int) async throws {
        let old = try await interrupted(), phone = try ContinuationPhone(), notice = try notice(old)
        let transport = DeterministicSyncTransport(channel: .preparation)
        transport.receiver = { try phone.receive($0) }
        let delivery = try ContinuationDelivery(store: FaultInjectingDocumentStore(disk: .init()), transport: transport)
        if stage == 0 { phone.recordDisks[notice.previous.id] = .init(bytes: Data("invalid".utf8)) }
        if stage == 1 { phone.storage.writes = [.fail] }
        if stage == 2 { phone.configureFails = true }
        try delivery.retain(notice); try delivery.retry()
        await #expect(throws: (any Error).self) { try await transport.deliver() }
        #expect(delivery.pendingCount == 1)
        if stage < 2 { #expect(phone.association.current?.session == notice.previous.id) }
        if stage == 0 { phone.recordDisks[notice.previous.id] = .init() }
        phone.configureFails = false
        try delivery.retry(); try await transport.deliver()
        #expect(delivery.pendingCount == 0 && phone.configured?.session == notice.session)
        #expect(phone.repository.snapshot().contents.trainings.count == 1)
    }
    @Test("连续两次中断离线续练按身份链交付，旧关联不阻塞其他课表")
    func chainedOfflineContinuationsDeliverInOrder() async throws {
        let old = try await interrupted(), phone = try ContinuationPhone(), first = try notice(old)
        let nextDevice = FakeWorkoutDevice()
        let next = try WorkoutController(plan: first.plan, device: nextDevice,
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init())), repository: old.repository,
            clock: { WFixture.at(120) })
        try await next.start(id: first.session, at: WFixture.at(100))
        nextDevice.proof = WorkoutEvidence(identity: WorkoutIdentity(id: first.session, version: first.plan.version,
            startedAt: WFixture.at(100)), timing: .running, through: WFixture.at(120))
        try next.checkpoint(at: WFixture.at(120)); nextDevice.emit(.failed(.anotherWorkoutStarted))
        let second = try WorkoutContinuation.prepare(from: next, currentSession: first.session, acceptedPlan: first.plan,
            session: SessionID(WFixture.uuid(502)), at: WFixture.at(130))
        let transport = DeterministicSyncTransport(channel: .preparation)
        transport.receiver = { try phone.receive($0) }
        let disk = FaultInjectingDocumentStore.Disk()
        var delivery = try ContinuationDelivery(store: FaultInjectingDocumentStore(disk: disk), transport: transport)
        try delivery.retain(first); try delivery.retain(second)
        transport.disconnect(); try delivery.retry()
        delivery = try ContinuationDelivery(store: FaultInjectingDocumentStore(disk: disk), transport: transport)
        transport.reconnect(); try delivery.retry()
        #expect(transport.submitted.count == 1)
        try await transport.deliver()
        #expect(transport.submitted.count == 2 && phone.configured?.session == first.session)
        try await transport.deliver()
        #expect(phone.configured?.session == second.session && delivery.pendingCount == 0)
        _ = try phone.receive(#require(transport.submitted.first))
        #expect(phone.configured?.session == second.session)
        #expect(phone.repository.snapshot().contents.trainings.count == 2)

        // 未确认的旧链不能阻止另一课表／会话链的数据通知发出。
        let source = first.previous
        let unrelatedOld = try TrainingRecord(id: SessionID(WFixture.uuid(599)), startedAt: source.startedAt,
            conclusion: source.conclusion, segments: source.segments, pauses: source.pauses,
            heartRate: source.heartRate, activeEnergy: source.activeEnergy, startSnapshot: source.startSnapshot,
            notes: source.notes, localSave: .saved, phoneSync: .notRequested)
        let unrelated = try InterruptedContinuation(previous: unrelatedOld, session: SessionID(WFixture.uuid(600)), plan: first.plan)
        let mixed = try ContinuationDelivery(store: FaultInjectingDocumentStore(disk: .init()), transport: transport)
        try mixed.retain(first); try mixed.retain(second); try mixed.retain(unrelated)
        let count = transport.submitted.count
        try mixed.retry()
        #expect(transport.submitted.count == count + 2)
        #expect(transport.submitted.last?.message.sessionID == unrelated.session)

    }

    @Test("错误身份回执不确认；确认落盘失败后重启仍为待同步")
    func wrongReceiptAndAcknowledgementWriteFailureDoNotClaimSync() async throws {
        let old = try await interrupted(), phone = try ContinuationPhone(), notice = try notice(old)
        let transport = DeterministicSyncTransport(channel: .preparation)
        transport.receiver = { try phone.receive($0) }
        let disk = FaultInjectingDocumentStore.Disk()
        let storage = FaultInjectingDocumentStore(disk: disk)
        let delivery = try ContinuationDelivery(store: storage, transport: transport)
        try delivery.retain(notice); try delivery.retry()
        let packet = try #require(transport.submitted.last)
        transport.injectReply(SyncPacket(channel: packet.channel, sequence: packet.sequence,
            message: try DeviceMessage(id: packet.message.id, sessionID: notice.previous.id, planVersion: notice.plan.version,
                payload: .receipt(replyTo: packet.message.id, result: .applied))))
        #expect(delivery.pendingCount == 1)
        storage.writes = [.fail]
        try await transport.deliver()
        #expect(delivery.pendingCount == 1 && delivery.issue != nil)
        let reopened = try ContinuationDelivery(store: FaultInjectingDocumentStore(disk: disk), transport: transport)
        #expect(reopened.pendingCount == 1)
        try reopened.retry(); try await transport.deliver()
        #expect(reopened.pendingCount == 0)
    }

    @Test("旧手机镜像身份文件可迁移；两端生产入口接入 T06，历史页面没有续练入口")
    func legacyContextAndProductionWiring() throws {
        struct LegacyContext: Codable { let plan: ConfirmedPlan; let session: SessionID }
        let bytes = try JSONEncoder().encode(LegacyContext(plan: WFixture.plan(), session: WFixture.id))
        let association = try PhoneSessionAssociation(store: FaultInjectingDocumentStore(disk: .init(bytes: bytes)))
        #expect(association.current?.session == WFixture.id)
        let code = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let runtime = try String(contentsOf: code.appending(path: "SlashWODWatch/WatchWorkoutRuntime.swift"), encoding: .utf8)
        let phone = try String(contentsOf: code.appending(path: "SlashWOD/Capture/CaptureServices.swift"), encoding: .utf8)
        let app = try String(contentsOf: code.appending(path: "SlashWODWatch/SlashWODWatchApp.swift"), encoding: .utf8)
        #expect(runtime.contains("WorkoutContinuation.prepare(from: previous, currentSession: startID"))
        #expect(runtime.contains("try saveSlot(id, preparationSession: verifiedReceiver?.context.sessionID, notices: notices)"))
        #expect(runtime.contains("try store.save(WorkoutJournal(plan: plan))"))
        #expect(phone.contains("transport.receiveContinuation =") && phone.contains("receiver.receiveContinuation(packet"))
        #expect(app.contains("ContinuationDeliveryView"))
        let view = try String(contentsOf: code.appending(path: "SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutView.swift"), encoding: .utf8)
        #expect(view.contains("Button(\"沿用课表，接着练\", action: continueInterrupted)"))
    }

}
