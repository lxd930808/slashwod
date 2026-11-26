import Foundation
import SlashWODCore
import Testing

@Suite("B03 今日工具") struct B03TodayAndToolsTests {
    @Test func competitionPlateLoads() throws {
        let load = try #require(PlateCalculator.calculate(targetKg: 87.5, bar: .men))
        #expect(load.platesPerSide == [.red, .white, .black, .fractional])
        #expect(load.totalKg == 87.5 && load.perSideKg == 33.75)
        #expect(load.summary == "单侧 33.75kg：红25 + 白5 + 黑2.5 + 1.25")
        let lighterBar = try #require(PlateCalculator.calculate(oneRepMaxKg: 111, percent: 75, bar: .women))
        #expect(lighterBar.platesPerSide == [.red, .white, .black, .fractional])
        #expect(lighterBar.totalKg == 82.5)
        #expect(PlateCalculator.calculate(targetKg: 83.75, bar: .men)?.totalKg == 85)
        #expect(PlateCalculator.calculate(targetKg: 10, bar: .women)?.platesPerSide.isEmpty == true)
        #expect(PlateCalculator.calculate(targetKg: .nan) == nil)
        #expect(PlateCalculator.prescribedTargetKg(in: "21-15-9：前蹲 82.5 kg") == 82.5)
        #expect(PlateCalculator.prescribedTargetKg(in: "前蹲 155/105 lb") == nil)
        #expect(PlateCalculator.prescribedTargetKg(in: "前蹲 60 kg，再做 70 kg") == nil)
        #expect(PlateCalculator.referenceTable(oneRepMaxKg: 110).map(\.percent) == Array(stride(from: 50, through: 100, by: 5)))
    }

    @Test func libraryPrescriptionsResolveMovementIDs() throws {
        let movements = try MovementCatalog()
        #expect(BenchmarkWODCatalog.all.count >= 8)
        #expect(BenchmarkWODCatalog.search("cInDy", category: .girls).first?.timer == .amrap(minutes: 20))
        #expect(BenchmarkWODCatalog.search("cindy", category: .heroes).isEmpty)
        #expect(BenchmarkWODCatalog.search(category: .heroes).map(\.id).contains("murph"))
        for item in BenchmarkWODCatalog.all {
            #expect(!item.movementIDs.isEmpty)
            #expect(item.movementIDs.allSatisfy { movements.movement(id: $0) != nil })
            let rx = try item.plan(enteredOn: Fixture.day, scheduledDay: Fixture.day)
            let scaled = try item.plan(enteredOn: Fixture.day, scheduledDay: Fixture.day, scaling: .scaled)
            #expect(rx.content.wod.text.contains(item.rxText) && scaled.content.wod.text.contains(item.scaledText))
            #expect(rx.content.effectiveStages.first?.timer == item.timer)
            #expect(rx.watchSync == .notRequested && rx.effectiveScheduledDay == Fixture.day)
        }
    }

    @Test func benchmarkBestUsesSameNameOrIDAndKeepsTracksSeparate() throws {
        let item = try #require(BenchmarkWODCatalog.search("Fran").first)
        let oldRx = try record(title: " fran ", score: .init(value: .forTime(seconds: 290), scaling: .rx))
        let betterRx = try record(title: "其他名称", score: .init(value: .forTime(seconds: 282), scaling: .rx, benchmarkID: "FRAN"))
        let scaled = try record(title: "Fran", score: .init(value: .forTime(seconds: 240), scaling: .scaled))
        let falseMatch = try record(title: "Fran", score: .init(value: .forTime(seconds: 30), scaling: .rx, benchmarkID: "grace"))
        let partialMatch = try record(title: "Fran 变式", score: nil)
        let history = BenchmarkWODCatalog.history(for: item, in: [oldRx, betterRx, scaled, falseMatch, partialMatch])
        #expect(Set(history.records.map(\.id)) == Set([oldRx.id, betterRx.id, scaled.id]))
        #expect(history.bestRx?.value == .forTime(seconds: 282))
        #expect(history.bestScaled?.value == .forTime(seconds: 240))
        #expect(history.bestSummary == "4:42 · Rx")
        let legacy = try record(title: "Fran", score: nil)
        #expect(BenchmarkWODCatalog.history(for: item, in: [legacy]).fastestUnscoredSeconds == 270)
    }

