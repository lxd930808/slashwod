import Foundation
import SlashWODCore
import Testing

@Test("正常组间休息未主动暂停时，仍参与统计")
func normalRestParticipatesInHeartRateAndEnergy() throws {
    let record = try StatsFixture.record(readings: [(0, 180), (600, 90), (1200, 150)])
    try StatsFixture.heart(TrainingStatistics.heartRate(for: record), average: 140, maximum: 180)
    let energy = try TrainingStatistics.activeEnergy(samples: [StatsFixture.sample(0, 600, 100),
        StatsFixture.sample(600, 1200, 20), StatsFixture.sample(1200, 1800, 80)],
        during: StatsFixture.interval(0, 1800), pauses: [], coverage: .complete)
    try StatsFixture.energy(energy, 200, .complete)
}

@Test("无法可靠区分时不能伪称已排除暂停或用按时长比例猜算的数值冒充结果")
func inseparablePauseEnergyIsNeverProrated() throws {
    let pause = try ActivePause(interval: StatsFixture.interval(600, 900))
    for reliable in [false, true] {
        let samples = try [StatsFixture.sample(0, 1200, 210)] + (reliable ? [StatsFixture.sample(1200, 1800, 50)] : [])
        let result = try TrainingStatistics.activeEnergy(samples: samples,
            during: StatsFixture.interval(0, 1800), pauses: [pause], coverage: .complete)
        try StatsFixture.energy(result, reliable ? 50 : nil, .cannotSeparateActivePauses)
        let value = try result.recordValue()
        let record = try StatsFixture.record(pauses: [(600, 900)], energy: value.kilocalories,
            energyCompleteness: value.completeness)
        let month = try StatsFixture.totals([record, StatsFixture.record(id: 2, energy: nil)])
        try StatsFixture.energy(month.activeEnergy, reliable ? 50 : nil, .missingSamples)
        #expect(month.completeness == .incomplete)
    }
}

@Test("部分记录缺少热量时，不能将缺失按 0 当作完整总量")
func missingRecordEnergyPropagatesThroughMonthlyTotal() throws {
    let present = try StatsFixture.record()
    let missing = try StatsFixture.record(id: 2, energy: nil)
    for records in [[present, missing], [missing, present]] {
        let totals = try StatsFixture.totals(records)
        try StatsFixture.energy(totals.activeEnergy, 200, .missingSamples)
        #expect(totals.completeness == .incomplete)
        #expect(totals.duration == .available(seconds: 3600, completeness: .complete))
    }
    try StatsFixture.energy(StatsFixture.totals([missing]).activeEnergy, nil, .missingSamples)
}

@Test("心率缺失区间留空、不连线、不补 0；重叠与乱序缺失区间同样成立")
func unorderedOverlappingGapsAndPauseBoundaries() throws {
    let record = try StatsFixture.record(pauses: [(400, 600), (500, 700)],
        readings: [(700, 140), (0, 100), (300, 120), (400, 240), (699, 240)],
        gaps: [(150, 250), (100, 200)])
    let review = try TrainingStatistics.heartRate(for: record)
    #expect(review.runs.map { $0.samples.map(\.beatsPerMinute) } == [[100], [120], [140]])
    try StatsFixture.heart(review, average: 120, maximum: 140, completeness: .incomplete)
    #expect(try StatsFixture.totals([record]).duration == .available(seconds: 1500, completeness: .complete))
}

@Test("缺失边界与可靠截止之外的心率不会被用来补足；无读数是暂无数据")
func missingAndOutOfRangeHeartRateCannotLookComplete() throws {
    let record = try StatsFixture.record(readings: [(-1, 240), (100, 220), (200, 120), (1800, 140), (1801, 240)],
        gaps: [(100, 200)])
    let review = try TrainingStatistics.heartRate(for: record)
    try StatsFixture.heart(review, average: 130, maximum: 140, completeness: .incomplete)
    #expect(review.runs.flatMap(\.samples).map(\.beatsPerMinute) == [120, 140])
    #expect(try TrainingStatistics.heartRate(for: StatsFixture.record(readings: [])).summary == .noData)
    #expect(try TrainingStatistics.heartRate(for: StatsFixture.record(readings: [(150, 100)], gaps: [(0, 1800)])).summary == .noData)
}

