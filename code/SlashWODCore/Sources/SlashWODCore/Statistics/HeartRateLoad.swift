import Foundation

public struct MaximumHeartRateReference: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case manual, tanaka, sustainedPeak
        public var label: String {
            switch self { case .manual: "手动填写"; case .tanaka: "年龄公式（估算）"; case .sustainedPeak: "可靠实测峰值" }
        }
    }
    public let value: HeartRateValue
    public let source: Source
    public init(value: HeartRateValue, source: Source) { self.value = value; self.source = source }
}

/// 同时冻结缺少依据的状态和结果，后续设置／算法更新不改变历史。
public struct HeartRateLoadSnapshot: Codable, Equatable, Sendable {
    public let hrMaxUsed: MaximumHeartRateReference?
    public let algorithmVersion: String
    public let result: HeartRateLoad?
    public init(record: TrainingRecord, reference: MaximumHeartRateReference?) {
        hrMaxUsed = reference
        algorithmVersion = HeartRateLoad.algorithmVersion
        result = reference.map { HeartRateLoad.calculate(record, maximum: $0.value) }
    }
    private enum CodingKeys: String, CodingKey { case hrMaxUsed, algorithmVersion, result }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hrMaxUsed = try c.decodeIfPresent(MaximumHeartRateReference.self, forKey: .hrMaxUsed)
        algorithmVersion = try c.decode(String.self, forKey: .algorithmVersion)
        result = try c.decodeIfPresent(HeartRateLoad.self, forKey: .result)
        guard (hrMaxUsed == nil) == (result == nil), !algorithmVersion.isEmpty else {
            throw ContractError.invalidValue("inconsistent heart rate load snapshot")
        }
    }
}

public struct HeartRateLoad: Codable, Equatable, Sendable {
    public static let algorithmVersion = "edwards-v1-hold15-peak15"
    public static let maximumSampleInterval: TimeInterval = 15
    public static let sustainedPeakDuration: TimeInterval = 15
    /// 下标0为低于50%，1…5为五个区间；缺失不混入0档。
    public let zoneSeconds: [TimeInterval]
    public let missingSeconds: TimeInterval
    public let pausedSeconds: TimeInterval
    public let aboveMaximumSeconds: TimeInterval
    public var coveredSeconds: TimeInterval { zoneSeconds.reduce(0, +) }
    public var coverage: Double { coveredSeconds + missingSeconds > 0 ? coveredSeconds / (coveredSeconds + missingSeconds) : 0 }
    public var total: Double? {
        coveredSeconds > 0 ? zoneSeconds.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element / 60 } : nil
    }

    private enum CodingKeys: String, CodingKey { case zoneSeconds, missingSeconds, pausedSeconds, aboveMaximumSeconds }
    private init(zoneSeconds: [TimeInterval], missingSeconds: TimeInterval, pausedSeconds: TimeInterval, aboveMaximumSeconds: TimeInterval) {
        self.zoneSeconds = zoneSeconds; self.missingSeconds = missingSeconds
        self.pausedSeconds = pausedSeconds; self.aboveMaximumSeconds = aboveMaximumSeconds
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let zones = try c.decode([TimeInterval].self, forKey: .zoneSeconds)
        let missing = try c.decode(TimeInterval.self, forKey: .missingSeconds)
        let paused = try c.decode(TimeInterval.self, forKey: .pausedSeconds)
        let above = try c.decode(TimeInterval.self, forKey: .aboveMaximumSeconds)
        guard zones.count == 6, (zones + [missing, paused, above]).allSatisfy({ $0.isFinite && $0 >= 0 }),
              zones.reduce(0, +).isFinite, above <= zones[5] else {
            throw ContractError.invalidValue("invalid heart rate load durations")
        }
        self.init(zoneSeconds: zones, missingSeconds: missing, pausedSeconds: paused, aboveMaximumSeconds: above)
    }

    public static func calculate(_ record: TrainingRecord, maximum: HeartRateValue) -> HeartRateLoad {
        var zones = Array(repeating: 0.0, count: 6)
        var above = 0.0
        for interval in observedIntervals(record) {
            let ratio = interval.bpm / maximum.value
            let zone = [0.5, 0.6, 0.7, 0.8, 0.9].filter { ratio >= $0 }.count
            let duration = interval.end.timeIntervalSince(interval.start)
            zones[zone] += duration
            if ratio > 1 { above += duration }
        }
        let wall = record.recordedThrough.timeIntervalSince(record.startedAt)
        let active = activeDuration(record)
        return HeartRateLoad(zoneSeconds: zones, missingSeconds: max(0, active - zones.reduce(0, +)),
            pausedSeconds: max(0, wall - active), aboveMaximumSeconds: above)
    }

    struct Observation { let start: Date; let end: Date; let bpm: Double; let nextBpm: Double }
    /// 相邻读数最多15秒保持前值；首尾不外推；暂停／缺失后重新建立锚点。
    static func observedIntervals(_ record: TrainingRecord) -> [Observation] {
        let groups = Dictionary(grouping: record.heartRate.samples.filter {
            $0.timestamp >= record.startedAt && $0.timestamp <= record.recordedThrough
                && $0.timestamp.timeIntervalSinceReferenceDate.isFinite
        }, by: { $0.timestamp })
        // 同时刻冲突读数作为缺失屏障，避免选择任意值或桥接前后。
        let samples = groups.values.compactMap { $0.first }.sorted { $0.timestamp < $1.timestamp }
        guard samples.count > 1 else { return [] }
        var result: [Observation] = []
        for (a, b) in zip(samples, samples.dropFirst()) {
            guard Set(groups[a.timestamp]!.map { $0.beatsPerMinute }).count == 1,
                  b.timestamp.timeIntervalSince(a.timestamp) <= maximumSampleInterval else { continue }
            let stops = (record.pauses.map { $0.interval } + record.heartRate.gaps.map { $0.interval })
                .filter { $0.start < b.timestamp && $0.end > a.timestamp }
            guard !stops.contains(where: { $0.start <= a.timestamp }) else { continue }
            let end = min(b.timestamp, stops.map { $0.start }.min() ?? b.timestamp)
            if end > a.timestamp { result.append(Observation(start: a.timestamp, end: end, bpm: a.beatsPerMinute, nextBpm: Set(groups[b.timestamp]!.map { $0.beatsPerMinute }).count == 1 ? b.beatsPerMinute : 0)) }
        }
        return result
    }

    static func activeDuration(_ record: TrainingRecord) -> TimeInterval {
        guard let interval = try? RecordedInterval(start: record.startedAt, end: record.recordedThrough) else { return 0 }
        return TimedSegment(part: .wod, interval: interval).totalDuration(excluding: record.pauses)
    }

    /// 任意连续15秒窗口内取最低心率，再对窗口取最大；单点尖峰不升级参考。
    public static func reliablePeak(_ records: [TrainingRecord]) -> Double? {
        var peak: Double?
        for record in records {
            if record.heartRate.isSharded {
                if let sustainedPeak = record.heartRate.shardedSustainedPeak {
                    peak = max(peak ?? 0, sustainedPeak)
                }
                continue
            }
            let intervals = observedIntervals(record)
            for start in intervals.indices {
                var duration = 0.0
                var floor = Double.infinity
                var end = intervals[start].start
                for interval in intervals[start...] {
                    guard interval.start == end else { break }
                    duration += interval.end.timeIntervalSince(interval.start)
                    floor = min(floor, interval.bpm, interval.nextBpm)
                    end = interval.end
                    if duration >= sustainedPeakDuration {
                        guard floor > 0 else { break }
                        peak = max(peak ?? 0, floor)
                        break
                    }
                }
            }
        }
        return peak
    }

    public static func maximum(profile: PersonalProfile, records: [TrainingRecord], at date: Date, calendar: Calendar) -> MaximumHeartRateReference? {
        if let manual = profile.manualMaximumHeartRate { return MaximumHeartRateReference(value: manual, source: .manual) }
        guard let birth = profile.birthMonth else { return nil }
        // 出生年月采用公历；保留调用方时区，不受系统佛历等日历偏好影响。
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let current = gregorian.dateComponents([.year, .month], from: date)
        guard let year = current.year, let month = current.month else { return nil }
        let age = year - birth.year - (month < birth.month ? 1 : 0)
        guard age >= 0, let formula = try? HeartRateValue(208 - 0.7 * Double(age)) else { return nil }
        if let peak = reliablePeak(records), peak > formula.value, let value = try? HeartRateValue(peak) {
            return MaximumHeartRateReference(value: value, source: .sustainedPeak)
        }
        return MaximumHeartRateReference(value: formula, source: .tanaka)
    }
}

