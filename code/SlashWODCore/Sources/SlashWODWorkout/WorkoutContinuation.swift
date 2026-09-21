import Foundation
import SlashWODCore

/// 组合根的续练准备工具。只沿用刚才中断的快照，不修改原控制器或 T03。
public enum WorkoutContinuation {
    /// 仅组合根当前槽的中断可消费；不能把历史 controller 交进来另开训练。
    @MainActor public static func prepare(from controller: WorkoutController, currentSession: SessionID?,
                                          acceptedPlan: ConfirmedPlan?, session: SessionID,
                                          at date: Date) throws -> InterruptedContinuation {
        guard let currentSession, controller.state.id == currentSession else { throw SessionRejection.noInterruptedSession }
        let plan = try plan(from: controller, acceptedPlan: acceptedPlan, at: date)
        guard plan.watchSync == .acknowledged(version: plan.version) else { throw SessionRejection.planNotConfirmed }
        try controller.preserveCompletion()
        guard let record = try controller.completedRecord(), record.localSave == .saved else { throw PersistenceError.storageUnavailable }
        return try InterruptedContinuation(previous: record, session: session, plan: plan)
    }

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
