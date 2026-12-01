#if os(macOS) || os(iOS)
import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODUI
import SwiftUI
import Testing

@MainActor @Suite("B10 自定义动作、四档体操与配片") struct B10CustomMovementAndSkillTierTests {
    private let day = try! CalendarDay(year: 2026, month: 11, day: 25)
    private let consent = AIConsent(courseParsing: false, abilityRecommendations: true,
                                    bodyInformation: false, providerModelTraining: false)
    private let personal = PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil)

    @Test func savesCustomMovementWithCurrentBestAndLinksItByAliasAfterReopening() throws {
        let catalog = try MovementCatalog()
        let initial = try emptyData()
        let store = FaultInjectingDocumentStore(disk: .init())
        let repository = try LocalTrainingRepository(store: store, initialData: initial)
        let performance = try AbilityPerformance.strength(.repetitions(weight: Weight(value: 70, unit: .kg), count: RepetitionCount(3)))
        let saved = try AbilityMaintenance(repository: repository, catalog: catalog).save(expecting: initial.abilities) { editor in
            try editor.createCustomMovement(chineseName: " 沙袋过肩 ", englishName: "Sandbag Clean",
                aliases: "SB Clean, 抱沙袋， sb clean", capability: .strength, initialBest: performance, enteredOn: day)
        }
        let reopened = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: store.disk), initialData: initial)
        let profile = reopened.snapshot().contents.abilities
        #expect(profile == saved)
        let definition = try #require(profile.customMovements.first)
        #expect(definition.chineseName == "沙袋过肩")
        #expect(definition.englishName == "Sandbag Clean")
        #expect(definition.aliases == ["SB Clean", "抱沙袋"])
        let refreshed = try MovementCatalog(customMovements: profile.customMovements)
        let movement = try #require(refreshed.search("sb clean").first)
        #expect(movement.id == definition.id && movement.isCustom)
        var openSearch = MovementBrowse(catalog: catalog)
        openSearch.query = "SB Clean"
        #expect(openSearch.candidates.isEmpty)
        openSearch.refresh(using: refreshed)
        #expect(openSearch.candidates.map(\.id) == [movement.id])
        #expect(refreshed.customMatches(in: "8 SB   CLEAN @ 50kg").map(\.id) == [movement.id])
        #expect(refreshed.customMatches(in: "8 抱沙袋").map(\.id) == [movement.id])
        #expect(refreshed.customMatches(in: "8 XSB Clean").isEmpty)
        let editor = try AbilityProfileEditor(profile: profile, catalog: refreshed)
        let key = try AbilityKey(movement: movement.id, target: .strengthRepetitions(RepetitionCount(3)))
        #expect(editor.currentRecord(for: key)?.performance == performance)
        #expect(profile.records.count == 1)

        let subject = AdviceSubject(id: "sandbag", part: .wod, movement: movement.id, original: "SB Clean")
        let plan = try confirmedPlan(text: "8 SB Clean", subject: subject, customMovements: profile.customMovements)
        let decoded = try JSONDecoder().decode(ConfirmedPlan.self, from: JSONEncoder().encode(plan))
        #expect(decoded == plan)
        #expect(decoded.subjects.first?.movement == movement.id)
    }

    @Test func allMetricsCanBeSavedAndARejectedBestLeavesNoPartialMovement() throws {
        let catalog = try MovementCatalog()
        let initial = try emptyData()
        let store = FaultInjectingDocumentStore(disk: .init(), writes: [.fail])
        let repository = try LocalTrainingRepository(store: store, initialData: initial)
        let maintenance = AbilityMaintenance(repository: repository, catalog: catalog)
        #expect(throws: PersistenceError.self) {
            try maintenance.save(expecting: initial.abilities) {
                try $0.createCustomMovement(chineseName: "空箱", englishName: "", aliases: "",
                    capability: .strength, initialBest: nil, enteredOn: day)
            }
        }
        #expect(repository.snapshot().contents.abilities == initial.abilities)
        #expect(store.disk.bytes == nil)

        let reps = try RepetitionCount(2)
        let elapsed = try PositiveDuration(120)
        let skill = AbilityPerformance.skill(SkillPerformance(tier: .singleBreakthrough, level: .continuousRepetitions(reps)))
        let distance = try AbilityPerformance.aerobic(.distance(Distance(value: 400, unit: .m), elapsed: elapsed, machineModel: nil))
        let calories = try AbilityPerformance.aerobic(.machineCalories(MachineCalories(value: 25), elapsed: elapsed, machineModel: nil))
        let saved = try maintenance.save(expecting: initial.abilities) { editor in
            #expect(throws: ContractError.self) {
                try editor.createCustomMovement(chineseName: "计量不符", englishName: "", aliases: "",
                    capability: .strength, initialBest: distance, enteredOn: day)
            }
            #expect(editor.profile == initial.abilities)
            try editor.createCustomMovement(chineseName: "", englishName: "Sandbag Carry", aliases: "",
                capability: .strength, initialBest: nil, enteredOn: day)
            try editor.createCustomMovement(chineseName: "翻杠", englishName: "", aliases: "",
                capability: .skill(preset: .continuousRepetitions), initialBest: skill, enteredOn: day)
            try editor.createCustomMovement(chineseName: "冲刺测试", englishName: "", aliases: "",
                capability: .aerobic(machine: nil), initialBest: distance, enteredOn: day)
            try editor.createCustomMovement(chineseName: "健身车", englishName: "", aliases: "",
                capability: .aerobic(machine: .other), initialBest: calories, enteredOn: day)
        }
        let refreshed = try MovementCatalog(customMovements: saved.customMovements)
        #expect(refreshed.search("Sandbag Carry").first?.chineseName == "Sandbag Carry")
        #expect(saved.customMovements.count == 4)
        #expect(saved.records.map(\.performance) == [skill, distance, calories])
        #expect(saved.selections.count == 3)
    }

    @Test func eachTierPersistsAndRefreshesAuthorizedAdviceWithTheOfflineRule() async throws {
        let initial = try emptyData()
        let store = FaultInjectingDocumentStore(disk: .init())
        let repository = try LocalTrainingRepository(store: store, initialData: initial)
        let catalog = try MovementCatalog()
        let bmu = try #require(catalog.movement(sourceNumber: "CF-065"))
        let other = try #require(catalog.movement(sourceNumber: "CF-071"))
        let unrelated = try AbilityMaintenance(repository: repository, catalog: catalog).save(expecting: initial.abilities) { editor in
            let review = try editor.review(movementID: other.id, performance: .skill(SkillPerformance(tier: .fatigueUnbroken)),
                performedOn: nil, enteredOn: day)
            try editor.confirm(review, makeCurrent: true)
        }
        let subject = AdviceSubject(id: "bmu", part: .wod, movement: bmu.id, original: "9 单杠双力臂")
        let plan = try confirmedPlan(text: subject.original, subject: subject)
        let grant = AIConsentGrant(service: .deepseek, consent: consent)
        let fake = FakeAIGateway(enabled: true, grant: grant)
        let advice = AdviceCoordinator(gateway: fake.gateway, grant: grant, recommendationRevocation: .discardInFlight,
                                       abilities: unrelated, profile: personal)
        advice.restore(plan, subjects: plan.subjects)
        let changes: [(SkillMasteryTier, Int?, String)] = [
            (.unmastered, nil, "前置动作替代"),
            (.assisted, nil, "辅助变式"),
            (.singleBreakthrough, 2, "少量单下"),
            (.fatigueUnbroken, 12, "可先试 5 个")
        ]
        for (index, change) in changes.enumerated() {
            let (tier, reps, rule) = change
            let count = try reps.map(RepetitionCount.init)
            let skill = SkillPerformance(tier: tier, level: count.map(SkillLevel.continuousRepetitions))
            let original = repository.snapshot().contents.abilities
            let saved = try AbilityMaintenance(repository: repository, catalog: catalog).save(expecting: original) { editor in
                let review = try editor.review(movementID: bmu.id, performance: .skill(skill), performedOn: nil, enteredOn: day)
                try editor.confirm(review, makeCurrent: true)
            }
            let reopened = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: store.disk), initialData: initial)
            let editor = try AbilityProfileEditor(profile: reopened.snapshot().contents.abilities, catalog: catalog)
            let record = try #require(editor.currentRecord(for: AbilityKey(movement: bmu.id, target: .skill)))
            #expect(record.performance == .skill(skill))
            #expect(tier.advicePreview(maxUnbroken: skill.maxUnbroken).contains(rule))

            advice.abilitiesConfirmed(saved)
            let deadline = ContinuousClock.now + .seconds(3)
            while fake.sentCount <= index, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(fake.sentCount == index + 1)
            fake.complete(index, with: .failure(.offline))
            let sent = try #require(fake.requests.last)
            guard case .advice(let request) = sent else { Issue.record("应发送个人建议请求"); return }
            #expect(request.subjects == plan.subjects)
            let payload = try JSONDecoder().decode(AdvicePayload.self, from: JSONEncoder().encode(request))
            #expect(payload.abilities == [record])
            #expect(advice.localSkillGuidance(for: plan) == ["\(subject.original) · \(tier.code) \(tier.advicePreview(maxUnbroken: skill.maxUnbroken))"])
        }
        #expect(repository.snapshot().contents.abilities.records.filter { $0.movement.id == bmu.id }.count == 4)
    }

    @Test func bothBarsUseActualSymmetricCompetitionLoads() throws {
        let entries = PlateCalculator.referenceTable(oneRepMaxKg: 110, bar: .men)
        #expect(entries.map(\.percent) == [50, 55, 60, 65, 70, 75, 80, 85, 90, 95, 100])
        #expect(entries.first(where: { $0.percent == 75 })?.load.totalKg == 82.5)
        #expect(entries.first(where: { $0.percent == 90 })?.load.totalKg == 100)
        let men = try #require(PlateCalculator.calculate(targetKg: 85, bar: .men))
        let women = try #require(PlateCalculator.calculate(targetKg: 85, bar: .women))
        #expect(men.totalKg == 85 && men.perSideKg == 32.5 && men.platesPerSide == [.red, .white, .black])
        #expect(women.totalKg == 85 && women.perSideKg == 35 && women.platesPerSide == [.red, .green])
        #expect(PlateCalculator.calculate(targetKg: 22.5, bar: .men)?.platesPerSide == [.fractional])
        #expect(PlateCalculator.calculate(targetKg: 15, bar: .men)?.platesPerSide.isEmpty == true)
        #expect(PlateCalculator.calculate(targetKg: 15, bar: .men)?.totalKg == 20)
    }

    @Test(arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility3])
    func rendersCalculatorAndFourTierCards(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let catalog = try MovementCatalog()
        let squat = try #require(catalog.search("前蹲").first)
        var editor = try AbilityProfileEditor(catalog: catalog)
        let review = try editor.review(movementID: squat.id, performance: .strength(.oneRepMax(weight: Weight(value: 110, unit: .kg))),
                                       performedOn: nil, enteredOn: day)
        try editor.confirm(review, makeCurrent: true)
        let width: CGFloat = size.isAccessibilitySize ? 320 : 393
        let calculator = PlateCalculatorView(profile: editor.profile, catalog: catalog,
                                             preferences: DisplayPreferences(weightUnit: scheme == .dark ? .lb : .kg))
        let cards = SkillTierEditorView(tier: .constant(.singleBreakthrough), repetitions: .constant("2"))
        try render(calculator, width: width, scheme: scheme, size: size)
        try render(cards, width: width, scheme: scheme, size: size)
    }

    private func render(_ view: some View, width: CGFloat, scheme: ColorScheme, size: DynamicTypeSize) throws {
        let renderer = ImageRenderer(content: view.frame(width: width)
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int(width) && image.height > 250)
    }

    private struct AdvicePayload: Decodable { let abilities: [AbilityRecord] }

    private func emptyData() throws -> LocalData {
        try LocalData(trainings: [], deletedTrainings: [],
            abilities: AbilityProfile(records: [], selections: [], deletedRecordIDs: []),
            personalProfile: personal, preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [],
            aiConsent: consent, displayPreferences: WeightDisplay.defaultPreferences)
    }

    private func confirmedPlan(text: String, subject: AdviceSubject,
                               customMovements: [CustomMovementDefinition] = []) throws -> ConfirmedPlan {
        let empty = TrainingSection(text: "", unitStatus: .notApplicable)
        let content = TrainingContent(strengthAndSkill: empty, wod: TrainingSection(text: text, unitStatus: .notApplicable),
                                      conditioning: empty)
        return try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: day,
            content: content, watchSync: .notRequested,
            recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested),
            subjects: [subject], customMovements: customMovements)
    }
}
#endif
