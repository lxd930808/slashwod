import Foundation
import Combine

/// 独立于训练保存、健康同步的编辑接口。写入动作均需原子提交，失败不修改快照。
@MainActor public protocol TrainingReviewRepository: TrainingRepository {
    func detailedRecord(id: SessionID) -> TrainingRecord?
    @discardableResult func saveNotes(_ notes: TrainingNotes, for id: SessionID,
                                      expecting: TrainingNotes) throws -> TrainingRecord
    @discardableResult func saveStrengthLog(_ log: StrengthLog?, for id: SessionID,
                                           expecting: StrengthLog?) throws -> TrainingRecord
    func saveConfirmedAbilities(_ profile: AbilityProfile, expecting: AbilityProfile) throws
    @discardableResult func saveCompletionReview(_ review: CompletionReview, for id: SessionID,
        expecting: CompletionReview, startSnapshot: TrainingStartSnapshot,
        abilities: AbilityProfile?, expectingAbilities: AbilityProfile) throws -> TrainingRecord
    @discardableResult func bindFreeWorkout(_ id: SessionID, to plan: ConfirmedPlan, swapped: Bool,
                                            photo: Data?) throws -> TrainingRecord
}

extension TrainingReviewRepository {
    public func detailedRecord(id: SessionID) -> TrainingRecord? {
        snapshot().contents.trainings.first { $0.id == id }
    }
}

public enum NotesReviewError: Error { case notReviewing, noSelection, invalidSelection }

/// 保存文字没有能力输入，也不调用解析／统计。能力 review 是短暂值，不形成训练成绩表。
@MainActor public final class TrainingNotesEditor: ObservableObject {
    @Published public private(set) var record: TrainingRecord
    @Published public private(set) var candidates: [AbilityReview] = []
    @Published public private(set) var isReviewingAbilities = false
    private let repository: any TrainingReviewRepository
    private let catalog: MovementCatalog
    private var expectedAbilities: AbilityProfile?

    public init(record: TrainingRecord, repository: any TrainingReviewRepository, catalog: MovementCatalog) {
        self.record = record; self.repository = repository; self.catalog = catalog
    }

    public func saveNotes(_ notes: TrainingNotes) throws {
        record = try repository.saveNotes(notes, for: record.id, expecting: record.notes)
    }

    /// 只在用户主动选择入口后调用；不会写入能力，取消后补记仍保留。
    public func beginAbilityReview() {
        expectedAbilities = repository.snapshot().contents.abilities
        candidates = []; isReviewingAbilities = true
    }

    public func addCandidate(movement: MovementID, performance: AbilityPerformance,
                             performedOn: CalendarDay?, enteredOn: CalendarDay, replacing: AbilityRecordID? = nil) throws {
        guard isReviewingAbilities, let expectedAbilities else { throw NotesReviewError.notReviewing }
        let editor = try AbilityProfileEditor(profile: expectedAbilities, catalog: catalog)
        let review = try editor.review(movementID: movement, performance: performance,
                                       performedOn: performedOn, enteredOn: enteredOn)
        // 同目标的再次核对替换临时候选；不隐式写两次当前值。
        candidates.removeAll { $0.record.key == review.record.key || $0.record.id == replacing }
        candidates.append(review)
    }

    public func currentRecord(for review: AbilityReview) throws -> AbilityRecord? {
        guard let expectedAbilities else { throw NotesReviewError.notReviewing }
        return try AbilityProfileEditor(profile: expectedAbilities, catalog: catalog).currentRecord(for: review.record.key)
    }

    public func confirmAbilities(selected: Set<AbilityRecordID>) throws {
        guard isReviewingAbilities, let expectedAbilities else { throw NotesReviewError.notReviewing }
        guard !selected.isEmpty else { throw NotesReviewError.noSelection }
        guard selected.isSubset(of: Set(candidates.map { $0.record.id })) else { throw NotesReviewError.invalidSelection }
        var editor = try AbilityProfileEditor(profile: expectedAbilities, catalog: catalog)
        for candidate in candidates where selected.contains(candidate.record.id) {
            try editor.confirm(candidate, makeCurrent: true)
        }
        try repository.saveConfirmedAbilities(editor.profile, expecting: expectedAbilities)
        cancelAbilityReview()
    }

    public func cancelAbilityReview() {
        candidates = []; expectedAbilities = nil; isReviewingAbilities = false
    }
}
