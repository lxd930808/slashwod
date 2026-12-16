import Foundation

public enum ReadinessLevel: String, Codable, CaseIterable, Sendable {
    case high, normal, reduced
    public var title: String {
        switch self { case .high: "建议高强度"; case .normal: "正常训练"; case .reduced: "降强度" }
    }
    public var message: String {
        switch self {
        case .high: "恢复信号稳定且负荷适中，可按计划尝试高强度训练。"
        case .normal: "按计划训练，留意当下感受并灵活调整。"
        case .reduced: "今天以技巧、轻重量或轻松有氧为主。"
        }
    }
}

public enum ReadinessAvailability: Equatable, Sendable {
    case complete, partial, loadOnly, buildingBaseline
}

public enum ReadinessSignalState: String, Sendable {
    case low = "偏低", normal = "正常", high = "偏高", missing = "暂无数据", baseline = "建立基线中"
}

public struct RecoveryComparison: Equatable, Sendable {
    public let mean: Double?
    public let baseline: Double?
    public let recentCount: Int
    public let baselineCount: Int
    public let isFresh: Bool
    public var deviation: Double? {
        guard let mean, let baseline, baseline > 0, recentCount >= 3, isFresh else { return nil }
        return (mean - baseline) / baseline
    }
}

public struct ReadinessDay: Equatable, Identifiable, Sendable {
    public var id: Date { date }
    public let date: Date
    public let load: Double?
    public let trainingCount: Int
    public let recovery: RecoveryNight?
    public let hrvDeviation: Double?
}

public struct ReadinessResult: Equatable, Sendable {
    public let level: ReadinessLevel
    public let availability: ReadinessAvailability
    public let hrv: RecoveryComparison
    public let restingHeartRate: RecoveryComparison
    public let sleep: RecoveryComparison
    public let temperature: RecoveryComparison
    public let recoveryState: ReadinessSignalState
    public let weeklyLoad: Double?
    public let baselineWeeklyLoad: Double?
    public let loadDeviation: Double?
    public let consecutiveDays: Int
    public let days: [ReadinessDay]
    public let missingSignals: [String]
    public let baselineNights: Int
    public let calculatedAt: Date
    /// 069 试用值，尚未经验证，不代表训练安全线。
    public static let shortSleepTrialThresholdHours: Double = 6
    /// days 最后一项是今天归属的夜晚；缺失时不回退到此前的记录。
    public var lastNightSleepHours: Double? { days.last?.recovery?.sleepHours }
    public var hasShortSleep: Bool {
        lastNightSleepHours.map { $0 < Self.shortSleepTrialThresholdHours } ?? false
    }
    public var remainingNights: Int { max(0, 7 - baselineNights) }
    public var loadState: ReadinessSignalState {
        guard let loadDeviation else { return .missing }
        return loadDeviation >= 0.3 ? .high : loadDeviation < -0.3 ? .low : .normal
    }
    /// 只列实际参与档位判断的依据：负荷要有与前四周的对比才算用上，缺失不充数。
    public var basisItems: [String] {
        var items: [String] = []
        if loadDeviation != nil { items.append("近 7 天负荷") }
        items.append("连续天数")
        if hrv.deviation != nil { items.append("HRV") }
        if sleep.deviation != nil { items.append("睡眠") }
        if restingHeartRate.deviation != nil { items.append("静息心率") }
        return items
    }
    public var basis: String { basisItems.joined(separator: " · ") }
}

public struct ReadinessTrainingDay: Sendable {
    public let date: Date
    public let load: Double?
    public init(date: Date, load: Double?) {
        self.date = date
        self.load = load.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}

public enum ReadinessCalculator {
    public static let algorithmVersion = "readiness-v1-votes-7of30"

    public static func calculate(nights: [RecoveryNight], records: [TrainingRecord],
                                 at date: Date, calendar: Calendar) -> ReadinessResult {
        calculate(nights: nights, trainings: ReadinessTrendLookup.savedSessions(records).filter { !$0.segments.isEmpty }
            .map { ReadinessTrainingDay(date: $0.startedAt, load: $0.heartRateLoad?.result?.total) },
            at: date, calendar: calendar)
    }

