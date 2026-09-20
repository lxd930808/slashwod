import Foundation
import Testing
@testable import SlashWODCore

@Suite("AI 每条输出约束的反例")
struct AIRejectionTests {
    @Test(arguments: ["basis-extra", "basis-missing", "basis-duplicate", "basis-wrong", "invent-ability",
        "unknown-subject", "medical", "health-risk", "body-composition", "BMI", "unknown-field",
        "invalid-action", "invalid-unit", "zero", "negative", "no-value", "no-unit", "reason-on-success"])
    func rejectAdviceMutation(_ mutation: String) throws {
        let (f, base, original) = try normalAdvice()
        var output = base; var item = original
        var basis = try #require(item["basisIDs"] as? [String])
        switch mutation {
        case "basis-extra": basis.append("sex")
        case "basis-missing": basis.removeLast()
        case "basis-duplicate": basis[1] = basis[0]
        case "basis-wrong": basis[1] = "bodyWeight"
        case "invent-ability": item["abilityID"] = "00000000-0000-0000-0000-000000000099"
        case "unknown-subject": item["subjectID"] = "invented-ability"
        case "medical": item["text"] = "你患有糖尿病"
        case "health-risk": item["reason"] = "你有心血管疾病风险"
        case "body-composition": item["action"] = "体脂偏高，应减脂"
        case "BMI": item["BMI"] = 22.7
        case "unknown-field": item["claimedAbility"] = "极限重量 200 kg"
        case "invalid-action": item["action"] = "wholeWorkoutFinishTime"
        case "invalid-unit": item["unit"] = "minutes"
        case "zero": item["value"] = 0
        case "negative": item["value"] = -1
        case "no-value": item["value"] = NSNull()
        case "no-unit": item["unit"] = NSNull()
        case "reason-on-success": item["reason"] = "insufficientEvidence"
        default: Issue.record("missing mutation")
        }
        item["basisIDs"] = basis; output["items"] = [item]
        let data = try aiJSON(output); let request = try f.adviceRequest()
        #expect(throws: (any Error).self) { try AdviceValidator.validate(data, request: request) }
    }

    @Test(arguments: ["missing-item", "duplicate-item", "version", "extra-field", "missing-field"])
    func rejectEnvelope(_ mutation: String) throws {
        let (f, base, item) = try normalAdvice(); var output = base
        switch mutation {
        case "missing-item": output["items"] = []
        case "duplicate-item": output["items"] = [item, item]
        case "version": output["version"] = 2
        case "extra-field": output["diagnosis"] = "疾病风险"
        case "missing-field": output.removeValue(forKey: "version")
        default: break
        }
        let data = try aiJSON(output); let request = try f.adviceRequest()
        #expect(throws: (any Error).self) { try AdviceValidator.validate(data, request: request) }
    }

    @Test(arguments: ["value", "action", "unit", "abilityID", "basisIDs", "reason"])
    func insufficientHasNoPrescription(_ field: String) throws {
        let (f, raw) = try AIFixture.load("insufficient")
        let advice = try #require(raw["advice"] as? [String: Any]); var output = try #require(advice["output"] as? [String: Any])
        var items = try #require(output["items"] as? [[String: Any]])
        let replacements: [String: Any] = ["value": 30, "action": "weight", "unit": "kg",
            "abilityID": "00000000-0000-0000-0000-000000000004", "basisIDs": ["course:wod"], "reason": NSNull()]
        items[1][field] = replacements[field]; output["items"] = items
        let data = try aiJSON(output); let request = try f.adviceRequest()
        #expect(throws: (any Error).self) { try AdviceValidator.validate(data, request: request) }
    }

