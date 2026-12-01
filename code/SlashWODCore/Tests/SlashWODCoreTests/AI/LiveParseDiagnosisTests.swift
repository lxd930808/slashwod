import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

/// 真实百炼调用的虚构输入快照；回放不访问网络、不读取密钥。
@Suite("T25 图片解析失败诊断回放")
struct LiveParseDiagnosisTests {
    private struct Snapshot: Decodable {
        let sources: [WorkoutSource]
    }

    @Test func capturedLiveResponseBecomesEditableDraft() throws {
        let data = try Data(contentsOf: TestRepository.codeURL("Fixtures/Evaluations/ai-parse-025/synthetic-response.json"))
        let sources = try JSONDecoder().decode(Snapshot.self, from: data).sources
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let output = try aiJSON(try #require(object["output"] as? [String: Any]))
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let review = try WorkoutParseValidator.validate(output, request: request)
        #expect(review.content.strengthAndSkill.text == "Back Squat 5 x 5")
        #expect(review.content.wod.text == "AMRAP 12 min\n10 Burpees\n15 KB Swings 16kg")
    }

    @Test func multiLineKeepPreservesAllSelectedLines() throws {
        let sources = ["AMRAP 12 min", "10 Burpees", "15 KB Swings 16kg"].enumerated().map {
            WorkoutSource(id: "s\($0.offset)", occurrence: "line\($0.offset)", text: $0.element, unitStatus: .unspecified)
        }
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let merged = try aiJSON(["version": 1, "groups": [["part": "wod", "sourceIDs": sources.map(\.id), "decision": "keep"]]])
        let mergedReview = try WorkoutParseValidator.validate(merged, request: request)
        #expect(mergedReview.content.wod.text == sources.map(\.text).joined(separator: "\n"))
        let separate = try aiJSON(["version": 1, "groups": sources.map { ["part": "wod", "sourceIDs": [$0.id], "decision": "keep"] as [String: Any] }])
        let review = try WorkoutParseValidator.validate(separate, request: request)
        #expect(review.content.wod.text == sources.map(\.text).joined(separator: "\n"))
    }
    @Test func bilingualSelectionOmitsEnglishAndScreenChromeWithoutLosingUniqueDetail() throws {
        let sources = ["09:41 5G", "Front Squat 4 x 4 at 50 kg", "前蹲 4组×4次 50 kg", "Rest 90 seconds"].enumerated().map {
            WorkoutSource(id: "s\($0.offset)", occurrence: "line\($0.offset)", text: $0.element, unitStatus: .unspecified)
        }
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let output = try aiJSON(["version": 1, "groups": [["part": "strengthAndSkill", "sourceIDs": ["s2", "s3"], "decision": "keep"]]])
        let review = try WorkoutParseValidator.validate(output, request: request)
        #expect(review.content.strengthAndSkill.text == "前蹲 4组×4次 50 kg\nRest 90 seconds")
        #expect(review.content.strengthAndSkill.unitStatus == .unspecified)
    }

    @Test func selectedOCRConflictCannotSilentlyOmitAlternative() throws {
        let sources = ["前蹲 50 kg", "前蹲 55 kg"].enumerated().map {
            WorkoutSource(id: "s\($0.offset)", occurrence: "same-line", text: $0.element, unitStatus: .unspecified)
        }
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let output = try aiJSON(["version": 1, "groups": [["part": "strengthAndSkill", "sourceIDs": ["s0"], "decision": "keep"]]])
        #expect(throws: AIOutputError.invalid("split occurrence", code: .parseSchema)) {
            try WorkoutParseValidator.validate(output, request: request)
        }
    }

    @Test(arguments: ["bilingual-live", "conflicting-values-live", "missing-unit-live"])
    func revisedPromptLiveResponsesPassThroughProductionValidator(_ name: String) throws {
        let data = try Data(contentsOf: TestRepository.codeURL("Fixtures/Evaluations/ai-parse-025/\(name).json"))
        let sources = try JSONDecoder().decode(Snapshot.self, from: data).sources
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let output = try aiJSON(try #require(object["output"] as? [String: Any]))
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let review = try WorkoutParseValidator.validate(output, request: request)
        if name == "bilingual-live" {
            #expect(review.content.strengthAndSkill.text == "Part A\n前蹲\n4组，每组4次，50 kg\nRest 90 seconds")
            #expect(review.content.wod.text == "Part B\n10分钟尽可能多轮\n8次波比跳\n12次徒手深蹲")
            #expect(review.candidates.isEmpty)
        } else if name == "conflicting-values-live" {
            #expect(review.content.strengthAndSkill.text.isEmpty)
            #expect(review.candidates.first?.sources == sources)
        } else {
            #expect(review.content.strengthAndSkill.text == "前蹲 5×5，60")
            #expect(review.content.strengthAndSkill.unitStatus == .unspecified)
        }
    }

    @Test func extraModelMetadataAndTextNeverReachDraft() throws {
        let request = try WorkoutParseRequest(sources: [WorkoutSource(id: "s", occurrence: "line", text: "前蹲 40", unitStatus: .unspecified)], aiEnabled: true, consent: aiConsent)
        let data = try aiJSON(["version": 1, "$schema": "ignored", "medical": "ignored", "groups": [["part": "strengthAndSkill", "sourceIDs": ["s"], "decision": "keep", "text": "新增后蹲 100 kg", "unitStatus": "explicitInText"]]])
        let review = try WorkoutParseValidator.validate(data, request: request)
        #expect(review.content.strengthAndSkill.text == "前蹲 40")
        #expect(review.content.strengthAndSkill.unitStatus == .unspecified)
    }

}
