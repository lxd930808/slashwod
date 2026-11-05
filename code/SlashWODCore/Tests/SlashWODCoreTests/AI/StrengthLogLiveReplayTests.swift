import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

/// 057 真实百炼（qwen3.8-max）虚构样例回放：原始响应经生产校验与本机转换，不重新调用模型。
@Suite("057 真实响应回放") struct StrengthLogLiveReplayTests {
    private let samples: [(notes: String, course: String, unit: WeightUnit)] = [
        ("后蹲用了 70kg，最后一组只做了 3 个；硬拉降到 90", "后蹲 5x5 @80kg；硬拉 3x5 @100kg", .kg),
        ("前蹲实际用了 65lb，做了4组，每组4次", "前蹲 5x5 @70kg\n硬拉 3x5 @90", .kg),
        ("后蹲按75%做了3组，每组5次", "后蹲 5x5 @80%", .lb),
        ("前蹲最后一组只做了3次，其他照课表", "前蹲 5x5 @60kg\n硬拉 3x5 @90kg", .kg),
    ]
    private let consent = AIConsent(courseParsing: false, abilityRecommendations: false, bodyInformation: false,
                                    providerModelTraining: false, abilityParsing: true)

    private func drafts(_ index: Int, profile: AbilityProfile) throws -> [String] {
        let sample = samples[index - 1]
        let section = TrainingSection(text: sample.course, unitStatus: TrainingSection.textUnitStatus(sample.course),
                                      defaultWeightUnit: sample.unit)
        let request = try StrengthLogParseRequest(.init(notes: sample.notes, section: section), aiEnabled: true, consent: consent)
        let data = try Data(contentsOf: TestRepository.codeURL("Fixtures/Evaluations/strength-log-057/sample-\(index)-output.json"))
        let catalog = try MovementCatalog()
        return try StrengthLogParseValidator.validate(data, request: request).map { row in
            let draft = try row.draft(section: section, profile: profile)
            let name = draft.movement.flatMap { catalog.movement(id: $0)?.chineseName } ?? "?"
            return "\(name) \(draft.amount)\(draft.unit?.rawValue ?? "") \(draft.repetitions)×\(draft.sets) \(draft.source?.rawValue ?? "")"
        }
    }

    @Test func realResponsesPassValidationAndMatchExpectations() throws {
        let empty = try AbilityProfile(records: [], selections: [], deletedRecordIDs: [])
        #expect(try drafts(1, profile: empty) == ["后蹲 70kg 5×4 notes", "后蹲 70kg 3×1 notes", "硬拉 90kg 5×3 notes"])
        // 补记 lb 只作用于本行；课表无单位硬拉仍按确认时默认 kg。
        #expect(try drafts(2, profile: empty) == ["前蹲 65lb 4×4 notes", "硬拉 90kg 5×3 course"])
        #expect(try drafts(4, profile: empty) == ["前蹲 60kg 5×4 notes", "前蹲 60kg 3×1 notes", "硬拉 90kg 5×3 course"])
    }

    @Test func percentStaysLocalAndUsesProfileReference() throws {
        let empty = try AbilityProfile(records: [], selections: [], deletedRecordIDs: [])
        #expect(try drafts(3, profile: empty) == ["后蹲  5×3 notes"])
        let catalog = try MovementCatalog()
        let squat = try #require(catalog.movements.first { $0.chineseName == "后蹲" })
        let record = try AbilityRecord(id: AbilityRecordID(UUID()), movement: squat.definition,
            performance: .strength(.oneRepMax(weight: Weight(value: 200, unit: .lb))), performedOn: nil, enteredOn: Fixture.day)
        let profile = try AbilityProfile(records: [record], selections: [AbilitySelection(key: record.key, current: .selected(record.id))],
                                         deletedRecordIDs: [])
        #expect(try drafts(3, profile: profile) == ["后蹲 150lb 5×3 notes"])
    }
}
