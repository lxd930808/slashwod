import Foundation
import Testing
@testable import SlashWODCore

// 全部样例为虚构。相对源码定位仓库，只读，不依赖执行命令的 cwd。
let aiCodeURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let aiConsent = AIConsent(courseParsing: true, abilityRecommendations: true, bodyInformation: true, providerModelTraining: false)

struct AIFixture: Decodable {
    let fictional: Bool
    let scenario: String
    let version: PlanVersionID
    let sources: [WorkoutSource]
    let expectedContent: TrainingContent
    let expectedCandidates: [[String]]
    let advice: AdviceFixture?
    struct AdviceFixture: Decodable {
        let subjects: [AdviceSubject]
        let abilities: [AbilityRecord]
        let profile: PersonalProfile
        let expectedSuggested: Int
        let expectedInsufficient: Int
    }
    static func load(_ name: String) throws -> (AIFixture, [String: Any]) {
        let data = try Data(contentsOf: aiCodeURL.appendingPathComponent("Fixtures/T10/\(name).json"))
        return (try JSONDecoder().decode(AIFixture.self, from: data), try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]))
    }
    func parseRequest() throws -> WorkoutParseRequest { try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent) }
    func adviceRequest(consent: AIConsent = aiConsent) throws -> AdviceRequest {
        let a = try #require(advice)
        return try AdviceRequest(version: version, content: expectedContent, subjects: a.subjects,
            currentAbilities: a.abilities, profile: a.profile, aiEnabled: true, consent: consent)
    }
}
func aiJSON(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }
func normalAdvice() throws -> (AIFixture, [String: Any], [String: Any]) {
    let (fixture, raw) = try AIFixture.load("normal")
    let advice = try #require(raw["advice"] as? [String: Any])
    let output = try #require(advice["output"] as? [String: Any])
    let item = try #require((output["items"] as? [[String: Any]])?.first)
    return (fixture, output, item)
}

@Suite("AI 离线样例：验证校验与覆盖，不验证模型质量")
struct AIFixtureTests {
    @Test(arguments: ["normal", "missing-unit", "insufficient", "duplicate-images", "conflicting-values"])
    func fictionalCoverage(_ name: String) throws {
        let (f, raw) = try AIFixture.load(name)
        #expect(f.fictional)
        let parsed = try WorkoutParseValidator.validate(aiJSON(try #require(raw["parseOutput"])), request: f.parseRequest())
        #expect(parsed.content == f.expectedContent)
        #expect(parsed.candidates.map { $0.sources.map(\.text) } == f.expectedCandidates)
        if let a = f.advice {
            let rawAdvice = try #require(raw["advice"] as? [String: Any])
            let validated = try AdviceValidator.validate(aiJSON(try #require(rawAdvice["output"])), request: f.adviceRequest())
            #expect(validated.originalContent == f.expectedContent)
            #expect(validated.recommendations.items.count == a.expectedSuggested)
            #expect(validated.recommendations.insufficient.count == a.expectedInsufficient)
            if a.expectedSuggested == 0 { #expect(validated.recommendations.generation == .insufficientInformation) }
            else { #expect(validated.recommendations.generation == .completed) }
        }
    }

    @Test func basisSummaryUsesExactSnapshots() throws {
        let (f, output, _) = try normalAdvice()
        let result = try AdviceValidator.validate(aiJSON(output), request: f.adviceRequest())
        let basis = try #require(result.recommendations.items.first?.basis)
        let summary = AdviceBasisSummary.text(basis, catalog: try MovementCatalog())
        #expect(summary.contains("前蹲"))
        #expect(summary.contains("80 kg × 5 次（完成记录）"))
        #expect(!summary.contains("单次最大"))
        #expect(summary.contains("1995-4") && summary.contains("女") && summary.contains("168 cm") && summary.contains("64 kg"))
    }
}
