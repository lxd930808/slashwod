import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport
import Testing

@Suite("T20 Watch → iPhone 完整记录交付") @MainActor
struct RecordDeliveryTests {
    @Test("049 轮次经过出站箱重启、重复交付、补记和健康状态更新仍完整，冲突不能替换")
    func roundDeliverySurvivesCopiesAndRestart() async throws {
        let rounds = [TrainingRound(part: .wod, timestamp: PFixture.start.addingTimeInterval(100))]
        let rig = try RecordDeliveryRig(rounds: rounds)
        let restarted = try TrainingRecordDelivery(store: FaultInjectingDocumentStore(disk: rig.outbox.disk), transport: rig.transport)
        #expect(restarted.items.first?.record.rounds == rounds)
        rig.transport.faults = [.duplicate]
        try restarted.retryPending(); try await rig.transport.deliver()
        let notes = TrainingNotes(strengthAndSkill: nil, wod: "虚构新补记", conditioning: nil)
        try rig.phone.saveNotes(notes, for: PFixture.id, expecting: rig.record.notes)
        try rig.phone.updateHealth(.needsAuthorization, for: PFixture.id)
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: rig.phoneStore.disk))
        #expect(reopened.snapshot().contents.trainings.count == 1)
        #expect(try reopened.durableRecord(id: PFixture.id)?.rounds == rounds)
        #expect(throws: PersistenceError.identityConflict(PFixture.id)) {
            try restarted.retain(PFixture.record(status: .saved))
        }
    }

    @Test("047 前台和可达事件重叠时只发一次，回执丢失后再次事件补发幂等")
    func overlappingTriggersAndLostReceiptRetry() async throws {
        let rig = try RecordDeliveryRig()
        rig.transport.faults = [.replyLost]
        try rig.delivery.retryPending()
        try rig.delivery.retryPending(retaining: [rig.record])
        try rig.delivery.retry(PFixture.id)
        #expect(rig.transport.submitted.count == 1)
        try await rig.transport.deliver()
        #expect(rig.delivery.pendingItems.count == 1)
        try rig.delivery.retryPending()
        #expect(rig.transport.submitted.count == 2)
        try await rig.transport.deliver()
        #expect(rig.delivery.pendingItems.isEmpty)
        #expect(rig.phone.snapshot().contents.trainings.count == 1)
        try rig.delivery.retryPending(retaining: [rig.record])
        #expect(rig.transport.submitted.count == 2)
    }

    @Test("047 重启可只从旧出站箱补发 awaiting；不依赖当前课表或当前 journal")
    func pendingOutboxSurvivesWithoutCurrentRecord() async throws {
        let rig = try RecordDeliveryRig()
        try rig.delivery.retry(PFixture.id)
        rig.transport.disconnect()
        let restarted = try TrainingRecordDelivery(store: FaultInjectingDocumentStore(disk: rig.outbox.disk), transport: rig.transport)
        #expect(restarted.pendingItems.count == 1)
        try restarted.retryPending()
        #expect(rig.transport.submitted.count == 1)
        rig.transport.reconnect()
        try restarted.retryPending()
        try await rig.transport.deliver()
        #expect(restarted.pendingItems.isEmpty)
        #expect(rig.phone.snapshot().contents.trainings.count == 1)
    }

    @Test("047 本地已保存但还未发送的记录在离线时入账，可达后自动交付")
    func neverRequestedRecordWaitsForReachability() async throws {
        let rig = try RecordDeliveryRig()
        rig.transport.disconnect()
        try rig.delivery.retryPending(retaining: [rig.record])
        #expect(rig.delivery.items.first?.status == .notRequested)
        #expect(rig.transport.submitted.isEmpty)
        rig.transport.reconnect()
        try rig.delivery.retryPending()
        try await rig.transport.deliver()
        #expect(rig.delivery.items.first?.status == .acknowledged)
    }

    @Test("047 单条入账失败不阻断其他旧记录交付，失败项仍可下次补齐")
    func oneRetentionFailureDoesNotBlockOtherRecords() async throws {
        let rig = try RecordDeliveryRig()
        let second = try PFixture.record(id: SessionID(UUID()), status: .saved)
        rig.outbox.writes = [.fail]
        #expect(throws: PersistenceError.self) {
            try rig.delivery.retryPending(retaining: [second, rig.record])
        }
        #expect(rig.transport.submitted.count == 1)
        try await rig.transport.deliver()
        #expect(rig.delivery.items.first?.status == .acknowledged)
        rig.transport.disconnect()
        try rig.delivery.retryPending(retaining: [second])
        #expect(rig.delivery.pendingItems.map(\.id) == [second.id])
    }

    @Test("047 手机已收到后回执丢失，再删除记录，重启补发不会复活")
    func automaticRedeliveryDoesNotResurrectDeletedRecord() async throws {
        let rig = try RecordDeliveryRig()
        rig.transport.faults = [.replyLost]
        try rig.delivery.retryPending()
        try await rig.transport.deliver()
        try rig.phone.deleteTraining(id: PFixture.id, status: .notApplicable)
        let receiver = try rig.receiverAfterRestart()
        rig.transport.receiver = { try receiver.receiveRecord($0, repository: rig.phone) }
        let restarted = try TrainingRecordDelivery(store: FaultInjectingDocumentStore(disk: rig.outbox.disk), transport: rig.transport)
        try restarted.retryPending()
        try await rig.transport.deliver()
        #expect(restarted.pendingItems.isEmpty)
        #expect(rig.phone.snapshot().contents.trainings.isEmpty)
        #expect(rig.phone.snapshot().contents.deletedTrainings.map(\.id) == [PFixture.id])
    }

    @Test("047 旧版本已入账但未送达记录，重启后生命周期补发无需再次 retain 成功")
    func retainedRecordResendsOnLifecycleRetry() async throws {
        let rig = try RecordDeliveryRig()
        rig.transport.disconnect()
        try rig.delivery.retry(PFixture.id)
        let restarted = try TrainingRecordDelivery(store: FaultInjectingDocumentStore(disk: rig.outbox.disk), transport: rig.transport)
        rig.transport.reconnect()
        try restarted.retryPending(retaining: [rig.record])
        #expect(rig.transport.submitted.count == 1, "已有出站记录也须补发")
        guard rig.transport.inFlightCount > 0 else { return }
        try await rig.transport.deliver()
        #expect(restarted.items.first?.status == .acknowledged)
        #expect(rig.phone.snapshot().contents.trainings.count == 1)
    }

    @Test("成功落盘：匹配 applied 回执后 Watch 才显示已同步，完整曲线分段与快照不丢失")
    func successfulDeliveryIsDurableBeforeAcknowledgement() async throws {
        let rig = try RecordDeliveryRig()
        try rig.delivery.retry(PFixture.id)
        #expect(rig.delivery.items.first?.status != .acknowledged)
        #expect(rig.phone.snapshot().contents.trainings.isEmpty)
        try await rig.transport.deliver()
        #expect(rig.delivery.items.first?.status == .acknowledged)
        let received = try #require(try rig.phone.durableRecord(id: PFixture.id))
        #expect(received == (try rig.record.deliveryCopy(localSave: .saved, phoneSync: .acknowledged)))
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: rig.phoneStore.disk))
        #expect(reopened.snapshot().contents.trainings == [received])
    }

    @Test("重复幂等：重复包、回执丢失后的新消息及重启都只有一条训练，手机补记不被覆盖")
    func duplicateDeliveryIsIdempotentAcrossRestartAndNotes() async throws {
        let rig = try RecordDeliveryRig()
        rig.transport.faults = [.duplicate]
        try rig.delivery.retry(PFixture.id)
        try await rig.transport.deliver()
        #expect(rig.phone.snapshot().contents.trainings.count == 1)
        let packet = try #require(rig.transport.submitted.first)
        let notes = TrainingNotes(strengthAndSkill: "手机后来补记", wod: nil, conditioning: nil)
        try rig.phone.saveNotes(notes, for: PFixture.id, expecting: rig.record.notes)
        let restarted = try rig.receiverAfterRestart()
        let repeated = SyncPacket(channel: .preparation, sequence: 1, message: try DeviceMessage(id: MessageID(UUID()),
            sessionID: PFixture.id, planVersion: PFixture.version, payload: packet.message.payload))
        #expect(try restarted.receiveRecord(repeated, repository: rig.phone) != nil)
        #expect(rig.phone.snapshot().contents.trainings.count == 1)
        #expect(try rig.phone.durableRecord(id: PFixture.id)?.notes == notes)
        try rig.phone.deleteTraining(id: PFixture.id, status: .notApplicable)
        _ = try restarted.receiveRecord(repeated, repository: rig.phone)
        #expect(rig.phone.snapshot().contents.trainings.isEmpty)
    }

    @Test("失败保留可重试：手机落盘失败不回成功，Watch 重启仍有完整记录并可主动重试")
    func failedPhoneSaveRetainsRecordAndCanRetryAfterRestart() async throws {
        let rig = try RecordDeliveryRig()
        rig.phoneStore.writes = [.fail, .fail]
        try rig.delivery.retry(PFixture.id)
        await #expect(throws: (any Error).self) { try await rig.transport.deliver() }
        #expect(rig.delivery.items.first?.status != .acknowledged)
        let restarted = try TrainingRecordDelivery(store: FaultInjectingDocumentStore(disk: rig.outbox.disk), transport: rig.transport)
        #expect(restarted.items.first?.record == rig.record)
        #expect(rig.transport.submitted.count == 1) // 初始化不偷偷重发。
        try restarted.retry(PFixture.id)
        try await rig.transport.deliver()
        #expect(restarted.items.first?.status == .acknowledged)
        #expect(rig.phone.snapshot().contents.trainings.count == 1)
    }

    @Test("传输自身不重放：断连与回执丢失保留待确认，显式重试仍幂等")
    func disconnectAndLostReceiptNeverClaimSuccess() async throws {
        let rig = try RecordDeliveryRig()
        rig.transport.disconnect()
        try rig.delivery.retry(PFixture.id)
        #expect(rig.delivery.items.first?.status != .acknowledged)
        #expect(rig.transport.submitted.isEmpty)
        rig.transport.reconnect()
        #expect(rig.transport.submitted.isEmpty)
        rig.transport.faults = [.replyLost]
        try rig.delivery.retry(PFixture.id)
        try await rig.transport.deliver()
        #expect(rig.delivery.items.first?.status != .acknowledged)
        #expect(try rig.phone.durableRecord(id: PFixture.id)?.localSave == .saved)
        try rig.delivery.retry(PFixture.id)
        try await rig.transport.deliver()
        #expect(rig.delivery.items.first?.status == .acknowledged)
        #expect(rig.phone.snapshot().contents.trainings.count == 1)
    }

    @Test("伪造或不匹配回执不能冒报同步；确认状态落盘失败也可重试")
    func wrongReceiptAndFailedAcknowledgementPersistenceStayPending() async throws {
        let rig = try RecordDeliveryRig()
        try rig.delivery.retry(PFixture.id)
        let packet = try #require(rig.transport.submitted.first)
        let wrong = SyncPacket(channel: packet.channel, sequence: packet.sequence + 1,
            message: try DeviceMessage(id: MessageID(UUID()), sessionID: PFixture.id, planVersion: PFixture.version,
                payload: .receipt(replyTo: packet.message.id, result: .applied)))
        rig.transport.injectReply(wrong)
        #expect(rig.delivery.items.first?.status != .acknowledged)
        rig.outbox.writes = [.fail]
        try await rig.transport.deliver()
        #expect(rig.delivery.items.first?.status != .acknowledged)
        #expect(rig.delivery.issue != nil)
        try rig.delivery.retry(PFixture.id)
        try await rig.transport.deliver()
        #expect(rig.delivery.items.first?.status == .acknowledged)
    }

    @Test("中断记录同样交付，健康不适用且保持最后可靠截止、不补未知尾部")
    func interruptedRecordDeliversWithHealthNotApplicable() async throws {
        let rig = try RecordDeliveryRig(interrupted: true)
        try rig.delivery.retry(PFixture.id)
        try await rig.transport.deliver()
        let received = try #require(try rig.phone.durableRecord(id: PFixture.id))
        #expect(received.healthWrite == .notApplicable)
        #expect(received.endedAt == nil && received.recordedThrough == PFixture.end)
        #expect(received.isDataIncomplete)
        #expect(rig.delivery.items.first?.status == .acknowledged)
    }

    @Test("待交付快照写失败不发送；历史多条记录独立保留，后续健康更新不修改重试 payload")
    func retentionFailureAndMultipleRecordsKeepIndependentSnapshots() async throws {
        let rig = try RecordDeliveryRig()
        let second = try PFixture.record(id: SessionID(UUID()), status: .saved)
        rig.outbox.writes = [.fail]
        #expect(throws: PersistenceError.self) { try rig.delivery.retain(second) }
        #expect(rig.transport.submitted.isEmpty)
        #expect(rig.delivery.items.count == 1)
        try rig.delivery.retain(second)
        #expect(rig.delivery.items.count == 2)
        let later = try PFixture.record(status: .saved, conclusion: .ended(at: PFixture.end, health: .saved(HealthWorkoutID(UUID()))))
        #expect(try rig.delivery.retain(later) == false)
        #expect(rig.delivery.items.first?.record == rig.record)
        let restarted = try TrainingRecordDelivery(store: FaultInjectingDocumentStore(disk: rig.outbox.disk), transport: rig.transport)
        #expect(restarted.items.map(\.id) == [PFixture.id, second.id])
    }

    @Test("同身份不同完整记录拒绝，不覆盖首条结果；错误会话不会得到 applied")
    func conflictingRecordAndWrongSessionAreRejected() async throws {
        let rig = try RecordDeliveryRig()
        try rig.delivery.retry(PFixture.id)
        try await rig.transport.deliver()
        let conflict = try rig.record.deliveryCopy(localSave: .saved, phoneSync: .notRequested,
            notes: TrainingNotes(strengthAndSkill: nil, wod: "冲突内容", conditioning: nil))
        let packet = SyncPacket(channel: .preparation, sequence: 1, message: try DeviceMessage(id: MessageID(UUID()),
            sessionID: PFixture.id, planVersion: PFixture.version, payload: .record(conflict)))
        let reply = try #require(try rig.receiver.receiveRecord(packet, repository: rig.phone))
        if case .receipt(_, .rejected) = reply.message.payload {} else { Issue.record("冲突必须拒绝") }
        let other = try SyncReceiver(channel: .preparation, sessionID: SessionID(UUID()), planVersion: PFixture.version, store: PFixture.fake())
        #expect(throws: SyncError.identityMismatch) { try other.receiveRecord(packet, repository: rig.phone) }
        #expect(rig.phone.snapshot().contents.trainings.count == 1)
    }

    @Test("手机回执账本写失败后以持久记录恢复，不覆盖补记、不重复 stage 记录")
    func inboxCommitFailureRecoversAfterNotesEdit() async throws {
        let rig = try RecordDeliveryRig()
        rig.inbox.writes = [.succeed, .fail]
        try rig.delivery.retry(PFixture.id)
        await #expect(throws: (any Error).self) { try await rig.transport.deliver() }
        let notes = TrainingNotes(strengthAndSkill: nil, wod: "保留手机补记", conditioning: nil)
        try rig.phone.saveNotes(notes, for: PFixture.id, expecting: rig.record.notes)
        let receiver = try rig.receiverAfterRestart()
        rig.transport.receiver = { try receiver.receiveRecord($0, repository: rig.phone) }
        try rig.delivery.retry(PFixture.id)
        try await rig.transport.deliver()
        #expect(rig.delivery.items.first?.status == .acknowledged)
        #expect(try rig.phone.durableRecord(id: PFixture.id)?.notes == notes)
    }
}

