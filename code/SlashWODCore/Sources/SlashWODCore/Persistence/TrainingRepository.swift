import Foundation

public enum PersistenceError: Error, Equatable, Sendable {
    case storageUnavailable
    case unsupportedVersion(Int)
    case invalidDocument
    case concurrentModification
    case recordNotFound(SessionID)
    case identityConflict(SessionID)
    case invalidSaveState
}

/// 失败页必须同时呈现 localSave 与此错误中的恢复保障；不能把内存保留说成已落盘。
public struct TrainingSaveError: Error, Equatable, Sendable {
    public let cause: PersistenceError
    public let id: SessionID
    public let recoveryAvailable: Bool
    public let latestStatusPersisted: Bool

    public init(cause: PersistenceError, id: SessionID, recoveryAvailable: Bool, latestStatusPersisted: Bool) {
        self.cause = cause
        self.id = id
        self.recoveryAvailable = recoveryAvailable
        self.latestStatusPersisted = latestStatusPersisted
    }
}

/// 单进程串行访问；replace 必须原子提交，抛错时不得公开部分写入。
/// expected 是上一次读取的原始字节；不匹配须抛 concurrentModification，禁止覆盖。
/// nil 只表示确实没有文档；读取失败、损坏、不兼容版本不能返回 nil。
@MainActor
public protocol PersistenceDocumentStore: AnyObject {
    func read() throws -> Data?
    func replace(with data: Data, expecting expected: Data?) throws
}

/// 可注入到 T07／T11／T14；实现不得隐式重试、读系统时间或创建训练身份。
/// 每个设备的本机库由一个实例持有；所有写入均通过该实例。
@MainActor
public protocol TrainingRepository: AnyObject {
    func snapshot() -> PersistenceDocument
    func pendingTrainings() -> [TrainingRecord]
    func durableRecord(id: SessionID) throws -> TrainingRecord?
    /// 先落盘结束结论，首次成功仍是 notSaved；重复输入返回已确认的现有状态。只接受 notSaved 的完整结束／中断记录。
    @discardableResult func stage(_ record: TrainingRecord) throws -> TrainingRecord
    /// 只按身份重试，没有新结束时刻参数；返回 saved 之前必须确认提交。
    @discardableResult func retry(id: SessionID) throws -> TrainingRecord
    @discardableResult func deferSave(id: SessionID) throws -> TrainingRecord
    /// T11 传入已核对的唯一草稿／待练槽；不会按当前日期清理。
    func savePreparation(_ preparation: TrainingPreparation, retiredPlans: [RetiredPlan]) throws
}
