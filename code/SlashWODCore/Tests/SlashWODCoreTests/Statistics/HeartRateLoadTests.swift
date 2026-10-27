import Foundation
import SlashWODCore
import Testing

@Suite("060 心率负荷：独立时间区间期望") struct HeartRateLoadTests {
    func result(_ readings: [(Double, Double)], seconds: Double = 60, pauses: [(Double, Double)] = [], gaps: [(Double, Double)] = []) throws -> HeartRateLoad {
        try HeartRateLoad.calculate(StatsFixture.record(seconds: seconds, pauses: pauses, readings: readings, gaps: gaps), maximum: HeartRateValue(200))
    }
    @Test("分区边界不先舍入，超限仅顶档", arguments: [99.99, 100, 119.99, 120, 140, 160, 180, 200, 210])
    func boundaries(_ bpm: Double) throws {
        let expected = [99.99: 0, 100: 1, 119.99: 1, 120: 2, 140: 3, 160: 4, 180: 5, 200: 5, 210: 5][bpm]!
        let value = try result([(0, bpm), (10, bpm)])
        #expect(abs((value.total ?? -1) - Double(expected) / 6) < 0.000001)
        #expect(value.zoneSeconds[expected] == 10)
        #expect(value.aboveMaximumSeconds == (bpm > 200 ? 10 : 0))
        #expect(value.missingSeconds == 50)
    }
    @Test("不规则间隔按秒积分，跨阶梯跳变不插值")
    func irregular() throws {
        // [0,5)100×1，[5,15)180×5，[15,22)140×3，共76/60 AU。
        let value = try result([(22, 100), (5, 180), (0, 100), (15, 140), (5, 180)], seconds: 30)
        #expect(abs((value.total ?? -1) - 76.0 / 60) < 0.000001)
        #expect(value.zoneSeconds == [0, 5, 0, 7, 0, 10])
        #expect(value.coveredSeconds == 22 && value.missingSeconds == 8)
        // 159.99 与160分别处于3/4档，即使显示百分比均为80%。
        #expect(try result([(0, 159.99), (10, 160)]).total == 0.5)
        #expect(try result([(0, 160), (10, 160)]).total == 2.0 / 3)
    }
    @Test("长间隔整段缺失，不延长首尾；有效低心率是0，缺失是nil")
    func missing() throws {
        let empty = try result([], seconds: 40)
        #expect(empty.total == nil && empty.missingSeconds == 40 && empty.coverage == 0)
        #expect(try result([(0, 190), (16, 190)], seconds: 20).total == nil)
        #expect(try result([(10, 80), (20, 80)], seconds: 30).total == 0)
        #expect(try result([(10, 80), (20, 80)], seconds: 30).zoneSeconds[0] == 10)
    }
    @Test("暂停和显式缺失不桥接；重叠暂停只扣一次")
    func interruptions() throws {
        // 观测[0,8)、[20,25)、[40,50)，暂停[8,18)，缺失[25,35)。
        let value = try result([(0, 180), (10, 180), (20, 180), (30, 180), (40, 180), (50, 180)],
            pauses: [(8, 15), (12, 18)], gaps: [(25, 35)])
        #expect(value.coveredSeconds == 23 && value.pausedSeconds == 10)
        #expect(value.missingSeconds == 27 && value.coverage == 23.0 / 50)
        #expect(abs((value.total ?? -1) - 23.0 / 12) < 0.000001)
    }
    @Test("同刻冲突不任意取值，乱序及重复不重复积分")
    func duplicates() throws {
        let value = try result([(20, 180), (0, 180), (10, 180), (10, 100), (20, 180), (30, 180)])
        #expect(value.coveredSeconds == 20)
    }
    @Test("峰值门槛：10秒尖峰被15秒拒绝；15秒平台纳入；暂停缺失切断")
    func peaks() throws {
        let spike = try StatsFixture.record(seconds: 30, readings: [(0, 130), (5, 210), (15, 130), (20, 130), (30, 130)])
        #expect(HeartRateLoad.reliablePeak([spike]) == 130)
        let single = try StatsFixture.record(seconds: 15, readings: [(0, 210), (15, 130)])
        #expect(HeartRateLoad.reliablePeak([single]) == 130)
        let plateau = try StatsFixture.record(seconds: 30, readings: [(0, 130), (5, 210), (10, 212), (20, 210), (25, 130), (30, 130)])
        #expect(HeartRateLoad.reliablePeak([plateau]) == 210)
        let paused = try StatsFixture.record(seconds: 20, pauses: [(8, 12)], readings: [(0, 210), (10, 210), (20, 210)])
        #expect(HeartRateLoad.reliablePeak([paused]) == nil)
        let gapped = try StatsFixture.record(seconds: 20, readings: [(0, 210), (10, 210), (20, 210)], gaps: [(8, 12)])
        #expect(HeartRateLoad.reliablePeak([gapped]) == nil)
    }
    func profile(_ birth: YearMonth? = nil, manual: Double? = nil) throws -> PersonalProfile {
        try PersonalProfile(nickname: nil, birthMonth: birth, sex: nil, height: nil, bodyWeight: nil,
            manualMaximumHeartRate: manual.map { try HeartRateValue($0) })
    }
    @Test("手动优先，自动取公式与可靠峰值较大者；无出生不以峰值替代")
    func reference() throws {
        let birth = try YearMonth(year: 1996, month: 10)
        let record = try StatsFixture.record(seconds: 20, readings: [(0, 210), (10, 210), (20, 210)])
        let at = StatsFixture.date()
        #expect(HeartRateLoad.maximum(profile: try profile(), records: [record], at: at, calendar: StatsFixture.calendar) == nil)
        let formula = HeartRateLoad.maximum(profile: try profile(birth), records: [], at: at, calendar: StatsFixture.calendar)
        #expect(formula?.value.value == 187.7 && formula?.source == .tanaka)
        var buddhist = Calendar(identifier: .buddhist); buddhist.timeZone = StatsFixture.calendar.timeZone
        #expect(HeartRateLoad.maximum(profile: try profile(birth), records: [], at: at, calendar: buddhist) == formula)
        #expect(HeartRateLoad.maximum(profile: try profile(birth), records: [record], at: at, calendar: StatsFixture.calendar)?.source == .sustainedPeak)
        let manual = HeartRateLoad.maximum(profile: try profile(birth, manual: 180), records: [record], at: at, calendar: StatsFixture.calendar)
        #expect(manual?.value.value == 180 && manual?.source == .manual)
    }
    @Test("损坏的区间数组与超限时长拒绝解码，不让备份导致界面下标越界")
    func corruptResult() throws {
        for json in [
            "{\"zoneSeconds\":[],\"missingSeconds\":0,\"pausedSeconds\":0,\"aboveMaximumSeconds\":0}",
            "{\"zoneSeconds\":[0,0,0,0,0,10],\"missingSeconds\":-1,\"pausedSeconds\":0,\"aboveMaximumSeconds\":0}",
            "{\"zoneSeconds\":[0,0,0,0,0,10],\"missingSeconds\":0,\"pausedSeconds\":0,\"aboveMaximumSeconds\":11}"
        ] {
            #expect(throws: ContractError.self) { try JSONDecoder().decode(HeartRateLoad.self, from: Data(json.utf8)) }
        }
    }

