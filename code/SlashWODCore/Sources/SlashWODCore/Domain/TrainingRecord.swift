import Foundation

/// 可靠的正时长区间；中断后未知的尾部不得计入用时。
public struct RecordedInterval: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) throws {
        guard start.timeIntervalSinceReferenceDate.isFinite, end.timeIntervalSinceReferenceDate.isFinite, end > start else { throw ContractError.invalidValue("interval end precedes start") }
        self.start = start
        self.end = end
    }

    private enum CodingKeys: String, CodingKey { case start, end }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            start: c.decode(Date.self, forKey: .start),
            end: c.decode(Date.self, forKey: .end)
        )
    }
}

public struct ActivePause: Codable, Equatable, Sendable {
    public let interval: RecordedInterval

    public init(interval: RecordedInterval) {
        self.interval = interval
    }
}

public enum SegmentKind: String, Codable, Sendable { case active, transition }

public struct TimedSegment: Codable, Equatable, Sendable {
    public let part: TrainingPart
    public let interval: RecordedInterval
    public let kind: SegmentKind
    public let stageID: String?

    public init(part: TrainingPart, interval: RecordedInterval, kind: SegmentKind = .active, stageID: String? = nil) {
        self.part = part
        self.interval = interval
        self.kind = kind
        self.stageID = stageID
    }

    private enum CodingKeys: String, CodingKey { case part, interval, kind, stageID }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(part: c.decode(TrainingPart.self, forKey: .part),
            interval: c.decode(RecordedInterval.self, forKey: .interval),
            kind: c.decodeIfPresent(SegmentKind.self, forKey: .kind) ?? .active,
            stageID: c.decodeIfPresent(String.self, forKey: .stageID))
    }
    /// 时长不可写入或编码；包含正常休息，按交集与并集扣除主动暂停。
    /// 此区间口径属于 T02 契约；心率与热量统计算法由 T04 实现。
    public func totalDuration(excluding pauses: [ActivePause]) -> TimeInterval {
        let intersections = pauses.compactMap { pause -> (Date, Date)? in
            let start = max(interval.start, pause.interval.start)
            let end = min(interval.end, pause.interval.end)
            return end > start ? (start, end) : nil
        }.sorted { $0.0 < $1.0 }
        var paused: TimeInterval = 0
        var lastEnd = interval.start
        for (start, end) in intersections where end > lastEnd {
            paused += end.timeIntervalSince(max(start, lastEnd))
            lastEnd = end
        }
        return interval.end.timeIntervalSince(interval.start) - paused
    }
}

extension Array where Element == TimedSegment {
    func duration(of kind: SegmentKind, excluding pauses: [ActivePause]) -> TimeInterval {
        reduce(0) { $1.kind == kind ? $0 + $1.totalDuration(excluding: pauses) : $0 }
    }
}

public struct HeartRateSample: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let beatsPerMinute: Double

    public init(timestamp: Date, beatsPerMinute: Double) throws {
        _ = try HeartRateValue(beatsPerMinute)
        self.timestamp = timestamp
        self.beatsPerMinute = beatsPerMinute
    }
    private enum CodingKeys: String, CodingKey { case timestamp, beatsPerMinute }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(timestamp: c.decode(Date.self, forKey: .timestamp),
                      beatsPerMinute: c.decode(Double.self, forKey: .beatsPerMinute))
    }
}

public struct HeartRateGap: Codable, Equatable, Sendable {
    public let interval: RecordedInterval

    public init(interval: RecordedInterval) {
        self.interval = interval
    }
}

public struct HeartRateSeries: Codable, Equatable, Sendable {
    public let samples: [HeartRateSample]
    public let gaps: [HeartRateGap]
    public let shardedSummary: HeartRateSummary?
    public let shardedCompleteness: DataCompleteness?
    public let shardedSampleCount: Int?
    let shardedSustainedPeak: Double?

    public var isSharded: Bool { samples.isEmpty && (shardedSampleCount ?? 0) > 0 }

