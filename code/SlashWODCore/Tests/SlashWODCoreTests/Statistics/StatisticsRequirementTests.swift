import Foundation
import SlashWODCore
import Testing

@Test("训练中主动暂停 5 分钟，这段时间的心率读数不影响本次平均／最高心率，曲线上可辨认暂停区间；若只有暂停期间有读数，训练心率汇总显示暂无数据，不使用暂停读数补足。")
func pauseReadingsCannotFillTrainingHeartRate() throws {

    let record = try StatsFixture.record(pauses: [(300, 600)], readings: [(100, 100), (400, 230), (600, 140)])
    let review = try TrainingStatistics.heartRate(for: record)
    try StatsFixture.heart(review, average: 120, maximum: 140)
    #expect(review.pauses == record.pauses)
    #expect(review.runs.count == 2)
    let onlyPaused = try StatsFixture.record(pauses: [(300, 600)], readings: [(350, 200), (500, 240)])
    let unavailable = try TrainingStatistics.heartRate(for: onlyPaused)
    #expect(unavailable.summary == .noData)
    #expect(unavailable.runs.isEmpty)
    #expect(unavailable.completeness == .incomplete)
}

@Test("一堂训练经过力量／技巧和 WOD 两个阶段，详情中可看到心率曲线及两阶段边界；中途心率缺失时对应区间留空，且不因缺失生成虚假的 0 值低谷。")
func stageBoundariesAndGapsNeverCreateZeroValleys() throws {

    let segments = try [TimedSegment(part: .strengthAndSkill, interval: StatsFixture.interval(0, 900)),
                        TimedSegment(part: .wod, interval: StatsFixture.interval(900, 1800))]
    let record = try StatsFixture.record(readings: [(0, 100), (600, 200), (1000, 140)],
        gaps: [(500, 700)], segments: segments)
    let review = try TrainingStatistics.heartRate(for: record)
    #expect(review.segments == segments)
    #expect(review.gaps == record.heartRate.gaps)
    #expect(review.runs.map { $0.samples.map(\.beatsPerMinute) } == [[100], [140]])
    #expect(review.runs.flatMap(\.samples).allSatisfy { $0.beatsPerMinute > 0 })
    try StatsFixture.heart(review, average: 120, maximum: 140, completeness: .incomplete)
}

@Test("在可可靠区分的有效数据中，未暂停区间活动热量为 200 kcal，主动暂停区间为 10 kcal，则本次展示 200 kcal（估算），月度也仅累计 200 kcal；不能直接将包含暂停的 210 kcal 用作本次结果。")
func activeTwoHundredExcludesPausedTenInDetailAndMonth() throws {

    let pause = try ActivePause(interval: StatsFixture.interval(600, 900))
    let result = try TrainingStatistics.activeEnergy(samples: [StatsFixture.sample(0, 600, 80),
        StatsFixture.sample(600, 900, 10), StatsFixture.sample(900, 1800, 120)],
        during: StatsFixture.interval(0, 1800), pauses: [pause], coverage: .complete)
    try StatsFixture.energy(result, 200, .complete)
    let value = try result.recordValue()
    let record = try StatsFixture.record(pauses: [(600, 900)], energy: value.kilocalories,
                                         energyCompleteness: value.completeness)
    try StatsFixture.energy(TrainingStatistics.activeEnergy(for: record), 200, .complete)
    let month = try StatsFixture.totals([record])
    try StatsFixture.energy(month.activeEnergy, 200, .complete)
    #expect(month.duration == .available(seconds: 1500, completeness: .complete))
}

@Test("详情中的热量标签明确为活动热量及估算属性，不与总热量混用；无可用热量数据时显示暂无数据。")
func energyIsEstimatedActivityAndAbsenceIsNotZero() throws {

    let available = try TrainingStatistics.activeEnergy(for: StatsFixture.record())
    try StatsFixture.energy(available, 200, .complete)
    let missing = try TrainingStatistics.activeEnergy(for: StatsFixture.record(energy: nil))
    try StatsFixture.energy(missing, nil, .missingSamples)
    // 标签渲染属于 T14；这里只验证唯一能量种类与强制估算属性。
}

