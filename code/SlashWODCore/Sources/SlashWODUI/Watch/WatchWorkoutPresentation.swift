import Foundation
import SlashWODCore
import SlashWODWorkout

public enum WatchCompletionDisposition: Equatable {
    case unresolved, saved, deleted

    public static func resolve(localSave: LocalSaveStatus?, deleted: Bool) -> Self {
        if deleted { return .deleted }
        return localSave == .saved ? .saved : .unresolved
    }
}

/// 只记录本次可见的完成摘要；冷启动读到历史 finished 时保持首页。
public enum WatchCompletionNavigation {
    public static func visibleCompletion(current: SessionID?, from oldPhase: SessionPhase?,
                                         to newPhase: SessionPhase?, sessionID: SessionID?,
                                         interrupted: Bool) -> SessionID? {
        if newPhase == .ready { return nil }
        if oldPhase != nil && oldPhase != .finished && newPhase == .finished && !interrupted {
            return sessionID
        }
        return current
    }
}

public struct WatchPartAdvice {
    public let introduction: String?
    public let items: [PersonalRecommendation]
    public let isOutdated: Bool
    public var hasContent: Bool { introduction != nil || !items.isEmpty }

    public init(_ advice: RecommendationSet?, part: TrainingPart) {
        introduction = advice?.partTexts?[part] ?? advice?.introduction
        items = advice?.items.filter { $0.part == part } ?? []
        isOutdated = advice?.freshness == .outdated
    }
}

/// 每次读取控制器；不缓存、演进或持久化第二份训练状态。
@MainActor
public struct WatchWorkoutPresentation: Equatable {
    public enum Screen: Equatable { case blocked, syncing, start, live, switched, paused, end, recovering, interrupted, finished }
    public let controller: WorkoutController?
    /// 由组合根提供当前拟用身份是否已核实；旧 journal 的同步标签不足以授权开始。
    public let hasPreparedIdentity: Bool

    public let isSynchronizing: Bool
    public let hasNewerPreparation: Bool
    public let preparationFailed: Bool

