import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport
import Testing

@Suite("056 核对记录保存与交付") @MainActor struct StrengthLogPersistenceTests {
    func log() throws -> StrengthLog {
        let movement = try #require(MovementCatalog().movements.first { $0.chineseName == "后蹲" })
        let reference = try OneRepMaxReference(movement: movement.id, weight: Weight(value: 100, unit: .kg), source: .recorded(AbilityRecordID(UUID())))
        let entry = try StrengthLogEntry(movement: movement.id, weight: Weight(value: 80, unit: .kg), repetitions: RepetitionCount(5), sets: 5)
        return try StrengthLog(entries: [entry], references: [reference], confirmedAt: PFixture.end)
    }

    @Test("所有复制路径：stage/retry、补记、健康、手机同步确认与重启均保留力量核对")
    func copies() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let value = try log()
        let record = try PFixture.record(part: .strengthAndSkill).deliveryCopy(localSave: .notSaved, phoneSync: .notRequested, strengthLog: .some(value))
        try repository.stage(record)
        #expect(try repository.retry(id: record.id).strengthLog == value)
        try repository.saveNotes(TrainingNotes(strengthAndSkill: "补记", wod: nil, conditioning: nil), for: record.id, expecting: record.notes)
        #expect(try repository.durableRecord(id: record.id)?.strengthLog == value)
        try repository.updateHealth(.needsAuthorization, for: record.id)
        try repository.confirmPhoneDelivery(record.id)
        #expect(try repository.durableRecord(id: record.id)?.strengthLog == value)
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(reopened.snapshot().contents.trainings.first?.strengthLog == value)
        let pending = try PFixture.repository(PFixture.fake())
        try pending.stage(record)
        #expect(try pending.deferSave(id: record.id).strengthLog == value)
    }

    @Test("确认、乐观并发与写入失败原子性；nil清除且统计随之减少", arguments: [FaultInjectingDocumentStore.WriteOutcome.fail, .partialWrite])
    func saveAndClear(_ outcome: FaultInjectingDocumentStore.WriteOutcome) throws {
        let store = PFixture.fake(), repository = try PFixture.repository(store)
        try repository.stage(PFixture.record(part: .strengthAndSkill)); let original = try repository.retry(id: PFixture.id)
        let value = try log()
        store.writes = [outcome]
        #expect(throws: PersistenceError.self) { try repository.saveStrengthLog(value, for: original.id, expecting: nil) }
        #expect(try repository.durableRecord(id: original.id)?.strengthLog == nil)
        let saved = try repository.saveStrengthLog(value, for: original.id, expecting: nil)
        #expect(try RelativeVolume.calculate(try #require(saved.strengthLog)).total == 20)
        #expect(throws: PersistenceError.concurrentModification) { try repository.saveStrengthLog(nil, for: original.id, expecting: nil) }
        let day = try original.attributionDay(in: Calendar(identifier: .gregorian))
        let month = try YearMonth(year: day.year, month: day.month)
        #expect(try TrainingStatistics.relativeVolume(records: [saved], month: month, calendar: Calendar(identifier: .gregorian)).total == 20)
        let cleared = try repository.saveStrengthLog(nil, for: original.id, expecting: value)
        #expect(cleared.strengthLog == nil)
        #expect(try TrainingStatistics.relativeVolume(records: [cleared], month: month, calendar: Calendar(identifier: .gregorian)).total == nil)
        #expect(cleared.startSnapshot == original.startSnapshot && cleared.notes == original.notes)
    }

    @Test("未保存的训练不能核对；备份导出恢复保留参考、缺失和原始单位，删除后不复活")
    func backupAndDeletion() throws {
        let repository = try PFixture.repository(PFixture.fake())
        try repository.stage(PFixture.record(part: .strengthAndSkill))
        let base = try log()
        let front = try #require(MovementCatalog().movements.first { $0.chineseName == "前蹲" })
        let missing = try StrengthLogEntry(movement: front.id, weight: Weight(value: 100, unit: .lb), repetitions: RepetitionCount(5), sets: 3)
        let value = try StrengthLog(entries: base.entries + [missing], references: base.references, confirmedAt: base.confirmedAt)
        #expect(throws: PersistenceError.invalidSaveState) { try repository.saveStrengthLog(value, for: PFixture.id, expecting: nil) }
        try repository.retry(id: PFixture.id)
        let saved = try repository.saveStrengthLog(value, for: PFixture.id, expecting: nil)
        let bytes = try repository.exportBackup()
        let target = try PFixture.repository(PFixture.fake())
        _ = try target.importBackup(bytes)
        #expect(target.snapshot().contents.trainings.first?.strengthLog == saved.strengthLog)
        #expect(try RelativeVolume.calculate(try #require(target.snapshot().contents.trainings.first?.strengthLog)).total == 20)
        try target.deleteTraining(id: PFixture.id, status: .notApplicable)
        _ = try target.importBackup(bytes)
        #expect(target.snapshot().contents.trainings.isEmpty)
    }

    @Test("跳过力量的训练即使课表有力量文字也不能核对", arguments: [TrainingPart.wod, .conditioning])
    func skippedStrengthCannotBeConfirmed(_ part: TrainingPart) throws {
        let repository = try PFixture.repository(PFixture.fake())
        try repository.stage(PFixture.record(part: part))
        let record = try repository.retry(id: PFixture.id)
        #expect(!record.hasStrengthAndSkillSegment)
        #expect(!record.startSnapshot.content.strengthAndSkill.text.isEmpty)
        #expect(throws: PersistenceError.invalidSaveState) {
            try repository.saveStrengthLog(log(), for: record.id, expecting: nil)
        }
        #expect(try repository.durableRecord(id: record.id)?.strengthLog == nil)
    }

    @Test("Watch重交付与回执账本提交失败后恢复都保留手机核对；清除后不从Watch复活", arguments: [false, true])
    func redelivery(_ failReceipt: Bool) async throws {
        let repository = try PFixture.repository(PFixture.fake())
        let inbox = PFixture.fake()
        let receiver = try SyncReceiver(channel: .preparation, sessionID: PFixture.id, planVersion: PFixture.version, store: inbox)
        let record = try PFixture.record(status: .saved, part: .strengthAndSkill)
        func packet() throws -> SyncPacket {
            SyncPacket(channel: .preparation, sequence: 1, message: try DeviceMessage(id: MessageID(UUID()), sessionID: record.id,
                planVersion: PFixture.version, payload: .record(record)))
        }
        if failReceipt {
            inbox.writes = [.succeed, .fail]
            #expect(throws: PersistenceError.self) { try receiver.receiveRecord(packet(), repository: repository) }
        } else { _ = try receiver.receiveRecord(packet(), repository: repository) }
        let value = try log()
        try repository.saveStrengthLog(value, for: record.id, expecting: nil)
        let notes = TrainingNotes(strengthAndSkill: "手机修改", wod: nil, conditioning: nil)
        try repository.saveNotes(notes, for: record.id, expecting: record.notes)
        let restarted = try SyncReceiver(channel: .preparation, sessionID: record.id, planVersion: PFixture.version,
            store: FaultInjectingDocumentStore(disk: inbox.disk))
        _ = try restarted.receiveRecord(packet(), repository: repository)
        #expect(try repository.durableRecord(id: record.id)?.strengthLog == value)
        #expect(try repository.durableRecord(id: record.id)?.notes == notes)
        try repository.saveStrengthLog(nil, for: record.id, expecting: value)
        _ = try restarted.receiveRecord(packet(), repository: repository)
        #expect(try repository.durableRecord(id: record.id)?.strengthLog == nil)
    }
}
