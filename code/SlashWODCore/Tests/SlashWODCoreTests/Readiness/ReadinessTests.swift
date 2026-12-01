import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

enum ReadinessFixture {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    static let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 14))!
    static func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }
    static func nights(count: Int = 30, hrv: Double? = 50, resting: Double? = 55, sleep: Double? = 8) -> [RecoveryNight] {
        (-(count - 1)...0).map { offset in
            RecoveryNight(date: day(offset), hrv: offset >= -6 ? hrv : hrv.map { _ in 50 },
                restingHeartRate: offset >= -6 ? resting : resting.map { _ in 55 },
                sleepHours: offset >= -6 ? sleep : sleep.map { _ in 8 })
        }
    }
    static func trainings(load: Double? = 100) -> [ReadinessTrainingDay] {
        [-34, -27, -20, -13].map { ReadinessTrainingDay(date: day($0), load: 100) }
            + [ReadinessTrainingDay(date: day(-4), load: load)]
    }
    static func calculate(_ nights: [RecoveryNight], trainings: [ReadinessTrainingDay] = trainings()) -> ReadinessResult {
        ReadinessCalculator.calculate(nights: nights, trainings: trainings, at: now, calendar: calendar)
    }
    static func grant(_ enabled: Bool) -> AIConsentGrant {
        AIConsentGrant(service: .deepseek, consent: AIConsent(courseParsing: false, abilityRecommendations: false,
            bodyInformation: false, providerModelTraining: false, recoveryWording: enabled))
    }
}

@Suite("066 准备状态 · 虚构数据") struct ReadinessTests {
    @Test("昨晚取今天归属的夜晚，与近 7 天均值分开")
    func lastNightSleep() throws {
        let nights = (-6...0).map { offset in
            RecoveryNight(date: ReadinessFixture.day(offset), sleepHours: offset == 0 ? 5.7 : 6.4)
        }
        let result = ReadinessFixture.calculate(Array(nights.reversed()))
        #expect(result.days.last?.date == ReadinessFixture.day(0))
        #expect(result.lastNightSleepHours == 5.7)
        #expect(result.lastNightSleepHours == result.days.last?.recovery?.sleepHours)
        #expect(abs(try #require(result.sleep.mean) - 6.3) < 0.000_001)
        #expect(result.lastNightSleepHours != result.sleep.mean)
    }

    @Test("今天缺夜晚或缺睡眠时不借用昨天的短睡读数", arguments: [false, true])
    func missingLastNightSleep(hasToday: Bool) {
        var nights = [RecoveryNight(date: ReadinessFixture.day(-1), sleepHours: 5.7)]
        if hasToday { nights.append(RecoveryNight(date: ReadinessFixture.day(0), hrv: 50)) }
        let result = ReadinessFixture.calculate(nights)
        #expect(result.lastNightSleepHours == nil)
        #expect(!result.hasShortSleep)
        #expect(result.sleep.mean == 5.7)
    }

    @Test("短睡试用门槛严格小于 6 小时", arguments: [5.9, 6.0, 6.1, nil] as [Double?])
    func shortSleepBoundary(hours: Double?) {
        let result = ReadinessFixture.calculate([RecoveryNight(date: ReadinessFixture.day(0), sleepHours: hours)])
        #expect(ReadinessResult.shortSleepTrialThresholdHours == 6)
        #expect(result.hasShortSleep == (hours.map { $0 < 6 } ?? false))
    }

    @Test("只变最后一晚使提示切换，不额外改变档位、依据或算法版本", arguments: [100.0, 120.0, 130.0])
    func shortSleepDoesNotOverrideConclusion(load: Double) {
        let otherNights = ReadinessFixture.nights().filter { $0.date != ReadinessFixture.day(0) }
        func result(hours: Double) -> ReadinessResult {
            ReadinessFixture.calculate(otherNights + [RecoveryNight(date: ReadinessFixture.day(0),
                hrv: 50, restingHeartRate: 55, sleepHours: hours)], trainings: ReadinessFixture.trainings(load: load))
        }
        let short = result(hours: 5.9)
        let enough = result(hours: 6.0)
        #expect(short.hasShortSleep && !enough.hasShortSleep)
        #expect(short.level == enough.level)
        #expect(short.level == (load == 100 ? .high : load == 120 ? .normal : .reduced))
        #expect(short.basis == enough.basis && short.recoveryState == enough.recoveryState)
        #expect(short.availability == enough.availability && short.missingSignals == enough.missingSignals)
        #expect(ReadinessCalculator.algorithmVersion == "readiness-v1-votes-7of30")
    }

