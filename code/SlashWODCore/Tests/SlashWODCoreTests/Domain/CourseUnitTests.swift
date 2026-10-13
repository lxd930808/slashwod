import Foundation
import SlashWODCore
import Testing

@Suite("051 课表重量单位证据与兼容") struct CourseUnitTests {
    @Test func onlyAdjacentNumericUnitsAreEvidence() {
        for text in ["60kg", "60 kg", "６０公斤", "60.5千克", "60 KGS"] {
            #expect(TrainingSection.explicitWeightUnit(in: text) == .kg)
        }
        for text in ["90lb", "90 lbs", "90磅"] {
            #expect(TrainingSection.explicitWeightUnit(in: text) == .lb)
        }
        for text in ["kg 前蹲 60", "重量单位 lb：推举 40", "60 次 kg", "500m", "60kgf", "40"] {
            #expect(TrainingSection.explicitWeightUnit(in: text) == nil)
        }
        let mixed = TrainingSection(text: "前蹲 60kg；推举 40；硬拉 90lb", unitStatus: .unspecified).frozen(defaultUnit: .lb)
        #expect(mixed.defaultWeightUnit == .lb)
        #expect(mixed.text == "前蹲 60kg；推举 40；硬拉 90lb")
        #expect(!mixed.needsUnitClarification)
        #expect(mixed.weightUnit(forWeightText: "60kg") == .kg)
        #expect(mixed.weightUnit(forWeightText: "40") == .lb)
        #expect(mixed.weightUnit(forWeightText: "90lb") == .lb)
        #expect(mixed.weightUnitNote == nil)
    }

    @Test func oldSectionPlanAndSnapshotDecodeWithoutDefault() throws {
        let section = try JSONDecoder().decode(TrainingSection.self,
            from: Data(#"{"text":"前蹲 60","unitStatus":"unspecified"}"#.utf8))
        #expect(section.defaultWeightUnit == nil && section.needsUnitClarification)
        #expect(try roundTrip(Fixture.plan).content.strengthAndSkill.defaultWeightUnit == nil)
        #expect(try roundTrip(Fixture.snapshot).content.strengthAndSkill.needsUnitClarification)
        #expect(try roundTrip(section.frozen(defaultUnit: .lb)).defaultWeightUnit == .lb)
        #expect(try roundTrip(Fixture.content.freezingWeightUnit(.kg)).wod.defaultWeightUnit == .kg)
    }
    @Test func backupWithLegacyV1V2AdvicePreservesOptionalUnit() throws {
        let legacyParagraph = RecommendationSet(items: [], insufficient: [], freshness: .current,
            generation: .completed, introduction: "虚构旧版整体建议")
        for recommendations in [Fixture.recommendations, legacyParagraph] {
            for unit in [WeightUnit?.none, .some(.kg), .some(.lb)] {
                let content = unit.map { Fixture.content.freezingWeightUnit($0) } ?? Fixture.content
                let plan = try ConfirmedPlan(id: Fixture.planID, version: Fixture.version, enteredOn: Fixture.day,
                    content: content, watchSync: .notRequested, recommendations: recommendations)
                let file = BackupFile(contents: try BackupContents(trainings: [], deletedTrainings: [],
                    abilities: Fixture.abilities, personalProfile: Fixture.profile, pendingPlan: plan, retiredPlans: []))
                let restored = try BackupService.decode(JSONEncoder().encode(file))
                #expect(restored.contents.pendingPlan?.content == content)
                #expect(restored.contents.pendingPlan?.recommendations == recommendations)
            }
        }
    }

}