    @Test("历史缺省nil，冻结后复制及编码保持结果；月度去重、空月与6个月")
    func snapshotsAndMonths() throws {
        let original = try StatsFixture.record(seconds: 30, readings: [(0, 180), (10, 180), (20, 180), (30, 180)])
        let bytes = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(TrainingRecord.self, from: bytes).heartRateLoad == nil)
        let reference = MaximumHeartRateReference(value: try HeartRateValue(200), source: .manual)
        let snapshot = HeartRateLoadSnapshot(record: original, reference: reference)
        let frozen = try original.deliveryCopy(localSave: .saved, phoneSync: .acknowledged, heartRateLoad: .some(snapshot))
        #expect(frozen.heartRateLoad?.result?.total == 2.5)
        #expect(try JSONDecoder().decode(TrainingRecord.self, from: JSONEncoder().encode(frozen)) == frozen)
        let monthly = try TrainingStatistics.heartRateLoad(records: [frozen, frozen], month: StatsFixture.month, calendar: StatsFixture.calendar)
        #expect(monthly.total == 2.5 && monthly.calculatedCount == 1 && monthly.trainingCount == 1)
        let undecided = try StatsFixture.record(id: 2, seconds: 30, segments: [])
        let undecidedFrozen = try undecided.deliveryCopy(localSave: .saved, phoneSync: .acknowledged,
            heartRateLoad: .some(HeartRateLoadSnapshot(record: undecided, reference: reference)))
        let withUndecided = try TrainingStatistics.heartRateLoad(records: [frozen, undecidedFrozen], month: StatsFixture.month, calendar: StatsFixture.calendar)
        #expect(withUndecided == monthly)
        let trend = try TrainingStatistics.heartRateLoadTrend(records: [frozen], through: StatsFixture.month, calendar: StatsFixture.calendar)
        #expect(trend.count == 6 && trend.first?.month.month == 4 && trend.last?.total == 2.5)
        #expect(trend.dropLast().allSatisfy { $0.total == nil })
    }
}
