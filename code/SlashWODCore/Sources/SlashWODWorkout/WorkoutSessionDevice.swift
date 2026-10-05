import Foundation
import SlashWODCore

public enum WorkoutAuthorization: Equatable, Sendable {
    case available, healthDataUnavailable, workoutWriteNotDetermined, workoutWriteDenied
    public var guidance: String? {
        switch self {
        case .available: nil
        case .healthDataUnavailable: "此设备无法使用健康训练会话，不能开始记录。"
        case .workoutWriteNotDetermined: "需要先允许写入体能训练，才能可靠地在手表后台记录。请完成首次健康授权。"
        case .workoutWriteDenied: "缺少体能训练写入授权，无法可靠地在手表后台记录。请前往系统设置 → 健康 → 数据访问与设备 → SlashWOD 开启。"
        }
    }
}

public enum WorkoutDeviceError: Error, Equatable, Sendable {
    case authorization(WorkoutAuthorization), startFailed, anotherWorkoutStarted
    case databaseLocked, unavailable, operationUnconfirmed, identityMismatch, busy
    case invalidJournal, pendingSystemOperation, noNextPart, roundSaveFailed
}

public struct WorkoutIdentity: Codable, Equatable, Sendable {
    public let id: SessionID
    public let version: PlanVersionID
    public let startedAt: Date
    public init(id: SessionID, version: PlanVersionID, startedAt: Date) {
        self.id = id; self.version = version; self.startedAt = startedAt
    }
}

/// 系统会话观察值，不是另一套应用状态机。
/// 连续运行证据须同时具备身份、时间及无未解释的系统状态变化。
public struct WorkoutEvidence: Sendable {
    public let identity: WorkoutIdentity
    public let timing: SessionTiming
    public let through: Date
    public init(identity: WorkoutIdentity, timing: SessionTiming, through: Date) {
        self.identity = identity; self.timing = timing; self.through = through
    }
}

public enum WorkoutEffect: Equatable, Sendable {
    case begin(WorkoutIdentity, TrainingPart)
    case advance(TrainingPart)
    case undo(TrainingPart) // 修正系统元数据；合并边界由 T03 管理。
    case pause, resume, end
}

public enum WorkoutDeviceEvent: Sendable {
    case failed(WorkoutDeviceError)
    case timingChanged(SessionTiming, Date)
    case heartRate(HeartRateSample)
    case energy(WorkoutEnergySample)
    case energyTotal(WorkoutEnergyTotal)
    case queryFailed(WorkoutDeviceError)
}

/// 当前系统会话的累计活动热量观察值，不是跨训练的健康库总量。
public struct WorkoutEnergyTotal: Codable, Equatable, Sendable {
    public let startedAt: Date
    public let through: Date
    public let kilocalories: Decimal
    public init(startedAt: Date, through: Date, kilocalories: Decimal) {
        self.startedAt = startedAt; self.through = through; self.kilocalories = kilocalories
    }
}

public struct WorkoutEnergySample: Codable, Equatable, Sendable {
    public let id: UUID
    public let interval: RecordedInterval
    public let kilocalories: Decimal
    public init(id: UUID, interval: RecordedInterval, kilocalories: Decimal) throws {
        _ = try PositiveDecimal(kilocalories)
        self.id = id; self.interval = interval; self.kilocalories = kilocalories
    }
}

@MainActor
public protocol WorkoutSessionDevice: AnyObject {
    var eventHandler: (@MainActor (WorkoutDeviceEvent) -> Void)? { get set }
    func authorization() -> WorkoutAuthorization
    func requestAuthorization() async throws -> WorkoutAuthorization
    /// 仅在系统代理确认效果后返回；发送成功不充分。
    func perform(_ effect: WorkoutEffect, at date: Date) async throws -> Date
    func evidence(for state: TrainingSessionState, at date: Date) -> WorkoutEvidence?
    /// 仅由系统恢复代理调用，不在普通应用启动时调用。
    func recover(matching state: TrainingSessionState, at date: Date) async throws -> WorkoutEvidence?
    func startMirroring() async throws
    /// 提交最终镜像数据后释放系统会话模式，不写入健康记录。
    func endConfirmedSession()
    /// 停止不可用的主会话，不写入健康训练记录。
    func abandon()
}