@Test("同一天上午、晚上各完成一次训练，月历该日列出两次记录，两者的心率曲线、阶段与补记分别归属各自训练。")
func morningAndEveningKeepIndependentDetails() throws {

    let morning = try StatsFixture.record(start: StatsFixture.date(20, 8))
    let evening = try StatsFixture.record(id: 2, readings: [(0, 180)],
        notes: TrainingNotes(strengthAndSkill: nil, wod: "虚构晚间补记", conditioning: nil))
    let month = try StatsFixture.month([morning, evening])
    let day = try morning.attributionDay(in: StatsFixture.calendar)
    #expect(month.recordsByDay[day] == [morning, evening])
    try StatsFixture.heart(TrainingStatistics.heartRate(for: month.recordsByDay[day]![0]), average: 120, maximum: 140)
    try StatsFixture.heart(TrainingStatistics.heartRate(for: month.recordsByDay[day]![1]), average: 180, maximum: 180)
    let totals = try StatsFixture.totals([morning, evening])
    #expect(totals.trainingDays == 1)
    #expect(totals.trainingCount == 2)
}

@Test("9 月 20 日录入并确认课表但未开练，9 月 21 日仍可看到该内容及录入日期；同步完成后开始并结束训练，记录归 9 月 21 日，9 月 20 日不因录入课表而产生训练记录。")
func pendingPlanEntryDayDoesNotBecomeTrainingDay() throws {

    let entered = try CalendarDay(year: 2026, month: 9, day: 20)
    let snapshot = TrainingStartSnapshot(planID: Fixture.planID, planVersion: Fixture.version,
        enteredOn: entered, content: Fixture.content, recommendations: Fixture.recommendations)
    let record = try StatsFixture.record(start: StatsFixture.date(21), snapshot: snapshot)
    let month = try StatsFixture.month([record])
    #expect(month.recordsByDay[entered] == nil)
    #expect(month.recordsByDay[try CalendarDay(year: 2026, month: 9, day: 21)] == [record])
    #expect(record.startSnapshot.enteredOn == entered)
    #expect(try StatsFixture.totals([]).trainingCount == 0)
}

@Test("尚未开练，用户将前蹲从 5 组改为 4 组并确认，手机更新为 4 组，待 Watch 同步后以 4 组课表开始；取消编辑则仍为 5 组。建议如重新生成，须依据 4 组课表；同步失败不能显示已就绪。")
func confirmedEditStatisticsUseStartedVersion() throws {

    // T04 不实现编辑／同步／建议生成。验证经 T02/T03 形成的开练快照原样进入统计。
    let original = try StatsFixture.record()
    let section = TrainingSection(text: "前蹲 4 组", unitStatus: .explicitInText)
    let content = TrainingContent(strengthAndSkill: section, wod: Fixture.content.wod, conditioning: Fixture.emptySection)
    let snapshot = TrainingStartSnapshot(planID: Fixture.planID, planVersion: Fixture.version,
        enteredOn: Fixture.day, content: content, recommendations: Fixture.recommendations)
    let edited = try StatsFixture.record(id: 2, snapshot: snapshot)
    let records = try StatsFixture.month([original, edited]).recordsByDay.values.flatMap { $0 }
    #expect(records == [original, edited])
    #expect(records[1].startSnapshot.content.strengthAndSkill.text == "前蹲 4 组")
    #expect(records[0].startSnapshot == original.startSnapshot)
}

@Test("开练时原课表安排前蹲 5 组，教练临时改为 4 组；训练期间原课表仍显示 5 组，结束后可补记“实际完成 4 组”，复盘分别展示原安排和实际完成情况，不用补记覆盖原课表。")
func notesDoNotOverwriteStartedPlan() throws {

    let record = try StatsFixture.record()
    let returned = try #require(StatsFixture.month([record]).recordsByDay.values.first?.first)
    #expect(returned.startSnapshot.content.strengthAndSkill.text == "前蹲 5 × 5，60")
    #expect(returned.notes.strengthAndSkill == "实际做 4 组")
    #expect(returned.startSnapshot.recommendations == record.startSnapshot.recommendations)
}

@Test("首页已有课表甲，再录入课表乙，核对期间甲不被覆盖；取消或解析失败后仍保留甲，确认替换后当前内容为乙，甲的内容不混入乙，已完成的历史训练不受影响。")
func replacementOfPendingPlanDoesNotRewriteHistory() throws {

    let history = try StatsFixture.record()
    let before = try StatsFixture.month([history])
    let pendingB = try SessionFixture.plan(parts: [.conditioning])
    #expect(pendingB.content != history.startSnapshot.content)
    // 汇总 API 只接收实际记录，没有把待练课表作为训练计入的入口。
    #expect(try StatsFixture.month([history]) == before)
    #expect(before.recordsByDay.values.first?.first?.startSnapshot == history.startSnapshot)
}

