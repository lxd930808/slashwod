import Foundation
import Testing
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODHealthTestSupport

@MainActor struct G03AbilityMaintenanceTests {
    @Test("G03 手动新建/原位纠错/删除当前后未设置且不回退历史；重启可主动选历史")
    func maintenancePersistsExplicitSelectionWithoutHistoryFallback() throws {
        let store = PFixture.fake(), repo = try PFixture.repository(store), catalog = try MovementCatalog()
        let actions = AbilityMaintenance(repository: repo, catalog: catalog)
        let editor = try AbilityProfileEditor(catalog: catalog)
        func review(_ value: Decimal) throws -> AbilityReview {
            try editor.reviewStrength(movementID: try #require(catalog.movements.first { $0.sourceNumber == "CF-002" }).id, value: value, unit: .kg,
                repetitions: RepetitionCount(5), isOneRepMax: false, performedOn: nil, enteredOn: PFixture.day)
        }
        let old = try review(60), current = try review(70), correction = try review(65)
        var profile = try actions.save(expecting: repo.snapshot().contents.abilities) {
            try $0.confirm(old, makeCurrent: true); try $0.confirm(current, makeCurrent: true)
        }
        profile = try actions.save(expecting: profile) { try $0.correct(recordID: current.record.id, using: correction, makeCurrent: false) }
        #expect(profile.records.count == 2)
        #expect(profile.records.last?.id == current.record.id)
        #expect(profile.records.last?.performance == correction.record.performance)
        profile = try actions.save(expecting: profile) { try $0.delete(recordID: current.record.id) }
        #expect(profile.records == [old.record])
        #expect(profile.selections.first?.current == .cleared)
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        let restored = try AbilityProfileEditor(profile: reopened.snapshot().contents.abilities, catalog: catalog)
        #expect(restored.currentRecord(for: old.record.key) == nil)
        #expect(restored.currentRecordsForRecommendation.isEmpty)
        let selected = try AbilityMaintenance(repository: reopened, catalog: catalog).save(expecting: profile) {
            try $0.confirmCurrent(recordID: old.record.id)
        }
        #expect(selected.selections.first?.current == .selected(old.record.id))
    }
    @Test("G03 保存失败或并发修改不冒报成功、不覆盖已有档案")
    func failedMaintenanceDoesNotPublishChanges() throws {
        let store = PFixture.fake(), repo = try PFixture.repository(store), catalog = try MovementCatalog()
        let original = repo.snapshot().contents.abilities
        let review = try AbilityProfileEditor(catalog: catalog).reviewStrength(movementID: try #require(catalog.movements.first { $0.sourceNumber == "CF-002" }).id, value: 50,
            unit: .lb, repetitions: RepetitionCount(3), isOneRepMax: false, performedOn: nil, enteredOn: PFixture.day)
        store.writes = [.fail]
        #expect(throws: (any Error).self) {
            try AbilityMaintenance(repository: repo, catalog: catalog).save(expecting: original) { try $0.confirm(review, makeCurrent: true) }
        }
        #expect(repo.snapshot().contents.abilities == original)
    }
}

