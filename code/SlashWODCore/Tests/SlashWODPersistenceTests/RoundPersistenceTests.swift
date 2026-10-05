import Foundation
import Testing
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport

@MainActor @Suite("049 轮次持久化与备份兼容")
struct RoundPersistenceTests {
    @Test("轮次保留于保存重试、重启、备份恢复与重复导入")
    func roundsSurvivePersistenceAndBackup() throws {
        let rounds = [TrainingRound(part: .wod, timestamp: PFixture.start.addingTimeInterval(100)),
                      TrainingRound(part: .wod, timestamp: PFixture.end)]
        let store = PFixture.fake(), repository = try PFixture.repository(store)
        try repository.stage(PFixture.record(rounds: rounds)); try repository.retry(id: PFixture.id)
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(try reopened.durableRecord(id: PFixture.id)?.rounds == rounds)
        let bytes = try reopened.exportBackup()
        let restored = try PFixture.repository(PFixture.fake())
        _ = try restored.importBackup(bytes); _ = try restored.importBackup(bytes)
        #expect(restored.snapshot().contents.trainings.count == 1)
        #expect(try restored.durableRecord(id: PFixture.id)?.rounds == rounds)
    }

    @Test("旧记录缺少轮次字段时可读取、同步投影及备份，无需版本迁移")
    func oldRecordAndBackupRemainCompatible() throws {
        let old = try PFixture.record(status: .saved)
        let data = try JSONEncoder().encode(old)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["rounds"] == nil)
        let decoded = try JSONDecoder().decode(TrainingRecord.self, from: data)
        #expect(decoded.rounds == nil)
        #expect(try decoded.deliveryCopy(localSave: .saved, phoneSync: .acknowledged).rounds == nil)
        let bytes = try BackupService.export(BFixture.data(trainings: [old]))
        let repository = try PFixture.repository(PFixture.fake())
        _ = try repository.importBackup(bytes)
        #expect(try repository.durableRecord(id: PFixture.id)?.rounds == nil)
    }

    @Test("轮次记录拒绝越界、错误部分和倒序，不能通过解码绕过")
    func invalidRoundPayloadsAreRejected() throws {
        for rounds in [
            [TrainingRound(part: .strengthAndSkill, timestamp: PFixture.start)],
            [TrainingRound(part: .wod, timestamp: PFixture.end.addingTimeInterval(1))],
            [TrainingRound(part: .wod, timestamp: PFixture.end), TrainingRound(part: .wod, timestamp: PFixture.start)]
        ] {
            #expect(throws: ContractError.self) { try PFixture.record(rounds: rounds) }
            var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(PFixture.record())) as? [String: Any])
            object["rounds"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rounds))
            let bytes = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: ContractError.self) { try JSONDecoder().decode(TrainingRecord.self, from: bytes) }
        }
    }
}