    public init(samples: [HeartRateSample], gaps: [HeartRateGap]) {
        self.init(samples: samples, gaps: gaps, summary: nil, completeness: nil, sampleCount: nil, sustainedPeak: nil)
    }

    private init(samples: [HeartRateSample], gaps: [HeartRateGap], summary: HeartRateSummary?,
                 completeness: DataCompleteness?, sampleCount: Int?, sustainedPeak: Double?) {
        self.samples = samples
        self.gaps = gaps
        self.shardedSummary = summary
        self.shardedCompleteness = completeness
        self.shardedSampleCount = sampleCount
        self.shardedSustainedPeak = sustainedPeak
    }

    private enum CodingKeys: String, CodingKey {
        case samples, gaps, shardedSummary, shardedCompleteness, shardedSampleCount, shardedSustainedPeak
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(samples: c.decode([HeartRateSample].self, forKey: .samples),
            gaps: c.decode([HeartRateGap].self, forKey: .gaps),
            summary: c.decodeIfPresent(HeartRateSummary.self, forKey: .shardedSummary),
            completeness: c.decodeIfPresent(DataCompleteness.self, forKey: .shardedCompleteness),
            sampleCount: c.decodeIfPresent(Int.self, forKey: .shardedSampleCount),
            sustainedPeak: c.decodeIfPresent(Double.self, forKey: .shardedSustainedPeak))
    }

    public func hydrated(samples: [HeartRateSample]) -> HeartRateSeries {
        HeartRateSeries(samples: samples, gaps: gaps)
    }

    public func compacted(summary: HeartRateSummary, completeness: DataCompleteness, sampleCount: Int) -> HeartRateSeries {
        compacted(summary: summary, completeness: completeness, sampleCount: sampleCount, sustainedPeak: nil)
    }

    /// 持续峰值沿用心率负荷的最大心率口径，普通峰值仍由 summary 提供。
    public func compacted(summary: HeartRateSummary, completeness: DataCompleteness, sampleCount: Int,
                          sustainedPeak: Double?) -> HeartRateSeries {
        HeartRateSeries(samples: [], gaps: gaps, summary: summary, completeness: completeness,
                        sampleCount: sampleCount, sustainedPeak: sustainedPeak)
    }
}

public enum HeartRateSummary: Codable, Equatable, Sendable {
    case noData
    case available(average: HeartRateValue, maximum: HeartRateValue, completeness: DataCompleteness)
}
public enum EnergyCompleteness: String, Codable, CaseIterable, Sendable {
    case complete, missingSamples, cannotSeparateActivePauses
}
/// 有数据时只保留可靠的非暂停活动热量；不存在精确实测类型。
public struct EstimatedActiveEnergy: Codable, Equatable, Sendable {
    public let kilocalories: Decimal?
    public let completeness: EnergyCompleteness

    public init(kilocalories: Decimal?, completeness: EnergyCompleteness) throws {
        if let kilocalories { _ = try PositiveDecimal(kilocalories) }
        self.kilocalories = kilocalories
        self.completeness = completeness
    }
    private enum CodingKeys: String, CodingKey { case kilocalories, completeness }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(kilocalories: c.decodeIfPresent(Decimal.self, forKey: .kilocalories),
                      completeness: c.decode(EnergyCompleteness.self, forKey: .completeness))
    }
    public var isEstimated: Bool { true }
    /// 暂停边界无法拆分属于正常排除，不再作为采集缺失；保留原编码以兼容历史。
    public var isDataIncomplete: Bool {
        completeness == .missingSamples || (kilocalories == nil && completeness != .cannotSeparateActivePauses)
    }
}