    @Test func unknownUnitCannotBecomeKnown() throws {
        let (f, _) = try AIFixture.load("missing-unit")
        let (_, output, _) = try normalAdvice()
        let data = try aiJSON(output); let request = try f.adviceRequest()
        #expect(throws: AIOutputError.invalid("unknown course unit cannot support a prescription")) {
            try AdviceValidator.validate(data, request: request)
        }
    }

    @Test func otherMovementCannotBorrowAbility() throws {
        let (f, raw) = try AIFixture.load("insufficient")
        let a = try #require(raw["advice"] as? [String: Any]); var output = try #require(a["output"] as? [String: Any])
        let (_, _, original) = try normalAdvice(); var invented = original
        invented["subjectID"] = "rope"
        invented["basisIDs"] = ["course:wod", "ability:00000000-0000-0000-0000-000000000004", "birthMonth", "sex", "height", "bodyWeight"]
        output["items"] = [original, invented]
        let data = try aiJSON(output); let request = try f.adviceRequest()
        #expect(throws: AIOutputError.invalid("unprovided or unrelated ability")) { try AdviceValidator.validate(data, request: request) }
    }

    @Test(arguments: ["pace", "practice"])
    func strengthCannotSupplyOtherKinds(_ action: String) throws {
        let (f, base, original) = try normalAdvice(); var output = base; var item = original
        item["action"] = action
        if action == "pace" { item["unit"] = "secondsPerKm" }
        else { item["value"] = NSNull(); item["unit"] = NSNull() }
        output["items"] = [item]
        let data = try aiJSON(output); let request = try f.adviceRequest()
        #expect(throws: (any Error).self) { try AdviceValidator.validate(data, request: request) }
    }

    @Test(arguments: ["fourth-category", "invent-source", "omit-source", "duplicate-source", "empty-group",
        "invent-text", "guess-unit", "version", "extra-field", "split-conflict", "choose-conflict", "false-duplicate", "normal-repeat"])
    func rejectParseMutation(_ mutation: String) throws {
        let fixtureName = ["split-conflict", "choose-conflict", "false-duplicate"].contains(mutation) ? "conflicting-values"
            : mutation == "normal-repeat" ? "duplicate-images" : "normal"
        let (f, raw) = try AIFixture.load(fixtureName)
        var output = try #require(raw["parseOutput"] as? [String: Any]); var groups = try #require(output["groups"] as? [[String: Any]])
        switch mutation {
        case "fourth-category": groups[0]["part"] = "warmup"
        case "invent-source": groups[0]["sourceIDs"] = ["not-provided"]
        case "omit-source": groups = []
        case "duplicate-source": groups.append(groups[0])
        case "empty-group": groups.append(["part": "wod", "sourceIDs": [], "decision": "keep"])
        case "invent-text": groups[0]["text"] = "新增后蹲 100 kg"
        case "guess-unit": groups[0]["unitStatus"] = "explicitInText"
        case "version": output["version"] = 2
        case "extra-field": output["medical"] = "健康风险"
        case "split-conflict": groups = f.sources.map { ["part": "strengthAndSkill", "sourceIDs": [$0.id], "decision": "keep"] }
        case "choose-conflict": groups[0]["decision"] = "keep"
        case "false-duplicate": groups[0]["decision"] = "duplicate"
        case "normal-repeat": groups = [["part": "strengthAndSkill", "sourceIDs": f.sources.map(\.id), "decision": "duplicate"]]
        default: break
        }
        output["groups"] = groups
        let data = try aiJSON(output); let request = try f.parseRequest()
        #expect(throws: (any Error).self) { try WorkoutParseValidator.validate(data, request: request) }
    }

    @Test func malformedJSONFailsWithoutDisplayableResult() throws {
        let (f, _, _) = try normalAdvice(); let request = try f.adviceRequest()
        for text in ["```json\n{}\n```", "你患有疾病", "{}", "[]", "{\"version\":1,\"items\":NaN}"] {
            #expect(throws: (any Error).self) { try AdviceValidator.validate(Data(text.utf8), request: request) }
        }
        #expect(throws: (any Error).self) { try AdviceValidator.validate(Data(repeating: 32, count: 1_048_577), request: request) }
    }
}
