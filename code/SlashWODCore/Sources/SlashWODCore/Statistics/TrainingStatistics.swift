import Foundation

public enum TrainingStatistics {
    /// 有效读数的算术平均，不按时长加权；缺失判定由采集层显式给出。
    /// 区间采用 [start, end)，整次可靠截止点的有效读数允许保留。
    public static func heartRate(for record: TrainingRecord) throws -> HeartRateReview {
        let start = record.startedAt
        let end = record.recordedThrough
        let gaps = try record.heartRate.gaps.compactMap { gap -> HeartRateGap? in
            let lower = max(start, gap.interval.start)
            let upper = min(end, gap.interval.end)
            guard lower < upper else { return nil }
            return HeartRateGap(interval: try RecordedInterval(start: lower, end: upper))
        }
        if record.heartRate.isSharded, let summary = record.heartRate.shardedSummary {
            return HeartRateReview(summary: summary, runs: [], gaps: gaps, pauses: record.pauses,
                segments: record.segments, completeness: record.heartRate.shardedCompleteness ?? .incomplete,
                includesInterruption: record.conclusion.isInterrupted)
        }
        let holes = gaps.map(\.interval) + record.pauses.map(\.interval)
        var incomplete = record.conclusion.isInterrupted || !gaps.isEmpty
        var unique: [Date: HeartRateSample] = [:]
        for sample in record.heartRate.samples {
            guard sample.timestamp.timeIntervalSinceReferenceDate.isFinite else {
                throw StatisticsError.invalidHeartRateTimestamp
            }
            guard sample.timestamp >= start && sample.timestamp <= end else {
                incomplete = true
                continue
            }
            if let previous = unique[sample.timestamp], previous != sample {
                throw StatisticsError.conflictingHeartRateSamples(sample.timestamp)
            }
            unique[sample.timestamp] = sample
        }
        let samples = unique.values.filter { sample in
            !holes.contains { $0.start <= sample.timestamp && sample.timestamp < $0.end }
        }.sorted { $0.timestamp < $1.timestamp }

        var runs: [HeartRateCurveRun] = []
        var current: [HeartRateSample] = []
        for sample in samples {
            if let previous = current.last,
               holes.contains(where: { $0.start <= sample.timestamp && $0.end > previous.timestamp }) {
                runs.append(HeartRateCurveRun(samples: current))
                current = []
            }
            current.append(sample)
        }
        if !current.isEmpty { runs.append(HeartRateCurveRun(samples: current)) }

        let summary: HeartRateSummary
        if let maximum = samples.map(\.beatsPerMinute).max() {
            // 在线均值避免有限正数直接求和溢出；不插值、不按间隔加权。
            var average = samples[0].beatsPerMinute
            for (index, sample) in samples.enumerated().dropFirst() {
                average += (sample.beatsPerMinute - average) / Double(index + 1)
            }
            summary = try .available(average: HeartRateValue(average), maximum: HeartRateValue(maximum),
                                     completeness: incomplete ? .incomplete : .complete)
        } else {
            summary = .noData
            incomplete = true
        }
        return HeartRateReview(summary: summary, runs: runs, gaps: gaps, pauses: record.pauses,
                               segments: record.segments, completeness: incomplete ? .incomplete : .complete,
                               includesInterruption: record.conclusion.isInterrupted)
    }

    /// 只接受活动能量增量。coverage 是上游对采集完整性的声明，不能省略。
    /// 即便声明 complete，仍检查未暂停区间是否覆盖；相交样本拒绝以防重复求和。
    public static func activeEnergy(samples: [EstimatedActivitySample],
                                    during interval: RecordedInterval, pauses: [ActivePause],
                                    coverage: DataCompleteness) throws -> ActiveEnergySummary {
        let sorted = samples.sorted { $0.interval.start < $1.interval.start }
        for (a, b) in zip(sorted, sorted.dropFirst()) where a.interval.end > b.interval.start {
            throw StatisticsError.overlappingEnergySamples
        }
        let active = try subtract(pauses.map(\.interval), from: interval)
        var sum: Decimal?
        var accepted: [RecordedInterval] = []
        var completeness: EnergyCompleteness = coverage == .complete ? .complete : .missingSamples
        for sample in sorted {
            let window = sample.interval
            guard active.contains(where: { overlaps($0, window) }) else { continue }
            if pauses.contains(where: { overlaps($0.interval, window) }) {
                completeness = .cannotSeparateActivePauses
                continue
            }
            guard window.start >= interval.start && window.end <= interval.end else {
                if completeness == .complete { completeness = .missingSamples }
                continue // 跨越可靠截止也不能按比例截取。
            }
            sum = try add(sum, sample.kilocalories)
            accepted.append(window)
        }
        for window in active where try !subtract(accepted, from: window).isEmpty {
            if completeness == .complete { completeness = .missingSamples }
        }
        return try energyResult(sum: sum, completeness: completeness)
    }

    /// T02 记录已存储可靠非暂停活动能量；此处不再次扣暂停或猜算。
    public static func activeEnergy(for record: TrainingRecord) throws -> ActiveEnergySummary {
        let completeness = record.conclusion.isInterrupted && record.activeEnergy.completeness == .complete
            ? EnergyCompleteness.missingSamples : record.activeEnergy.completeness
        return try energyResult(sum: record.activeEnergy.kilocalories, completeness: completeness)
    }

    static func energyResult(sum: Decimal?, completeness: EnergyCompleteness) throws -> ActiveEnergySummary {
        guard let sum else {
            return .noData(completeness: completeness == .complete ? .missingSamples : completeness)
        }
        return try .available(EstimatedActiveEnergy(kilocalories: sum, completeness: completeness))
    }

    static func add(_ total: Decimal?, _ value: Decimal) throws -> Decimal {
        guard var lhs = total else { return value }
        var rhs = value
        var result = Decimal()
        guard NSDecimalAdd(&result, &lhs, &rhs, .plain) == .noError else {
            throw StatisticsError.numericOverflow
        }
        return result
    }

    private static func overlaps(_ a: RecordedInterval, _ b: RecordedInterval) -> Bool {
        a.start < b.end && b.start < a.end
    }

    /// 区间差集；重叠暂停只扣一次，不把正常休息视为暂停。
    private static func subtract(_ holes: [RecordedInterval], from interval: RecordedInterval) throws -> [RecordedInterval] {
        var cursor = interval.start
        var result: [RecordedInterval] = []
        for hole in holes.sorted(by: { $0.start < $1.start }) where overlaps(hole, interval) {
            let lower = max(hole.start, interval.start)
            let upper = min(hole.end, interval.end)
            if lower > cursor { result.append(try RecordedInterval(start: cursor, end: lower)) }
            cursor = max(cursor, upper)
        }
        if cursor < interval.end { result.append(try RecordedInterval(start: cursor, end: interval.end)) }
        return result
    }
}