public enum LocalSaveStatus: Codable, Equatable, Sendable {
    case notSaved
    case saving
    case saved
    case failed(OperationFailure)
    case deferred(OperationFailure)
}
public enum WatchToPhoneSyncStatus: Codable, Equatable, Sendable {
    case notRequested
    case awaitingAcknowledgement(MessageID)
    case acknowledged
    case failed(OperationFailure)
}
public enum HealthWriteStatus: Codable, Equatable, Sendable {
    case notRequested
    case awaitingConfirmation
    case saved(HealthWorkoutID)
    case retryPending(OperationFailure)
    case needsAuthorization
    case notApplicable
}
/// 正常结束的健康写入状态；“不适用”只能由中断结论导出。
public enum EndedHealthWriteStatus: Codable, Equatable, Sendable {
    case notRequested
    case awaitingConfirmation
    case saved(HealthWorkoutID)
    case retryPending(OperationFailure)
    case needsAuthorization

    public var healthWrite: HealthWriteStatus {
        switch self {
        case .notRequested: .notRequested
        case .awaitingConfirmation: .awaitingConfirmation
        case .saved(let id): .saved(id)
        case .retryPending(let failure): .retryPending(failure)
        case .needsAuthorization: .needsAuthorization
        }
    }
}
/// 中断记录不能声明正常结束或健康写入成功。
public enum TrainingConclusion: Codable, Equatable, Sendable {
    case ended(at: Date, health: EndedHealthWriteStatus)
    case interrupted(recordedThrough: Date)

    public var recordedThrough: Date {
        switch self {
        case .ended(let date, _), .interrupted(let date): date
        }
    }
    public var endedAt: Date? {
        if case .ended(let date, _) = self { return date }
        return nil
    }
    public var healthWrite: HealthWriteStatus {
        switch self {
        case .ended(_, let health): health.healthWrite
        case .interrupted: .notApplicable
        }
    }
    public var isInterrupted: Bool {
        if case .interrupted = self { return true }
        return false
    }
}
public struct TrainingNotes: Codable, Equatable, Sendable {
    public let strengthAndSkill: String?
    public let wod: String?
    public let conditioning: String?

    public init(strengthAndSkill: String?, wod: String?, conditioning: String?) {
        self.strengthAndSkill = strengthAndSkill
        self.wod = wod
        self.conditioning = conditioning
    }
}

/// 用户完成一轮的时间点；编号由所属部分内的顺序生成，不单独持久化。
public struct TrainingRound: Codable, Equatable, Sendable {
    public let part: TrainingPart
    public let timestamp: Date
    public let stageID: String?

    public init(part: TrainingPart, timestamp: Date, stageID: String? = nil) {
        self.part = part
        self.timestamp = timestamp
        self.stageID = stageID
    }
}

public struct TrainingRecord: Codable, Equatable, Sendable {
    public let id: SessionID
    public let startedAt: Date
    public let conclusion: TrainingConclusion
    public let segments: [TimedSegment]
    public let pauses: [ActivePause]
    public let heartRate: HeartRateSeries
    public let activeEnergy: EstimatedActiveEnergy
    public let startSnapshot: TrainingStartSnapshot
    public let notes: TrainingNotes
    public let localSave: LocalSaveStatus
    public let phoneSync: WatchToPhoneSyncStatus
    /// 旧记录缺省为 nil，不迁移，也不展示零轮。
    public let rounds: [TrainingRound]?
    public let strengthLog: StrengthLog?
    public let heartRateLoad: HeartRateLoadSnapshot?
    public let wodScore: WODScore?
    public let completionRPE: Int?
    public let prHighlights: [PRHighlight]
    public let whiteboardImages: [ImageID]
    public let heartRateSource: HeartRateSourceMetadata?
    public let isFreeWorkout: Bool

