import Foundation

/// 生命周期调度，不是第二套训练状态机。普通启动不证明系统已放弃恢复。
@MainActor
public final class WorkoutRecoveryDispatch {
    public enum LaunchResult { case noRecoveryNeeded, awaitingSystemEvidence }
    private var recovering = false
    public init() {}

    public func ordinaryLaunch(_ controller: WorkoutController?) -> LaunchResult {
        controller?.requiresRecovery == true ? .awaitingSystemEvidence : .noRecoveryNeeded
    }

    /// 只由 WKApplicationDelegate 恢复入口调用；明确 nil／不匹配等仍由 T07 分类中断。
    /// 没有回调时不调用 recoveryFailed，也没有延迟、后台重试或恢复接口探测。
    public func systemCallback(_ controller: WorkoutController, at date: Date) async throws {
        guard controller.requiresRecovery, !recovering else { return }
        recovering = true
        defer { recovering = false }
        try await controller.handleActiveWorkoutRecovery(at: date)
    }
}
