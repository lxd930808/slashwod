import Foundation

public struct LapSplitAnalysis: Equatable, Sendable {
    public struct Lap: Equatable, Identifiable, Sendable {
        public var id: Int { number }
        public let number: Int
        public let durationSeconds: TimeInterval
        public let changeFromPrevious: TimeInterval?
        public let ratioToFirst: Double?
        public let ratioToFastest: Double?
        public let barFraction: Double
    }

    public enum Stability: Equatable, Sendable {
        case insufficientLaps, steady, variable
    }

    public let segmentIndex: Int
    public let part: TrainingPart
    public let stageID: String?
    public let laps: [Lap]
    public let averageSeconds: TimeInterval
    public let fastest: Lap
    public let slowest: Lap
    public let maximumSlowdown: Lap?
    public let stability: Stability
}

public enum LapSplitAnalyzer {
    public static func analyze(record: TrainingRecord) -> [LapSplitAnalysis] {
        guard let rounds = record.rounds else { return [] }
        var endsBySegment: [Int: [Date]] = [:]
        for round in rounds {
            // 若旧记录未写阶段 ID，边界上的记轮归入刚结束的同类分段。
            guard let index = record.segments.firstIndex(where: {
                $0.kind == .active && $0.part == round.part
                    && (round.stageID == nil || round.stageID == $0.stageID)
                    && $0.interval.start <= round.timestamp && round.timestamp <= $0.interval.end
            }) else { continue } // 零时长尾段只保留计数点，没有可测配速。
            endsBySegment[index, default: []].append(round.timestamp)
        }

        return endsBySegment.keys.sorted().compactMap { index in
            let segment = record.segments[index]
            let ends = endsBySegment[index, default: []]
            let starts = [segment.interval.start] + ends.dropLast()
            let durations = zip(starts, ends).map { start, end in
                guard let interval = try? RecordedInterval(start: start, end: end) else { return 0.0 }
                return TimedSegment(part: segment.part, interval: interval).totalDuration(excluding: record.pauses)
            }
            guard let first = durations.first, let shortest = durations.min(), let longest = durations.max() else { return nil }
            let laps = durations.enumerated().map { offset, duration in
                LapSplitAnalysis.Lap(number: offset + 1, durationSeconds: duration,
                    changeFromPrevious: offset > 0 ? duration - durations[offset - 1] : nil,
                    ratioToFirst: first > 0 ? duration / first : nil,
                    ratioToFastest: shortest > 0 ? duration / shortest : nil,
                    barFraction: longest > 0 ? duration / longest : 0)
            }
            let average = durations.reduce(0) { $0 + $1 / Double(durations.count) }
            let slowdown = laps.filter { ($0.changeFromPrevious ?? 0) > 0 }
                .max { ($0.changeFromPrevious ?? 0) < ($1.changeFromPrevious ?? 0) }
            // 以单阶段最快与最慢轮的极差衡量稳定性，15% 以内视为稳定。
            let stability: LapSplitAnalysis.Stability = laps.count < 2 || average == 0
                ? .insufficientLaps : (longest - shortest) / average <= 0.15 ? .steady : .variable
            return LapSplitAnalysis(segmentIndex: index, part: segment.part, stageID: segment.stageID, laps: laps,
                averageSeconds: average, fastest: laps.min { $0.durationSeconds < $1.durationSeconds }!,
                slowest: laps.max { $0.durationSeconds < $1.durationSeconds }!,
                maximumSlowdown: slowdown, stability: stability)
        }
    }
}