    public init(id: SessionID, startedAt: Date, conclusion: TrainingConclusion, segments: [TimedSegment],
                pauses: [ActivePause], heartRate: HeartRateSeries, activeEnergy: EstimatedActiveEnergy,
                startSnapshot: TrainingStartSnapshot, notes: TrainingNotes, localSave: LocalSaveStatus,
                phoneSync: WatchToPhoneSyncStatus, rounds: [TrainingRound]? = nil, strengthLog: StrengthLog? = nil,
                heartRateLoad: HeartRateLoadSnapshot? = nil, wodScore: WODScore? = nil, prHighlights: [PRHighlight] = [],
                whiteboardImages: [ImageID] = [], heartRateSource: HeartRateSourceMetadata? = nil,
                isFreeWorkout: Bool = false, completionRPE: Int? = nil) throws {
        guard startedAt.timeIntervalSinceReferenceDate.isFinite, conclusion.recordedThrough.timeIntervalSinceReferenceDate.isFinite, conclusion.recordedThrough >= startedAt else { throw ContractError.invalidValue("record end precedes start") }
        let usesLegacyPartOrder = segments.allSatisfy { $0.kind == .active && $0.stageID == nil }
        var previousEnd = startedAt
        var previousPart = -1
        for segment in segments {
            let partIndex = TrainingPart.allCases.firstIndex(of: segment.part)!
            guard segment.interval.start == previousEnd, segment.interval.end <= conclusion.recordedThrough,
                  !usesLegacyPartOrder || partIndex > previousPart else {
                throw ContractError.invalidValue("segments must be contiguous and legacy parts must progress without duplicates")
            }
            previousEnd = segment.interval.end
            previousPart = partIndex
        }
        guard segments.isEmpty || previousEnd == conclusion.recordedThrough else {
            throw ContractError.invalidValue("segments must cover the full recorded interval")
        }
        guard pauses.allSatisfy({ $0.interval.start >= startedAt && $0.interval.end <= conclusion.recordedThrough }) else {
            throw ContractError.invalidValue("pause outside recorded interval")
        }
        var previousRoundAt = startedAt
        for round in rounds ?? [] {
            // 刚开始或切换的同一时刻计数后中断，可能只有轮次点、尚无正时长尾段。
            // 保留该点，不能为满足校验伪造分段时长。
            let isZeroLengthTail = usesLegacyPartOrder && round.timestamp == conclusion.recordedThrough
                && TrainingPart.allCases.firstIndex(of: round.part)! > previousPart
                && !startSnapshot.content[round.part].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isZeroLengthStageTail = round.timestamp == conclusion.recordedThrough && round.stageID != nil
                && (startSnapshot.isFreeWorkout || FreeWorkoutBinder.isUnmapped(round.stageID) || startSnapshot.content.effectiveStages.contains {
                    $0.id == round.stageID && $0.partRole == round.part && !$0.isWarmup
                })
            guard round.timestamp.timeIntervalSinceReferenceDate.isFinite,
                  round.timestamp >= previousRoundAt, round.timestamp <= conclusion.recordedThrough,
                  segments.contains(where: {
                      $0.kind == .active && $0.part == round.part
                          && (round.stageID == nil || round.stageID == $0.stageID)
                          && round.timestamp >= $0.interval.start && round.timestamp <= $0.interval.end
                  }) || isZeroLengthTail || isZeroLengthStageTail else {
                throw ContractError.invalidValue("round outside its recorded segment or out of order")
            }
            previousRoundAt = round.timestamp
        }
        self.strengthLog = strengthLog
        self.heartRateLoad = heartRateLoad
        self.rounds = rounds?.isEmpty == false ? rounds : nil
        self.id = id
        self.startedAt = startedAt
        self.conclusion = conclusion
        self.segments = segments
        self.pauses = pauses
        self.heartRate = heartRate
        self.activeEnergy = activeEnergy
        self.startSnapshot = startSnapshot
        self.notes = notes
        self.localSave = localSave
        self.phoneSync = phoneSync
        self.wodScore = wodScore
        self.completionRPE = completionRPE
        self.prHighlights = prHighlights
        self.whiteboardImages = whiteboardImages
        self.heartRateSource = heartRateSource
        self.isFreeWorkout = isFreeWorkout
    }

