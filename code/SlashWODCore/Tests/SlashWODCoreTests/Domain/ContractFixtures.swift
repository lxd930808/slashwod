import Foundation
import SlashWODCore
import Testing

func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
    let copy = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    #expect(copy == value)
    return copy
}

func editingJSON<T: Encodable>(_ value: T, _ edit: (inout [String: Any]) -> Void) throws -> Data {
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    edit(&json)
    return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
}

// 全部样例均为虚构，不使用真实传感器或个人数据。
enum Fixture {
    static let date = Date(timeIntervalSince1970: 1_790_787_600)
    static let day = try! CalendarDay(year: 2026, month: 9, day: 30)
    static let planID = PlanID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
    static let version = PlanVersionID(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
    static let session = SessionID(UUID(uuidString: "00000000-0000-0000-0000-000000000003")!)
    static let abilityID = AbilityRecordID(UUID(uuidString: "00000000-0000-0000-0000-000000000004")!)
    static let messageID = MessageID(UUID(uuidString: "00000000-0000-0000-0000-000000000005")!)
    static let healthID = HealthWorkoutID(UUID(uuidString: "00000000-0000-0000-0000-000000000006")!)
    static let emptySection = TrainingSection(text: "", unitStatus: .notApplicable)
    static let content = TrainingContent(
        strengthAndSkill: TrainingSection(text: "前蹲 5 × 5，60", unitStatus: .unspecified),
        wod: TrainingSection(text: "划船 500 m", unitStatus: .explicitInText), conditioning: emptySection)
    static let weight = try! Weight(value: 155, unit: .lb)
    static let profile = PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil)
    static let consent = AIConsent(courseParsing: true, abilityRecommendations: false,
                                   bodyInformation: true, providerModelTraining: false)
    static let ability = try! AbilityRecord(
        id: abilityID, movement: MovementDefinition(id: MovementID(rawValue: "fixture-front-squat"), capability: .strength),
        performance: .strength(.repetitions(weight: weight, count: try RepetitionCount(5))), performedOn: nil, enteredOn: day)
    static let basis = try! RecommendationBasis(usedMaterials: [
        .course(version: version, part: .strengthAndSkill, section: content.strengthAndSkill), .ability(ability)])
    static let recommendations = RecommendationSet(
        items: [PersonalRecommendation(part: .strengthAndSkill, text: "先核对原课表单位；按已确认能力量力调整", basis: basis)],
        insufficient: [InsufficientRecommendation(part: .wod, subject: "划船", reason: nil)],
        freshness: .outdated, generation: .failed(.explained("测试用网络失败")))
    static let plan = try! ConfirmedPlan(id: planID, version: version, enteredOn: day, content: content,
                                    watchSync: .awaitingAcknowledgement(messageID), recommendations: recommendations)
    static let snapshot = TrainingStartSnapshot(planID: planID, planVersion: version, enteredOn: day,
                                                content: content, recommendations: recommendations)
    static let draft = TrainingDraft(id: planID, version: version, enteredOn: day, content: content,
                                     images: try! SelectedImages(references: [ImageID(UUID())]))
    static let abilities = try! AbilityProfile(records: [ability],
        selections: [AbilitySelection(key: ability.key, current: .selected(abilityID))], deletedRecordIDs: [])
    static let notes = TrainingNotes(strengthAndSkill: "实际做 4 组", wod: nil, conditioning: nil)
    static func interval(_ start: Double, _ end: Double) throws -> RecordedInterval {
        try RecordedInterval(start: date.addingTimeInterval(start), end: date.addingTimeInterval(end))
    }
    static func training(conclusion: TrainingConclusion? = nil, localSave: LocalSaveStatus = .saved) throws -> TrainingRecord {
        try TrainingRecord(id: session, startedAt: date,
            conclusion: conclusion ?? .ended(at: date.addingTimeInterval(1200), health: .retryPending(.unknown)),
            segments: [TimedSegment(part: .strengthAndSkill, interval: interval(0, 600)),
                       TimedSegment(part: .conditioning, interval: interval(600, 1200))],
            pauses: [ActivePause(interval: interval(100, 200))],
            heartRate: HeartRateSeries(samples: [try HeartRateSample(timestamp: date, beatsPerMinute: 120)],
                                      gaps: [HeartRateGap(interval: interval(500, 550))]),
            activeEnergy: try EstimatedActiveEnergy(kilocalories: nil, completeness: .cannotSeparateActivePauses),
            startSnapshot: snapshot, notes: notes, localSave: localSave, phoneSync: .awaitingAcknowledgement(messageID))
    }
    static func backup() throws -> BackupFile {
        try BackupFile(contents: BackupContents(trainings: [training()], deletedTrainings: [], abilities: abilities,
            personalProfile: profile, pendingPlan: plan, retiredPlans: []))
    }
}