public struct MonthlyHeartRateLoad: Equatable, Sendable {
    public let month: YearMonth
    public let total: Double?
    public let trainingCount: Int
    public let calculatedCount: Int
    public let coveredSeconds: TimeInterval
    public let missingSeconds: TimeInterval
    public var coverage: Double { coveredSeconds + missingSeconds > 0 ? coveredSeconds / (coveredSeconds + missingSeconds) : 0 }
}
extension TrainingStatistics {
    public static func heartRateLoad(records: [TrainingRecord], month: YearMonth, calendar: Calendar) throws -> MonthlyHeartRateLoad {
        let monthly = try monthly(records: records, month: month, calendar: calendar)
        let included = monthly.recordsByDay.values.joined().filter { !$0.segments.isEmpty }
        let results = included.compactMap { $0.heartRateLoad?.result }
        let totals = results.compactMap { $0.total }
        return MonthlyHeartRateLoad(month: month, total: totals.isEmpty ? nil : totals.reduce(0, +),
            trainingCount: included.count, calculatedCount: totals.count,
            coveredSeconds: results.reduce(0) { $0 + $1.coveredSeconds }, missingSeconds: results.reduce(0) { $0 + $1.missingSeconds })
    }
    public static func heartRateLoadTrend(records: [TrainingRecord], through month: YearMonth, calendar: Calendar) throws -> [MonthlyHeartRateLoad] {
        guard calendar.identifier == .gregorian else { throw StatisticsError.unsupportedCalendar }
        guard let end = calendar.date(from: DateComponents(year: month.year, month: month.month, day: 1)) else { throw StatisticsError.numericOverflow }
        return try (-5...0).map { offset in
            guard let date = calendar.date(byAdding: .month, value: offset, to: end) else { throw StatisticsError.numericOverflow }
            return try heartRateLoad(records: records, month: YearMonth(year: calendar.component(.year, from: date), month: calendar.component(.month, from: date)), calendar: calendar)
        }
    }
}
