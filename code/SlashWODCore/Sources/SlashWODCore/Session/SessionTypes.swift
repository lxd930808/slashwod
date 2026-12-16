import Foundation

public enum SessionPhase: Equatable, Sendable { case ready, active, awaitingRecovery, finished }
public enum SessionTiming: Equatable, Sendable { case running, paused }

/// 调用方提供的操作来源与可达性事实；不发送消息、不保存失败指令。
public enum SessionControlSource: Equatable, Sendable {
    case watch
    case phone(watchReachable: Bool)
    case phoneSolo
}

/// 必要授权由设备层核查；心率读不到不能冒充必要授权缺失。
public enum SessionStartAuthorization: Equatable, Sendable {
    case ready
    case missingRequired(String)
}

public enum SessionAction: Equatable, Sendable {
    case selectStart(TrainingPart)
    case selectStartStage(String)
    case start(id: SessionID, authorization: SessionStartAuthorization, checkIn: PreWorkoutCheckIn? = nil)
    case advance(to: TrainingPart)
    case advanceStage(String)
    case finishCurrentStageAndEnterTransition
    case resumeFromTransition(to: TrainingPart)
    case startNextActiveSegment
    case undoLastSwitch
    case plateStep(PlateCommand)
    case countRound, undoLastRound, completeStrengthSet
    case pause, resume, requestEnd, cancelEnd, confirmEnd
}

/// 中断截止的证据来源；发现中断的事件时刻本身不能证明会话持续运行。
public enum SessionInterruptionEvidence: Equatable, Sendable {
    /// 没有额外设备证据，保留状态中最后已确认的 reliableThrough，不接收新时刻。
    case appLastKnownOnly
    /// 设备层已证实同一会话连续维持原运行／暂停状态至该时刻。
    case deviceConfirmedThrough(Date)
}

public enum SessionEvent: Equatable, Sendable {
    case prepare(ConfirmedPlan)
    case command(SessionAction, source: SessionControlSource)
    case browse(TrainingPart)
    /// 单纯读数缺失不改变计时；不携带或统计传感器数据。
    case heartRateUnavailable
    /// 调用方已可靠确认会话计时至输入时刻，与最后一条心率无关。
    case checkpoint
    case interruptionDetected(evidence: SessionInterruptionEvidence)
    /// 设备层已验证会话身份、课表版本、运行状态及恢复期间的连续性。
    case recover(id: SessionID, planVersion: PlanVersionID, timing: SessionTiming)
    case recoveryFailed
    /// 只沿用刚才中断的课表；同步状态必须由调用方重新核实。
    case prepareContinuation(watchSync: PlanSyncStatus)
}

public enum SessionUndefinedPolicy: Equatable, Sendable {
    case advanceWhilePaused
    case controlsDuringEndConfirmation
}

public enum SessionRejection: Error, Equatable, Sendable {
    case invalidTime, timeMovedBackwards, invalidReliableTime, missingReliableTime
    case planNotConfirmed, planNotSynced(PlanSyncStatus), noTrainingContent
    case emptyPart(TrainingPart), alreadyStarted, notStarted, sessionFinished, recoveryPending
    case watchUnavailable, phoneStartNotEnabled, missingAuthorization(String), reusedSessionID
    case samePart, cannotMoveBackwards, zeroLengthStage, noSwitchToUndo
    case unknownStage, transitionRequired, stageAlreadyFinished, noNextStage
    case roundWhilePaused, noRoundToUndo, phoneRoundNotEnabled
    case strengthSetUnavailable
    case alreadyPaused, notPaused, endAlreadyRequested, endNotRequested
    case recoveryNotPending, recoveryIdentityMismatch, recoveryTimingMismatch
    case noInterruptedSession, invalidContinuationSync
    case policyNotDefined(SessionUndefinedPolicy)
}

/// 开放阶段与 T02 的正时长闭合区间分开，开始瞬间不伪造一段时长。
public struct OpenSessionSegment: Equatable, Sendable {
    public let part: TrainingPart
    public let startedAt: Date
    public let kind: SegmentKind
    public let stageID: String?

    public init(part: TrainingPart, startedAt: Date, kind: SegmentKind = .active, stageID: String? = nil) {
        self.part = part; self.startedAt = startedAt; self.kind = kind; self.stageID = stageID
    }

    func closing(at end: Date) throws -> TimedSegment {
        TimedSegment(part: part, interval: try RecordedInterval(start: startedAt, end: end), kind: kind, stageID: stageID)
    }
}

/// 完成的纯时间线；传感器与保存状态由后续任务显式组合，不能默认冒报成功。
public struct SessionCompletion: Equatable, Sendable {
    public let id: SessionID
    public let startedAt: Date
    public let snapshot: TrainingStartSnapshot
    public let segments: [TimedSegment]
    public let pauses: [ActivePause]
    public let conclusion: TrainingConclusion
    public let rounds: [TrainingRound]

    public var activeWorkoutDuration: TimeInterval { segments.duration(of: .active, excluding: pauses) }
    public var transitionDuration: TimeInterval { segments.duration(of: .transition, excluding: pauses) }

    public var totalDuration: TimeInterval {
        activeWorkoutDuration + transitionDuration
    }

    public func makeRecord(heartRate: HeartRateSeries, activeEnergy: EstimatedActiveEnergy,
                           notes: TrainingNotes, localSave: LocalSaveStatus,
                           phoneSync: WatchToPhoneSyncStatus,
                           heartRateSource: HeartRateSourceMetadata? = nil) throws -> TrainingRecord {
        try TrainingRecord(id: id, startedAt: startedAt, conclusion: conclusion, segments: segments,
                           pauses: pauses, heartRate: heartRate, activeEnergy: activeEnergy,
                           startSnapshot: snapshot, notes: notes, localSave: localSave, phoneSync: phoneSync,
                           rounds: rounds, whiteboardImages: snapshot.whiteboardImages,
                           heartRateSource: heartRateSource, isFreeWorkout: snapshot.isFreeWorkout)
    }
}

/// 分段变更包含闭合列表的最小尾部替换，以及开放阶段的前后值。
/// 撤销时会移除误切边界，调用方不得将变更当成另开一段。
public struct SessionSegmentChanges: Equatable, Sendable {
    public let removed: [TimedSegment]
    public let appended: [TimedSegment]
    public let previousOpen: OpenSessionSegment?
    public let currentOpen: OpenSessionSegment?
}

public struct SessionTransition: Equatable, Sendable {
    public let state: TrainingSessionState
    public let segments: SessionSegmentChanges
    /// 准备中断后续练时交回旧结论；调用方须保留为独立记录。
    public let retainedInterruption: SessionCompletion?
}
