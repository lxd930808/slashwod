import Foundation
import Testing
@testable import SlashWODCore

@Suite("AI 输入边界和有效建议类型")
struct AIBoundaryTests {
    @Test(arguments: ["distance", "machineCal", "can", "cannot", "unknownSkill"])
    func typedAbilityActions(_ kind: String) throws {
        let (f, base, original) = try normalAdvice(); let a = try #require(f.advice)
        let capability: MovementCapability
        let performance: AbilityPerformance
        var item = original
        switch kind {
        case "distance":
            capability = .aerobic(machine: nil)
            performance = .aerobic(.distance(try Distance(value: 1000, unit: .m), elapsed: try PositiveDuration(240), machineModel: nil))
            item["action"] = "pace"; item["unit"] = "secondsPerKm"; item["value"] = 260
        case "machineCal":
            capability = .aerobic(machine: .rower)
            performance = .aerobic(.machineCalories(try MachineCalories(value: 20), elapsed: try PositiveDuration(80), machineModel: nil))
            item["action"] = "pace"; item["unit"] = "secondsPerMachineCal"; item["value"] = 4.5
        default:
            capability = .skill(preset: nil)
            performance = .skill(SkillPerformance(mastery: kind == "can" ? .can : kind == "cannot" ? .cannot : .unknown, level: nil))
            item["action"] = "practice"; item["unit"] = NSNull(); item["value"] = NSNull()
        }
        let movement = MovementDefinition(id: MovementID(rawValue: "fictional-\(kind)"), capability: capability)
        let ability = try AbilityRecord(id: a.abilities[0].id, movement: movement, performance: performance, performedOn: nil, enteredOn: a.abilities[0].enteredOn)
        let subject = AdviceSubject(id: "squat", part: .strengthAndSkill, movement: movement.id, original: "虚构项目")
        let content = TrainingContent(strengthAndSkill: TrainingSection(text: "虚构项目", unitStatus: .notApplicable), wod: f.expectedContent.wod, conditioning: f.expectedContent.conditioning)
        let request = try AdviceRequest(version: f.version, content: content, subjects: [subject], currentAbilities: [ability], profile: a.profile, aiEnabled: true, consent: aiConsent)
        var output = base; output["items"] = [item]
        if kind == "unknownSkill" {
            #expect(throws: (any Error).self) { try AdviceValidator.validate(aiJSON(output), request: request) }
        } else {
            let result = try AdviceValidator.validate(aiJSON(output), request: request)
            #expect(result.recommendations.items.count == 1)
            if kind == "distance" || kind == "machineCal" {
                item["unit"] = kind == "distance" ? "secondsPerMachineCal" : "secondsPerKm"
            } else { item["value"] = 30 }
            output["items"] = [item]
            #expect(throws: (any Error).self) { try AdviceValidator.validate(aiJSON(output), request: request) }
        }
    }

    @Test func requestRejectsInvalidSourcesAndSubjects() throws {
        let (f, _, _) = try normalAdvice(); let a = try #require(f.advice)
        for sources in [[], f.sources + f.sources,
            [WorkoutSource(id: "", occurrence: "a", text: "虚构", unitStatus: .notApplicable)],
            [WorkoutSource(id: "a", occurrence: "", text: "虚构", unitStatus: .notApplicable)],
            [WorkoutSource(id: "a", occurrence: "a", text: " \n", unitStatus: .notApplicable)]] {
            #expect(throws: (any Error).self) { try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent) }
        }
        for subjects in [[], a.subjects + a.subjects,
            [AdviceSubject(id: "", part: .strengthAndSkill, movement: a.subjects[0].movement, original: a.subjects[0].original)],
            [AdviceSubject(id: "a", part: .strengthAndSkill, movement: a.subjects[0].movement, original: "")],
            [AdviceSubject(id: "a", part: .strengthAndSkill, movement: a.subjects[0].movement, original: "不在课表")]] {
            #expect(throws: (any Error).self) {
                try AdviceRequest(version: f.version, content: f.expectedContent, subjects: subjects,
                    currentAbilities: a.abilities, profile: a.profile, aiEnabled: true, consent: aiConsent)
            }
        }
        #expect(throws: (any Error).self) {
            try AdviceRequest(version: f.version, content: f.expectedContent, subjects: a.subjects,
                currentAbilities: a.abilities + a.abilities, profile: a.profile, aiEnabled: true, consent: aiConsent)
        }
    }

    @Test func knownAvailableButUnusedBasisIsRejected() throws {
        let (f, raw) = try AIFixture.load("insufficient")
        let advice = try #require(raw["advice"] as? [String: Any]); var output = try #require(advice["output"] as? [String: Any])
        var items = try #require(output["items"] as? [[String: Any]])
        var basis = try #require(items[0]["basisIDs"] as? [String]); basis.append("course:wod")
        items[0]["basisIDs"] = basis; output["items"] = items
        let request = try f.adviceRequest()
        #expect(throws: ContractError.invalidValue("reported evidence differs from actual used materials")) {
            try AdviceValidator.validate(aiJSON(output), request: request)
        }
    }

    @Test func uncertainDuplicateStaysCandidatesAndUnitConflictCannotCollapse() throws {
        let (f, raw) = try AIFixture.load("conflicting-values")
        let output = try aiJSON(try #require(raw["parseOutput"]))
        let uncertain = f.sources.enumerated().map { WorkoutSource(id: $0.element.id, occurrence: "uncertain-\($0.offset)", text: $0.element.text, unitStatus: $0.element.unitStatus) }
        let request = try WorkoutParseRequest(sources: uncertain, aiEnabled: true, consent: aiConsent)
        #expect(try WorkoutParseValidator.validate(output, request: request).candidates.count == 1)
        let unitConflict = f.sources.enumerated().map { WorkoutSource(id: $0.element.id, occurrence: "same", text: "前蹲 60", unitStatus: $0.offset == 0 ? .unspecified : .explicitInText) }
        var bad = try #require(raw["parseOutput"] as? [String: Any]); var groups = try #require(bad["groups"] as? [[String: Any]])
        groups[0]["decision"] = "duplicate"; bad["groups"] = groups
        let units = try WorkoutParseRequest(sources: unitConflict, aiEnabled: true, consent: aiConsent)
        #expect(throws: (any Error).self) { try WorkoutParseValidator.validate(aiJSON(bad), request: units) }
        let (normal, normalRaw) = try AIFixture.load("normal")
        var single = try #require(normalRaw["parseOutput"] as? [String: Any]); var singleGroups = try #require(single["groups"] as? [[String: Any]])
        for decision in ["duplicate", "candidates"] {
            singleGroups[0]["decision"] = decision; single["groups"] = singleGroups
            #expect(throws: (any Error).self) { try WorkoutParseValidator.validate(aiJSON(single), request: normal.parseRequest()) }
        }
    }
}