@Test("有效读数算术平均不按时长猜算；重复不加权、冲突读数明确拒绝")
func heartRateMeanDuplicateAndConflictingSamples() throws {
    let record = try StatsFixture.record(readings: [(0, 100), (1, 130), (1700, 160), (1, 130)])
    try StatsFixture.heart(TrainingStatistics.heartRate(for: record), average: 130, maximum: 160)
    let conflict = try StatsFixture.record(readings: [(0, 100), (0, 120)])
    #expect(throws: StatisticsError.conflictingHeartRateSamples(StatsFixture.date())) {
        try TrainingStatistics.heartRate(for: conflict)
    }
    let invalid = try StatsFixture.record(readings: [(.nan, 100)])
    #expect(throws: StatisticsError.invalidHeartRateTimestamp) { try TrainingStatistics.heartRate(for: invalid) }
    let huge = try StatsFixture.record(readings: [(0, Double.greatestFiniteMagnitude), (1, Double.greatestFiniteMagnitude)])
    try StatsFixture.heart(TrainingStatistics.heartRate(for: huge), average: Double.greatestFiniteMagnitude,
                           maximum: Double.greatestFiniteMagnitude)
}

@Test("活动能量缺失覆盖、跨可靠截止与上游不完整声明均一路保留；不按时长比例截取")
func energyCoverageCutoffAndMissingEvidence() throws {
    for coverage in [DataCompleteness.complete, .incomplete] {
        let result = try TrainingStatistics.activeEnergy(samples: [StatsFixture.sample(0, 600, 80),
            StatsFixture.sample(1000, 2000, 120)], during: StatsFixture.interval(0, 1800), pauses: [], coverage: coverage)
        try StatsFixture.energy(result, 80, .missingSamples)
    }
    let incomplete = try TrainingStatistics.activeEnergy(samples: [StatsFixture.sample(0, 1800, 200)],
        during: StatsFixture.interval(0, 1800), pauses: [], coverage: .incomplete)
    try StatsFixture.energy(incomplete, 200, .missingSamples)
    let empty = try TrainingStatistics.activeEnergy(samples: [], during: StatsFixture.interval(0, 1800),
                                                    pauses: [], coverage: .complete)
    try StatsFixture.energy(empty, nil, .missingSamples)
}

@Test("只有暂停期间有活动热量时暂无数据；重叠暂停只排除一次且边界不误伤正常区间")
func pausedOnlyEnergyAndUnionBoundaries() throws {
    let pauses = try [ActivePause(interval: StatsFixture.interval(600, 1000)),
                      ActivePause(interval: StatsFixture.interval(800, 1200))]
    let onlyPause = try TrainingStatistics.activeEnergy(samples: [StatsFixture.sample(600, 1200, 10)],
        during: StatsFixture.interval(0, 1800), pauses: pauses, coverage: .complete)
    try StatsFixture.energy(onlyPause, nil, .missingSamples)
    let covered = try TrainingStatistics.activeEnergy(samples: [StatsFixture.sample(0, 600, 80),
        StatsFixture.sample(600, 1200, 10), StatsFixture.sample(1200, 1800, 120)],
        during: StatsFixture.interval(0, 1800), pauses: pauses, coverage: .complete)
    try StatsFixture.energy(covered, 200, .complete)
}

@Test("重叠活动能量样本必须明确拒绝，不能静默重复累计")
func overlappingEnergyCannotBeDoubleCounted() throws {
    #expect(throws: StatisticsError.overlappingEnergySamples) {
        try TrainingStatistics.activeEnergy(samples: [StatsFixture.sample(0, 1000, 100),
            StatsFixture.sample(900, 1800, 100)], during: StatsFixture.interval(0, 1800), pauses: [], coverage: .complete)
    }
}

@Test("中断记录只累计实际保留有效部分，心率、热量及月度均标明不完整")
func interruptedCompletenessCannotBeLostWithPresentMetrics() throws {
    let record = try StatsFixture.record(interrupted: true, energy: 100)
    try StatsFixture.heart(TrainingStatistics.heartRate(for: record), average: 120, maximum: 140, completeness: .incomplete)
    try StatsFixture.energy(TrainingStatistics.activeEnergy(for: record), 100, .missingSamples)
    let totals = try StatsFixture.totals([record])
    try StatsFixture.energy(totals.activeEnergy, 100, .missingSamples)
    #expect(totals.duration == .available(seconds: 1800, completeness: .incomplete))
    #expect(totals.completeness == .incomplete)
    #expect(totals.includesInterruptions)
}

