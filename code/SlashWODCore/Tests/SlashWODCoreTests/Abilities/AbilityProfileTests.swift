import Foundation
import SlashWODCore
import Testing

struct AbilityProfileTests {
    @Test("T13：缺单位、未核对能力不能入档或用于建议；默认 kg 仅用于显示")
    func missingUnitAndUnconfirmedInputNeverReachProfileOrRecommendations() throws {
        var f = try AbilityFixture()
        #expect(WeightDisplay.defaultPreferences.weightUnit == .kg)
        #expect(throws: ContractError.self) {
            try f.editor.reviewStrength(movementID: f.id("CF-002"), value: 70, unit: nil,
                                        repetitions: RepetitionCount(5), isOneRepMax: false, performedOn: nil, enteredOn: f.day)
        }
        #expect(f.editor.profile.records.isEmpty)
        #expect(f.editor.currentRecordsForRecommendation.isEmpty)
        let review = try f.editor.reviewStrength(movementID: f.id("CF-002"), value: 70, unit: .lb,
                                                repetitions: RepetitionCount(5), isOneRepMax: false, performedOn: nil, enteredOn: f.day)
        #expect(f.editor.profile.records.isEmpty)
        #expect(f.editor.currentRecordsForRecommendation.isEmpty)
        #expect(review.record.performance == (try f.strength(70, .lb)))
        try f.editor.confirm(review, makeCurrent: true)
        #expect(f.editor.currentRecordsForRecommendation == [review.record])
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Weight.self, from: Data(#"{"value":70}"#.utf8)) }
        #expect(throws: ContractError.self) {
            try f.editor.reviewStrength(movementID: f.id("CF-002"), value: 70, unit: .kg,
                                        repetitions: RepetitionCount(5), isOneRepMax: true, performedOn: nil, enteredOn: f.day)
        }
    }

    @Test("T13：力量不同次数、普通单次与单次最大并存；下降后推荐仅取明确当前")
    func strengthTargetsCoexistAndRecommendationsUseExplicitCurrent() throws {
        var f = try AbilityFixture()
        let max = try f.review(.strength(.oneRepMax(weight: Weight(value: 90, unit: .kg))))
        let single = try f.review(f.strength(85, .kg, 1))
        let old = try f.review(f.strength(80))
        let current = try f.review(f.strength(70))
        for review in [max, single, old, current] { try f.editor.confirm(review, makeCurrent: true) }
        #expect(f.editor.currentRecord(for: max.record.key) == max.record)
        #expect(f.editor.currentRecord(for: single.record.key) == single.record)
        #expect(f.editor.currentRecord(for: old.record.key) == current.record)
        #expect(f.editor.records(for: old.record.key) == [old.record, current.record])
        #expect(Set(f.editor.currentRecordsForRecommendation.map(\.id)) == Set([max.record.id, single.record.id, current.record.id]))
    }

    @Test("T13：有氧距离和 cal 多目标并存；更新 500 m 不改 2000 m、20 cal 或其他项目")
    func aerobicTargetsKeepIndependentCurrentAndHistory() throws {
        var f = try AbilityFixture()
        let short = try f.review("CF-090", f.distance(500, .m, 120))
        let long = try f.review("CF-090", f.distance(2000, .m, 480))
        let cal = try f.review("CF-090", .aerobic(.machineCalories(MachineCalories(value: 20), elapsed: PositiveDuration(60), machineModel: "测试型号 A")))
        let run = try f.review("CF-121", f.distance(500, .m, 150))
        for review in [short, long, cal, run] { try f.editor.confirm(review, makeCurrent: true) }
        let improved = try f.review("CF-090", f.distance(500, .m, 115))
        try f.editor.confirm(improved, makeCurrent: true)
        #expect(f.editor.records(for: short.record.key) == [short.record, improved.record])
        #expect(f.editor.currentRecord(for: short.record.key) == improved.record)
        for review in [long, cal, run] { #expect(f.editor.currentRecord(for: review.record.key) == review.record) }
        #expect(f.editor.profile.selections.count == 4)
    }

    @Test("T13：2 km 与 2000 m 是同一目标；保留原始距离，不折算不同距离能力")
    func equivalentDistanceUnitsShareTargetWithoutExtrapolating() throws {
        var f = try AbilityFixture()
        let metres = try f.review("CF-090", f.distance(2000, .m, 480))
        let kilometres = try f.review("CF-090", f.distance(2, .km, 470))
        let different = try f.review("CF-090", f.distance(500, .m, 120))
        for review in [metres, kilometres, different] { try f.editor.confirm(review, makeCurrent: true) }
        #expect(metres.record.key == kilometres.record.key)
        #expect(metres.record.key != different.record.key)
        #expect(f.editor.profile.selections.count == 2)
        #expect(f.editor.records(for: metres.record.key) == [metres.record, kilometres.record])
        #expect(f.editor.currentRecord(for: metres.record.key) == kilometres.record)
        #expect(f.editor.profile.records.map(\.performance) == [metres.record.performance, kilometres.record.performance, different.record.performance])
    }

    @Test("T13：更新保留旧值和双日期；补录过去成绩、未知完成日不自动成为当前")
    func historyKeepsDatesAndBackfillDoesNotSelectItself() throws {
        var f = try AbilityFixture()
        let oldDay = try CalendarDay(year: 2026, month: 8, day: 15)
        let old = try f.review(f.strength(70), performedOn: oldDay)
        let current = try f.review(f.strength(80))
        try f.editor.confirm(old, makeCurrent: true)
        try f.editor.confirm(current, makeCurrent: true)
        let backfill = try f.review(f.strength(90), performedOn: oldDay)
        try f.editor.confirm(backfill, makeCurrent: false)
        #expect(f.editor.currentRecord(for: old.record.key) == current.record)
        #expect(f.editor.records(for: old.record.key) == [old.record, current.record, backfill.record])
        #expect(old.record.performedOn == oldDay && old.record.enteredOn == f.day)
        #expect(current.record.performedOn == nil && current.record.enteredOn == f.day)
        #expect(f.editor.currentRecordsForRecommendation == [current.record])
    }

    @Test("T13：纠错原地改删，不新增下降历史，保留身份与原录入日")
    func correctionReplacesMistakeWithoutFalseAbilityDecline() throws {
        var f = try AbilityFixture()
        let bad = try f.review(f.strength(750))
        let good = try f.review(f.strength(70))
        try f.editor.confirm(bad, makeCurrent: true)
        try f.editor.confirm(good, makeCurrent: false)
        let later = try CalendarDay(year: 2026, month: 9, day: 21)
        let correction = try f.editor.review(movementID: f.id("CF-002"), performance: f.strength(75), performedOn: nil, enteredOn: later)
        try f.editor.correct(recordID: bad.record.id, using: correction, makeCurrent: false)
        let corrected = try #require(f.editor.currentRecord(for: bad.record.key))
        #expect(corrected.id == bad.record.id && corrected.enteredOn == f.day)
        #expect(corrected.performance == (try f.strength(75)))
        #expect(f.editor.profile.records.count == 2)
        #expect(f.editor.currentRecordsForRecommendation == [corrected])
        try f.editor.delete(recordID: good.record.id)
        #expect(f.editor.currentRecord(for: bad.record.key) == corrected)
        #expect(f.editor.profile.deletedRecordIDs == [good.record.id])
    }

    @Test("T13：纠错改变目标时不静默覆盖另一当前值；旧组清空，可明确选择新组")
    func correctingTargetRequiresExplicitNewCurrentSelection() throws {
        var f = try AbilityFixture()
        let five = try f.review(f.strength(70))
        let three = try f.review(f.strength(80, .kg, 3))
        try f.editor.confirm(five, makeCurrent: true)
        try f.editor.confirm(three, makeCurrent: true)
        let fix = try f.review(f.strength(75, .kg, 3))
        try f.editor.correct(recordID: five.record.id, using: fix, makeCurrent: false)
        #expect(f.editor.currentSelection(for: five.record.key) == .cleared)
        #expect(f.editor.currentRecord(for: three.record.key) == three.record)
        #expect(f.editor.records(for: three.record.key).count == 2)
        try f.editor.confirmCurrent(recordID: five.record.id)
        #expect(f.editor.currentRecord(for: three.record.key)?.id == five.record.id)
    }

    @Test("T13：删除当前后未设置、不回退历史；其他目标保留，可主动重选历史")
    func deletingCurrentClearsWithoutFallbackAndAllowsExplicitHistorySelection() throws {
        var f = try AbilityFixture()
        let past = try f.review(f.strength(80))
        let current = try f.review(f.strength(70))
        let other = try f.review(.strength(.oneRepMax(weight: Weight(value: 90, unit: .kg))))
        #expect(f.editor.currentSelection(for: past.record.key) == .neverSet)
        for review in [past, current, other] { try f.editor.confirm(review, makeCurrent: true) }
        try f.editor.delete(recordID: current.record.id)
        #expect(f.editor.currentSelection(for: current.record.key) == .cleared)
        #expect(f.editor.currentRecord(for: current.record.key) == nil)
        #expect(f.editor.currentRecord(for: other.record.key) == other.record)
        #expect(f.editor.records(for: current.record.key) == [past.record])
        #expect(f.editor.currentRecordsForRecommendation == [other.record])
        #expect(f.editor.profile.deletedRecordIDs.contains(current.record.id))
        let encoded = try JSONEncoder().encode(f.editor.profile)
        var reopened = try AbilityProfileEditor(profile: JSONDecoder().decode(AbilityProfile.self, from: encoded), catalog: f.catalog)
        #expect(reopened.currentSelection(for: current.record.key) == .cleared)
        try reopened.confirmCurrent(recordID: past.record.id)
        #expect(reopened.currentRecord(for: past.record.key) == past.record)
        #expect(throws: ContractError.self) { try reopened.confirmCurrent(recordID: current.record.id) }
        #expect(throws: ContractError.self) { try reopened.confirm(current, makeCurrent: true) }
    }

    @Test("T13：技巧不会／会／未知与数值未知分别保留，不自动补零或推算")
    func skillMasteryAndUnknownLevelsRemainIndependent() throws {
        var f = try AbilityFixture()
        for mastery in SkillMastery.allCases {
            let review = try f.review("CF-025", .skill(SkillPerformance(mastery: mastery, level: nil)))
            try f.editor.confirm(review, makeCurrent: true)
            #expect(f.editor.currentRecord(for: review.record.key)?.performance == .skill(SkillPerformance(mastery: mastery, level: nil)))
        }
        #expect(f.editor.profile.records.count == 3)
        #expect(f.editor.profile.selections.count == 1)
    }

    @Test("T13：重复确认、无效纠错与已删身份拒绝且不改变档案")
    func rejectedMutationsAreAtomicAndNeverResurrectDeletedRecords() throws {
        var f = try AbilityFixture()
        let review = try f.review(f.strength())
        try f.editor.confirm(review, makeCurrent: true)
        let before = f.editor.profile
        #expect(throws: ContractError.self) { try f.editor.confirm(review, makeCurrent: true) }
        #expect(throws: ContractError.self) { try f.editor.correct(recordID: AbilityRecordID(UUID()), using: review, makeCurrent: true) }
        #expect(f.editor.profile == before)
        try f.editor.delete(recordID: review.record.id)
        let deleted = f.editor.profile
        #expect(throws: ContractError.self) { try f.editor.confirm(review, makeCurrent: true) }
        #expect(throws: ContractError.self) { try f.editor.correct(recordID: review.record.id, using: review, makeCurrent: true) }
        #expect(f.editor.profile == deleted)
    }
}

extension AbilityFixture {
    func review(_ performance: AbilityPerformance, performedOn: CalendarDay? = nil) throws -> AbilityReview {
        try review("CF-002", performance, performedOn: performedOn)
    }
}
