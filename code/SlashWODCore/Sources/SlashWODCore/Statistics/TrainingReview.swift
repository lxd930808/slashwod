import Foundation

/// T14 的一次性读取结果：保留 T04 全部状态，界面不接触原始读数来重新统计。
public struct TrainingReview: Equatable, Sendable {
    public let record: TrainingRecord
    public let heartRate: HeartRateReview
    public let activeEnergy: ActiveEnergySummary
    public let duration: RecordedDurationSummary
    public let segments: [SegmentDurationReview]
    public let countingPolicyRequired: Bool
}

public struct SegmentDurationReview: Equatable, Sendable {
    public let segment: TimedSegment
    public let duration: RecordedDurationSummary
}

extension TrainingStatistics {
    /// 组合既有入口，未新增统计口径。整次时长沿用 monthly，分段沿用 T02 的唯一扣暂停函数。
    public static func review(for record: TrainingRecord, calendar: Calendar) throws -> TrainingReview {
        let day = try record.attributionDay(in: calendar)
        let month = try YearMonth(year: day.year, month: day.month)
        let monthly = try monthly(records: [record], month: month, calendar: calendar)
        let duration: RecordedDurationSummary
        let requiresPolicy: Bool
        switch monthly.summary {
        case .available(let totals): duration = totals.duration; requiresPolicy = false
        case .countingPolicyRequired: duration = .noData; requiresPolicy = true
        }
        return try TrainingReview(record: record, heartRate: heartRate(for: record),
            activeEnergy: activeEnergy(for: record), duration: duration,
            segments: record.segments.map { segment in
                SegmentDurationReview(segment: segment,
                    duration: .available(seconds: segment.totalDuration(excluding: record.pauses),
                        completeness: record.conclusion.isInterrupted ? .incomplete : .complete))
            }, countingPolicyRequired: requiresPolicy)
    }
}
