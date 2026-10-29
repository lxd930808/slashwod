import Foundation

public enum StatisticsError: Error, Equatable, Sendable {
    case invalidHeartRateTimestamp
    case conflictingHeartRateSamples(Date)
    case overlappingEnergySamples
    case conflictingRecords(SessionID)
    case unsupportedCalendar
    case numericOverflow
}

/// 一组可连续绘制的实际读数。不同组之间禁止连线，也不插值或补零。
public struct HeartRateCurveRun: Equatable, Sendable {
    public let samples: [HeartRateSample]
}

public struct HeartRateReview: Equatable, Sendable {
    public let summary: HeartRateSummary
    public let runs: [HeartRateCurveRun]
    public let gaps: [HeartRateGap]
    public let pauses: [ActivePause]
    /// 实际分段及边界；不是分阶段的心率汇总。
    public let segments: [TimedSegment]
    public let completeness: DataCompleteness
    public let includesInterruption: Bool
}

/// 上游明确识别的活动能量增量，非累计表头、非静息能量、非器械成绩。
/// 区间内部不能再可靠细分时，汇总函数不会按时间比例拆分。
public struct EstimatedActivitySample: Equatable, Sendable {
    public let interval: RecordedInterval
    public let kilocalories: Decimal

    public init(interval: RecordedInterval, kilocalories: Decimal) throws {
        _ = try PositiveDecimal(kilocalories)
        self.interval = interval
        self.kilocalories = kilocalories
    }
}

/// 保留 T02 的估算值及 EnergyCompleteness，同时要求调用方处理暂无数据。
public enum ActiveEnergySummary: Equatable, Sendable {
    case noData(completeness: EnergyCompleteness)
    case available(EstimatedActiveEnergy)

    public var completeness: EnergyCompleteness {
        switch self {
        case .noData(let completeness): completeness
        case .available(let energy): energy.completeness
        }
    }
    public var isEstimated: Bool { true }
    public var isDataIncomplete: Bool {
        switch self {
        case .noData(let completeness): completeness != .cannotSeparateActivePauses
        case .available(let energy): energy.isDataIncomplete
        }
    }

    /// T05 可把同一口径的值存入既有契约；不会补零。
    public func recordValue() throws -> EstimatedActiveEnergy {
        switch self {
        case .noData(let completeness):
            try EstimatedActiveEnergy(kilocalories: nil, completeness: completeness)
        case .available(let energy): energy
        }
    }
}

public enum RecordedDurationSummary: Equatable, Sendable {
    case noData
    case available(seconds: TimeInterval, completeness: DataCompleteness)
}

public struct MonthlyTotals: Equatable, Sendable {
    public let trainingDays: Int
    public let trainingCount: Int
    public let duration: RecordedDurationSummary
    public let activeEnergy: ActiveEnergySummary
    public let includesInterruptions: Bool
    public let completeness: DataCompleteness
}

public enum MonthlySummary: Equatable, Sendable {
    case available(MonthlyTotals)
    /// confirmedRecordsOnly 不能作为全月最终总量展示；计数取舍仍属 P-04。
    case countingPolicyRequired(recordIDs: [SessionID], confirmedRecordsOnly: MonthlyTotals)
}

public struct MonthlyStatistics: Equatable, Sendable {
    /// 按开始日分组，保留整条独立记录；组内保持调用方顺序，不制定排序政策。
    public let recordsByDay: [CalendarDay: [TrainingRecord]]
    public let summary: MonthlySummary
    /// 与月度训练次数采用同一去重、月份及有效分段口径；空 WOD 不计入。
    public let wodTypeCounts: [WODType: Int]
}
