import Foundation

/// 值状态只能通过 reducer 演进；无系统时钟、随机 ID、设备或存储副作用。
public struct TrainingSessionState: Equatable, Sendable {
    public fileprivate(set) var plateProgress: [String: Int] = [:]
    public fileprivate(set) var plateRevision = 0
    public fileprivate(set) var checkedStacks: [String: [PlateCalculator.Plate]] = [:]
    public fileprivate(set) var skippedAt: [String: Int] = [:]
    public fileprivate(set) var phase: SessionPhase = .ready
    public fileprivate(set) var plan: ConfirmedPlan?
    public fileprivate(set) var selectedStart: TrainingPart?
    public fileprivate(set) var selectedStartStageID: String?
    public fileprivate(set) var availableStages: [WorkoutStage]
    public fileprivate(set) var id: SessionID?
    public fileprivate(set) var startedAt: Date?
    public fileprivate(set) var snapshot: TrainingStartSnapshot?
    public fileprivate(set) var timing: SessionTiming = .running
    public fileprivate(set) var endConfirmationPending = false
    public fileprivate(set) var closedSegments: [TimedSegment] = []
    public fileprivate(set) var openSegment: OpenSessionSegment?
    public fileprivate(set) var pauses: [ActivePause] = []
    public fileprivate(set) var pauseStartedAt: Date?
    public fileprivate(set) var reliableThrough: Date?
    public fileprivate(set) var completion: SessionCompletion?
    public fileprivate(set) var rounds: [TrainingRound] = []
    fileprivate var strengthSetMarks: [Date: [Date]] = [:]
    fileprivate var canUndoRound = false
    fileprivate var lastInputAt: Date?
    fileprivate var canUndo = false
    fileprivate var usedIDs: Set<SessionID> = []

    public init(plan: ConfirmedPlan? = nil) {
        self.plan = plan
        self.selectedStart = plan.flatMap { Self.parts(in: $0).first }
        self.availableStages = Self.stages(in: plan)
        if plan?.content.stages?.contains(where: { $0.stageKind != nil }) == true, let first = availableStages.first {
            selectedStart = first.partRole
            selectedStartStageID = first.id
        }
    }

    public var currentPart: TrainingPart? { openSegment?.part }
    public var canUndoLastSwitch: Bool { phase == .active && canUndo }
    public var currentRoundCount: Int {
        guard let openSegment else { return 0 }
        return rounds.filter { $0.part == openSegment.part && $0.stageID == openSegment.stageID }.count
    }
    public var canUndoLastRound: Bool { phase == .active && canUndoRound }
    public var availableParts: [TrainingPart] { plan.map(Self.parts) ?? [] }
    public var isFreeWorkout: Bool { plan?.isFreeWorkout == true }

    public var currentStage: WorkoutStage? {
        guard let open = openSegment else { return nil }
        if let id = open.stageID { return availableStages.first { $0.id == id } }
        return availableStages.first { $0.partRole == open.part }
    }

    public var liveTimerSpec: StageTimerSpec { currentStage?.timer ?? .free }
    public var liveFocusMode: LiveFocusMode {
        LiveFocusMode(isFreeWorkout: isFreeWorkout, part: currentPart, timer: liveTimerSpec)
    }
    public var liveStageTimer: LiveStageTimer? {
        reliableThrough.flatMap { liveStageTimer(through: $0) }
    }
    private func liveStageTimer(through date: Date) -> LiveStageTimer? {
        guard let open = openSegment, open.kind == .active else { return nil }
        let end = min(date, pauseStartedAt ?? date)
        return LiveStageTimer(spec: liveTimerSpec,
            elapsed: LiveLapSplit.activeSeconds(from: open.startedAt, through: end, pauses: pauses))
    }
    public var lastStrengthSetCompletedAt: Date? {
        openSegment.flatMap { strengthSetMarks[$0.startedAt]?.last }
    }
    public var liveStrengthSets: LiveStrengthSets? {
        reliableThrough.flatMap { strengthSets(through: $0) }
    }
    fileprivate func strengthSets(through date: Date) -> LiveStrengthSets? {
        guard liveFocusMode == .strength, let open = openSegment,
              let timer = liveStageTimer(through: date) else { return nil }
        let marks = strengthSetMarks[open.startedAt] ?? []
        return LiveStrengthSets(spec: liveTimerSpec, timer: timer,
            lastCompletion: marks.last.map { LiveLapSplit.activeSeconds(from: open.startedAt, through: $0, pauses: pauses) },
            completedCount: marks.count,
            plannedCount: liveTimerSpec.kind == .emom ? nil : LiveStrengthSets.plannedCount(in: currentStage?.text))
    }

