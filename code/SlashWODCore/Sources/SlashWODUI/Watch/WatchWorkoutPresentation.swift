import Foundation
import SlashWODCore
import SlashWODWorkout

/// 每次读取控制器；不缓存、演进或持久化第二份训练状态。
@MainActor
public struct WatchWorkoutPresentation {
    public enum Screen: Equatable { case blocked, start, live, switched, paused, end, recovering, interrupted, finished }
    public let controller: WorkoutController?
    /// 由组合根提供当前拟用身份是否已核实；旧 journal 的同步标签不足以授权开始。
    public let hasPreparedIdentity: Bool

    public init(controller: WorkoutController?, hasPreparedIdentity: Bool) {
        self.controller = controller; self.hasPreparedIdentity = hasPreparedIdentity
    }
    public var state: TrainingSessionState { controller?.state ?? TrainingSessionState() }
    public var canStart: Bool {
        guard let controller, hasPreparedIdentity, !controller.requiresRecovery,
              state.phase == .ready, let plan = state.plan,
              plan.watchSync == .acknowledged(version: plan.version),
              let selected = state.selectedStart, state.availableParts.contains(selected) else { return false }
        return true
    }
    public var screen: Screen {
        if controller?.requiresRecovery == true || state.phase == .awaitingRecovery { return .recovering }
        switch state.phase {
        case .ready: return canStart ? .start : .blocked
        case .awaitingRecovery: return .recovering
        case .finished: return state.completion?.conclusion.isInterrupted == true ? .interrupted : .finished
        case .active:
            if state.endConfirmationPending { return .end }
            if state.timing == .paused { return .paused }
            return state.canUndoLastSwitch ? .switched : .live
        }
    }
    public var didRecover: Bool {
        state.phase == .active && controller?.requiresRecovery == false
            && controller?.journal.entries.contains(where: { $0.input == .recovered }) == true
    }
    public var laterParts: [TrainingPart] {
        guard let next = nextPart, let index = state.availableParts.firstIndex(of: next) else { return [] }
        return Array(state.availableParts[index...])
    }
    public var nextPart: TrainingPart? {
        guard state.phase == .active, state.timing == .running, !state.endConfirmationPending,
              controller?.requiresRecovery == false, let current = state.currentPart,
              let index = state.availableParts.firstIndex(of: current), index + 1 < state.availableParts.count else { return nil }
        return state.availableParts[index + 1]
    }
    public var canUndo: Bool {
        state.canUndoLastSwitch && !state.endConfirmationPending && controller?.requiresRecovery == false
    }
    /// 不发明超时阈值。实际样本始终注明“最近读数”和采样时间，不冒充持续实时读数。
    public var heartRate: HeartRateSample? {
        guard state.phase == .active, controller?.requiresRecovery == false else { return nil }
        return controller?.journal.heartRate.max { $0.timestamp < $1.timestamp }
    }
    public var activeEnergy: EstimatedActiveEnergy? { try? controller?.recordedActiveEnergy() }
    public var totalDuration: TimeInterval? { try? state.recordedDuration() }
    public var stageDuration: TimeInterval? {
        guard let open = state.openSegment, let cutoff = state.reliableThrough else { return nil }
        if cutoff == open.startedAt { return 0 }
        guard let interval = try? RecordedInterval(start: open.startedAt, end: cutoff),
              let pauses = try? state.recordedPauses() else { return nil }
        return TimedSegment(part: open.part, interval: interval).totalDuration(excluding: pauses)
    }
    public var pauseDuration: TimeInterval? {
        try? state.recordedPauses().reduce(0) { $0 + $1.interval.end.timeIntervalSince($1.interval.start) }
    }
    public var endExplanation: String {
        state.timing == .paused ? "已暂停，确认后才结束；取消后仍保持暂停。" : "计时仍在继续，确认后才结束。"
    }
    public static func title(_ part: TrainingPart) -> String {
        switch part { case .strengthAndSkill: "力量／技巧"; case .wod: "WOD"; case .conditioning: "素质" }
    }
    public static func duration(_ value: TimeInterval) -> String {
        let seconds = Int(max(0, value))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

/// 屏幕和 Action intent 共用的命令适配；合法性与全部训练副作用仍由 T07 决定。
public enum WatchWorkoutCommand: Equatable, Sendable {
    case selectStart(TrainingPart), advanceTo(TrainingPart), switchPart, undo, pause, resume, requestEnd, cancelEnd, confirmEnd

    @MainActor public func perform(on controller: WorkoutController, at date: Date) async throws {
        switch self {
        case .selectStart(let part): try await controller.selectStart(part, at: date)
        case .switchPart: try await controller.switchToNextPart(at: date)
        case .advanceTo(let part): try await controller.advance(to: part, at: date)
        case .undo: try await controller.undo(at: date)
        case .pause: try await controller.pause(at: date)
        case .resume: try await controller.resume(at: date)
        case .requestEnd: try await controller.requestEnd(at: date)
        case .cancelEnd: try await controller.cancelEnd(at: date)
        case .confirmEnd: try await controller.confirmEnd(at: date)
        }
    }
}