@MainActor private final class RecordDeliveryRig {
    let phoneStore = PFixture.fake()
    let inbox = PFixture.fake()
    let outbox = PFixture.fake()
    let transport = DeterministicSyncTransport(channel: .preparation)
    let phone: LocalTrainingRepository
    let receiver: SyncReceiver
    let delivery: TrainingRecordDelivery
    let record: TrainingRecord
    init(interrupted: Bool = false, rounds: [TrainingRound]? = nil) throws {
        phone = try PFixture.repository(phoneStore)
        record = try PFixture.record(status: .saved,
            conclusion: interrupted ? .interrupted(recordedThrough: PFixture.end) : .ended(at: PFixture.end, health: .notRequested), rounds: rounds)
        receiver = try SyncReceiver(channel: .preparation, sessionID: PFixture.id, planVersion: PFixture.version, store: inbox)
        delivery = try TrainingRecordDelivery(store: outbox, transport: transport)
        try delivery.retain(record)
        transport.receiver = { [receiver, phone] in try receiver.receiveRecord($0, repository: phone) }
    }
    func receiverAfterRestart() throws -> SyncReceiver {
        try SyncReceiver(channel: .preparation, sessionID: PFixture.id, planVersion: PFixture.version,
            store: FaultInjectingDocumentStore(disk: inbox.disk))
    }
}
