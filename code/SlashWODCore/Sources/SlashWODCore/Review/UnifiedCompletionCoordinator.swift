import Foundation

public struct CompletionReview: Equatable, Sendable {
    public let notes: TrainingNotes
    public let strengthLog: StrengthLog?
    public let wodScore: WODScore?
    public let prHighlights: [PRHighlight]
    public let rpe: Int?

    public init(notes: TrainingNotes, strengthLog: StrengthLog?, wodScore: WODScore?, prHighlights: [PRHighlight], rpe: Int?) {
        self.notes = notes
        self.strengthLog = strengthLog
        self.wodScore = wodScore
        self.prHighlights = prHighlights
        self.rpe = rpe
    }

    public init(record: TrainingRecord) {
        self.init(notes: record.notes, strengthLog: record.strengthLog, wodScore: record.wodScore,
                  prHighlights: record.prHighlights, rpe: record.completionRPE)
    }
}

public struct CompletionSaveResult: Sendable {
    public let record: TrainingRecord
    public let newHighlights: [PRHighlight]
    public let updatedAbilities: Bool
}

@MainActor public struct UnifiedCompletionCoordinator {
    private let repository: any TrainingReviewRepository
    private let catalog: MovementCatalog
    private let calendar: Calendar

    public init(repository: any TrainingReviewRepository, catalog: MovementCatalog, calendar: Calendar) {
        self.repository = repository
        self.catalog = catalog
        self.calendar = calendar
    }

    public func save(record: TrainingRecord, notes: TrainingNotes, entries: [StrengthLogEntry],
                     wodScore: WODScore?, rpe: Int?, syncAbilities: Bool, at date: Date = Date()) throws -> CompletionSaveResult {
        guard rpe.map({ (7...10).contains($0) }) ?? true, wodScore?.value.isValid ?? true else {
            throw ContractError.invalidValue("invalid completion score")
        }
        let data = repository.snapshot().contents
        let log: StrengthLog?
        if record.strengthLog?.entries == entries {
            log = record.strengthLog
        } else if entries.isEmpty {
            log = nil
        } else {
            log = try StrengthLog.confirm(entries: entries, profile: data.abilities, previous: record.strengthLog, at: date)
        }
        let detected = PRDetector.detect(record: record, strengthLog: log, wodScore: wodScore,
            profile: data.abilities, history: data.trainings, catalog: catalog)
        let existing = record.prHighlights.filter { highlight in
            if let movement = highlight.movementID {
                let liftEntries = entries.filter { $0.movement == movement }
                if let performance = highlight.strengthPerformance {
                    // 修正成绩后，仅保留仍代表该次数最重一组的高光。
                    return liftEntries.contains { PRDetector.performance(of: $0) == performance }
                        && !liftEntries.contains {
                            $0.repetitions.value == performance.reps && PRDetector.isHeavier($0.weight, than: performance.weight)
                        }
                }
                return liftEntries == record.strengthLog?.entries.filter { $0.movement == movement }
            }
            return sameResult(wodScore, record.wodScore, in: record)
        }
        let newHighlights = detected.filter { candidate in
            !existing.contains { $0.id == candidate.id || ($0.movementID == nil && candidate.movementID == nil) }
        }
        let review = CompletionReview(notes: notes, strengthLog: log, wodScore: wodScore,
            prHighlights: existing + newHighlights, rpe: rpe)
        let updated = syncAbilities
            ? try profileUpdating(review.prHighlights, profile: data.abilities, record: record, at: date) : data.abilities
        let saved = try repository.saveCompletionReview(review, for: record.id,
            expecting: CompletionReview(record: record), startSnapshot: record.startSnapshot,
            abilities: updated == data.abilities ? nil : updated, expectingAbilities: data.abilities)
        return CompletionSaveResult(record: saved, newHighlights: newHighlights, updatedAbilities: updated != data.abilities)
    }

    @discardableResult
    public func syncHighlights(for record: TrainingRecord, at date: Date = Date()) throws -> Bool {
        let profile = repository.snapshot().contents.abilities
        let updated = try profileUpdating(record.prHighlights, profile: profile, record: record, at: date)
        guard updated != profile else { return false }
        _ = try repository.saveCompletionReview(CompletionReview(record: record), for: record.id,
            expecting: CompletionReview(record: record), startSnapshot: record.startSnapshot,
            abilities: updated, expectingAbilities: profile)
        return true
    }

    private func profileUpdating(_ highlights: [PRHighlight], profile: AbilityProfile,
                                 record: TrainingRecord, at date: Date) throws -> AbilityProfile {
        var editor = try AbilityProfileEditor(profile: profile, catalog: catalog)
        let performedOn = try record.attributionDay(in: calendar)
        let enteredOn = try CalendarDay(date: max(date, record.startedAt), calendar: calendar)
        for highlight in highlights {
            guard let movement = highlight.movementID, let performance = highlight.strengthPerformance else { continue }
            if let best = PRDetector.bestWeight(movement: movement, reps: performance.reps, profile: editor.profile),
               !PRDetector.isHeavier(performance.weight, than: best) { continue }
            let candidate = try editor.review(movementID: movement, performance: .strength(performance),
                performedOn: performedOn, enteredOn: enteredOn)
            try editor.confirm(candidate, makeCurrent: true)
        }
        return editor.profile
    }

    private func sameResult(_ lhs: WODScore?, _ rhs: WODScore?, in record: TrainingRecord) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return record.scoredWODStage(for: lhs)?.id == record.scoredWODStage(for: rhs)?.id
            && lhs.scaling == rhs.scaling && lhs.benchmarkID == rhs.benchmarkID && lhs.formattedText == rhs.formattedText
    }
}

public extension TrainingRecord {
    var wodStagesForReview: [WorkoutStage] {
        startSnapshot.content.effectiveStages.filter {
            $0.partRole == .wod && !$0.isWarmup && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func scoredWODStage(for score: WODScore) -> WorkoutStage? {
        if let stageID = score.stageID { return wodStagesForReview.first { $0.id == stageID } }
        return wodStagesForReview.first
    }
}

extension WODScoreValue {
    var isValid: Bool {
        switch self {
        case .amrap(let rounds, let reps): rounds >= 0 && reps >= 0
        case .forTime(let seconds): seconds > 0
        case .timeCapped(let cap, let reps, _): cap > 0 && reps >= 0
        case .emom(let complete, let total, let peak):
            total > 0 && complete >= 0 && complete <= total && (peak.map { !$0.isNaN && $0 > 0 } ?? true)
        }
    }
}
