import Foundation
import SlashWODCore

/// 组合根的续练准备工具。只沿用刚才中断的快照，不修改原控制器或 T03。
public enum WorkoutContinuation {
    @MainActor public static func plan(from controller: WorkoutController, acceptedPlan: ConfirmedPlan?,
                                       at date: Date) throws -> ConfirmedPlan {
        guard !controller.requiresRecovery, let old = controller.state.completion,
              old.conclusion.isInterrupted else { throw SessionRejection.noInterruptedSession }
        // 当前接收器的持久接收事实必须与中断快照完全相符；不能复制 journal 中的旧同步标签。
        let sync: PlanSyncStatus
        if let acceptedPlan, acceptedPlan.id == old.snapshot.planID,
           acceptedPlan.version == old.snapshot.planVersion,
           acceptedPlan.content == old.snapshot.content,
           acceptedPlan.recommendations == old.snapshot.recommendations,
           acceptedPlan.watchSync == .acknowledged(version: old.snapshot.planVersion) {
            sync = acceptedPlan.watchSync
        } else { sync = .notRequested }
        let transition = try TrainingSessionStateMachine.reduce(controller.state,
            event: .prepareContinuation(watchSync: sync), at: date)
        guard let plan = transition.state.plan else { throw SessionRejection.planNotConfirmed }
        return plan
    }
}