@MainActor private final class HealthUpdateWire: HealthStatusTransport {
    let phone: LocalTrainingRepository
    var connected = true
    var loseReceipt = false
    var sent = 0
    init(_ phone: LocalTrainingRepository) { self.phone = phone }
    func sendHealthUpdate(_ update: ConfirmedHealthUpdate) async -> Bool {
        guard connected else { return false }
        sent += 1
        return ((try? update.receive(repository: phone)) == true) && !loseReceipt
    }
}
@MainActor struct G07HealthUpdateTests {
    @Test("G07 未确认健康状态不回传成功；补存确认后增量更新手机且保留补记")
    func confirmedHealthIncrementPreservesPhoneNotes() async throws {
        let phone = try PFixture.repository(PFixture.fake()), outbox = PFixture.fake()
        let original = try PFixture.record()
        try phone.stage(original); try phone.retry(id: original.id)
        let wire = HealthUpdateWire(phone), delivery = try HealthStatusDelivery(store: outbox, transport: wire)
        for status in [EndedHealthWriteStatus.notRequested, .needsAuthorization, .awaitingConfirmation, .retryPending(.unknown)] {
            let record = try PFixture.record(status: .saved, conclusion: .ended(at: PFixture.end, health: status))
            try delivery.retain(record)
            #expect(ConfirmedHealthUpdate(record: record) == nil)
        }
        await delivery.retry(); #expect(wire.sent == 0)
        #expect(try phone.durableRecord(id: original.id)?.healthWrite == .retryPending(.unknown))
        let notes = TrainingNotes(strengthAndSkill: nil, wod: "手机后来补记", conditioning: nil)
        try phone.saveNotes(notes, for: original.id, expecting: original.notes)
        let workout = HealthWorkoutID(UUID())
        let confirmed = try PFixture.record(status: .saved, conclusion: .ended(at: PFixture.end, health: .saved(workout)))
        try delivery.retain(confirmed)
        wire.connected = false; await delivery.retry(); #expect(delivery.pendingCount == 1)
        let reopened = try HealthStatusDelivery(store: FaultInjectingDocumentStore(disk: outbox.disk), transport: wire)
        wire.connected = true; wire.loseReceipt = true; await reopened.retry()
        #expect(reopened.pendingCount == 1)
        #expect(try phone.durableRecord(id: original.id)?.healthWrite == .saved(workout))
        wire.loseReceipt = false; await reopened.retry()
        #expect(reopened.pendingCount == 0)
        #expect(try phone.durableRecord(id: original.id)?.notes == notes)
        #expect(phone.snapshot().contents.trainings.count == 1)
    }
    @Test("G07 增量先到、落盘失败、身份错误都不确认；删除记录不复活")
    func missingFailedOrDeletedRecordDoesNotClaimFalseSuccess() throws {
        let store = PFixture.fake(), phone = try PFixture.repository(store)
        let saved = try PFixture.record(status: .saved, conclusion: .ended(at: PFixture.end, health: .saved(HealthWorkoutID(UUID()))))
        let update = try #require(ConfirmedHealthUpdate(record: saved))
        #expect(try !update.receive(repository: phone))
        try phone.stage(PFixture.record()); try phone.retry(id: saved.id)
        var wrong = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
        wrong["planVersion"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PlanVersionID(UUID())), options: [.fragmentsAllowed])
        let mismatch = try JSONDecoder().decode(ConfirmedHealthUpdate.self, from: JSONSerialization.data(withJSONObject: wrong))
        #expect(throws: SyncError.identityMismatch) { try mismatch.receive(repository: phone) }
        store.writes = [.fail]
        #expect(throws: (any Error).self) { try update.receive(repository: phone) }
        #expect(try phone.durableRecord(id: saved.id)?.healthWrite != saved.healthWrite)
        try phone.deleteTraining(id: saved.id, status: .notApplicable)
        #expect(try update.receive(repository: phone))
        #expect(phone.snapshot().contents.trainings.isEmpty)
    }
}

@MainActor struct G07HealthRetryIntegrationTests {
    @Test("G07 健康写入结果未知先保持待确认，核对补存成功后才增量回传")
    func actualHealthRetryProducesOnlyConfirmedUpdate() async throws {
        let watch = try PFixture.repository(PFixture.fake()), phone = try PFixture.repository(PFixture.fake())
        let record = try PFixture.record()
        try watch.stage(record); try watch.retry(id: record.id)
        try phone.stage(record); try phone.retry(id: record.id)
        let service = FakeHealthService(); service.saveOutcomes = [.unknown(committed: true)]
        let health = try HealthCoordinator(repository: watch, service: service, journalStore: PFixture.fake())
        let wire = HealthUpdateWire(phone), delivery = try HealthStatusDelivery(store: PFixture.fake(), transport: wire)
        try await health.localTrainingEnded(record.id)
        try delivery.retain(#require(try watch.durableRecord(id: record.id)))
        await delivery.retry()
        #expect(wire.sent == 0)
        #expect(try watch.durableRecord(id: record.id)?.healthWrite == .awaitingConfirmation)
        try await health.retryRecoverableWrites()
        try delivery.retain(#require(try watch.durableRecord(id: record.id)))
        await delivery.retry()
        #expect(wire.sent == 1)
        #expect(try phone.durableRecord(id: record.id)?.healthWrite == .saved(#require(service.workouts[record.id])))
        #expect(service.saveCalls == 1) // 核对原提交，不重复创建健康训练。
    }
}
