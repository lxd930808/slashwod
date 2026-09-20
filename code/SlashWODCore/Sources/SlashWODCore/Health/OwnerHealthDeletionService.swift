import Foundation

/// 健康写入所有者是 Watch。手机必须取得 Watch 落盘的删除结果后才能宣称已删除，
/// 否则 Watch 上的未决补存可能晚到；断连时手机仅保留删除墓碑与手动重试。
@MainActor public protocol HealthDeletionTransport: AnyObject {
    func deleteOnOwner(session: SessionID, expected: HealthWorkoutID?) async -> HealthDeletionStatus
}

@MainActor public final class OwnerHealthDeletionService: HealthService {
    private let transport: any HealthDeletionTransport
    public init(transport: any HealthDeletionTransport) { self.transport = transport }
    public func writeAuthorization() -> HealthWriteAuthorization { .unavailable }
    public func confirmedWorkout(for session: SessionID, expected: HealthWorkoutID?) async -> HealthWorkoutID? { nil }
    public func save(_ record: TrainingRecord) async -> EndedHealthWriteStatus { .awaitingConfirmation }
    public func delete(session: SessionID, expected: HealthWorkoutID?) async -> HealthDeletionStatus {
        await transport.deleteOnOwner(session: session, expected: expected)
    }
}