    private enum CodingKeys: String, CodingKey {
        case id, startedAt, conclusion, segments, pauses, heartRate, activeEnergy, startSnapshot, notes
        case localSave, phoneSync, rounds, strengthLog, heartRateLoad, wodScore, prHighlights, whiteboardImages
        case heartRateSource, isFreeWorkout, completionRPE
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: c.decode(SessionID.self, forKey: .id),
            startedAt: c.decode(Date.self, forKey: .startedAt),
            conclusion: c.decode(TrainingConclusion.self, forKey: .conclusion),
            segments: c.decode([TimedSegment].self, forKey: .segments),
            pauses: c.decode([ActivePause].self, forKey: .pauses),
            heartRate: c.decode(HeartRateSeries.self, forKey: .heartRate),
            activeEnergy: c.decode(EstimatedActiveEnergy.self, forKey: .activeEnergy),
            startSnapshot: c.decode(TrainingStartSnapshot.self, forKey: .startSnapshot),
            notes: c.decode(TrainingNotes.self, forKey: .notes),
            localSave: c.decode(LocalSaveStatus.self, forKey: .localSave),
            phoneSync: c.decode(WatchToPhoneSyncStatus.self, forKey: .phoneSync),
            rounds: c.decodeIfPresent([TrainingRound].self, forKey: .rounds),
            strengthLog: c.decodeIfPresent(StrengthLog.self, forKey: .strengthLog),
            heartRateLoad: c.decodeIfPresent(HeartRateLoadSnapshot.self, forKey: .heartRateLoad),
            wodScore: c.decodeIfPresent(WODScore.self, forKey: .wodScore),
            prHighlights: c.decodeIfPresent([PRHighlight].self, forKey: .prHighlights) ?? [],
            whiteboardImages: c.decodeIfPresent([ImageID].self, forKey: .whiteboardImages) ?? [],
            heartRateSource: c.decodeIfPresent(HeartRateSourceMetadata.self, forKey: .heartRateSource),
            isFreeWorkout: c.decodeIfPresent(Bool.self, forKey: .isFreeWorkout) ?? false,
            completionRPE: c.decodeIfPresent(Int.self, forKey: .completionRPE)
        )
    }
    /// 相对容量核对与统计只针对实际记录了力量／技巧分段的训练。
    public var hasStrengthAndSkillSegment: Bool { segments.contains { $0.kind == .active && $0.part == .strengthAndSkill } }
    public var activeWorkoutDuration: TimeInterval { segments.duration(of: .active, excluding: pauses) }
    public var transitionDuration: TimeInterval { segments.duration(of: .transition, excluding: pauses) }
    public var endedAt: Date? { conclusion.endedAt }
    public var recordedThrough: Date { conclusion.recordedThrough }
    public var healthWrite: HealthWriteStatus { conclusion.healthWrite }
    public var isDataIncomplete: Bool {
        let missingHeartRate = heartRate.isSharded
            ? heartRate.shardedCompleteness == .incomplete : heartRate.samples.isEmpty
        return conclusion.isInterrupted || !heartRate.gaps.isEmpty || missingHeartRate || activeEnergy.isDataIncomplete
    }

    public func replacingHeartRate(_ series: HeartRateSeries) throws -> TrainingRecord {
        try deliveryCopy(localSave: localSave, phoneSync: phoneSync, heartRate: series)
    }

    /// 记录归属只取开始时间；日历与时区由调用方提供。
    /// 跨时区产品规则不在本契约中决定（P-04）。
    public func attributionDay(in calendar: Calendar) throws -> CalendarDay {
        let c = calendar.dateComponents([.year, .month, .day], from: startedAt)
        return try CalendarDay(year: c.year!, month: c.month!, day: c.day!)
    }
}

public enum HealthDeletionStatus: Codable, Equatable, Sendable {
    case notApplicable
    case awaitingConfirmation(workout: HealthWorkoutID?)
    case retryPending(workout: HealthWorkoutID?, failure: OperationFailure)
    case deleted
}
/// 删除墓碑不含训练内容；从月历与统计移除后仍保留身份。
public struct DeletedTraining: Codable, Equatable, Sendable {
    public let id: SessionID
    public let healthDeletion: HealthDeletionStatus

    public init(id: SessionID, healthDeletion: HealthDeletionStatus) {
        self.id = id
        self.healthDeletion = healthDeletion
    }
}