    /// 只作为 SwiftUI 的变化标记，读取仍走控制器。控制器是引用且不可观察，
    /// 缺少此值时状态改变不会改变视图输入，开始后仍停留在开始页（045 真机日志）。
    private let changeToken: ChangeToken
    private struct ChangeToken: Equatable {
        let controller: ObjectIdentifier?
        let state: TrainingSessionState?
        let processing: Bool
        let requiresRecovery: Bool?
        let pending: WorkoutInput?
        let authorization: WorkoutAuthorization?
        let heartRate: HeartRateSample?
        let activeEnergy: EstimatedActiveEnergy?
    }

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hasPreparedIdentity == rhs.hasPreparedIdentity && lhs.changeToken == rhs.changeToken
            && lhs.isSynchronizing == rhs.isSynchronizing && lhs.hasNewerPreparation == rhs.hasNewerPreparation
            && lhs.preparationFailed == rhs.preparationFailed
    }

    public init(controller: WorkoutController?, hasPreparedIdentity: Bool,
                isSynchronizing: Bool = false, hasNewerPreparation: Bool = false,
                preparationFailed: Bool = false) {
        self.controller = controller; self.hasPreparedIdentity = hasPreparedIdentity
        self.isSynchronizing = isSynchronizing
        self.hasNewerPreparation = hasNewerPreparation
        self.preparationFailed = preparationFailed
        let state = controller?.state
        changeToken = ChangeToken(controller: controller.map(ObjectIdentifier.init), state: state,
                                  processing: controller?.isPerformingOperation == true,
                                  requiresRecovery: controller?.requiresRecovery, pending: controller?.journal.pending?.input,
                                  authorization: state?.phase == .ready ? controller?.authorization : nil,
                                  heartRate: state?.phase == .active && controller?.requiresRecovery == false ? controller?.latestHeartRate : nil,
                                  activeEnergy: try? controller?.recordedActiveEnergy())
    }
    /// 两份明确的准备会话不同，才证明有新准备待安装；缺少续练绑定不代表正在同步。
    public static func hasNewerPreparation(currentSession: SessionID?, preparedSession: SessionID?) -> Bool {
        guard let currentSession, let preparedSession else { return false }
        return currentSession != preparedSession
    }
    public var state: TrainingSessionState { controller?.state ?? TrainingSessionState() }
    public var isProcessing: Bool { controller?.isPerformingOperation == true }
    public var operationLabel: String {
        switch controller?.journal.pending?.input {
        case .start: "正在开始…"
        case .advance, .undo: "正在切换…"
        case .pause: "正在暂停…"
        case .resume: "正在继续…"
        case .end: "正在结束…"
        default: state.phase == .ready ? "正在开始…" : "正在处理…"
        }
    }
    /// Watch 屏幕和 Action intent 共用，重复输入不排队、不覆盖首个操作。
    public func start(id: SessionID, at date: Date) async throws {
        guard !isProcessing else { return }
        guard let controller, canStart else { throw SessionRejection.planNotConfirmed }
        try await controller.start(id: id, at: date)
    }
    public var canStart: Bool {
        guard let controller, hasPreparedIdentity, !isSynchronizing, !controller.requiresRecovery,
              state.phase == .ready, let plan = state.plan,
              plan.watchSync == .acknowledged(version: plan.version),
              let selected = state.selectedStart, state.availableParts.contains(selected) else { return false }
        return true
    }
    public var screen: Screen {
        if controller?.requiresRecovery == true || state.phase == .awaitingRecovery { return .recovering }
        switch state.phase {
        case .ready:
            if isSynchronizing || (hasNewerPreparation && !hasPreparedIdentity && !preparationFailed) { return .syncing }
            return canStart ? .start : .blocked
        case .awaitingRecovery: return .recovering
        case .finished: return state.completion?.conclusion.isInterrupted == true ? .interrupted : .finished
        case .active:
            if state.endConfirmationPending { return .end }
            if state.timing == .paused { return .paused }
            return state.canUndoLastSwitch ? .switched : .live
        }
    }
    /// 完成摘要只在刚结束的这次会话展示；再次进入时回到未同步首页。
    /// 本地保存失败及中断记录仍留在各自的处理页。
    public func showsUnsyncedHome(completionToShow: SessionID?, disposition: WatchCompletionDisposition) -> Bool {
        guard screen == .finished, state.completion?.conclusion.isInterrupted == false,
              state.id != completionToShow else { return false }
        return disposition != .unresolved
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
    public var canCountRound: Bool {
        !isProcessing && state.phase == .active && state.timing == .running
            && !state.endConfirmationPending && controller?.requiresRecovery == false
    }
    public var canUndoRound: Bool { canCountRound && state.canUndoLastRound }
    public var canUndo: Bool {
        state.canUndoLastSwitch && !state.endConfirmationPending && controller?.requiresRecovery == false
    }
    /// 不发明超时阈值。实际样本始终注明“最近读数”和采样时间，不冒充持续实时读数。
    public var heartRate: HeartRateSample? {
        guard state.phase == .active, controller?.requiresRecovery == false else { return nil }
        return controller?.latestHeartRate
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
    case selectStart(TrainingPart), advanceTo(TrainingPart), switchPart, undo, countRound, undoLastRound, pause, resume, requestEnd, cancelEnd, confirmEnd

    @MainActor public func perform(on controller: WorkoutController, at date: Date) async throws {
        guard !controller.isPerformingOperation else { return }
        switch self {
        case .selectStart(let part): try await controller.selectStart(part, at: date)
        case .switchPart: try await controller.switchToNextPart(at: date)
        case .advanceTo(let part): try await controller.advance(to: part, at: date)
        case .undo: try await controller.undo(at: date)
        case .countRound: try await controller.countRound(at: date)
        case .undoLastRound: try await controller.undoLastRound(at: date)
        case .pause: try await controller.pause(at: date)
        case .resume: try await controller.resume(at: date)
        case .requestEnd: try await controller.requestEnd(at: date)
        case .cancelEnd: try await controller.cancelEnd(at: date)
        case .confirmEnd: try await controller.confirmEnd(at: date)
        }
    }
}
