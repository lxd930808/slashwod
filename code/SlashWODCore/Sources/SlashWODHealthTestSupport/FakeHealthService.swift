import Foundation
import SlashWODCore

/// 独立假实现；故障按队列确定性注入，支持提交成功但回调丢失、挂起与恢复。
@MainActor public final class FakeHealthService: HealthService {
    public enum SaveOutcome { case success, denied, failure, unknown(committed: Bool) }
    public var authorization: HealthWriteAuthorization = .authorized
    public var saveOutcomes: [SaveOutcome] = []
    public var deletionFails = false
    public var associationUnknown = false
    public var suspendSave = false
    public private(set) var saveCalls = 0
    public private(set) var deleteCalls = 0
    public private(set) var workouts: [SessionID: HealthWorkoutID] = [:]
    /// 其他来源永不参与精确身份匹配；用于证明不会按时间或宽泛查询删除。
    public var otherSourceWorkouts: Set<HealthWorkoutID> = []
    public private(set) var savedRecord: TrainingRecord?
    private var continuation: CheckedContinuation<Void, Never>?
    public init() {}
    public func writeAuthorization() -> HealthWriteAuthorization { authorization }
    public func confirmedWorkout(for session: SessionID, expected: HealthWorkoutID?) async -> HealthWorkoutID? {
        guard !associationUnknown, let id = workouts[session], expected == nil || expected == id else { return nil }
        return id
    }
    public func save(_ record: TrainingRecord) async -> EndedHealthWriteStatus {
        saveCalls += 1; savedRecord = record
        if suspendSave { await withCheckedContinuation { continuation = $0 } }
        let outcome = saveOutcomes.isEmpty ? .success : saveOutcomes.removeFirst()
        switch outcome {
        case .denied: return .needsAuthorization
        case .failure: return .retryPending(.unknown)
        case .unknown(let committed):
            if committed { workouts[record.id] = workouts[record.id] ?? HealthWorkoutID(UUID()) }
            return .awaitingConfirmation
        case .success:
            let id = workouts[record.id] ?? HealthWorkoutID(UUID()); workouts[record.id] = id
            return .saved(id)
        }
    }
    public func resumeSave() { continuation?.resume(); continuation = nil }
    public func delete(session: SessionID, expected: HealthWorkoutID?) async -> HealthDeletionStatus {
        deleteCalls += 1
        guard authorization == .authorized else { return .retryPending(workout: expected, failure: .explained("请到系统设置开启健康写权限")) }
        guard let id = await confirmedWorkout(for: session, expected: expected) else { return .awaitingConfirmation(workout: expected) }
        if deletionFails { return .retryPending(workout: id, failure: .unknown) }
        workouts[session] = nil
        return .deleted
    }
}
