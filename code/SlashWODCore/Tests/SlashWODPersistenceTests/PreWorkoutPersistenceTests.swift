import Foundation
import SlashWODCore
@testable import SlashWODPersistence
import SlashWODPersistenceTestSupport
import Testing

@MainActor @Suite("练前自评持久化与隐私") struct PreWorkoutPersistenceTests {
    @Test func versionOneWithoutCheckIns() throws {
        let bytes = try DocumentCodec.encode(PersistenceDocument(contents: PFixture.initial))
        var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var contents = try #require(json["contents"] as? [String: Any])
        contents.removeValue(forKey: "preWorkoutCheckIns")
        json["contents"] = contents
        let old = try DocumentCodec.decode(JSONSerialization.data(withJSONObject: json))
        #expect(old.version == 1)
        #expect(old.contents.preWorkoutCheckIns.isEmpty)
        let backup = try BackupService.decode(BackupService.export(old.contents))
        #expect(backup.contents.preWorkoutCheckIns.isEmpty)
        let snapshot = try PFixture.record().startSnapshot
        let encoded = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(TrainingStartSnapshot.self, from: encoded).preWorkoutCheckIn == nil)
    }

    @Test func localConfirmationWinsTimestampConflict() throws {
        let local = try PFixture.repository(PFixture.fake())
        let other = try PFixture.repository(PFixture.fake())
        try local.savePreWorkoutCheckIn(.okay, at: PFixture.start)
        try other.savePreWorkoutCheckIn(.great, at: PFixture.start)
        _ = try local.importBackup(other.exportBackup())
        #expect(local.snapshot().contents.preWorkoutCheckIns.map(\.feeling) == [.okay])
    }

    @Test func failedSaveAndLateDelivery() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let start = PFixture.start
        store.writes = [.fail]
        #expect(throws: PersistenceError.self) { try repository.savePreWorkoutCheckIn(.okay, at: start) }
        #expect(repository.snapshot().contents.preWorkoutCheckIns.isEmpty)
        try repository.savePreWorkoutCheckIn(.tired, at: start)
        try repository.savePreWorkoutCheckIn(.great, at: start.addingTimeInterval(1))
        let reopened = try PFixture.repository(store)
        let history = reopened.snapshot().contents.preWorkoutCheckIns
        #expect(history.count == 2)
        let day = try CalendarDay(date: start.addingTimeInterval(1), calendar: .current)
        #expect(PreWorkoutCheckIn.latest(in: history, on: day)?.feeling == .great)
        let record = try PFixture.record()
        try reopened.stage(record)
        let saved = try reopened.retry(id: record.id)
        #expect(saved.startSnapshot.preWorkoutCheckIn?.feeling == .tired)
        #expect(saved.startSnapshot.omittingPersonalRecommendations().preWorkoutCheckIn == nil)
        try reopened.savePreWorkoutCheckIn(.okay, at: PFixture.end)
        #expect(try reopened.stage(record) == saved)
        #expect(try reopened.durableRecord(id: record.id) == saved)
        let file = try reopened.exportBackup()
        let target = try PFixture.repository(PFixture.fake())
        _ = try target.importBackup(file)
        _ = try target.importBackup(file)
        #expect(target.snapshot().contents.preWorkoutCheckIns == reopened.snapshot().contents.preWorkoutCheckIns)
        #expect(try target.durableRecord(id: record.id) == saved)
        let cloud = try reopened.cloudSyncBackup()
        #expect(cloud.contents.preWorkoutCheckIns.isEmpty)
        #expect(cloud.contents.trainings.first?.startSnapshot.preWorkoutCheckIn == nil)
        let payload = try JSONEncoder().encode(cloud)
        #expect(!String(decoding: payload, as: UTF8.self).contains("preWorkoutCheckIn"))
    }
}