@Test("上午训练完成并保存后，录入晚上的训练，首页围绕晚上的当前待练内容展示，统计页仍能查看上午的完整记录。")
func eveningPreparationKeepsMorningHistory() throws {

    let morning = try StatsFixture.record(start: StatsFixture.date(20, 8))
    let month = try StatsFixture.month([morning])
    #expect(month.recordsByDay.values.first == [morning])
    #expect(try StatsFixture.totals([morning]).trainingCount == 1)
}

@Test("打开已完成训练可查看历史内容，但无“再练一次”操作；用户重新录入相同内容并完成下一次训练后，保留两次独立记录。")
func sameContentTrainedAgainKeepsTwoRecords() throws {

    let first = try StatsFixture.record()
    let next = try StatsFixture.record(id: 2, start: StatsFixture.date(21))
    #expect(first.startSnapshot == next.startSnapshot)
    let month = try StatsFixture.month([first, next])
    #expect(month.recordsByDay.count == 2)
    #expect(try StatsFixture.totals([first, next]).trainingCount == 2)
    // 无“再练一次”按钮是 T14 验收项，纯统计不提供复用／启动操作。
}

@Test("同一天一条正常训练为 30 分钟，另一条中断训练可靠保留 10 分钟，汇总为 1 个训练日、2 次训练、40 分钟，并注明其中有中断记录；不补算未知尾部，缺失热量不按 0 冒充完整总量。")
func normalThirtyAndInterruptedTenMakeFortyIncompleteMinutes() throws {

    let normal = try StatsFixture.record()
    let interrupted = try StatsFixture.record(id: 2, seconds: 600, interrupted: true, energy: nil)
    let month = try StatsFixture.totals([normal, interrupted])
    #expect(month.trainingDays == 1)
    #expect(month.trainingCount == 2)
    #expect(month.duration == .available(seconds: 2400, completeness: .incomplete))
    #expect(month.includesInterruptions)
    #expect(month.completeness == .incomplete)
    try StatsFixture.energy(month.activeEnergy, 200, .missingSamples)
}

@Test("某月两个日期分别训练 1 次与 2 次，汇总为 2 个训练日、3 次训练；各次训练仍可在对应日期下分别查看。")
func twoDatesWithOneAndTwoSessionsMakeTwoDaysThreeSessions() throws {

    let records = try [StatsFixture.record(), StatsFixture.record(id: 2, start: StatsFixture.date(21, 8)),
                       StatsFixture.record(id: 3, start: StatsFixture.date(21, 18))]
    let month = try StatsFixture.month(records)
    let totals = try StatsFixture.totals(records)
    #expect(totals.trainingDays == 2)
    #expect(totals.trainingCount == 3)
    #expect(month.recordsByDay[try CalendarDay(year: 2026, month: 9, day: 21)] == Array(records.dropFirst()))
    #expect(totals.duration == .available(seconds: 5400, completeness: .complete))
    try StatsFixture.energy(totals.activeEnergy, 600, .complete)
}

@Test("9 月 30 日 23:40 开始，10 月 1 日 00:20 结束，且未主动暂停，月历在 9 月 30 日显示一条完整记录，9 月汇总计入 1 次、40 分钟及本次可用活动热量，10 月不重复计入。")
func midnightCrossingBelongsEntirelyToSeptember() throws {

    let record = try StatsFixture.record(start: StatsFixture.date(30, 23, 40), seconds: 2400)
    let september = try StatsFixture.totals([record])
    #expect(september.trainingDays == 1)
    #expect(september.trainingCount == 1)
    #expect(september.duration == .available(seconds: 2400, completeness: .complete))
    try StatsFixture.energy(september.activeEnergy, 200, .complete)
    let october = try StatsFixture.totals([record], month: YearMonth(year: 2026, month: 10))
    #expect(october.trainingDays == 0)
    #expect(october.trainingCount == 0)
    #expect(october.duration == .noData)
    try StatsFixture.energy(october.activeEnergy, nil, .missingSamples)
    #expect(try StatsFixture.month([record]).recordsByDay[CalendarDay(year: 2026, month: 9, day: 30)] == [record])
}

