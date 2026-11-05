import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

@Suite("AI 动作关联的目录和原文边界")
struct MovementAssociationTests {
    @Test func onlyRetainedKnownUnambiguousMovementsBecomeSubjects() throws {
        let sources = ["前蹲 4×4 50kg", "Squat 10", "09:41", "未知动作"].enumerated().map {
            WorkoutSource(id: "s\($0.offset)", occurrence: "s\($0.offset)", text: $0.element, unitStatus: .unspecified)
        }
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let data = Data(#"{"version":1,"groups":[{"part":"wod","sourceIDs":["s0","s1","s3"],"decision":"keep"}],"movements":[{"sourceID":"s0","movementIDs":["795f6b61-c8a0-5e83-9720-96b3788cc52c"]},{"sourceID":"s1","movementIDs":["795f6b61-c8a0-5e83-9720-96b3788cc52c","f5f45527-497d-5561-a0d6-a9566f91728b"]},{"sourceID":"s2","movementIDs":["795f6b61-c8a0-5e83-9720-96b3788cc52c"]},{"sourceID":"s3","movementIDs":["invented"]}]}"#.utf8)
        let result = try WorkoutParseValidator.validate(data, request: request)
        #expect(result.subjects.count == 1)
        #expect(result.subjects.first?.original == sources[0].text)
        #expect(result.subjects.first?.movement.rawValue == "795f6b61-c8a0-5e83-9720-96b3788cc52c")
        #expect(result.movementSuggestions.count == 1)
        #expect(result.movementSuggestions.first?.original == sources[1].text)
        #expect(result.content.wod.text.contains("未知动作"))
        #expect(request.movements.contains { $0.id == "795f6b61-c8a0-5e83-9720-96b3788cc52c" })
    }
    @Test func conflictingOCRDoesNotGetAnAutomaticMovement() throws {
        let sources = ["前蹲 40", "前蹲 60"].enumerated().map {
            WorkoutSource(id: "s\($0.offset)", occurrence: "same", text: $0.element, unitStatus: .unspecified)
        }
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let data = Data(#"{"version":1,"groups":[{"part":"wod","sourceIDs":["s0","s1"],"decision":"candidates"}],"movements":[{"sourceID":"s0","movementIDs":["795f6b61-c8a0-5e83-9720-96b3788cc52c"]}]}"#.utf8)
        let result = try WorkoutParseValidator.validate(data, request: request)
        #expect(result.subjects.isEmpty)
        #expect(result.candidates.count == 1)
    }
    @Test func actualModelBilingualResponseReplaysThroughProductionValidator() throws {
        let url = TestRepository.codeURL("Fixtures/Evaluations/ai-movements-027/bilingual.json")
        let raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let sources = try JSONDecoder().decode([WorkoutSource].self, from: JSONSerialization.data(withJSONObject: raw["sources"]!))
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let result = try WorkoutParseValidator.validate(JSONSerialization.data(withJSONObject: raw["output"]!), request: request)
        #expect(result.subjects.count == 2)
        #expect(result.movementSuggestions.count == 1)
        #expect(result.subjects.contains { $0.original == "挺举 1RM" })
        #expect(!result.content.strengthAndSkill.text.contains("Clean & Jerk"))
    }

}
