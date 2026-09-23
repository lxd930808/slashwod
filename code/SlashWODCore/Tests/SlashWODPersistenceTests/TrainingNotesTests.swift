import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import Testing

@Suite("T15 补记与独立能力确认") @MainActor
struct TrainingNotesTests {
    private func setup() throws -> (LocalTrainingRepository, FaultInjectingDocumentStore, TrainingNotesEditor, MovementCatalog) {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        try repository.stage(PFixture.record())
        let record = try repository.retry(id: PFixture.id)
        let catalog = try MovementCatalog()
        return (repository, store, TrainingNotesEditor(record: record, repository: repository, catalog: catalog), catalog)
    }
    private func add(_ editor: TrainingNotesEditor, catalog: MovementCatalog, weight: Decimal = 80) throws {
        let movement = try #require(catalog.movements.first { $0.chineseName == "前蹲" })
        try editor.addCandidate(movement: movement.id,
            performance: .strength(.repetitions(weight: Weight(value: weight, unit: .kg), count: RepetitionCount(5))),
            performedOn: nil, enteredOn: PFixture.day)
    }
    @Test("文字候选整批保存失败或并发档案变化均不部分更新，补记保持已保存")
    func textBatchFailureAndConflict() throws {
        let (repository, store, editor, catalog) = try setup()
        let notes = TrainingNotes(strengthAndSkill: "前蹲 60 kg × 5 次，硬拉 90 kg × 5 次", wod: nil, conditioning: nil)
        try editor.saveNotes(notes)
        let original = repository.snapshot().contents.abilities
        let candidates = LocalAbilityTextParser(catalog: catalog).parse([AbilityTextSource(id: "notes", text: notes.strengthAndSkill!)])
        let drafts = candidates.map { candidate in
            var draft = AbilityTextDraft(candidate: candidate, selected: true); draft.makeCurrent = true; return draft
        }
        let batch = try AbilityTextReview.confirmedProfile(drafts: drafts, original: original, catalog: catalog, enteredOn: PFixture.day)
        store.writes = [.fail]
        #expect(throws: PersistenceError.self) { try repository.saveConfirmedAbilities(batch, expecting: original) }
        #expect(repository.snapshot().contents.abilities == original)
        #expect(repository.snapshot().contents.trainings.first?.notes == notes)
        try repository.saveConfirmedAbilities(batch, expecting: original)
        #expect(repository.snapshot().contents.abilities.records.count == 2)
        #expect(throws: PersistenceError.self) { try repository.saveConfirmedAbilities(batch, expecting: original) }
        #expect(repository.snapshot().contents.abilities == batch)
    }
    @Test("只保存补记不改变能力档案，也不改变原课表建议过程和统计")
    func notesOnlyNeverChangesAbilitiesOrTraining() throws {
        let (repository, store, editor, _) = try setup()
        let original = editor.record
        let abilities = repository.snapshot().contents.abilities
        let notes = TrainingNotes(strengthAndSkill: "前蹲 80 kg × 5 次", wod: "5 轮，用时 12 分钟", conditioning: nil)
        try editor.saveNotes(notes)
        #expect(repository.snapshot().contents.abilities == abilities)
        let result = try #require(try repository.durableRecord(id: original.id))
        #expect(result.notes == notes)
        #expect(result.startSnapshot == original.startSnapshot)
        #expect(result.segments == original.segments && result.pauses == original.pauses)
        #expect(result.heartRate == original.heartRate && result.activeEnergy == original.activeEnergy)
        #expect(result.conclusion == original.conclusion)
        let calendar = Calendar(identifier: .gregorian)
        #expect(try TrainingStatistics.heartRate(for: result) == TrainingStatistics.heartRate(for: original))
        #expect(try TrainingStatistics.review(for: result, calendar: calendar).duration == TrainingStatistics.review(for: original, calendar: calendar).duration)
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.snapshot().contents.trainings.first?.notes == notes)
        #expect(restarted.snapshot().contents.abilities == abilities)
    }
    @Test("主动选择与加入候选均不更新，只有核对确认才更新")
    func onlyExplicitConfirmationUpdatesAbilities() throws {
        let (repository, _, editor, catalog) = try setup()
        #expect(throws: NotesReviewError.self) { try add(editor, catalog: catalog) }
        editor.beginAbilityReview()
        try add(editor, catalog: catalog)
        #expect(repository.snapshot().contents.abilities.records.isEmpty)
        let candidate = try #require(editor.candidates.first)
        #expect(candidate.record.performance.target == .strengthRepetitions(try RepetitionCount(5)))
        try editor.confirmAbilities(selected: [candidate.record.id])
        #expect(repository.snapshot().contents.abilities.records == [candidate.record])
        #expect(repository.snapshot().contents.abilities.selections.first?.current == .selected(candidate.record.id))
        #expect(!editor.isReviewingAbilities)
        #expect(throws: NotesReviewError.self) { try editor.confirmAbilities(selected: [candidate.record.id]) }
    }
    @Test("修改补记不联动已确认能力；再次主动确认保留旧能力与日期")
    func laterNotesEditsDoNotChangeConfirmedAbility() throws {
        let (repository, _, editor, catalog) = try setup()
        try editor.saveNotes(TrainingNotes(strengthAndSkill: "80 kg × 5 次", wod: nil, conditioning: nil))
        editor.beginAbilityReview(); try add(editor, catalog: catalog)
        let first = try #require(editor.candidates.first)
        try editor.confirmAbilities(selected: [first.record.id])
        let confirmed = repository.snapshot().contents.abilities
        try editor.saveNotes(TrainingNotes(strengthAndSkill: "70 kg × 5 次", wod: nil, conditioning: nil))
        #expect(repository.snapshot().contents.abilities == confirmed)
        #expect(!editor.isReviewingAbilities)
        editor.beginAbilityReview(); try add(editor, catalog: catalog, weight: 70)
        let second = try #require(editor.candidates.first)
        try editor.confirmAbilities(selected: [second.record.id])
        #expect(repository.snapshot().contents.abilities.records == [first.record, second.record])
        #expect(repository.snapshot().contents.abilities.selections.first?.current == .selected(second.record.id))
    }
    @Test("取消能力核对保留补记；未选候选不能确认")
    func cancelReviewKeepsSavedNotes() throws {
        let (repository, _, editor, catalog) = try setup()
        let notes = TrainingNotes(strengthAndSkill: "60 kg", wod: nil, conditioning: nil)
        try editor.saveNotes(notes)
        editor.beginAbilityReview(); try add(editor, catalog: catalog)
        #expect(throws: NotesReviewError.self) { try editor.confirmAbilities(selected: []) }
        editor.cancelAbilityReview()
        #expect(repository.snapshot().contents.abilities.records.isEmpty)
        #expect(repository.snapshot().contents.trainings.first?.notes == notes)
    }
    @Test("补记写入失败不发布成功或触动能力，可重试", arguments: [FaultInjectingDocumentStore.WriteOutcome.fail, .partialWrite])
    func notesFailureRemainsRecoverable(outcome: FaultInjectingDocumentStore.WriteOutcome) throws {
        let (repository, store, editor, _) = try setup()
        let before = repository.snapshot()
        let notes = TrainingNotes(strengthAndSkill: "文字仍在", wod: nil, conditioning: nil)
        store.writes = [outcome]
        #expect(throws: PersistenceError.self) { try editor.saveNotes(notes) }
        #expect(repository.snapshot() == before && editor.record == before.contents.trainings.first)
        try editor.saveNotes(notes)
        #expect(repository.snapshot().contents.trainings.first?.notes == notes)
    }
    @Test("能力确认写入失败不发布部分档案，补记保持已保存，可重试")
    func abilitySaveFailureDoesNotLoseNotes() throws {
        let (repository, store, editor, catalog) = try setup()
        try editor.saveNotes(TrainingNotes(strengthAndSkill: "80 kg × 5", wod: nil, conditioning: nil))
        let before = repository.snapshot()
        editor.beginAbilityReview(); try add(editor, catalog: catalog)
        let candidate = try #require(editor.candidates.first)
        store.writes = [.partialWrite]
        #expect(throws: PersistenceError.self) { try editor.confirmAbilities(selected: [candidate.record.id]) }
        #expect(repository.snapshot() == before && editor.isReviewingAbilities)
        try editor.confirmAbilities(selected: [candidate.record.id])
        #expect(repository.snapshot().contents.abilities.records.count == 1)
        #expect(repository.snapshot().contents.trainings == before.contents.trainings)
    }
    @Test("并发补记和能力核对拒绝覆盖较新值")
    func staleReviewDoesNotOverwriteNewerEdits() throws {
        let (repository, _, editor, catalog) = try setup()
        let other = TrainingNotesEditor(record: editor.record, repository: repository, catalog: catalog)
        try other.saveNotes(TrainingNotes(strengthAndSkill: "较新文字", wod: nil, conditioning: nil))
        #expect(throws: PersistenceError.concurrentModification) {
            try editor.saveNotes(TrainingNotes(strengthAndSkill: "旧界面", wod: nil, conditioning: nil))
        }
        editor.beginAbilityReview(); other.beginAbilityReview()
        try add(editor, catalog: catalog); try add(other, catalog: catalog, weight: 60)
        try other.confirmAbilities(selected: [try #require(other.candidates.first).record.id])
        #expect(throws: PersistenceError.concurrentModification) {
            try editor.confirmAbilities(selected: [try #require(editor.candidates.first).record.id])
        }
    }

    @Test("核对页修改目标替换旧候选，不静默确认原来的次数")
    func editingCandidateReplacesPreviousTargetBeforeConfirmation() throws {
        let (repository, _, editor, catalog) = try setup()
        editor.beginAbilityReview(); try add(editor, catalog: catalog)
        let original = try #require(editor.candidates.first)
        try editor.addCandidate(movement: original.record.movement.id,
            performance: .strength(.repetitions(weight: Weight(value: 70, unit: .kg), count: RepetitionCount(3))),
            performedOn: nil, enteredOn: PFixture.day, replacing: original.record.id)
        #expect(editor.candidates.count == 1)
        #expect(editor.candidates.first?.record.performance.target == .strengthRepetitions(try RepetitionCount(3)))
        #expect(throws: NotesReviewError.self) { try editor.confirmAbilities(selected: [original.record.id]) }
        #expect(repository.snapshot().contents.abilities.records.isEmpty)
    }

    @Test("未勾选项目不写入，空补记可保存且不生成成绩统计")
    func unselectedCandidatesAndOptionalNotes() throws {
        let (repository, _, editor, catalog) = try setup()
        try editor.saveNotes(TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil))
        editor.beginAbilityReview(); try add(editor, catalog: catalog)
        let selected = try #require(editor.candidates.first)
        let movement = try #require(catalog.movements.first { $0.chineseName == "硬拉" })
        try editor.addCandidate(movement: movement.id,
            performance: .strength(.repetitions(weight: Weight(value: 90, unit: .kg), count: RepetitionCount(5))),
            performedOn: nil, enteredOn: PFixture.day)
        try editor.confirmAbilities(selected: [selected.record.id])
        #expect(repository.snapshot().contents.abilities.records == [selected.record])
        #expect(repository.snapshot().contents.trainings.count == 1)
        #expect(editor.record.notes == TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil))
    }
}
