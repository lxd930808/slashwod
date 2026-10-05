import Foundation
import SlashWODCore
import Testing

struct WODTypeTests {
    @Test(arguments: [
        ("AMRAP 12", WODType.amrap), ("amrap12", .amrap), ("ＡＭＲＡＰ 12", .amrap),
        ("For Time", .forTime), ("for-time 21-15-9", .forTime), ("计时完成 5 轮", .forTime),
        ("EMOM 10", .emom), ("每分钟 10 次", .emom), ("每 2 分钟", .interval),
        ("每两分钟", .interval), ("Every 3 mins", .interval), ("5 rounds with rest", .interval),
        ("Tabata", .tabata), ("塔巴塔", .tabata), ("间歇训练", .interval),
        ("尽可能多轮", .amrap), ("Chipper", .chipper), ("划船、波比跳、深蹲", .other),
        ("pretabata chippering", .other), ("AMRAP 12\nFor Time", .amrap),
        ("For Time\nAMRAP 12", .forTime), ("Every 2 min\nEMOM", .interval)
    ])
    func identifiesFirstKeyword(text: String, expected: WODType) {
        #expect(WODType.identify(in: text) == expected)
    }

    @Test func excludesEmptyText() {
        #expect(WODType.identify(in: " \n\t") == nil)
    }

    @Test func monthlyUsesSnapshotAndExistingCountingPolicy() throws {
        func record(_ id: Int, _ text: String, start: Date = StatsFixture.date(),
                    interrupted: Bool = false, segments: [TimedSegment]? = nil) throws -> TrainingRecord {
            let original = Fixture.snapshot
            let snapshot = TrainingStartSnapshot(planID: original.planID, planVersion: original.planVersion,
                enteredOn: original.enteredOn,
                content: TrainingContent(strengthAndSkill: TrainingSection(text: "EMOM", unitStatus: .notApplicable),
                    wod: TrainingSection(text: text, unitStatus: .notApplicable),
                    conditioning: original.content.conditioning), recommendations: original.recommendations)
            return try StatsFixture.record(id: id, start: start, interrupted: interrupted, segments: segments, snapshot: snapshot)
        }
        let amrap = try record(1, "AMRAP 12")
        let records = try [amrap, amrap, record(2, "For Time", interrupted: true),
            record(3, "  "), record(4, "划船"),
            record(5, "EMOM", start: StatsFixture.date(30, 23, 50)),
            record(6, "Tabata", start: StatsFixture.date(1, month: 10)),
            record(7, "Chipper", interrupted: true, segments: [])]
        let september = try StatsFixture.month(records)
        #expect(september.wodTypeCounts == [.amrap: 1, .forTime: 1, .other: 1, .emom: 1])
        #expect(september.wodTypeCounts.values.reduce(0, +) == 4)
        let october = try StatsFixture.month(records, month: YearMonth(year: 2026, month: 10))
        #expect(october.wodTypeCounts == [.tabata: 1])
        #expect(try StatsFixture.month([]).wodTypeCounts.isEmpty)
    }
}
