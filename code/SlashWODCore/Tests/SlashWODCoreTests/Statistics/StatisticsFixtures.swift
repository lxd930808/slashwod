import Foundation
import SlashWODCore
import Testing

// 虚构数据，固定 UTC 日期，不读取系统时间。
enum StatsFixture {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    static let month = try! YearMonth(year: 2026, month: 9)
    static func date(_ day: Int = 20, _ hour: Int = 18, _ minute: Int = 0, month: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }
    static func interval(_ start: Double, _ end: Double, base: Date = date()) throws -> RecordedInterval {
        try RecordedInterval(start: base.addingTimeInterval(start), end: base.addingTimeInterval(end))
    }
    static func record(id: Int = 1, start: Date = date(), seconds: Double = 1800,
                       interrupted: Bool = false, pauses: [(Double, Double)] = [],
                       readings: [(Double, Double)] = [(0, 100), (100, 140)],
                       gaps: [(Double, Double)] = [], energy: Decimal? = 200,
                       energyCompleteness: EnergyCompleteness = .complete,
                       segments: [TimedSegment]? = nil, snapshot: TrainingStartSnapshot = Fixture.snapshot,
                       notes: TrainingNotes = Fixture.notes) throws -> TrainingRecord {
        let end = start.addingTimeInterval(seconds)
        return try TrainingRecord(
            id: SessionID(UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", id))!),
            startedAt: start,
            conclusion: interrupted ? .interrupted(recordedThrough: end) : .ended(at: end, health: .notRequested),
            segments: segments ?? [TimedSegment(part: .wod, interval: interval(0, seconds, base: start))],
            pauses: pauses.map { ActivePause(interval: try interval($0.0, $0.1, base: start)) },
            heartRate: HeartRateSeries(samples: readings.map {
                try HeartRateSample(timestamp: start.addingTimeInterval($0.0), beatsPerMinute: $0.1)
            }, gaps: gaps.map { HeartRateGap(interval: try interval($0.0, $0.1, base: start)) }),
            activeEnergy: EstimatedActiveEnergy(kilocalories: energy, completeness: energyCompleteness),
            startSnapshot: snapshot, notes: notes, localSave: .saved, phoneSync: .notRequested)
    }
    static func month(_ records: [TrainingRecord], month: YearMonth = month) throws -> MonthlyStatistics {
        try TrainingStatistics.monthly(records: records, month: month, calendar: calendar)
    }
    static func totals(_ records: [TrainingRecord], month: YearMonth = month) throws -> MonthlyTotals {
        let result = try self.month(records, month: month)
        guard case .available(let totals) = result.summary else {
            Issue.record("Expected resolved totals, got \(result.summary)")
            throw ContractError.invalidValue("unresolved test month")
        }
        return totals
    }
    static func energy(_ summary: ActiveEnergySummary, _ value: Decimal?, _ completeness: EnergyCompleteness) throws {
        #expect(summary.isEstimated)
        #expect(summary.completeness == completeness)
        let stored = try summary.recordValue()
        #expect(stored.kilocalories == value)
        #expect(stored.completeness == completeness)
        if value == nil { #expect(summary == .noData(completeness: completeness)) }
        else { #expect(summary == .available(stored)) }
    }
    static func heart(_ review: HeartRateReview, average: Double, maximum: Double,
                      completeness: DataCompleteness = .complete) throws {
        #expect(review.summary == .available(average: try HeartRateValue(average),
            maximum: try HeartRateValue(maximum), completeness: completeness))
        #expect(review.completeness == completeness)
    }
    static func sample(_ start: Double, _ end: Double, _ kcal: Decimal) throws -> EstimatedActivitySample {
        try EstimatedActivitySample(interval: interval(start, end), kilocalories: kcal)
    }
}
