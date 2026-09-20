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
    case invalidJournal, pendingSystemOperation, noNextPart
}

public struct WorkoutIdentity: Codable, Equatable, Sendable {
    public let id: SessionID
    public let version: PlanVersionID
    public let startedAt: Date
    public init(id: SessionID, version: PlanVersionID, startedAt: Date) {
        self.id = id; self.version = version; self.startedAt = startedAt
    }
}

/// A native session observation, never a second application state machine.
/// Continuous evidence requires identity + timing + no unaccounted native state changes.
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
    case undo(TrainingPart) // Native metadata correction; T03 owns the merged boundary.
    case pause, resume, end
}

public enum WorkoutDeviceEvent: Sendable {
    case failed(WorkoutDeviceError)
    case timingChanged(SessionTiming, Date)
    case heartRate(HeartRateSample)
    case energy(WorkoutEnergySample)
    case queryFailed(WorkoutDeviceError)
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
    /// Returns only after the native delegate confirms the effect. Send success is insufficient.
    func perform(_ effect: WorkoutEffect, at date: Date) async throws -> Date
    func evidence(for state: TrainingSessionState, at date: Date) -> WorkoutEvidence?
    /// Called exclusively by the system recovery delegate, not by ordinary app launch.
    func recover(matching state: TrainingSessionState, at date: Date) async throws -> WorkoutEvidence?
    func startMirroring() async throws
    /// Release native session mode after final mirror data has been submitted. No Health write.
    func endConfirmedSession()
    /// Stop an unusable primary session; never writes a Health workout.
    func abandon()
}
