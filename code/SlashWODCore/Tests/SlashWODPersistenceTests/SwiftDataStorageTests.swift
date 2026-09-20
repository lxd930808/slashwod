import Foundation
import SlashWODCore
import SlashWODPersistence
import Testing

@Suite("T05 实际 SwiftData 存储") @MainActor
struct SwiftDataStorageTests {
    @Test("实际 SwiftData 内存容器写入后从新仓储读回等价文档")
    func swiftDataEndToEndEquivalentReadback() throws {
        let store = try SwiftDataDocumentStore.inMemory()
        let repository = try PFixture.repository(store)
        try repository.savePreparation(TrainingPreparation(draft: nil, pendingPlan: PFixture.plan), retiredPlans: [])
        let original = try PFixture.record()
        try repository.stage(original)
        let saved = try repository.retry(id: original.id)
        let expected = repository.snapshot()
        let reopened = try PFixture.repository(store)
        #expect(reopened.snapshot() == expected)
        #expect(reopened.snapshot().contents.trainings == [saved])
        #expect(reopened.snapshot().contents.preparation.pendingPlan == PFixture.plan)
        #expect(try reopened.durableRecord(id: original.id) == saved)
    }

    @Test("实际文件库关闭后重新建容器，恢复未保存与稍后处理的原结论")
    func swiftDataDiskReopenRecoversPendingRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("T05-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("local.store")
        let nextID = SessionID(UUID())
        func writeAndClose() throws {
            let repository = try PFixture.repository(SwiftDataDocumentStore(url: url))
            try repository.stage(PFixture.record())
            try repository.stage(PFixture.record(id: nextID))
            try repository.deferSave(id: nextID)
        }
        try writeAndClose()
        let reopened = try PFixture.repository(SwiftDataDocumentStore(url: url))
        #expect(reopened.pendingTrainings().count == 2)
        #expect(reopened.pendingTrainings().first?.localSave == .notSaved)
        #expect(reopened.pendingTrainings().last?.localSave == .deferred(.unknown))
        #expect(reopened.pendingTrainings().allSatisfy { $0.endedAt == PFixture.end })
        try reopened.retry(id: nextID)
        #expect(reopened.snapshot().contents.trainings.count == 2)
    }

    @Test("实际存储拒绝旧快照写入，旧数据保持完整")
    func swiftDataCompareAndReplaceRejectsStaleSnapshot() throws {
        let store = try SwiftDataDocumentStore.inMemory()
        let bytes = try DocumentCodec.encode(PersistenceDocument(contents: PFixture.initial))
        try store.replace(with: bytes, expecting: nil)
        #expect(throws: PersistenceError.concurrentModification) { try store.replace(with: bytes, expecting: nil) }
        #expect(try store.read() == bytes)
    }
}