    public static func calculate(nights: [RecoveryNight], trainings: [ReadinessTrainingDay],
                                 at date: Date, calendar: Calendar) -> ReadinessResult {
        let today = calendar.startOfDay(for: date)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }
        let unique = Dictionary(grouping: nights.filter { $0.date <= date }, by: { calendar.startOfDay(for: $0.date) })
            .compactMapValues { values in values.count == 1 ? values.first : nil }
        let recent = unique.filter { $0.key >= day(-6) && $0.key <= today }
        let prior = unique.filter { $0.key >= day(-29) && $0.key <= today }
        func comparison(_ key: KeyPath<RecoveryNight, Double?>) -> RecoveryComparison {
            let current = recent.sorted { $0.key < $1.key }.compactMap { $0.value[keyPath: key] }
            let baseline = prior.sorted { $0.key < $1.key }.compactMap { $0.value[keyPath: key] }
            let fresh = recent.contains { $0.key >= day(-1) && $0.value[keyPath: key] != nil }
            return RecoveryComparison(mean: average(current), baseline: baseline.count >= 7 ? average(baseline) : nil,
                recentCount: current.count, baselineCount: baseline.count, isFresh: fresh)
        }
        let hrv = comparison(\.hrv)
        let resting = comparison(\.restingHeartRate)
        let sleep = comparison(\.sleepHours)
        let temperature = comparison(\.wristTemperature)
        let core = [hrv, resting, sleep]
        let hasRecovery = core.contains { $0.mean != nil }
        let needsBaseline = core.contains { $0.mean != nil && $0.baselineCount < 7 }
        let complete = core.allSatisfy { $0.deviation != nil }
        let availability: ReadinessAvailability = !hasRecovery ? .loadOnly
            : needsBaseline ? .buildingBaseline : complete ? .complete : .partial

        let groupedTrainings = Dictionary(grouping: trainings.filter { $0.date <= date },
            by: { calendar.startOfDay(for: $0.date) })
        func load(_ date: Date) -> Double? {
            let items = groupedTrainings[date] ?? []
            guard items.allSatisfy({ $0.load != nil }) else { return nil }
            let total = items.compactMap(\.load).reduce(0, +)
            return total.isFinite ? total : nil
        }
        func total(_ offsets: ClosedRange<Int>) -> Double? {
            let values = offsets.map { load(day($0)) }
            guard values.allSatisfy({ $0 != nil }) else { return nil }
            let sum = values.compactMap { $0 }.reduce(0, +)
            return sum.isFinite ? sum : nil
        }
        let weekly = total(-6...0)
        let previous = total(-34 ... -7).map { $0 / 4 }
        let ratio: Double? = if let weekly, let previous, previous > 0 { (weekly - previous) / previous } else { nil }
        let deviation = ratio.flatMap { $0.isFinite ? $0 : nil }
        var consecutive = 0
        var cursor = groupedTrainings[today] == nil ? -1 : 0
        while groupedTrainings[day(cursor)] != nil {
            consecutive += 1; cursor -= 1
        }

        let adverse = [(hrv.deviation, -0.1, -0.2), (sleep.deviation, -0.1, -0.2),
                       (resting.deviation.map { -$0 }, -0.05, -0.1)]
        let adverseCount = adverse.filter { value, threshold, _ in value.map { $0 <= threshold } ?? false }.count
        let severe = adverse.contains { value, _, threshold in value.map { $0 <= threshold } ?? false }
        let recoveryState: ReadinessSignalState = adverseCount >= 2 || severe ? .low
            : core.contains(where: { $0.deviation != nil }) ? .normal : needsBaseline ? .baseline : .missing
        let reduced = recoveryState == .low || (deviation.map { $0 >= 0.3 } ?? false) || consecutive >= 4
        let high = complete && adverseCount == 0 && (deviation.map { $0 >= -0.3 && $0 <= 0.1 } ?? false)
            && consecutive < 4
        let level: ReadinessLevel = reduced ? .reduced : high ? .high : .normal
        let names = ["HRV", "静息心率", "睡眠"]
        let missing = zip(names, core).compactMap { name, signal -> String? in
            signal.deviation == nil ? name : nil
        }
        let days = (-6...0).map { offset in
            let date = day(offset)
            let night = unique[date]
            let deviation: Double? = if let value = night?.hrv, let baseline = hrv.baseline { (value - baseline) / baseline } else { nil }
            return ReadinessDay(date: date, load: load(date), trainingCount: groupedTrainings[date]?.count ?? 0,
                recovery: night, hrvDeviation: deviation)
        }
        return ReadinessResult(level: level, availability: availability, hrv: hrv, restingHeartRate: resting,
            sleep: sleep, temperature: temperature, recoveryState: recoveryState, weeklyLoad: weekly,
            baselineWeeklyLoad: previous, loadDeviation: deviation, consecutiveDays: consecutive,
            days: days, missingSignals: missing,
            baselineNights: min(7, core.filter { $0.mean != nil }.map(\.baselineCount).min() ?? 0), calculatedAt: date)
    }

    private static func average(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0) { $0 + $1 / Double(values.count) }
    }
}
