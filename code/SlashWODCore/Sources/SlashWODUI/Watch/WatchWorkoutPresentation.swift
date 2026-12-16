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

public struct WatchPartAdvice: Equatable {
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
    public enum Screen: Equatable { case blocked, syncing, start, live, switched, paused, transition, end, recovering, interrupted, finished }
    public enum LivePage: String, CaseIterable, Sendable { case controls, focus, course }
    public let controller: WorkoutController?
    /// 由组合根提供当前拟用身份是否已核实；旧 journal 的同步标签不足以授权开始。
    public let hasPreparedIdentity: Bool

    public let isSynchronizing: Bool
    public let hasNewerPreparation: Bool
    public let preparationFailed: Bool
    public let startCountdown: Int?
    private let permitsFreeWorkout: Bool
    private let isStarting: Bool
    public let authorization: WorkoutAuthorization?
    public let maximumHeartRate: HeartRateValue?

    /// 只作为 SwiftUI 的变化标记，读取仍走控制器。控制器是引用且不可观察，
    /// 缺少此值时状态改变不会改变视图输入，开始后仍停留在开始页（045 真机日志）。
    private let changeToken: ChangeToken
    private struct ChangeToken: Equatable {
        let controller: ObjectIdentifier?
        let state: TrainingSessionState?
        let processing: Bool
        let requiresRecovery: Bool?
        let pending: WorkoutInput?
        let heartRate: HeartRateSample?
        let activeEnergy: EstimatedActiveEnergy?
        let restTimerEndAt: Date?
    }

    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hasPreparedIdentity == rhs.hasPreparedIdentity && lhs.changeToken == rhs.changeToken
            && lhs.isSynchronizing == rhs.isSynchronizing && lhs.hasNewerPreparation == rhs.hasNewerPreparation
            && lhs.preparationFailed == rhs.preparationFailed
            && lhs.permitsFreeWorkout == rhs.permitsFreeWorkout && lhs.isStarting == rhs.isStarting
            && lhs.startCountdown == rhs.startCountdown && lhs.authorization == rhs.authorization
            && lhs.maximumHeartRate == rhs.maximumHeartRate
    }

    public init(controller: WorkoutController?, hasPreparedIdentity: Bool,
                isSynchronizing: Bool = false, hasNewerPreparation: Bool = false,
                preparationFailed: Bool = false, permitsFreeWorkout: Bool = true,
                authorization: WorkoutAuthorization? = nil, isStarting: Bool = false, startCountdown: Int? = nil,
                maximumHeartRate: HeartRateValue? = nil) {
        self.controller = controller; self.hasPreparedIdentity = hasPreparedIdentity
        self.isSynchronizing = isSynchronizing
        self.hasNewerPreparation = hasNewerPreparation
        self.preparationFailed = preparationFailed
        self.permitsFreeWorkout = permitsFreeWorkout
        self.isStarting = isStarting
        self.startCountdown = startCountdown
        self.maximumHeartRate = maximumHeartRate
        let state = controller?.state
        self.authorization = authorization ?? (state?.phase == .ready ? controller?.authorization : nil)
        changeToken = ChangeToken(controller: controller.map(ObjectIdentifier.init), state: state,
                                  processing: controller?.isPerformingOperation == true,
                                  requiresRecovery: controller?.requiresRecovery, pending: controller?.journal.pending?.input,
                                  heartRate: state?.phase == .active && controller?.requiresRecovery == false ? controller?.latestHeartRate : nil,
                                  activeEnergy: try? controller?.recordedActiveEnergy(),
                                  restTimerEndAt: controller?.restTimerEndAt)
    }
    /// 两份明确的准备会话不同，才证明有新准备待安装；缺少续练绑定不代表正在同步。
    public static func hasNewerPreparation(currentSession: SessionID?, preparedSession: SessionID?) -> Bool {
        guard let currentSession, let preparedSession else { return false }
        return currentSession != preparedSession
    }
    public var state: TrainingSessionState { controller?.state ?? TrainingSessionState() }
    public var isProcessing: Bool {
        (isStarting && state.phase != .active) || controller?.isPerformingOperation == true
    }
    public var operationLabel: String {
        switch controller?.journal.pending?.input {
        case .start: "正在开始…"
        case .advance, .advanceStage, .resumeFromTransition, .startNextActiveSegment, .undo: "正在切换…"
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
    public var canStartFree: Bool {
        permitsFreeWorkout && !isProcessing && controller?.requiresRecovery != true
            && !isSynchronizing && !(hasNewerPreparation && !hasPreparedIdentity && !preparationFailed)
            && (state.phase == .ready || state.phase == .finished)
    }
    public var usesLivePages: Bool {
        switch screen {
        case .live, .paused, .switched: true
        default: false
        }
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
            if state.openSegment?.kind == .transition { return .transition }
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
    public var nextStage: WorkoutStage? { state.nextStage }
    public var selectedStageID: String? {
        if let selected = state.selectedStartStageID { return selected }
        if state.plan?.content.stages?.isEmpty == false, controller?.journal.entries.isEmpty == true {
            return state.availableStages.first?.id
        }
        return state.availableStages.first { $0.partRole == state.selectedStart }?.id
    }
    public var currentStageID: String? {
        state.openSegment?.stageID ?? state.availableStages.first { $0.partRole == state.currentPart }?.id
    }
    public var laterStages: [WorkoutStage] {
        guard !state.isFreeWorkout, let index = state.availableStages.firstIndex(where: { $0.id == currentStageID }) else { return [] }
        if state.openSegment?.stageID == nil {
            return state.availableStages.dropFirst(index + 1).filter { $0.partRole != state.currentPart }
        }
        return Array(state.availableStages.dropFirst(index + 1))
    }
    public var canFinishStage: Bool {
        canCountRound && (state.currentPart == .wod || state.isFreeWorkout)
    }
    public var focusMode: LiveFocusMode { state.liveFocusMode }
    public var focusTimer: LiveStageTimer? { state.liveStageTimer }
    public var strengthSets: LiveStrengthSets? { state.liveStrengthSets }
    public var canCompleteStrengthSet: Bool { state.plateGuide?.ready != false && canCountRound && strengthSets?.canComplete == true }
    public var focusStageIndex: Int? { state.availableStages.firstIndex { $0.id == currentStageID } }
    public var focusStageBadge: String {
        if focusMode == .free { return "自由训练" }
        let timer = state.liveTimerSpec
        let title = timer == .free ? (currentTitle ?? "自由计时") : timer.todayLabel
        guard let index = focusStageIndex, index < 26, let letter = UnicodeScalar(65 + index) else { return title }
        return "\(letter) · \(title)"
    }
    public var focusMovementSummary: String? {
        guard let stage = state.currentStage else { return nil }
        let lines = stage.text.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        let movements = lines.count > 1 && StageTimerSpec.infer(from: lines[0]) != nil ? Array(lines.dropFirst()) : lines
        return movements.isEmpty ? nil : movements.joined(separator: " · ")
    }
    public var focusStrengthTarget: (title: String, text: String)? {
        guard focusMode == .strength, let stage = state.currentStage else { return nil }
        if let guide = state.plateGuide, let target = guide.steps.last?.after {
            return ("本次目标", "\(target.totalKg) kg")
        }
        // 当前建议按类别存储，只在能明确归属唯一力量段时取用。
        if state.availableStages.filter({ $0.partRole == .strengthAndSkill }).count == 1,
           let advice = state.snapshot?.recommendations, advice.freshness == .current {
            let texts = [advice.partTexts?[.strengthAndSkill]].compactMap { $0 }
                + advice.items.filter { $0.part == .strengthAndSkill }.map(\.text)
            if let target = Self.explicitLoad(in: texts.joined(separator: "\n")) {
                return ("建议目标配重", target)
            }
        }
        return Self.explicitLoad(in: stage.text).map { ("课表配重", $0) }
    }
    public var lapSplit: LiveLapSplit? {
        guard let open = state.openSegment, let end = state.reliableThrough else { return nil }
        return LiveLapSplit(rounds: state.rounds, segment: open, through: end, pauses: state.pauses)
    }
    public var focusHeartRate: HeartRateSample? {
        guard state.timing == .running, let heartRate, let now = state.reliableThrough,
              (0...HeartRateLoad.maximumSampleInterval).contains(now.timeIntervalSince(heartRate.timestamp)),
              state.pauses.last.map({ heartRate.timestamp >= $0.interval.end }) ?? true else { return nil }
        if strengthSets?.resting == true, let completed = state.lastStrengthSetCompletedAt,
           heartRate.timestamp < completed { return nil }
        return heartRate
    }
    public var focusHeartRateZone: LiveHeartRateZone? {
        LiveHeartRateZone(bpm: focusHeartRate?.beatsPerMinute, maximum: maximumHeartRate)
    }
    private static let loadPattern = /(?i)(?:^|[^\d.%])(\d+(?:\.\d+)?(?:\s*[-–—~～]\s*\d+(?:\.\d+)?)?)\s*(kg|lbs?|公斤|千克|磅)(?![a-z])/
    private static func explicitLoad(in text: String) -> String? {
        let targets = text.split(whereSeparator: \.isNewline).flatMap { line in
            // 单独列出的 1RM 是参考值，不能当作组训练配重。
            if line.lowercased().trimmingCharacters(in: .whitespaces).hasPrefix("1rm") { return [String]() }
            return line.matches(of: loadPattern).map { match in
                let amount = match.1
                let unit = match.2.lowercased()
                return "\(amount) \(unit)"
            }
        }
        let unique = Set(targets)
        return unique.count == 1 ? unique.first : nil
    }
    public var restTimerEndAt: Date? { controller?.restTimerEndAt }
    public var canCountRound: Bool {
        !isProcessing && state.phase == .active && state.timing == .running
            && state.openSegment?.kind == .active && !state.endConfirmationPending && controller?.requiresRecovery == false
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
        return TimedSegment(part: open.part, interval: interval, kind: open.kind).totalDuration(excluding: pauses)
    }
    public var activeDuration: TimeInterval? {
        guard let segments = try? state.recordedSegments(), let pauses = try? state.recordedPauses() else { return nil }
        return segments.reduce(0) { $1.kind == .active ? $0 + $1.totalDuration(excluding: pauses) : $0 }
    }
    public var transitionDuration: TimeInterval? { state.openSegment?.kind == .transition ? stageDuration : nil }
    public var lockedHeartRate: HeartRateSample? { controller?.transitionStartHeartRate }
    public var recoveryHeartRate: HeartRateSample? {
        guard let open = state.openSegment, open.kind == .transition,
              let heartRate, heartRate.timestamp > open.startedAt else { return nil }
        return heartRate
    }
    public var lockedStage: TimedSegment? {
        guard state.openSegment?.kind == .transition else { return nil }
        return state.closedSegments.last
    }
    public var currentTitle: String? { state.currentPart.map { title($0, stageID: state.openSegment?.stageID) } }
    public func title(_ part: TrainingPart, stageID: String?) -> String {
        guard let stageID else { return Self.title(part) }
        if state.isFreeWorkout { return "Segment \(stageID)" }
        return state.availableStages.first { $0.id == stageID }?.title ?? Self.title(part)
    }
    public func duration(of segment: TimedSegment) -> TimeInterval {
        segment.totalDuration(excluding: (try? state.recordedPauses()) ?? [])
    }
    public func roundCount(in segment: TimedSegment) -> Int {
        state.rounds.count { $0.part == segment.part && $0.stageID == segment.stageID
            && $0.timestamp >= segment.interval.start && $0.timestamp <= segment.interval.end }
    }
    public var pauseDuration: TimeInterval? {
        try? state.recordedPauses().reduce(0) { $0 + $1.interval.end.timeIntervalSince($1.interval.start) }
    }
    public var endExplanation: String {
        if state.timing == .paused { return "已暂停，确认后才结束。取消后仍保持暂停。" }
        return state.openSegment?.kind == .transition ? "过渡休息仍在计时，确认后结束。" : "计时仍在继续，确认后才结束。"
    }
    public static func title(_ part: TrainingPart) -> String {
        switch part { case .strengthAndSkill: "力量／技巧"; case .wod: "WOD"; case .conditioning: "素质" }
    }
    public static func duration(_ value: TimeInterval) -> String {
        let seconds = Int(exactly: max(0, value).rounded(.down)) ?? Int.max
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

/// 屏幕和 Action intent 共用的命令适配；合法性与全部训练副作用仍由 T07 决定。
public enum WatchWorkoutCommand: Codable, Equatable, Sendable {
    case selectStart(TrainingPart), advanceTo(TrainingPart), switchPart, undo, countRound, undoLastRound, pause, resume, requestEnd, cancelEnd, confirmEnd
    case selectStartStage(String), advanceStage(String)
    case finishCurrentStageAndEnterTransition, resumeFromTransition(to: TrainingPart), startNextActiveSegment
    case plateStep(PlateCommand)
    case startRestTimer(WorkoutRestPreset), cancelRestTimer, completeStrengthSet

    @MainActor public func perform(on controller: WorkoutController, at date: Date) async throws {
        guard !controller.isPerformingOperation else { return }
        switch self {
        case .selectStart(let part): try await controller.selectStart(part, at: date)
        case .selectStartStage(let id): try await controller.selectStartStage(id, at: date)
        case .switchPart: try await controller.switchToNextPart(at: date)
        case .advanceTo(let part): try await controller.advance(to: part, at: date)
        case .advanceStage(let id): try await controller.advance(toStage: id, at: date)
        case .finishCurrentStageAndEnterTransition: try await controller.finishCurrentStageAndEnterTransition(at: date)
        case .resumeFromTransition(let part): try await controller.resumeFromTransition(to: part, at: date)
        case .startNextActiveSegment: try await controller.startNextActiveSegment(at: date)
        case .startRestTimer(let preset): try controller.startRestTimer(preset)
        case .cancelRestTimer: controller.cancelRestTimer()
        case .undo: try await controller.undo(at: date)
        case .plateStep(let step): try await controller.plateStep(step, at: date)
        case .completeStrengthSet: try await controller.completeStrengthSet(at: date)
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
