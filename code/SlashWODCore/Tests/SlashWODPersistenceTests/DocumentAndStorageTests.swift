import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import Testing

@Suite("T05 schema、待练与实际存储") @MainActor
struct DocumentAndStorageTests {
    @Test("9 月 20 日确认的待练课表重启后跨日可用，保留录入日期和建议，不产生训练")
    func pendingPlanSurvivesAcrossDaysWithEntryDate() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        try repository.savePreparation(TrainingPreparation(draft: nil, pendingPlan: PFixture.plan), retiredPlans: [])
        // 仓储不读取当天时间；9/21 或任意后续日期打开均读取同一份待练内容。
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.snapshot().contents.preparation.pendingPlan == PFixture.plan)
        #expect(restarted.snapshot().contents.preparation.pendingPlan?.enteredOn == PFixture.day)
        #expect(restarted.snapshot().contents.trainings.isEmpty)
        #expect(restarted.snapshot().contents.aiConsent == PFixture.initial.aiConsent)
    }

    @Test("部分写入不破坏已有待练内容，重启仍保留完整旧版本")
    func preparationPartialFailureKeepsOldSlot() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let preparation = TrainingPreparation(draft: nil, pendingPlan: PFixture.plan)
        try repository.savePreparation(preparation, retiredPlans: [])
        store.writes = [.partialWrite]
        #expect(throws: PersistenceError.storageUnavailable) {
            try repository.savePreparation(TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [])
        }
        #expect(repository.snapshot().contents.preparation == preparation)
        #expect(try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
            .snapshot().contents.preparation == preparation)
    }

    @Test("草稿槽、图片逻辑引用、待练槽及已使用课表状态一起持久化，不写原图")
    func draftAndRetiredPlanRoundTrip() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let draft = TrainingDraft(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: PFixture.day,
            content: PFixture.content, images: try SelectedImages(references: [ImageID(UUID())]))
        let retired = RetiredPlan(id: PFixture.planID, version: PFixture.version, reason: .used)
        let preparation = TrainingPreparation(draft: draft, pendingPlan: nil)
        try repository.savePreparation(preparation, retiredPlans: [retired])
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.snapshot().contents.preparation == preparation)
        #expect(restarted.snapshot().contents.retiredPlans == [retired])
        #expect(throws: PersistenceError.invalidDocument) {
            try restarted.savePreparation(TrainingPreparation(draft: nil, pendingPlan: PFixture.plan), retiredPlans: [retired])
        }
    }

    @Test("未知高版本与旧版明确报错，不降级、不覆写文件", arguments: [0, 2, 99])
    func unsupportedVersionsFailWithoutOverwrite(version: Int) throws {
        // 不提供 contents，证明版本检查先于内容解析。
        let bytes = Data("{\"version\":\(version)}".utf8)
        let store = FaultInjectingDocumentStore(disk: .init(bytes: bytes))
        #expect(throws: PersistenceError.unsupportedVersion(version)) { try PFixture.repository(store) }
        #expect(store.disk.bytes == bytes && store.attempts.isEmpty)
    }

    @Test("损坏内容与读取错误不能伪装新库或空记录")
    func corruptOrUnreadableStoreDoesNotBecomeEmpty() throws {
        let store = FaultInjectingDocumentStore(disk: .init(bytes: Data("{\"version\":1,\"contents\":".utf8)))
        #expect(throws: PersistenceError.invalidDocument) { try PFixture.repository(store) }
        store.failReads = true
        #expect(throws: PersistenceError.storageUnavailable) { try PFixture.repository(store) }
        #expect(store.attempts.isEmpty)
    }

    @Test("v1 编码与冻结 PersistenceDocument 等价；未知附加字段兼容")
    func versionOneUsesFrozenDocumentFormat() throws {
        let document = PersistenceDocument(contents: PFixture.initial)
        let bytes = try DocumentCodec.encode(document)
        #expect(try JSONDecoder().decode(PersistenceDocument.self, from: bytes) == document)
        #expect(try DocumentCodec.decode(JSONEncoder().encode(document)) == document)
        var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        json["futureOptionalField"] = "ignored"
        #expect(try DocumentCodec.decode(JSONSerialization.data(withJSONObject: json)) == document)
        #expect(document.version == 1)
    }

    @Test("重复身份、已删身份同时存活的数据拒绝打开")
    func invalidIdentitySetsAreRejected() throws {
        let record = try PFixture.record()
        for (records, deleted) in [([record, record], [DeletedTraining]()),
            ([record], [DeletedTraining(id: record.id, healthDeletion: .notApplicable)])] {
            let d = PFixture.initial
            let invalid = PersistenceDocument(contents: LocalData(trainings: records, deletedTrainings: deleted,
                abilities: d.abilities, personalProfile: d.personalProfile, preparation: d.preparation,
                retiredPlans: d.retiredPlans, aiConsent: d.aiConsent, displayPreferences: d.displayPreferences))
            let store = FaultInjectingDocumentStore(disk: .init(bytes: try JSONEncoder().encode(invalid)))
            #expect(throws: PersistenceError.invalidDocument) { try PFixture.repository(store) }
        }
    }

    @Test("不同仓储写入旧快照明确冲突，不覆盖另一份训练")
    func staleWriterCannotOverwriteAnotherSession() throws {
        let store = PFixture.fake()
        let first = try PFixture.repository(store)
        let second = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        try first.stage(PFixture.record())
        let next = try PFixture.record(id: SessionID(UUID()))
        let error = try captureSaveError { _ = try second.stage(next) }
        #expect(error.cause == .concurrentModification)
        #expect(!error.recoveryAvailable)
        #expect(second.pendingTrainings().first?.id == next.id) // 冲突内容仍在当前进程，不能悄悄丢弃。
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(reopened.pendingTrainings().map(\.id) == [PFixture.id])
    }

    @Test("上层可直接注入假 TrainingRepository，确定性失败并重建仓储恢复")
    func fakeRepositoryCanBeInjectedAndRestarted() throws {
        let disk = FaultInjectingDocumentStore.Disk()
        let fake = try FaultInjectingTrainingRepository(disk: disk, initialData: PFixture.initial,
                                                        writes: [.fail, .succeed])
        let injected: any TrainingRepository = fake
        let error = try captureSaveError { _ = try injected.stage(PFixture.record()) }
        #expect(error.recoveryAvailable)
        #expect(injected.pendingTrainings().first?.localSave == .failed(.unknown))
        let restarted: any TrainingRepository = try FaultInjectingTrainingRepository(
            disk: disk, initialData: PFixture.initial)
        #expect(try restarted.retry(id: PFixture.id).localSave == .saved)
        #expect(restarted.snapshot().contents.trainings.count == 1)
        #expect(restarted.snapshot().contents.trainings.first?.endedAt == PFixture.end)
    }

}