    public var nextStage: WorkoutStage? {
        guard let openSegment else { return nil }
        if isFreeWorkout, let index = openSegment.stageID.flatMap(Int.init) {
            let number = String(index + 1)
            return WorkoutStage(id: number, title: "Segment \(number)", partRole: openSegment.part, text: "", timer: .free)
        }
        if let id = openSegment.stageID, let index = availableStages.firstIndex(where: { $0.id == id }) {
            return availableStages.dropFirst(index + 1).first
        }
        guard let index = availableParts.firstIndex(of: openSegment.part),
              let part = availableParts.dropFirst(index + 1).first else { return nil }
        return availableStages.first { $0.partRole == part }
    }

    private static func stages(in plan: ConfirmedPlan?) -> [WorkoutStage] {
        plan?.content.effectiveStages.compactMap { stage in
            guard !stage.isWarmup, stage.partRole != nil,
                  !stage.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var stage = stage
            stage.timer = stage.timer ?? StageTimerSpec.infer(from: stage.text)
            return stage
        } ?? []
    }

    fileprivate static func parts(in plan: ConfirmedPlan) -> [TrainingPart] {
        TrainingPart.allCases.filter { !plan.content[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 当前已可靠确认的时间线。查询不推进状态；需要推进时发送 checkpoint。
    public func recordedSegments() throws -> [TimedSegment] {
        var result = closedSegments
        if let open = openSegment, let end = reliableThrough, end > open.startedAt {
            result.append(try open.closing(at: end))
        }
        return result
    }

    public func recordedPauses() throws -> [ActivePause] {
        var result = pauses
        if let start = pauseStartedAt, let end = reliableThrough, end > start {
            result.append(ActivePause(interval: try RecordedInterval(start: start, end: end)))
        }
        return result
    }

    public func recordedDuration() throws -> TimeInterval {
        let pauses = try recordedPauses()
        return try recordedSegments().reduce(0) { $0 + $1.totalDuration(excluding: pauses) }
    }
}

public enum TrainingSessionStateMachine {
    /// 拒绝抛出具名 SessionRejection，输入值不变，没有部分执行。
    public static func reduce(_ state: TrainingSessionState, event: SessionEvent,
                              at now: Date) throws -> SessionTransition {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw SessionRejection.invalidTime }
        if let last = state.lastInputAt, now < last { throw SessionRejection.timeMovedBackwards }
        var next = state
        var retained: SessionCompletion?

        switch event {
        case .browse(let part):
            guard state.plan != nil else { throw SessionRejection.planNotConfirmed }
            guard state.availableParts.contains(part) else { throw SessionRejection.emptyPart(part) }
            return transition(from: state, to: state)
        case .heartRateUnavailable:
            try requireActive(state)
            return transition(from: state, to: state)
        case .prepare(let plan):
            try requireReady(state)
            next = TrainingSessionState(plan: plan)
            next.usedIDs = state.usedIDs
        case .command(let command, let source):
            if case .phone(watchReachable: false) = source { throw SessionRejection.watchUnavailable }
            try apply(command, source: source, to: &next, at: now)
        case .checkpoint:
            try requireActive(state)
            next.reliableThrough = now
        case .interruptionDetected(let evidence):
            try requireActive(state)
            guard let known = state.reliableThrough else { throw SessionRejection.missingReliableTime }
            let cutoff: Date
            switch evidence {
            case .appLastKnownOnly: cutoff = known
            case .deviceConfirmedThrough(let confirmedAt): cutoff = confirmedAt
            }
            // 不准截掉已确认的切换、暂停或 checkpoint。更早的恢复须使用相应可靠快照。
            guard cutoff.timeIntervalSinceReferenceDate.isFinite,
                  cutoff >= known, cutoff <= now else {
                throw SessionRejection.invalidReliableTime
            }
            next.reliableThrough = cutoff
            next.phase = .awaitingRecovery
        case .recover(let id, let version, let timing):
            guard state.phase == .awaitingRecovery else { throw SessionRejection.recoveryNotPending }
            guard id == state.id, version == state.snapshot?.planVersion else {
                throw SessionRejection.recoveryIdentityMismatch
            }
            guard timing == state.timing else { throw SessionRejection.recoveryTimingMismatch }
            next.phase = .active
            next.reliableThrough = now
        case .recoveryFailed:
            guard state.phase == .awaitingRecovery else { throw SessionRejection.recoveryNotPending }
            guard let cutoff = state.reliableThrough else { throw SessionRejection.missingReliableTime }
            try finish(&next, conclusion: .interrupted(recordedThrough: cutoff))
        case .prepareContinuation(let sync):
            guard let old = state.completion, old.conclusion.isInterrupted else {
                throw SessionRejection.noInterruptedSession
            }
            if case .acknowledged(let version) = sync, version != old.snapshot.planVersion {
                throw SessionRejection.invalidContinuationSync
            }
            let plan: ConfirmedPlan
            if let current = state.plan, current.id == old.snapshot.planID, current.version == old.snapshot.planVersion {
                plan = try current.withSyncStatus(sync, recommendations: old.snapshot.recommendations)
            } else {
                plan = try ConfirmedPlan(id: old.snapshot.planID, version: old.snapshot.planVersion,
                    enteredOn: old.snapshot.enteredOn, content: old.snapshot.content, watchSync: sync,
                    recommendations: old.snapshot.recommendations, whiteboardImages: old.snapshot.whiteboardImages,
                    isFreeWorkout: old.snapshot.isFreeWorkout)
            }
            next = TrainingSessionState(plan: plan)
            next.usedIDs = state.usedIDs
            retained = old
        }
        next.lastInputAt = now
        return transition(from: state, to: next, retained: retained)
    }

    private static func requireReady(_ state: TrainingSessionState) throws {
        switch state.phase {
        case .ready: return
        case .active: throw SessionRejection.alreadyStarted
        case .awaitingRecovery: throw SessionRejection.recoveryPending
        case .finished: throw SessionRejection.sessionFinished
        }
    }

    private static func requireActive(_ state: TrainingSessionState) throws {
        switch state.phase {
        case .active: return
        case .ready: throw SessionRejection.notStarted
        case .awaitingRecovery: throw SessionRejection.recoveryPending
        case .finished: throw SessionRejection.sessionFinished
        }
    }

    private static func apply(_ command: SessionAction, source: SessionControlSource,
                              to state: inout TrainingSessionState, at now: Date) throws {
        switch command {
        case .selectStart(let part):
            try requireReady(state)
            guard state.plan != nil else { throw SessionRejection.planNotConfirmed }
            guard state.availableParts.contains(part) else { throw SessionRejection.emptyPart(part) }
            state.selectedStart = part
            state.selectedStartStageID = nil
            return
        case .selectStartStage(let id):
            try requireReady(state)
            guard state.plan != nil else { throw SessionRejection.planNotConfirmed }
            guard let part = state.availableStages.first(where: { $0.id == id })?.partRole else {
                throw SessionRejection.unknownStage
            }
            state.selectedStart = part
            state.selectedStartStageID = id
            return
        case .start(let id, let authorization, let checkIn):
            try requireReady(state)
            guard let plan = state.plan else { throw SessionRejection.planNotConfirmed }
            guard source == .phoneSolo || plan.isFreeWorkout || plan.watchSync == .acknowledged(version: plan.version) else {
                throw SessionRejection.planNotSynced(plan.watchSync)
            }
            guard let part = state.selectedStart else { throw SessionRejection.noTrainingContent }
            if case .missingRequired(let name) = authorization { throw SessionRejection.missingAuthorization(name) }
            guard !state.usedIDs.contains(id) else { throw SessionRejection.reusedSessionID }
            state.usedIDs.insert(id)
            state.id = id
            state.startedAt = now
            state.snapshot = TrainingStartSnapshot(planID: plan.id, planVersion: plan.version,
                enteredOn: plan.enteredOn, content: plan.content, recommendations: plan.recommendations,
                whiteboardImages: plan.whiteboardImages, isFreeWorkout: plan.isFreeWorkout, boxReference: plan.boxReference,
                preWorkoutCheckIn: source == .phoneSolo ? checkIn : nil)
            state.openSegment = OpenSessionSegment(part: part, startedAt: now,
                stageID: plan.isFreeWorkout ? "1" : state.selectedStartStageID)
            state.phase = .active
        default:
            try requireActive(state)
            if state.endConfirmationPending {
                switch command {
                case .cancelEnd, .confirmEnd, .requestEnd: break
                default: throw SessionRejection.policyNotDefined(.controlsDuringEndConfirmation)
                }
            }
            switch command {
            case .advance(let part):
                guard state.availableParts.contains(part) else { throw SessionRejection.emptyPart(part) }
                let open = state.openSegment!
                guard open.kind == .active else { throw SessionRejection.stageAlreadyFinished }
                guard part != open.part else { throw SessionRejection.samePart }
                guard TrainingPart.allCases.firstIndex(of: part)! > TrainingPart.allCases.firstIndex(of: open.part)! else {
                    throw SessionRejection.cannotMoveBackwards
                }
                guard state.timing == .running else { throw SessionRejection.policyNotDefined(.advanceWhilePaused) }
                let id = open.stageID == nil ? nil : state.availableStages.first { $0.partRole == part }?.id
                try switchSegment(&state, to: part, stageID: id, at: now)
            case .advanceStage(let id):
                let open = state.openSegment!
                guard open.kind == .active else { throw SessionRejection.stageAlreadyFinished }
                let stage = try laterStage(in: state) { $0.id == id }
                try switchSegment(&state, to: stage.partRole!, stageID: stage.id, at: now)
            case .finishCurrentStageAndEnterTransition:
                let open = state.openSegment!
                guard open.kind == .active else { throw SessionRejection.stageAlreadyFinished }
                guard state.timing == .running else { throw SessionRejection.policyNotDefined(.advanceWhilePaused) }
                guard now > open.startedAt else { throw SessionRejection.zeroLengthStage }
                state.closedSegments.append(try open.closing(at: now))
                state.openSegment = OpenSessionSegment(part: open.part, startedAt: now, kind: .transition, stageID: open.stageID)
                state.canUndo = false
                state.canUndoRound = false
            case .resumeFromTransition(let part):
                let open = state.openSegment!
                guard open.kind == .transition else { throw SessionRejection.transitionRequired }
                if state.isFreeWorkout, let next = state.nextStage, next.partRole == part {
                    try switchSegment(&state, to: part, stageID: next.id, at: now)
                } else {
                    let stage = try laterStage(in: state) { $0.partRole == part }
                    try switchSegment(&state, to: part, stageID: open.stageID == nil ? nil : stage.id, at: now)
                }
            case .startNextActiveSegment:
                let open = state.openSegment!
                guard state.isFreeWorkout || open.kind == .transition else { throw SessionRejection.transitionRequired }
                guard let next = state.nextStage, let part = next.partRole else { throw SessionRejection.noNextStage }
                try switchSegment(&state, to: part, stageID: open.stageID == nil ? nil : next.id, at: now)
            case .undoLastSwitch:
                guard state.canUndo, let previous = state.closedSegments.popLast() else {
                    throw SessionRejection.noSwitchToUndo
                }
                // 撤销误切后，该段时间归回前一部分；轮次一起归回，不丢弃或重复。
                let open = state.openSegment!
                state.rounds = state.rounds.map {
                    $0.part == open.part && $0.stageID == open.stageID
                        ? TrainingRound(part: previous.part, timestamp: $0.timestamp, stageID: previous.stageID) : $0
                }
                state.canUndoRound = false
                state.openSegment = OpenSessionSegment(part: previous.part, startedAt: previous.interval.start, stageID: previous.stageID)
                state.canUndo = false
            case .plateStep(let step):
                guard source == .watch, state.timing == .running, let guide = state.plateGuide,
                      step == guide.command(step.action), !guide.ready else { throw SessionRejection.strengthSetUnavailable }
                let id = guide.stage.id
                switch step.action {
                case .next: state.plateProgress[id] = guide.index + 1
                case .back where guide.index > 0:
                    state.plateProgress[id] = state.skippedAt.removeValue(forKey: id) ?? (guide.index - 1)
                case .skip where !guide.isFinal:
                    state.skippedAt[id] = guide.index
                    state.plateProgress[id] = guide.steps.count - 1
                case .stack(let plates) where plates.count <= 24 && guide.stage.partRole == .wod:
                    state.checkedStacks[id] = plates
                default: throw SessionRejection.strengthSetUnavailable
                }
                state.plateRevision += 1
            case .completeStrengthSet:
                guard state.plateGuide?.ready != false else { throw SessionRejection.strengthSetUnavailable }
                guard source == .watch, state.timing == .running,
                      let open = state.openSegment, state.strengthSets(through: now)?.canComplete == true else {
                    throw SessionRejection.strengthSetUnavailable
                }
                state.strengthSetMarks[open.startedAt, default: []].append(now)
            case .countRound, .undoLastRound:
                guard state.timing == .running else { throw SessionRejection.roundWhilePaused }
                let open = state.openSegment!
                guard open.kind == .active else { throw SessionRejection.stageAlreadyFinished }
                if command == .countRound {
                    state.rounds.append(TrainingRound(part: open.part, timestamp: now, stageID: open.stageID))
                    state.canUndoRound = true
                } else {
                    guard state.canUndoRound, state.rounds.last?.part == state.currentPart else {
                        throw SessionRejection.noRoundToUndo
                    }
                    state.rounds.removeLast()
                    state.canUndoRound = false
                }
            case .pause:
                guard state.timing == .running else { throw SessionRejection.alreadyPaused }
                state.timing = .paused
                state.pauseStartedAt = now
            case .resume:
                guard state.timing == .paused else { throw SessionRejection.notPaused }
                if let start = state.pauseStartedAt, now > start {
                    state.pauses.append(ActivePause(interval: try RecordedInterval(start: start, end: now)))
                }
                state.pauseStartedAt = nil
                state.timing = .running
            case .requestEnd:
                guard !state.endConfirmationPending else { throw SessionRejection.endAlreadyRequested }
                state.endConfirmationPending = true
            case .cancelEnd:
                guard state.endConfirmationPending else { throw SessionRejection.endNotRequested }
                state.endConfirmationPending = false
            case .confirmEnd:
                guard state.endConfirmationPending else { throw SessionRejection.endNotRequested }
                state.reliableThrough = now
                try finish(&state, conclusion: .ended(at: now, health: .notRequested))
            case .selectStart, .selectStartStage, .start: preconditionFailure("已由前置分支处理")
            }
        }
        state.reliableThrough = now
    }

    private static func laterStage(in state: TrainingSessionState,
                                   matching predicate: (WorkoutStage) -> Bool) throws -> WorkoutStage {
        let open = state.openSegment!
        let stages = state.availableStages
        if let id = open.stageID, let index = stages.firstIndex(where: { $0.id == id }) {
            guard let target = stages.dropFirst(index + 1).first(where: predicate) else {
                throw SessionRejection.noNextStage
            }
            return target
        }
        let parts = state.availableParts
        guard let index = parts.firstIndex(of: open.part),
              let target = stages.first(where: { stage in
                  predicate(stage) && stage.partRole.map { parts.dropFirst(index + 1).contains($0) } == true
              }) else { throw SessionRejection.noNextStage }
        return target
    }

    private static func switchSegment(_ state: inout TrainingSessionState,
                                      to part: TrainingPart, stageID: String?, at now: Date) throws {
        let open = state.openSegment!
        guard state.timing == .running else { throw SessionRejection.policyNotDefined(.advanceWhilePaused) }
        if now > open.startedAt {
            state.closedSegments.append(try open.closing(at: now))
        } else if open.kind == .active {
            throw SessionRejection.zeroLengthStage
        }
        // 拍表边界已锁定，即使下一段立即开始也不允许撤销到上一段。
        state.canUndo = open.kind == .active
        state.canUndoRound = false
        state.openSegment = OpenSessionSegment(part: part, startedAt: now, stageID: stageID)
    }

    private static func finish(_ state: inout TrainingSessionState, conclusion: TrainingConclusion) throws {
        state.closedSegments = try state.recordedSegments()
        state.pauses = try state.recordedPauses()
        state.completion = SessionCompletion(id: state.id!, startedAt: state.startedAt!, snapshot: state.snapshot!,
            segments: state.closedSegments, pauses: state.pauses, conclusion: conclusion, rounds: state.rounds)
        state.openSegment = nil
        state.pauseStartedAt = nil
        state.canUndo = false
        state.canUndoRound = false
        state.endConfirmationPending = false
        state.phase = .finished
    }

    private static func transition(from old: TrainingSessionState, to new: TrainingSessionState,
                                   retained: SessionCompletion? = nil) -> SessionTransition {
        let common = zip(old.closedSegments, new.closedSegments).prefix { $0 == $1 }.count
        return SessionTransition(state: new, segments: SessionSegmentChanges(
            removed: Array(old.closedSegments.dropFirst(common)), appended: Array(new.closedSegments.dropFirst(common)),
            previousOpen: old.openSegment, currentOpen: new.openSegment), retainedInterruption: retained)
    }
}
