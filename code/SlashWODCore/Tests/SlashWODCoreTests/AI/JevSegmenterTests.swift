import Foundation
import Testing
@testable import SlashWODCore

@Suite("053 v2 切段与词表维护")
struct JevSegmenterTests {
    private var prompts: PromptTemplate { .init(directory: aiCodeURL.appendingPathComponent("Prompts")) }
    private struct Reference: Decodable {
        let cases: [Case]
        struct Case: Decodable { let id: String; let lines: [String]; let referenceLines: [String]; let expected: [[Int]] }
    }
    @Test func matchesPythonReferenceOnFictionalInputs() throws {
        let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf:
            aiCodeURL.appendingPathComponent("Fixtures/Evaluations/jev-053/segment-cases.json")))
        let segmenter = try JevSegmenter(rules: .init(prompts: prompts))
        for fixture in reference.cases {
            #expect(fixture.lines.map(JevSegmenter.normalize) == fixture.referenceLines)
            #expect(segmenter.segments(fixture.lines) == fixture.expected, "参考 v2：\(fixture.id)")
        }
    }
    @Test func unheadedEnglishWODRemainsMergedAsKnownLimitation() throws {
        let segmenter = try JevSegmenter(rules: .init(prompts: prompts))
        // 记录现状：后三行并无 v2 认得的开头，英文 WOD 会并入测试力量段，留待新样本研究。
        #expect(segmenter.segments(["测试 1RM", "Back Squat", "Find a heavy single", "10 Burpees", "200 m Run"]) == [[0, 1, 2, 3, 4]])
    }
    @Test func editingOnlyVocabularyAddsNewBoundary() throws {
        let url = prompts.directory.appendingPathComponent("segment-rules.zh.json")
        let data = try Data(contentsOf: url)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let old = try JevSegmenter(rules: .init(prompts: prompts))
        let lines = ["前蹲3次", "体能补充：", "划船200米"]
        #expect(old.segments(lines) == [[0, 1, 2]])
        // 模拟产品经理只向 JSON 的段标题词表加词，不修改任何正则或切段代码。
        json["段标题"] = (try #require(json["段标题"] as? [String])) + ["体能补充"]
        let rules = try JSONDecoder().decode(JevSegmenter.Rules.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(JevSegmenter(rules: rules).segments(lines) == [[0], [1, 2]])
    }
    @Test func omittedTitleStillSeparatesTwoKeepsOfSamePart() throws {
        let texts = ["WOD", "10 Burpees", "WOD2:", "200 m Run"]
        let request = try WorkoutParseRequest(sources: texts.enumerated().map {
            .init(id: String($0.offset), occurrence: String($0.offset), text: $0.element, unitStatus: .notApplicable)
        }, aiEnabled: true, consent: aiConsent)
        let segmenter = try JevSegmenter(rules: .init(prompts: prompts))
        var answers: [String: JevAnswer] = [:]
        for i in 0..<2 { answers["segment_\(i)"] = .init(type: "choice", choice: "wod") }
        for i in texts.indices {
            // 即使模型将纯标题判为 keep，本地仍会省略，且标题代表的段边界不丢失。
            answers["omit_\(i)"] = .init(type: "choice", choice: "keep")
            answers["bilingual_dup_\(i)"] = .init(type: "noul", noul: 0)
            answers["movement_\(i)"] = .init(type: "choice", probabilities: ["none": 1])
        }
        let data = try JevParseAssembler.assemble(request: request, answers: answers, segmenter: segmenter)
        let output = try JSONDecoder().decode(JevParseAssembler.Output.self, from: data)
        #expect(output.groups.map(\.sourceIDs) == [["1"], ["3"]])
        #expect(output.groups.allSatisfy { $0.part == .wod && $0.decision == "keep" })
    }
}
