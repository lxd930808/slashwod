import Foundation
import SlashWODCore
import Testing

struct AbilityTextTests {
    private let day = try! CalendarDay(year: 2026, month: 9, day: 22)
    private func parse(_ text: String, catalog: MovementCatalog) -> [AbilityTextCandidate] {
        LocalAbilityTextParser(catalog: catalog).parse([AbilityTextSource(id: "typed", text: text)])
    }
    @Test("缺单位候选保留数值，补齐前整批不能入档")
    func missingUnit() throws {
        let catalog = try MovementCatalog()
        let candidate = try #require(parse("前蹲 70 做 5 次", catalog: catalog).first)
        #expect(candidate.fields.amount == 70 && candidate.fields.repetitions == 5 && candidate.fields.weightUnit == nil)
        var draft = AbilityTextDraft(candidate: candidate, selected: true)
        let original = try AbilityProfileEditor(catalog: catalog).profile
        #expect(throws: ContractError.self) { try AbilityTextReview.confirmedProfile(drafts: [draft], original: original, catalog: catalog, enteredOn: day) }
        draft.fields.weightUnit = .lb
        let saved = try AbilityTextReview.confirmedProfile(drafts: [draft], original: original, catalog: catalog, enteredOn: day)
        #expect(saved.records.count == 1 && saved.selections.isEmpty)
        #expect(saved.records[0].performance == .strength(.repetitions(weight: try Weight(value: 70, unit: .lb), count: try RepetitionCount(5))))
        #expect(original.records.isEmpty)
    }
    @Test("泛称不默认选变式，未知文字与来源仍可核对")
    func ambiguousAndUnrecognized() throws {
        let catalog = try MovementCatalog()
        let candidates = parse("单杠双力臂还不会，陌生动作 20 次", catalog: catalog)
        #expect(candidates.count == 2 && candidates[0].movementIDs.count == 2)
        #expect(candidates[1].movementIDs.isEmpty && candidates[1].quote == "陌生动作 20 次")
        #expect(AbilityTextDraft(candidate: candidates[0]).movementID == nil)
        #expect(candidates.allSatisfy { $0.sourceID == "typed" })
    }
    @Test("技巧未知不补不会，连续次数不推最大值")
    func skillsAndOrdinaryReps() throws {
        let catalog = try MovementCatalog()
        let candidates = parse("严格引体 8 个，严格单杠双力臂还不会，前蹲 90 kg × 1", catalog: catalog)
        #expect(candidates[0].fields.mastery == nil && candidates[0].fields.repetitions == 8)
        #expect(candidates[1].fields.mastery == .cannot)
        let draft = AbilityTextDraft(candidate: candidates[2], selected: true)
        #expect(try draft.review(catalog: catalog, enteredOn: day).record.performance.target == .strengthRepetitions(try RepetitionCount(1)))
    }
    @Test("历史日期与录入日独立；默认不替换当前")
    func pastDateAndExplicitCurrent() throws {
        let catalog = try MovementCatalog()
        let candidate = try #require(parse("2025-08-15 前蹲 70 kg 做 5 次", catalog: catalog).first)
        var draft = AbilityTextDraft(candidate: candidate, selected: true)
        #expect(candidate.fields.performedOn == (try CalendarDay(year: 2025, month: 8, day: 15)))
        let empty = try AbilityProfileEditor(catalog: catalog).profile
        let history = try AbilityTextReview.confirmedProfile(drafts: [draft], original: empty, catalog: catalog, enteredOn: day)
        #expect(history.selections.isEmpty && history.records[0].enteredOn == day)
        draft.makeCurrent = true
        let current = try AbilityTextReview.confirmedProfile(drafts: [draft], original: history, catalog: catalog, enteredOn: day)
        #expect(current.records.count == 2 && current.selections.count == 1)
    }
    @Test("跳过不完整项可保存，两个当前候选同目标拒绝整批")
    func selectionAndDuplicateCurrent() throws {
        let catalog = try MovementCatalog()
        let candidates = parse("前蹲 60 kg × 5，硬拉 90 kg，前蹲 65 kg × 5", catalog: catalog)
        var drafts = candidates.map { AbilityTextDraft(candidate: $0) }
        drafts[0].selected = true; drafts[0].makeCurrent = true
        let empty = try AbilityProfileEditor(catalog: catalog).profile
        #expect(try AbilityTextReview.confirmedProfile(drafts: drafts, original: empty, catalog: catalog, enteredOn: day).records.count == 1)
        drafts[2].selected = true; drafts[2].makeCurrent = true
        #expect(throws: ContractError.self) { try AbilityTextReview.confirmedProfile(drafts: drafts, original: empty, catalog: catalog, enteredOn: day) }
        drafts[2].makeCurrent = false
        #expect(try AbilityTextReview.confirmedProfile(drafts: drafts, original: empty, catalog: catalog, enteredOn: day).records.count == 2)
    }
    @Test("器械 cal 与距离不混淆，分钟秒转换，字段可往返编辑")
    func aerobicAndRoundTrip() throws {
        let catalog = try MovementCatalog()
        for text in ["划船机 20 cal 用时 1 分 10 秒", "跑步 2 km 用时 10 分钟"] {
            let candidate = try #require(parse(text, catalog: catalog).first)
            let draft = AbilityTextDraft(candidate: candidate)
            let review = try draft.review(catalog: catalog, enteredOn: day)
            let fields = AbilityFormPrefill(record: review.record)
            let movement = try #require(catalog.movement(id: review.record.movement.id))
            #expect(try fields.review(movement: movement, enteredOn: day, catalog: catalog).record.performance == review.record.performance)
        }
        #expect(parse("划船机 20 cal 用时 1 分 10 秒", catalog: catalog).first?.fields.seconds == 70)
    }
    @Test("组数不当成连续次数，做五次不当成重量")
    func setsAreNotRepetitions() throws {
        let catalog = try MovementCatalog()
        for text in ["前蹲 60 kg 做 5 组", "前蹲 60 kg × 5组"] {
            #expect(parse(text, catalog: catalog).first?.fields.repetitions == nil)
        }
        #expect(parse("前蹲 5 次", catalog: catalog).first?.fields.amount == nil)
    }
    @Test("明确 1RM 仍禁止次数冲突；计时窗口不擅自改写")
    func noInventedMaximum() throws {
        let catalog = try MovementCatalog()
        let candidate = try #require(parse("前蹲 90 kg 1RM 做 5 次", catalog: catalog).first)
        #expect(throws: ContractError.self) { try AbilityTextDraft(candidate: candidate).review(catalog: catalog, enteredOn: day) }
    }
}
