import SlashWODCore
import SlashWODPersistence

/// 直接注入上层 TrainingRepository 依赖的假实现；复用生产保存规则，避免两套状态语义。
/// store.writes 控制故障，store.disk 可交给新实例模拟重启，Disk.bytes 可注入版本不兼容。
@MainActor
public final class FaultInjectingTrainingRepository: TrainingRepository {
    public let store: FaultInjectingDocumentStore
    private let implementation: LocalTrainingRepository

    public init(disk: FaultInjectingDocumentStore.Disk, initialData: LocalData,
                writes: [FaultInjectingDocumentStore.WriteOutcome] = []) throws {
        store = FaultInjectingDocumentStore(disk: disk, writes: writes)
        implementation = try LocalTrainingRepository(store: store, initialData: initialData)
    }

    public func snapshot() -> PersistenceDocument { implementation.snapshot() }
    public func pendingTrainings() -> [TrainingRecord] { implementation.pendingTrainings() }
    public func durableRecord(id: SessionID) throws -> TrainingRecord? {
        try implementation.durableRecord(id: id)
    }
    @discardableResult public func stage(_ record: TrainingRecord) throws -> TrainingRecord {
        try implementation.stage(record)
    }
    @discardableResult public func retry(id: SessionID) throws -> TrainingRecord {
        try implementation.retry(id: id)
    }
    @discardableResult public func deferSave(id: SessionID) throws -> TrainingRecord {
        try implementation.deferSave(id: id)
    }
    public func savePreparation(_ preparation: TrainingPreparation, retiredPlans: [RetiredPlan]) throws {
        try implementation.savePreparation(preparation, retiredPlans: retiredPlans)
    }
}