@Test("P-04 没有可确认训练时长的空记录边界未决，不静默计入或忽略")
func emptyRecordRequiresExplicitCountingDecision() throws {
    let normal = try StatsFixture.record()
    let empty = try StatsFixture.record(id: 2, seconds: 0, interrupted: true, readings: [], energy: nil, segments: [])
    let month = try StatsFixture.month([normal, empty])
    guard case .countingPolicyRequired(let ids, let partial) = month.summary else {
        Issue.record("Empty interruption must not return a final monthly total")
        return
    }
    #expect(ids == [empty.id])
    #expect(partial.trainingCount == 1)
    #expect(month.recordsByDay.values.first == [normal, empty])
    // 已确认区间全部主动暂停，与完全无可靠区间的记录不同；0 是明确已确认时长。
    let paused = try StatsFixture.record(pauses: [(0, 1800)])
    #expect(try StatsFixture.totals([paused]).duration == .available(seconds: 0, completeness: .complete))
}

@Test("跨时区规则未决：归属由调用方日历决定，不读取系统日历或擅自固定时区")
func callerCalendarDeterminesAttribution() throws {
    let record = try StatsFixture.record(start: StatsFixture.date(30, 23, 40), seconds: 2400)
    var calendar = StatsFixture.calendar
    calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let september = try TrainingStatistics.monthly(records: [record], month: StatsFixture.month, calendar: calendar)
    #expect(september.recordsByDay.isEmpty)
    let october = try TrainingStatistics.monthly(records: [record], month: YearMonth(year: 2026, month: 10), calendar: calendar)
    #expect(october.recordsByDay[try CalendarDay(year: 2026, month: 10, day: 1)] == [record])
    #expect(try TrainingStatistics.monthly(records: [record], month: StatsFixture.month, calendar: calendar) == september)
    #expect(throws: StatisticsError.unsupportedCalendar) {
        try TrainingStatistics.monthly(records: [record], month: StatsFixture.month, calendar: Calendar(identifier: .chinese))
    }
}

@Test("独立训练按身份计数，相同投递不重复累计，冲突记录不能静默选一个")
func recordIdentityPreventsDoubleCountingAndSilentConflicts() throws {
    let record = try StatsFixture.record()
    #expect(try StatsFixture.totals([record, record]).trainingCount == 1)
    #expect(try StatsFixture.month([record, record]).recordsByDay.values.first == [record])
    let conflict = try StatsFixture.record(energy: 100)
    #expect(throws: StatisticsError.conflictingRecords(record.id)) { try StatsFixture.month([record, conflict]) }
}

@Test("活动热量超出数值范围时明确失败，不生成看起来合理的截断值")
func energyOverflowIsExplicit() throws {
    let huge = Decimal.greatestFiniteMagnitude
    let records = try (1...10).map { try StatsFixture.record(id: $0, energy: huge) }
    #expect(throws: StatisticsError.numericOverflow) { try StatsFixture.totals(records) }
}

@Test("暂停热量排除不归类缺失，旧记录无需迁移；真正缺失和中断仍标记")
func pauseExclusionIsNotIncomplete() throws {
    for energy: Decimal? in [Decimal(string: "413.0499999999711232"), nil] {
        let record = try StatsFixture.record(pauses: [(600, 900)], energy: energy, energyCompleteness: .cannotSeparateActivePauses)
        let restored = try JSONDecoder().decode(TrainingRecord.self, from: JSONEncoder().encode(record))
        #expect(!restored.isDataIncomplete)
        #expect(restored.activeEnergy.kilocalories == energy)
        #expect(restored.activeEnergy.completeness == .cannotSeparateActivePauses)
        #expect(try StatsFixture.totals([restored]).completeness == .complete)
        let missing = try StatsFixture.record(id: 2, energy: nil, energyCompleteness: .missingSamples)
        for records in [[record, missing], [missing, record]] {
            let totals = try StatsFixture.totals(records)
            #expect(totals.completeness == .incomplete && totals.activeEnergy.completeness == .missingSamples)
        }
    }
    #expect(try StatsFixture.record(interrupted: true, energyCompleteness: .cannotSeparateActivePauses).isDataIncomplete)
    #expect(try StatsFixture.record(gaps: [(100, 200)], energyCompleteness: .cannotSeparateActivePauses).isDataIncomplete)
}
