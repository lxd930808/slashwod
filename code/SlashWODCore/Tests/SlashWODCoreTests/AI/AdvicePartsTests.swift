import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

@Suite("AI v3 按部分建议")
struct AIAdvicePartsTests {
    @Test(arguments: ["with-ability", "unknown-unit"])
    func liveFictionalOutputPassesProductionValidation(_ name: String) throws {
        struct Saved: Decodable {
            struct Request: Decodable {
                let version: PlanVersionID
                let content: TrainingContent
                let subjects: [AdviceSubject]
                let abilities: [AbilityRecord]
            }
            let request: Request
        }
        let data = try Data(contentsOf: TestRepository.codeURL("Fixtures/Evaluations/advice-043/\(name).json"))
        let saved = try JSONDecoder().decode(Saved.self, from: data).request
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let output = try JSONSerialization.data(withJSONObject: #require(object["output"]))
        let consent = AIConsent(courseParsing: true, abilityRecommendations: true, bodyInformation: false, providerModelTraining: false)
        let request = try AdviceRequest(version: saved.version, content: saved.content, subjects: saved.subjects,
            currentAbilities: saved.abilities, profile: Fixture.profile, aiEnabled: true, consent: consent)
        let result = try AdviceValidator.validate(output, request: request)
        #expect(result.originalContent == saved.content)
        for part in TrainingPart.allCases { #expect(result.recommendations.partTexts?[part] != nil) }
        #expect(result.recommendations.introduction == nil)
    }

    @Test func roundTripAndLegacyCompatibility() throws {
        let (fixture, v1, _) = try normalAdvice()
        let request = try fixture.adviceRequest()
        let v3 = try AdviceValidator.validate(aiJSON(["version": 3, "parts": ["strengthAndSkill": "关注动作质量。\n适当休息。"]]), request: request).recommendations
        #expect(v3.partTexts?[.strengthAndSkill] == "关注动作质量。 适当休息。")
        #expect(v3.partTexts?[.wod] == nil && v3.introduction == nil && v3.hasAdvice)
        let legacy = try AdviceValidator.validate(aiJSON(v1), request: request).recommendations
        let paragraph = try AdviceValidator.validate(aiJSON(["version": 2, "text": "旧版整体建议"]), request: request).recommendations
        for advice in [v3, legacy, paragraph] {
            let plan = try ConfirmedPlan(id: Fixture.planID, version: Fixture.version, enteredOn: Fixture.day,
                content: Fixture.content, watchSync: .notRequested, recommendations: advice)
            let message = try DeviceMessage(id: MessageID(UUID()), sessionID: Fixture.session,
                planVersion: plan.version, payload: .plan(plan))
            #expect(try roundTrip(message) == message)
            var recordJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Fixture.training(localSave: .saved))) as? [String: Any])
            var snapshotJSON = try #require(recordJSON["startSnapshot"] as? [String: Any])
            snapshotJSON["recommendations"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(advice))
            recordJSON["startSnapshot"] = snapshotJSON
            let recordData = try JSONSerialization.data(withJSONObject: recordJSON)
            let record = try JSONDecoder().decode(TrainingRecord.self, from: recordData)
            let recordMessage = try DeviceMessage(id: MessageID(UUID()), sessionID: record.id,
                planVersion: record.startSnapshot.planVersion, payload: .record(record))
            #expect(try roundTrip(recordMessage) == recordMessage)
            let backup = try BackupFile(contents: BackupContents(trainings: [record], deletedTrainings: [],
                abilities: Fixture.abilities, personalProfile: Fixture.profile, pendingPlan: plan, retiredPlans: []))
            let restored = try roundTrip(backup)
            #expect(restored.contents.pendingPlan?.recommendations == advice)
            #expect(restored.contents.trainings.first?.startSnapshot.recommendations == advice)
            let snapshot = TrainingStartSnapshot(planID: plan.id, planVersion: plan.version, enteredOn: plan.enteredOn,
                content: plan.content, recommendations: advice)
            #expect(try roundTrip(snapshot).recommendations == advice)
        }
        #expect(legacy.partTexts == nil && !legacy.items.isEmpty)
        #expect(paragraph.partTexts == nil && paragraph.introduction == "旧版整体建议")
    }

    @Test(arguments: ["unknown", "absent", "empty", "oversized", "noParts", "null", "extra", "missing", "version"])
    func rejectsInvalidParts(_ scenario: String) throws {
        let (fixture, _, _) = try normalAdvice()
        var output: [String: Any] = ["version": 3, "parts": ["strengthAndSkill": "关注技术质量"]]
        switch scenario {
        case "unknown": output["parts"] = ["warmup": "建议"]
        case "absent": output["parts"] = ["conditioning": "建议"]
        case "empty": output["parts"] = ["strengthAndSkill": " \n "]
        case "oversized": output["parts"] = ["strengthAndSkill": String(repeating: "字", count: 4001)]
        case "noParts": output["parts"] = [String: String]()
        case "null": output["parts"] = ["strengthAndSkill": NSNull()]
        case "extra": output["text"] = "不允许混合协议"
        case "missing": output.removeValue(forKey: "parts")
        default: output["version"] = 4
        }
        let expected: AIDiagnosticCode = switch scenario {
        case "unknown", "absent": .advPart
        case "empty", "oversized", "noParts": .advEmpty
        case "null": .jsonDecode
        default: .jsonKeys
        }
        let error = #expect(throws: AIOutputError.self) {
            try AdviceValidator.validate(aiJSON(output), request: fixture.adviceRequest())
        }
        #expect(error?.code == expected)
    }

    @Test func invalidWeightDropsOnlyItsPart() throws {
        let content = TrainingContent(strengthAndSkill: .init(text: "前蹲 60", unitStatus: .unspecified),
            wod: .init(text: "划船 500 m", unitStatus: .explicitInText), conditioning: .init(text: "平板支撑", unitStatus: .notApplicable))
        let request = try AdviceRequest(version: Fixture.version, content: content, subjects: [], currentAbilities: [],
            profile: Fixture.profile, aiEnabled: true, consent: aiConsent)
        let output: [String: Any] = ["version": 3, "parts": ["strengthAndSkill": "使用60 kg", "wod": "保持匀速", "conditioning": "关注躯干姿势"]]
        let result = try AdviceValidator.validate(aiJSON(output), request: request)
        #expect(result.recommendations.partTexts?[.strengthAndSkill] == nil)
        #expect(result.recommendations.partTexts?[.wod] == "保持匀速")
        #expect(result.recommendations.partTexts?[.conditioning] == "关注躯干姿势")
        #expect(result.recommendations.generation == .completed)
        #expect(result.originalContent == content)
    }

    @Test func allPartsDiscardedFails() throws {
        let content = TrainingContent(strengthAndSkill: .init(text: "前蹲 60", unitStatus: .unspecified),
            wod: .init(text: "硬拉 40", unitStatus: .unspecified), conditioning: .init(text: "", unitStatus: .notApplicable))
        let request = try AdviceRequest(version: Fixture.version, content: content, subjects: [], currentAbilities: [],
            profile: Fixture.profile, aiEnabled: true, consent: aiConsent)
        let output: [String: Any] = ["version": 3, "parts": ["strengthAndSkill": "使用60 kg", "wod": "使用四十公斤"]]
        #expect(throws: AIOutputError.invalid("empty advice parts", code: .advEmpty)) { try AdviceValidator.validate(aiJSON(output), request: request) }
    }

    @Test func frozenDefaultsAllowNumericWeightAdviceAndReachPrompt() throws {
        for unit in [WeightUnit.kg, .lb] {
            let (fixture, raw) = try AIFixture.load("default-unit-" + unit.rawValue)
            let section = fixture.expectedContent.strengthAndSkill
            let request = try fixture.adviceRequest()
            let advice = try #require(raw["advice"] as? [String: Any])
            let output = try #require(advice["output"])
            let messages = try PromptTemplate(directory: TestRepository.codeURL("Prompts")).messages(for: request)
            #expect(messages.system.contains("defaultWeightUnit"))
            #expect(messages.user.contains("defaultWeightUnit"))
            #expect(try AdviceValidator.validate(aiJSON(output), request: request).recommendations.partTexts?[.strengthAndSkill] != nil)
            let encoded = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            #expect(encoded.contains("defaultWeightUnit"))
            #expect(encoded.contains(unit.rawValue))
            #expect(!section.needsUnitClarification)
        }
    }
    @Test func unknownUnitsAreCheckedPerPart() throws {
        let content = TrainingContent(strengthAndSkill: .init(text: "前蹲 5 × 5 @ 60", unitStatus: .unspecified),
            wod: .init(text: "硬拉 40 kg", unitStatus: .explicitInText), conditioning: .init(text: "平板支撑", unitStatus: .notApplicable))
        let request = try AdviceRequest(version: Fixture.version, content: content, subjects: [], currentAbilities: [],
            profile: Fixture.profile, aiEnabled: true, consent: aiConsent)
        let valid: [String: Any] = ["version": 3, "parts": ["strengthAndSkill": "单位未明确，暂不给具体重量。", "wod": "资料不足，先核对动作质量。", "conditioning": "适当休息，能力资料有限。"]]
        #expect(try AdviceValidator.validate(aiJSON(valid), request: request).recommendations.partTexts?[.conditioning] != nil)
        for weight in ["60 kg", "55公斤", "90 lb", "３０千克", "六十公斤", "五十五磅"] {
            let invalid: [String: Any] = ["version": 3, "parts": ["strengthAndSkill": "建议使用 " + weight]]
            #expect(throws: (any Error).self) { try AdviceValidator.validate(aiJSON(invalid), request: request) }
        }
    }
}