    @Test func adaptationsAreCourseSpecificAndCardioIsReversible() throws {
        let course = "1 Power Clean + 2 Front Squat\n12 Cal Row + 10 Toes-to-Bar\n5 Deadlifts"
        for limitation in ScalingAssistant.Limitation.allCases {
            #expect(!ScalingAssistant.substitutions(for: limitation, courseText: course).isEmpty)
            #expect(ScalingAssistant.substitutions(for: limitation, courseText: "冥想 3 分钟").isEmpty)
        }
        let row = try #require(ScalingAssistant.cardioPrescription(in: course))
        #expect(row.equipment == .row && row.effort == .calories(12))
        let options = ScalingAssistant.equivalents(from: .row, effort: row.effort)
        #expect(options.first(where: { $0.equipment == .echoBike })?.calories == 9)
        #expect(options.first(where: { $0.equipment == .skiErg })?.calories == 12)
        let run = try #require(options.first(where: { $0.equipment == .run }))
        #expect(run.metres == 200 && run.calories == nil)
        #expect(ScalingAssistant.equivalents(from: .run, effort: .metres(200)).first?.calories == 12)
        #expect(ScalingAssistant.cardioPrescription(in: "滑雪机 0.5 km")?.effort == .metres(500))
        #expect(ScalingAssistant.equivalents(from: .run, effort: .calories(9)).isEmpty)
    }

    @Test func shortSleepSelectsAdjustedEvenWithNormalReadiness() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = Fixture.date
        let nights = (0..<7).map { offset in
            RecoveryNight(date: calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now))!,
                hrv: 65, restingHeartRate: 57, sleepHours: offset == 0 ? 5.5 : 7.5)
        }
        let shortSleep = ReadinessCalculator.calculate(nights: nights, trainings: [], at: now, calendar: calendar)
        #expect(shortSleep.hasShortSleep)
        #expect(ScalingAssistant.defaultTrack(for: shortSleep) == .adjusted)
        #expect(ScalingAssistant.defaultTrack(for: nil) == .standard)
        #expect(ScalingAssistant.recommendations(for: .standard, plan: Fixture.plan) == Fixture.plan.recommendations)
        #expect(ScalingAssistant.recommendations(for: .adjusted, plan: Fixture.plan) == nil)
        #expect(ScalingAssistant.targetLoad(standardKg: 82.5, track: .adjusted)?.totalKg == 75)
        #expect(ScalingAssistant.targetLoad(standardKg: 82.5, track: .standard)?.totalKg == 82.5)
        let adjusted = RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .completed,
            partTexts: PartAdviceTexts(strengthAndSkill: "轻重量技巧组"))
        let plan = try ConfirmedPlan(id: Fixture.planID, version: Fixture.version, enteredOn: Fixture.day,
            content: Fixture.content, watchSync: .notRequested, recommendations: Fixture.recommendations,
            adjustedRecommendations: adjusted)
        #expect(ScalingAssistant.recommendations(for: .adjusted, plan: plan) == adjusted)
    }

    @Test func consentImageFieldIsOptInAndOldDocumentsDecode() throws {
        let old = Data(#"{"courseParsing":true,"abilityRecommendations":true,"bodyInformation":false,"providerModelTraining":false}"#.utf8)
        let consent = try JSONDecoder().decode(AIConsent.self, from: old)
        #expect(!consent.whiteboardImageUpload)
        let optedIn = AIConsentPurpose.whiteboardImageUpload.setting(true, in: consent)
        let roundTrip = try JSONDecoder().decode(AIConsent.self, from: JSONEncoder().encode(optedIn))
        #expect(roundTrip.whiteboardImageUpload && roundTrip.courseParsing)
        #expect(!AIConsentPurpose.courseParsing.setting(false, in: roundTrip).courseParsing)
        #expect(AIConsentPurpose.courseParsing.setting(false, in: roundTrip).whiteboardImageUpload)
    }

    private func record(title: String, score: WODScore?) throws -> TrainingRecord {
        let snapshot = TrainingStartSnapshot(planID: Fixture.planID, planVersion: Fixture.version, enteredOn: Fixture.day,
            content: .fromStages([WorkoutStage(id: UUID().uuidString, title: title, partRole: .wod, text: "引体向上")]),
            recommendations: Fixture.recommendations)
        return try TrainingRecord(id: SessionID(UUID()), startedAt: Fixture.date,
            conclusion: .ended(at: Fixture.date.addingTimeInterval(300), health: .notRequested),
            segments: [TimedSegment(part: .wod, interval: Fixture.interval(0, 300))],
            pauses: [ActivePause(interval: Fixture.interval(30, 60))],
            heartRate: .init(samples: [], gaps: []), activeEnergy: .init(kilocalories: nil, completeness: .missingSamples),
            startSnapshot: snapshot, notes: Fixture.notes, localSave: .saved, phoneSync: .notRequested, wodScore: score)
    }
}
