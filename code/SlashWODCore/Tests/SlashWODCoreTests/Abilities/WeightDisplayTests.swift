import Foundation
import SlashWODCore
import Testing

struct WeightDisplayTests {
    @Test("T13：kg／lb 精确比例、两位小数四舍五入；比较使用实际重量")
    func conversionPrecisionAndHalfUpRoundingAreConsistent() throws {
        let cases: [(String, WeightUnit, WeightUnit, String)] = [
            ("155", .lb, .kg, "70.31"), ("70", .kg, .lb, "154.32"),
            ("1", .lb, .kg, "0.45"), ("0.45359237", .kg, .lb, "1"),
            ("1.005", .kg, .kg, "1.01"), ("1.0049", .lb, .lb, "1"),
            ("1.0051", .lb, .lb, "1.01"), ("0.001", .kg, .kg, "0")]
        for (input, originalUnit, unit, expected) in cases {
            let weight = try Weight(value: #require(Decimal(string: input)), unit: originalUnit)
            let display = try WeightDisplay.display(weight, preferences: DisplayPreferences(weightUnit: unit))
            #expect(display.value == Decimal(string: expected))
            #expect(display.original == weight)
            #expect(display.unit == unit && display.isConverted == (unit != originalUnit))
        }
        #expect(try WeightDisplay.compare(Weight(value: 70, unit: .kg), Weight(value: 155, unit: .lb)) == .orderedAscending)
        #expect(try WeightDisplay.compare(Weight(value: Decimal(string: "0.45359237")!, unit: .kg), Weight(value: 1, unit: .lb)) == .orderedSame)
        #expect(try WeightDisplay.compare(Weight(value: 70, unit: .kg), Weight(value: 70, unit: .lb)) == .orderedDescending)
        #expect(throws: ContractError.self) {
            try WeightDisplay.display(Weight(value: Decimal.greatestFiniteMagnitude, unit: .kg), preferences: DisplayPreferences(weightUnit: .lb))
        }
    }

    @Test("T13：kg／lb 来回切换不变原值、次数、当前选择、历史或推荐依据，显示舍入不回写")
    func repeatedPreferenceSwitchesNeverMutateOriginalRecordsOrSelections() throws {
        var f = try AbilityFixture()
        let kg = try f.review(f.strength(70, .kg))
        let lb = try f.review(f.strength(155, .lb))
        try f.editor.confirm(kg, makeCurrent: true)
        try f.editor.confirm(lb, makeCurrent: true)
        let before = f.editor.profile
        let basis = f.editor.currentRecordsForRecommendation
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bytes = try encoder.encode(before)
        for index in 0..<100 {
            let preferences = DisplayPreferences(weightUnit: index.isMultiple(of: 2) ? .kg : .lb)
            for record in f.editor.profile.records {
                guard case .strength(.repetitions(let weight, let count)) = record.performance else { Issue.record("应为次数成绩"); continue }
                let display = try WeightDisplay.display(weight, preferences: preferences)
                #expect(display.original == weight)
                #expect(count.value == 5)
            }
        }
        #expect(f.editor.profile == before)
        #expect(try encoder.encode(f.editor.profile) == bytes)
        #expect(f.editor.currentRecordsForRecommendation == basis)
        #expect(f.editor.profile.records.count == 2)
        #expect(f.editor.currentRecord(for: kg.record.key) == lb.record)
        #expect(try WeightDisplay.display(Weight(value: 155, unit: .lb)).value == Decimal(string: "70.31"))
        #expect(lb.record.performance == (try f.strength(155, .lb)))
    }
}