    @Test("恢复文案请求只保留已有均值和偏离字段，不上传昨晚读数")
    func recoveryWordingRequestFields() throws {
        let nights = ReadinessFixture.nights().filter { $0.date != ReadinessFixture.day(0) }
            + [RecoveryNight(date: ReadinessFixture.day(0), hrv: 50, restingHeartRate: 55, sleepHours: 5.7)]
        let result = ReadinessFixture.calculate(nights)
        let request = try RecoveryWordingRequest(result: result, enabled: true,
            grant: ReadinessFixture.grant(true), service: .deepseek)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(Set(object.keys) == Set(["level", "hrv", "restingHeartRate", "sleep", "allowedWording"]))
        for name in ["hrv", "restingHeartRate", "sleep"] {
            let signal = try #require(object[name] as? [String: Any])
            #expect(Set(signal.keys) == Set(["sevenDayMean", "baselineDeviation"]))
        }
        #expect(request.sleep.sevenDayMean == result.sleep.mean)
        #expect(request.sleep.sevenDayMean != result.lastNightSleepHours)
        #expect(request.sleep.baselineDeviation == result.sleep.deviation)
    }

    @Test("结构化依据保留原顺序与逐字展示字符串")
    func basisItems() {
        let cases: [(Bool, Bool, Bool, [String], String)] = [
            (false, false, false, ["连续天数"], "连续天数"),
            (true, false, false, ["连续天数", "HRV"], "连续天数 · HRV"),
            (false, true, false, ["连续天数", "睡眠"], "连续天数 · 睡眠"),
            (false, false, true, ["连续天数", "静息心率"], "连续天数 · 静息心率"),
            (true, true, false, ["连续天数", "HRV", "睡眠"], "连续天数 · HRV · 睡眠"),
            (true, false, true, ["连续天数", "HRV", "静息心率"], "连续天数 · HRV · 静息心率"),
            (false, true, true, ["连续天数", "睡眠", "静息心率"], "连续天数 · 睡眠 · 静息心率"),
            (true, true, true, ["连续天数", "HRV", "睡眠", "静息心率"], "连续天数 · HRV · 睡眠 · 静息心率")
        ]
        for (hasHRV, hasSleep, hasResting, items, text) in cases {
            for hasLoad in [false, true] {
                let result = ReadinessFixture.calculate(ReadinessFixture.nights(hrv: hasHRV ? 50 : nil,
                    resting: hasResting ? 55 : nil, sleep: hasSleep ? 8 : nil),
                    trainings: ReadinessFixture.trainings(load: hasLoad ? 100 : nil))
                #expect(result.basisItems == (hasLoad ? ["近 7 天负荷"] + items : items))
                #expect(result.basis == (hasLoad ? "近 7 天负荷 · " + text : text))
            }
        }
        let building = ReadinessFixture.calculate(ReadinessFixture.nights(count: 3))
        #expect(building.basisItems == ["近 7 天负荷", "连续天数"])
        #expect(building.basis == "近 7 天负荷 · 连续天数")
    }

