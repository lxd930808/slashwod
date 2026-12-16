#if os(iOS) || os(macOS)
import Foundation
import Testing
import SlashWODCore
@testable import SlashWODUI

@Suite("手动录入力量成绩")
struct StrengthInputTests {
    @Test func incrementsPreserveDecimals() {
        #expect(StrengthInput.adjusted("92.5", by: 2.5) == "95")
        #expect(StrengthInput.adjusted("95", by: -2.5) == "92.5")
        #expect(StrengthInput.adjusted("5", by: -5) == nil)
        #expect(StrengthInput.adjusted("错误", by: 5) == nil)
    }

    @Test func singleRepetitionAndMaximumAreDistinct() throws {
        let weight = try Weight(value: 95, unit: .lb)
        let single = try StrengthInput.performance(amount: "95", unit: .lb, repetitions: "1", maximum: false)
        let maximum = try StrengthInput.performance(amount: "95", unit: .lb, repetitions: "1", maximum: true)
        let count = try RepetitionCount(1)
        #expect(single == .strength(.repetitions(weight: weight, count: count)))
        #expect(maximum == .strength(.oneRepMax(weight: weight)))
        #expect(throws: ContractError.self) {
            try StrengthInput.performance(amount: "95", unit: .lb, repetitions: "3", maximum: true)
        }
    }
}
#endif
