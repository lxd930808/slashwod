import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import Testing

@MainActor
@Test("B02 字段经过 B01 分片、保存状态、备注编辑和备份仍完整")
func v2RecordMetadataSurvivesPersistence() throws {
    let shards = InMemoryHeartRateSampleShardStore()
    let store = PFixture.fake()
    let repository = try LocalTrainingRepository(store: store, initialData: PFixture.initial, shardStore: shards)
    let base = try PFixture.record()
    let record = try TrainingRecord(id: base.id, startedAt: base.startedAt, conclusion: base.conclusion,
        segments: base.segments, pauses: base.pauses, heartRate: base.heartRate, activeEnergy: base.activeEnergy,
        startSnapshot: base.startSnapshot, notes: base.notes, localSave: base.localSave, phoneSync: base.phoneSync,
        wodScore: WODScore(value: .amrap(rounds: 6, extraReps: 2), scaling: .scaled),
        prHighlights: [PRHighlight(title: "测试 PR", newBest: "6 轮 + 2 次")], whiteboardImages: [ImageID(UUID())],
        heartRateSource: .appleWatch, isFreeWorkout: true)
    try repository.stage(record)
    let saved = try repository.retry(id: record.id)
    #expect(saved == (try record.deliveryCopy(localSave: .saved, phoneSync: .notRequested)))
    #expect(repository.snapshot().contents.trainings.first?.heartRate.isSharded == true)

    let notes = TrainingNotes(strengthAndSkill: nil, wod: "更新补记", conditioning: nil)
    _ = try repository.saveNotes(notes, for: saved.id, expecting: saved.notes)
    try repository.updateHealth(.awaitingConfirmation, for: saved.id)
    try repository.confirmPhoneDelivery(saved.id)
    let reopened = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: store.disk),
        initialData: PFixture.initial, shardStore: shards)
    let expected = try saved.deliveryCopy(localSave: .saved, phoneSync: .acknowledged, notes: notes,
        conclusion: .ended(at: PFixture.end, health: .awaitingConfirmation))
    #expect(try reopened.durableRecord(id: saved.id) == expected)
    #expect(try BackupService.decode(reopened.exportBackup()).contents.trainings == [expected])
}
