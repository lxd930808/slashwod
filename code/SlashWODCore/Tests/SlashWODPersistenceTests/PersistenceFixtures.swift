import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import Testing

// 所有训练、建议和读数均为虚构。
enum PFixture {
    static let start = Date(timeIntervalSince1970: 1_790_787_600)
    static let end = start.addingTimeInterval(1800)
    static let day = try! CalendarDay(year: 2026, month: 9, day: 20)
    static let id = SessionID(UUID(uuidString: "10000000-0000-0000-0000-000000000001")!)
    static let planID = PlanID(UUID(uuidString: "10000000-0000-0000-0000-000000000002")!)
    static let version = PlanVersionID(UUID(uuidString: "10000000-0000-0000-0000-000000000003")!)
    static let content = TrainingContent(
        strengthAndSkill: TrainingSection(text: "前蹲 5 × 5", unitStatus: .unspecified),
        wod: TrainingSection(text: "划船 500 m", unitStatus: .explicitInText),
        conditioning: TrainingSection(text: "", unitStatus: .notApplicable))
    static let recommendation = RecommendationSet(items: [], insufficient: [], freshness: .outdated,
                                                  generation: .failed(.unknown))
    static let plan = try! ConfirmedPlan(id: planID, version: version, enteredOn: day, content: content,
        watchSync: .acknowledged(version: version), recommendations: recommendation)
    static let initial = LocalData(trainings: [], deletedTrainings: [],
        abilities: try! AbilityProfile(records: [], selections: [], deletedRecordIDs: []),
        personalProfile: PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
        preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [],
        aiConsent: AIConsent(courseParsing: false, abilityRecommendations: false,
                             bodyInformation: false, providerModelTraining: false),
        displayPreferences: DisplayPreferences(weightUnit: .kg))

    static func record(id: SessionID = id, status: LocalSaveStatus = .notSaved,
                       conclusion: TrainingConclusion = .ended(at: end, health: .retryPending(.unknown)),
                       rounds: [TrainingRound]? = nil, part: TrainingPart = .wod) throws -> TrainingRecord {
        try TrainingRecord(id: id, startedAt: start, conclusion: conclusion,
            segments: [TimedSegment(part: part, interval: RecordedInterval(start: start, end: conclusion.recordedThrough))],
            pauses: [ActivePause(interval: RecordedInterval(start: start.addingTimeInterval(20), end: start.addingTimeInterval(50)))],
            heartRate: HeartRateSeries(samples: [HeartRateSample(timestamp: start, beatsPerMinute: 120)],
                gaps: [HeartRateGap(interval: RecordedInterval(start: start.addingTimeInterval(50), end: start.addingTimeInterval(60)))]),
            activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .cannotSeparateActivePauses),
            startSnapshot: TrainingStartSnapshot(planID: planID, planVersion: version, enteredOn: day,
                                                 content: content, recommendations: recommendation),
            notes: TrainingNotes(strengthAndSkill: nil, wod: "虚构补记", conditioning: nil),
            localSave: status, phoneSync: .notRequested, rounds: rounds)
    }

    @MainActor static func repository(_ store: any PersistenceDocumentStore) throws -> LocalTrainingRepository {
        try LocalTrainingRepository(store: store, initialData: initial)
    }
    @MainActor static func fake() -> FaultInjectingDocumentStore {
        FaultInjectingDocumentStore(disk: .init())
    }
}

@MainActor
func captureSaveError(_ work: () throws -> Void) throws -> TrainingSaveError {
    do { try work() }
    catch let error as TrainingSaveError { return error }
    Issue.record("预期 TrainingSaveError，实际操作成功")
    throw PersistenceError.invalidSaveState
}