@Test("WOD 阶段意外退出后成功恢复，仍为同一条训练的 WOD 阶段；退出前已暂停且系统状态可核实时，恢复后仍暂停，不擅自继续计时。")
func recoveredSessionIsCountedOnceAndPauseRemainsExcluded() throws {

    for paused in [false, true] {
        var driver = SessionDriver()
        try driver.command(.selectStart(.wod), 0)
        try driver.start()
        if paused { try driver.command(.pause, 600) }
        try driver.event(.checkpoint, 900)
        try driver.event(.interruptionDetected(evidence: .appLastKnownOnly), 1000)
        try driver.event(.recover(id: Fixture.session, planVersion: Fixture.version, timing: paused ? .paused : .running), 1200)
        let completion = try driver.end(1790, 1800)
        let record = try completion.makeRecord(heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
            notes: Fixture.notes, localSave: .saved, phoneSync: .notRequested)
        let totals = try StatsFixture.totals([record])
        #expect(totals.trainingCount == 1)
        #expect(!totals.includesInterruptions)
        #expect(totals.duration == .available(seconds: paused ? 600 : 1800, completeness: .complete))
    }
}

@Test("WOD 阶段无法恢复时，用户沿用课表并选择从 WOD 开始新记录，无需重新拍照或填写；旧中断记录仍可回看，新记录从新的实际开始时点计时，中间缺失时间不计入任何一条记录。")
func continuedTrainingDoesNotCountUnknownGap() throws {

    let old = try StatsFixture.record(seconds: 600, interrupted: true)
    let new = try StatsFixture.record(id: 2, start: StatsFixture.date().addingTimeInterval(1200), seconds: 900)
    let totals = try StatsFixture.totals([old, new])
    #expect(totals.trainingCount == 2)
    #expect(totals.duration == .available(seconds: 1500, completeness: .incomplete))
    #expect(try StatsFixture.month([old, new]).recordsByDay.values.first == [old, new])
}

@Test("已有部分阶段与心率数据，会话恢复失败后仍可回看已保存内容，并明确识别中断及数据不完整；缺失区间不补造，另开的训练不覆盖这条记录。")
func interruptedReviewKeepsOnlyRetainedReadingsAndGaps() throws {

    let old = try StatsFixture.record(seconds: 600, interrupted: true,
        readings: [(10, 100), (550, 140)], gaps: [(100, 500)])
    let new = try StatsFixture.record(id: 2, start: StatsFixture.date().addingTimeInterval(1000))
    let retained = try #require(StatsFixture.month([old, new]).recordsByDay.values.first?.first)
    #expect(retained == old)
    let review = try TrainingStatistics.heartRate(for: retained)
    #expect(review.includesInterruption)
    #expect(review.runs.map { $0.samples.map(\.beatsPerMinute) } == [[100], [140]])
    try StatsFixture.heart(review, average: 120, maximum: 140, completeness: .incomplete)
}

@Test("最后可靠计时截至 18:30，18:40 打开 App 且确认无法恢复会话，保留截至 18:30 的时长与已有数据，不把未知的 10 分钟加入；仍显示中断及不完整状态。")
func reliable1830CutoffNeverIncludesReopening1840() throws {

    var driver = SessionDriver()
    try driver.start()
    try driver.command(.pause, 600)
    try driver.command(.resume, 900)
    try driver.event(.checkpoint, 1800)
    try driver.event(.interruptionDetected(evidence: .appLastKnownOnly), 2400)
    try driver.event(.recoveryFailed, 2400)
    let completion = try #require(driver.state.completion)
    let record = try completion.makeRecord(heartRate: HeartRateSeries(samples: [
        HeartRateSample(timestamp: SessionFixture.at(10), beatsPerMinute: 100)], gaps: []),
        activeEnergy: EstimatedActiveEnergy(kilocalories: 100, completeness: .complete),
        notes: Fixture.notes, localSave: .saved, phoneSync: .notRequested)
    #expect(record.recordedThrough == SessionFixture.at(1800))
    #expect(record.endedAt == nil)
    let totals = try StatsFixture.totals([record])
    #expect(totals.duration == .available(seconds: 1500, completeness: .incomplete))
    #expect(totals.includesInterruptions)
    try StatsFixture.energy(totals.activeEnergy, 100, .missingSamples)
}

@Test("无法恢复的中断记录在 App 中可回看、按有效数据参与统计，且不会因该中断记录新建健康训练补存任务；健康状态不得显示为“已保存到健康”。")
func interruptedAppStatisticsDoNotClaimHealthSave() throws {

    let record = try StatsFixture.record(seconds: 600, interrupted: true)
    let month = try StatsFixture.month([record])
    let retained = try #require(month.recordsByDay.values.first?.first)
    #expect(retained.healthWrite == .notApplicable)
    #expect(retained.endedAt == nil)
    #expect(try StatsFixture.totals([record]).trainingCount == 1)
    #expect(record == retained) // 汇总无副作用，未产生健康补存动作。
}

