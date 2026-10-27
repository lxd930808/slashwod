import Foundation
import Testing
@testable import SlashWODCore

@Suite("053 真实虚构响应离线回放")
struct JevReplayTests {
    private struct Fixture: Decodable {
        let id: String
        let sources: [WorkoutSource]
    }
    private struct Recorded: Decodable {
        let answers: [String: JevAnswer]?
        let output: JevParseAssembler.Output?
        let qwenWithinDeadline: Bool?
        let validatorAccepted: Bool
        let effectiveOutput: Effective
        struct Effective: Decodable { let movements: [JevParseAssembler.Movement] }
    }
    private var directory: URL { aiCodeURL.appendingPathComponent("Fixtures/Evaluations/jev-053") }
    private var segmenter: JevSegmenter { get throws {
        try JevSegmenter(rules: .init(prompts: .init(directory: aiCodeURL.appendingPathComponent("Prompts"))))
    } }
    @Test func swiftMatchesEvaluationAssemblerAndValidatorForBothProviders() throws {
        let decoder = JSONDecoder()
        let cases = try decoder.decode([Fixture].self, from: Data(contentsOf: directory.appendingPathComponent("cases.json")))
        let records = try decoder.decode([String: [String: Recorded]].self, from: Data(contentsOf: directory.appendingPathComponent("round3/results.json")))
        let template = try JevQuestionTemplate(prompts: .init(directory: aiCodeURL.appendingPathComponent("Prompts")))
        for fixture in cases {
            let request = try WorkoutParseRequest(sources: fixture.sources, aiEnabled: true, consent: aiConsent)
            for provider in ["jev", "qwen"] {
                let record = try #require(records[fixture.id]?[provider])
                let data: Data
                if provider == "jev" {
                    let answers = try #require(record.answers)
                    let questions = try template.questions(for: request, indices: request.sources.indices, segments: try segmenter.segments(request.sources.map(\.text)))
                    for (key, question) in questions { try #require(answers[key]).validate(for: question) }
                    let grouping = try JevParseAssembler.assemble(request: request, answers: answers, segmenter: try segmenter)
                    data = try JevParseAssembler.merge(groups: grouping,
                        movements: record.qwenWithinDeadline == true
                        ? records[fixture.id]?["qwen"].flatMap { try? JSONEncoder().encode($0.output) } : nil, request: request)
                    let expected = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record.output)) as? NSDictionary
                    let actual = try JSONSerialization.jsonObject(with: data) as? NSDictionary
                    #expect(actual == expected, "Swift/Python assembly: \(fixture.id)")
                } else { data = try JSONEncoder().encode(record.output) }
                if record.validatorAccepted {
                    let review = try WorkoutParseValidator.validate(data, request: request)
                    let expected = Dictionary(record.effectiveOutput.movements.map { row in
                        (fixture.sources.first { $0.id == row.sourceID }!.text, Set(row.movementIDs))
                    }, uniquingKeysWith: { old, _ in old })
                    // 不同位置的同文动作允许重复，比较集合和总数，不按文字静默去重。
                    #expect(review.subjects.count + review.movementSuggestions.count == record.effectiveOutput.movements.count)
                    for subject in review.subjects { #expect(expected[subject.original] == [subject.movement.rawValue]) }
                    for suggestion in review.movementSuggestions {
                        #expect(expected[suggestion.original] == Set(suggestion.movementIDs.map(\.rawValue)))
                    }
                } else {
                    #expect(throws: (any Error).self) { try WorkoutParseValidator.validate(data, request: request) }
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SLASHWOD_JEV_REAL_REPLAY"] == "1"))
    func realBackupReplayUsesOnlyIgnoredLocalArtifacts() throws {
        let folder = aiCodeURL.deletingLastPathComponent().appendingPathComponent("手机导出数据/eval-053/round3")
        let decoder = JSONDecoder()
        let fixtures = try decoder.decode([Fixture].self, from: Data(contentsOf: folder.appendingPathComponent("plans.json")))
        let records = try decoder.decode([String: [String: Recorded]].self,
            from: Data(contentsOf: folder.appendingPathComponent("records.json")))
        let template = try JevQuestionTemplate(prompts: .init(directory: aiCodeURL.appendingPathComponent("Prompts")))
        for fixture in fixtures {
            let request = try WorkoutParseRequest(sources: fixture.sources, aiEnabled: true, consent: aiConsent)
            let record = try #require(records[fixture.id]?["jev"])
            let answers = try #require(record.answers)
            let questions = try template.questions(for: request, indices: request.sources.indices,
                segments: try segmenter.segments(request.sources.map(\.text)))
            for (key, question) in questions { try #require(answers[key]).validate(for: question) }
            let grouping = try JevParseAssembler.assemble(request: request, answers: answers, segmenter: try segmenter)
            let data = try JevParseAssembler.merge(groups: grouping,
                movements: record.qwenWithinDeadline == true
                        ? records[fixture.id]?["qwen"].flatMap { try? JSONEncoder().encode($0.output) } : nil, request: request)
            let expected = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record.output)) as? NSDictionary
            let actual = try JSONSerialization.jsonObject(with: data) as? NSDictionary
            // 断言只显示布尔值/数字，不把真实课表或响应扩展进测试日志。
            let assemblyMatches = actual == expected
            #expect(assemblyMatches)
            let review = try? WorkoutParseValidator.validate(data, request: request)
            #expect((review != nil) == record.validatorAccepted)
            if let review {
                let countMatches = review.subjects.count + review.movementSuggestions.count == record.effectiveOutput.movements.count
                #expect(countMatches)
            }
        }
    }

    @Test func occurrenceConflictsCannotBeLostToOneOmittedOrBilingualAnswer() throws {
        let sources = [WorkoutSource(id: "a", occurrence: "same", text: "前蹲50kg", unitStatus: .explicitInText),
                       WorkoutSource(id: "b", occurrence: "same", text: "前蹲55kg", unitStatus: .explicitInText)]
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        var answers: [String: JevAnswer] = [:]
        for i in 0..<2 {
            answers["segment_0"] = .init(type: "choice", choice: "strengthAndSkill")
            answers["omit_\(i)"] = .init(type: "choice", choice: i == 0 ? "omit" : "keep")
            answers["bilingual_dup_\(i)"] = .init(type: "noul", noul: 1)
        }
        let data = try JevParseAssembler.assemble(request: request, answers: answers, segmenter: try segmenter)
        let result = try WorkoutParseValidator.validate(data, request: request)
        #expect(result.candidates.count == 1 && result.candidates[0].sources == sources)
        #expect(result.content.strengthAndSkill.text.isEmpty && result.subjects.isEmpty)
    }

    @Test func sameOccurrenceWithDifferentUnitsIsStillConflict() throws {
        let sources = [WorkoutSource(id: "a", occurrence: "same", text: "前蹲50", unitStatus: .unspecified),
                       WorkoutSource(id: "b", occurrence: "same", text: "前蹲50", unitStatus: .explicitInText)]
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let answers = ["segment_0": JevAnswer(type: "choice", choice: "strengthAndSkill"),
                       "omit_0": JevAnswer(type: "choice", choice: "keep"),
                       "omit_1": JevAnswer(type: "choice", choice: "keep")]
        let result = try WorkoutParseValidator.validate(JevParseAssembler.assemble(request: request, answers: answers, segmenter: try segmenter), request: request)
        #expect(result.candidates.count == 1 && result.content.strengthAndSkill.text.isEmpty)
    }

    @Test func omittedOrBilingualRowsDoNotAssociateAndAllOmittedFailsValidator() throws {
        let request = try WorkoutParseRequest(sources: [.init(id: "a", occurrence: "a", text: "Warm up", unitStatus: .notApplicable),
            .init(id: "b", occurrence: "b", text: "Front squat", unitStatus: .notApplicable)], aiEnabled: true, consent: aiConsent)
        let answers = ["segment_0": JevAnswer(type: "choice", choice: "strengthAndSkill"),
                       "omit_0": JevAnswer(type: "choice", choice: "omit"),
                       "omit_1": JevAnswer(type: "choice", choice: "keep"),
                       "bilingual_dup_1": JevAnswer(type: "noul", noul: 1)]
        let data = try JevParseAssembler.assemble(request: request, answers: answers, segmenter: try segmenter)
        let output = try JSONDecoder().decode(JevParseAssembler.Output.self, from: data)
        #expect(output.groups.isEmpty && output.movements.isEmpty)
        #expect(throws: (any Error).self) { try WorkoutParseValidator.validate(data, request: request) }
    }
}

@MainActor private final class JevRoutingSpy: AIBackend {
    let service: AIServiceIdentity
    let trainingUse = AIProviderTrainingUse.notUsed
    var calls: [String] = []
    init(service: AIServiceIdentity) { self.service = service }
    func parse(_ request: WorkoutParseRequest) async throws -> Data {
        calls.append("parse")
        return try JSONEncoder().encode(JevParseAssembler.Output(groups: [.init(part: .wod, sourceIDs: request.sources.map(\.id), decision: "keep")]))
    }
    func recommend(_ request: AdviceRequest) async throws -> Data { calls.append("advice"); return Data() }
    func parseAbilities(_ request: AbilityParseRequest) async throws -> Data { calls.append("abilities"); return Data() }
    func parseStrengthLog(_ request: StrengthLogParseRequest) async throws -> Data { calls.append("strengthLog"); return Data() }
}
@Suite("053 用途路由") @MainActor
struct JevRoutingTests {
    @Test func recommendationsAndAbilitiesRemainBailianAndMissingJevNeverFallsBack() async throws {
        let jev = JevRoutingSpy(service: .jev), bailian = JevRoutingSpy(service: .bailian)
        let router = JevParseRoutingBackend(parsing: jev, other: bailian)
        let parse = try WorkoutParseRequest(sources: [.init(id: "s", occurrence: "s", text: "前蹲", unitStatus: .notApplicable)], aiEnabled: true, consent: aiConsent)
        let (fixture, _, _) = try normalAdvice()
        let advice = try gatewayInput(fixture).authorizedRequest(consent: aiConsent)
        let ability = try AbilityParseRequest(sources: [.init(id: "s", text: "前蹲50kg")], aiEnabled: true,
            consent: .init(courseParsing: true, abilityRecommendations: true, bodyInformation: true, providerModelTraining: false, abilityParsing: true))
        _ = try await router.parse(parse)
        _ = try await router.recommend(advice)
        _ = try await router.parseAbilities(ability)
        #expect(jev.calls == ["parse"] && bailian.calls == ["parse", "advice", "abilities"])
        let missing = JevParseRoutingBackend(parsing: nil, other: bailian)
        await #expect(throws: AIGatewayFailure.missingConfiguration) { try await missing.parse(parse) }
        _ = try await missing.recommend(advice)
        #expect(bailian.calls == ["parse", "advice", "abilities", "advice"])
        let strength = try StrengthLogParseRequest(.init(notes: "前蹲50kg", section: Fixture.content.strengthAndSkill), aiEnabled: true,
            consent: .init(courseParsing: false, abilityRecommendations: false, bodyInformation: false, providerModelTraining: false, abilityParsing: true))
        _ = try await router.parseStrengthLog(strength)
        #expect(jev.calls == ["parse"] && bailian.calls.last == "strengthLog")
        await #expect(throws: AIGatewayFailure.missingConfiguration) {
            try await JevParseRoutingBackend(parsing: jev, other: nil).parseStrengthLog(strength)
        }
    }
}