    @Test("齐全、仅负荷、基线不足")
    func availability() {
        let full = ReadinessFixture.calculate(ReadinessFixture.nights())
        #expect(full.availability == .complete && full.level == .high)
        let loadOnly = ReadinessFixture.calculate([])
        #expect(loadOnly.availability == .loadOnly && loadOnly.level == .normal)
        #expect(loadOnly.hrv.mean == nil && loadOnly.sleep.mean == nil)
        let building = ReadinessFixture.calculate(ReadinessFixture.nights(count: 3))
        #expect(building.availability == .buildingBaseline && building.remainingNights == 4)
        #expect(building.level == .normal)
    }
    @Test("7 晚基线边界", arguments: [1, 3, 6, 7, 8])
    func minimumNights(_ count: Int) {
        let result = ReadinessFixture.calculate(ReadinessFixture.nights(count: count))
        #expect(result.hrv.baselineCount == count)
        #expect((result.hrv.baseline != nil) == (count >= 7))
        #expect(result.remainingNights == max(0, 7 - count))
    }
    @Test("睡眠或 HRV 单侧缺失不产生高强度", arguments: [true, false])
    func singleSide(_ noHRV: Bool) {
        let result = ReadinessFixture.calculate(ReadinessFixture.nights(hrv: noHRV ? nil : 50, sleep: noHRV ? 8 : nil))
        #expect(result.availability == .partial && result.level == .normal)
        #expect(result.missingSignals.contains(noHRV ? "HRV" : "睡眠"))
    }
    @Test("工程阈值试验 fixture 与实际纯函数一致")
    func syntheticScenarios() throws {
        struct Scenario: Decodable {
            let name: String
            let hrv: Double?
            let resting: Double?
            let sleep: Double?
            let weeklyLoad: Double
            let expected: ReadinessLevel
        }
        let cases = try JSONDecoder().decode([Scenario].self, from: Data(contentsOf:
            TestRepository.codeURL("Fixtures/Readiness/threshold-cases.json")))
        #expect(cases.count == 15)
        for scenario in cases {
            let result = ReadinessFixture.calculate(ReadinessFixture.nights(hrv: scenario.hrv, resting: scenario.resting, sleep: scenario.sleep),
                trainings: ReadinessFixture.trainings(load: scenario.weeklyLoad))
            #expect(result.level == scenario.expected, "\(scenario.name)")
        }
    }
    @Test("异常值剔除，非数和零不伪装为数据")
    func outliers() {
        let bad = RecoveryNight(date: ReadinessFixture.day(0), hrv: .nan, restingHeartRate: .infinity,
            sleepHours: 0, wristTemperature: 90)
        #expect(bad.hrv == nil && bad.sleepHours == nil && bad.restingHeartRate == nil && bad.wristTemperature == nil)
        let result = ReadinessFixture.calculate([bad])
        #expect(result.availability == .loadOnly)
        #expect(ReadinessTrainingDay(date: ReadinessFixture.day(0), load: .infinity).load == nil)
    }
    @Test("缺失负荷与休息零分开，零基线不除零")
    func missingLoad() {
        let result = ReadinessFixture.calculate([], trainings: ReadinessFixture.trainings(load: nil))
        #expect(result.weeklyLoad == nil && result.loadDeviation == nil)
        #expect(result.days[2].load == nil && result.days[2].trainingCount == 1)
        #expect(result.days[3].load == 0 && result.days[3].trainingCount == 0)
        let empty = ReadinessFixture.calculate([], trainings: [])
        #expect(empty.weeklyLoad == 0 && empty.baselineWeeklyLoad == 0 && empty.loadDeviation == nil)
        #expect(empty.level == .normal)
    }
    @Test("同日有一条训练无负荷，整日与周对比保留缺失")
    func partiallyMissingLoad() {
        let trainings = ReadinessFixture.trainings() + [ReadinessTrainingDay(date: ReadinessFixture.day(-4), load: nil)]
        let result = ReadinessFixture.calculate([], trainings: trainings)
        #expect(result.weeklyLoad == nil && result.days[2].load == nil)
    }
    @Test("连续天数去重，未开练的今日沿用截至昨日的连续天数", arguments: [3, 4])
    func streak(_ count: Int) {
        let trainings = (1...count).flatMap { offset in
            [ReadinessTrainingDay(date: ReadinessFixture.day(-offset), load: 10),
             ReadinessTrainingDay(date: ReadinessFixture.day(-offset), load: 5)]
        }
        let result = ReadinessFixture.calculate([], trainings: trainings)
        #expect(result.consecutiveDays == count)
        #expect(result.level == (count >= 4 ? .reduced : .normal))
    }
    @Test("近期少于3晚或昨日以来无读数不作恢复推断")
    func stale() {
        let old = ReadinessFixture.nights().filter { $0.date < ReadinessFixture.day(-1) }
        let result = ReadinessFixture.calculate(old)
        #expect(result.hrv.baseline != nil && result.hrv.deviation == nil && result.level == .normal)
        let sparse = ReadinessFixture.nights().filter { $0.date < ReadinessFixture.day(-6) || $0.date >= ReadinessFixture.day(-1) }
        #expect(ReadinessFixture.calculate(sparse).hrv.deviation == nil)
    }
    @Test("未来日期及重复夜不放大基线；乱序无影响")
    func ordering() {
        let original = ReadinessFixture.nights(count: 6)
        let duplicate = original + [original[0], RecoveryNight(date: ReadinessFixture.day(1), hrv: 100)]
        let result = ReadinessFixture.calculate(duplicate)
        #expect(result.hrv.baselineCount == 5)
        #expect(result.level == .normal)
        #expect(ReadinessFixture.calculate(original) == ReadinessFixture.calculate(Array(original.reversed())))
    }
    @Test("30天窗口边界与7天窗口边界")
    func windows() {
        let values = (-35...0).map { RecoveryNight(date: ReadinessFixture.day($0), hrv: 50, restingHeartRate: 55, sleepHours: 8) }
        let result = ReadinessFixture.calculate(values)
        #expect(result.hrv.baselineCount == 30 && result.hrv.recentCount == 7 && result.days.count == 7)
    }
    @Test("睡眠重叠分期与多来源不重复累计，空集合保留缺失")
    func sleepUnion() {
        let start = ReadinessFixture.day(0)
        let intervals = [(0.0, 4.0), (3.0, 7.0), (3.0, 7.0)].map {
            RecoveryInterval(start: start.addingTimeInterval($0.0 * 3600), end: start.addingTimeInterval($0.1 * 3600))
        }
        #expect(RecoveryAggregation.hours(intervals, from: start, to: start.addingTimeInterval(8 * 3600)) == 7)
        #expect(RecoveryAggregation.hours(intervals, from: start, to: start.addingTimeInterval(5 * 3600)) == 5)
        #expect(RecoveryAggregation.hours([], from: start, to: start.addingTimeInterval(8 * 3600)) == nil)
    }
    @Test("昼夜窗口按当地中午划分，夏令时不固定成24小时")
    func daylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let spring = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let autumn = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let short = try #require(RecoveryAggregation.nightWindow(endingOn: spring, calendar: calendar))
        let long = try #require(RecoveryAggregation.nightWindow(endingOn: autumn, calendar: calendar))
        #expect(short.end.timeIntervalSince(short.start) == 23 * 3600)
        #expect(long.end.timeIntervalSince(long.start) == 25 * 3600)
        #expect(calendar.component(.hour, from: short.end) == 12)
        #expect(calendar.component(.hour, from: long.end) == 12)
    }
    @Test("负荷阈值不先舍入", arguments: [129.99, 130.0, 130.01])
    func loadThreshold(_ total: Double) {
        let result = ReadinessFixture.calculate([], trainings: ReadinessFixture.trainings(load: total))
        #expect(result.level == (total >= 130 ? .reduced : .normal))
    }
    @Test("只有一侧恢复信号明确偏低时仍可保守降强度")
    func singleAdverseSignal() {
        let result = ReadinessFixture.calculate(ReadinessFixture.nights(hrv: 35, resting: nil, sleep: nil))
        #expect(result.level == .reduced && result.availability == .partial)
        #expect(result.recoveryState == .low)
    }
    @Test("无新的健康读取时持久化旧训练快照仍只按缺失处理")
    func legacyRecords() throws {
        let record = try StatsFixture.record(start: ReadinessFixture.day(-1))
        let result = ReadinessCalculator.calculate(nights: [], records: [record], at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        #expect(result.weeklyLoad == nil && result.consecutiveDays == 1)
    }
}
