import Foundation
import SlashWODCore
import Testing

@Suite("准备趋势按训练开始日追溯") struct ReadinessTrendLookupTests {
    private let calendar = StatsFixture.calendar

    @Test("跨午夜按开始日，切换时区后与月历一致")
    func localDay() throws {
        let record = try StatsFixture.record(start: StatsFixture.date(20, 23, 55))
        for hours in [0, 8] {
            var local = calendar
            local.timeZone = try #require(TimeZone(secondsFromGMT: hours * 3600))
            let lookup = try ReadinessTrendLookup(records: [record], calendar: local)
            let month = try TrainingStatistics.monthly(records: [record], month: StatsFixture.month, calendar: local)
            let expected = try CalendarDay(year: 2026, month: 9, day: hours == 0 ? 20 : 21)
            #expect(lookup.sessions(on: expected).map(\.id) == [record.id])
            #expect(month.recordsByDay[expected]?.map(\.id) == lookup.sessions(on: expected).map(\.id))
        }
    }

    @Test("只保留已保存会话，重复同步不增项，同时间按 ID 排序")
    func orderAndIdentity() throws {
        let first = try StatsFixture.record(id: 3, start: StatsFixture.date(20, 8))
        let second = try StatsFixture.record(id: 1)
        let third = try StatsFixture.record(id: 2)
        let pending = try StatsFixture.record(id: 4).deliveryCopy(localSave: .saving, phoneSync: .notRequested)
        let draft = try first.deliveryCopy(localSave: .notSaved, phoneSync: .notRequested)
        let records = [draft, third, pending, first, third, second]
        let lookup = try ReadinessTrendLookup(records: records, calendar: calendar)
        let day = try first.attributionDay(in: calendar)
        let ids = lookup.sessions(on: day).map(\.id)
        #expect(ids == [first.id, second.id, third.id])
        let month = try StatsFixture.month(records.filter { $0.localSave == .saved })
        #expect(Set(ids) == Set((month.recordsByDay[day] ?? []).map(\.id)))
    }

    @Test("零负荷休息、未记录、缺心率与有负荷分开，缺基线不影响查询")
    func states() throws {
        let day = try CalendarDay(date: StatsFixture.date(), calendar: calendar)
        let empty = try ReadinessTrendLookup(records: [], calendar: calendar)
        #expect(empty.status(on: day, load: 0) == .rest)
        #expect(empty.status(on: day, load: nil) == .unrecorded)
        #expect(empty.sessions(on: day).isEmpty)

        let reference = try MaximumHeartRateReference(value: HeartRateValue(200), source: .manual)
        let raw = try StatsFixture.record(readings: [(0, 150), (10, 150)])
        let measured = try raw.deliveryCopy(localSave: .saved, phoneSync: .notRequested,
            heartRateLoad: .some(HeartRateLoadSnapshot(record: raw, reference: reference)))
        let lookup = try ReadinessTrendLookup(records: [measured], calendar: calendar)
        let result = ReadinessCalculator.calculate(nights: [RecoveryNight(date: StatsFixture.date(), hrv: 50)],
            records: [measured, measured], at: StatsFixture.date(20, 22), calendar: calendar)
        let last = try #require(result.days.last)
        #expect(result.availability == .buildingBaseline)
        #expect(last.hrvDeviation == nil && result.lastNightSleepHours == nil)
        #expect(last.trainingCount == 1 && last.load == measured.heartRateLoad?.result?.total)
        #expect(lookup.status(on: day, load: last.load) == .trained)
        #expect(lookup.sessions(on: day).map(\.id) == [measured.id])

        let noHeart = try StatsFixture.record(id: 2, pauses: [(50, 150)], readings: [])
        let score = WODScore(value: .amrap(rounds: 4, extraReps: 3), scaling: .rx, rpe: 7)
        let scored = try noHeart.deliveryCopy(localSave: .saved, phoneSync: .notRequested,
            heartRateLoad: .some(HeartRateLoadSnapshot(record: noHeart, reference: reference)),
            review: CompletionReview(notes: noHeart.notes, strengthLog: nil, wodScore: score, prHighlights: [], rpe: 9))
        let mixed = try ReadinessTrendLookup(records: [measured, scored], calendar: calendar)
        let session = try #require(mixed.sessions(on: day).last)
        #expect(session.missingLoad && session.score == score.formattedText)
        #expect(session.activeSeconds == 1700 && session.rpe == 9)
        #expect(mixed.status(on: day, load: nil) == .missingLoad)
        #expect(!mixed.sessions(on: day)[0].missingLoad)
    }
}
