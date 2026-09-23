import Foundation
import SlashWODCore
import SlashWODUI
import Testing

@Suite("活动热量整数与暂停排除展示")
struct EnergyFormattingTests {
    @Test(arguments: [("413.0499999999711232", "413"), ("413.999", "413"), ("0.99", "0"), ("12", "12"), ("999999999999999999999.99", "999999999999999999999")])
    func floorsWithoutChangingStoredPrecision(_ input: String, _ expected: String) throws {
        let value = try #require(Decimal(string: input))
        #expect(ReviewText.kilocalories(value) == expected)
        #expect(ReviewText.decimal(value) == input) // 重量／距离等原始显示不被整数格式误伤。
    }
    @Test func monthlySumIsFlooredOnlyAfterAggregationAndPauseNoticeRemoved() throws {
        let original = try ReviewFixture.record(energy: Decimal(string: "10.9"), completeness: .cannotSeparateActivePauses)
        func withoutGaps(_ record: TrainingRecord) throws -> TrainingRecord {
            try TrainingRecord(id: record.id, startedAt: record.startedAt, conclusion: record.conclusion,
                segments: record.segments, pauses: record.pauses,
                heartRate: HeartRateSeries(samples: record.heartRate.samples, gaps: []), activeEnergy: record.activeEnergy,
                startSnapshot: record.startSnapshot, notes: record.notes, localSave: record.localSave, phoneSync: record.phoneSync)
        }
        let first = try withoutGaps(original)
        let second = try withoutGaps(ReviewFixture.record(energy: Decimal(string: "10.9")))
        let presentation = MonthlyPresentation(try TrainingStatistics.monthly(records: [first, second], month: ReviewFixture.month, calendar: ReviewFixture.calendar))
        #expect(presentation.footnote == nil)
        #expect(!first.isDataIncomplete)
        if case .available(let energy) = presentation.totals.activeEnergy {
            #expect(energy.kilocalories == Decimal(string: "21.8"))
            #expect(ReviewText.kilocalories(try #require(energy.kilocalories)) == "21")
        } else { Issue.record("Expected energy") }
        #expect(ReviewText.energyCompleteness(.cannotSeparateActivePauses) == nil)
        #expect(ReviewText.energyCompleteness(.missingSamples)?.contains("数据不完整") == true)
    }
}
