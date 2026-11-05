import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

@Suite("个人建议文字协议")
struct AdviceParagraphTests {
    @Test func paragraphNeedsNoBasisIDsAndPreservesOriginal() throws {
        let (f, _, _) = try normalAdvice()
        let result = try AdviceValidator.validate(aiJSON(["version":2,"text":"优先关注动作质量。\n按课表休息。", "$schema":"ignored"]), request: f.adviceRequest())
        #expect(result.recommendations.introduction == "优先关注动作质量。 按课表休息。")
        #expect(result.recommendations.items.isEmpty)
        #expect(result.originalContent == f.expectedContent)
        let legacy = RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String:Any])
        json.removeValue(forKey: "introduction")
        #expect(try JSONDecoder().decode(RecommendationSet.self, from: aiJSON(json)).introduction == nil)
    }
    @Test func emptyOrOversizedTextIsRetryableFailure() throws {
        let (f, _, _) = try normalAdvice()
        for text in ["", " \n ", String(repeating:"字", count:4001)] {
            #expect(throws: (any Error).self) { try AdviceValidator.validate(aiJSON(["version":2,"text":text]), request: f.adviceRequest()) }
        }
    }
    @Test(arguments: ["with-ability", "course-only"])
    func liveFictionalParagraphPassesProductionValidator(_ name: String) throws {
        let data = try Data(contentsOf: TestRepository.codeURL("Fixtures/Evaluations/ai-advice-029/\(name).json"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let output = try aiJSON(try #require(object["output"] as? [String: Any]))
        let (f, _, _) = try normalAdvice()
        let result = try AdviceValidator.validate(output, request: f.adviceRequest())
        #expect(result.recommendations.introduction?.isEmpty == false)
        #expect(result.recommendations.items.isEmpty)
        #expect(result.originalContent == f.expectedContent)
    }

}
