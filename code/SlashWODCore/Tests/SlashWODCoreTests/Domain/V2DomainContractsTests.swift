import Foundation
@testable import SlashWODCore
import Testing

@Suite("B02 V2 领域契约")
struct V2DomainContractsTests {
    @Test func whiteboardTimerInference() {
        #expect(StageTimerSpec.infer(from: "12 min AMRAP") == .amrap(minutes: 12))
        #expect(StageTimerSpec.infer(from: "12' AMRAP") == .amrap(minutes: 12))
        #expect(StageTimerSpec.infer(from: "Part A: AMRAP 12 分钟") == .amrap(minutes: 12))
        #expect(StageTimerSpec.infer(from: "AMRAP 12min") == .amrap(minutes: 12))
        #expect(StageTimerSpec.infer(from: "13分钟循环\n3次 倒立撑") == .amrap(minutes: 13))
        #expect(StageTimerSpec.infer(from: "12 分钟最多轮数") == .amrap(minutes: 12))
        #expect(StageTimerSpec.infer(from: "E2MOM x 6") == .emom(everySeconds: 120, rounds: 6))
        #expect(StageTimerSpec.infer(from: "EMOM 10") == .emom(everySeconds: 60, rounds: 10))
        #expect(StageTimerSpec.infer(from: "每 2 分钟 x 6") == .emom(everySeconds: 120, rounds: 6))
        #expect(StageTimerSpec.infer(from: "每分钟，共 24 分钟") == .emom(everySeconds: 60, rounds: 24))
        #expect(StageTimerSpec.infer(from: "For Time (Cap 15:00)") == .forTime(capMinutes: 15))
        #expect(StageTimerSpec.infer(from: "计时完成（时间上限 15 分钟）") == .forTime(capMinutes: 15))
        #expect(StageTimerSpec.infer(from: "For Time\nTime Cap 15:00") == .forTime(capMinutes: 15))
        #expect(StageTimerSpec.infer(from: "For Time\nPart B\nCap 15:00") == .forTime(capMinutes: nil))
        #expect(StageTimerSpec.infer(from: "For Time (Cap 15:30)") == .forTime(capMinutes: nil))
        #expect(StageTimerSpec.infer(from: "For Time") == .forTime(capMinutes: nil))
        #expect(StageTimerSpec.infer(from: "Tabata") == .tabata(workSeconds: 20, restSeconds: 10, rounds: 8))
        #expect(StageTimerSpec.infer(from: "EMOM\n10 pull-ups") == nil)
        #expect(StageTimerSpec.infer(from: "0 min AMRAP") == nil)
        #expect(StageTimerSpec.infer(from: "3 sets of 5 back squats") == nil)
    }

    @Test func legacySectionEditingPreservesStageBoundaries() throws {
        let warmup = WorkoutStage(id: "warm", title: "热身", text: "轻松慢跑", isWarmup: true)
        let first = WorkoutStage(id: "wod-a", title: "Part A", partRole: .wod, text: "12 min AMRAP", timer: .amrap(minutes: 12))
        let strength = WorkoutStage(id: "strength", title: "Part B", partRole: .strengthAndSkill, text: "前蹲")
        let last = WorkoutStage(id: "wod-c", title: "Part C", partRole: .wod, text: "壶铃摆荡")
        let content = TrainingContent.fromStages([warmup, first, strength, last])
        #expect(content.replacing(.wod, with: content.wod).effectiveStages == [warmup, first, strength, last])

        let updated = content.replacing(.wod, with: TrainingSection(text: "10 min AMRAP\n\n壶铃摆荡", unitStatus: .notApplicable))
        #expect(updated.effectiveStages.map(\.id) == ["warm", "wod-a", "strength", "wod-c"])
        #expect(updated.effectiveStages[1].timer == .amrap(minutes: 10))
        #expect(updated.effectiveStages[2] == strength)
        #expect(TrainingContent.fromStages(updated.effectiveStages).wod == updated.wod)
        #expect(updated.replacing(.wod, with: Fixture.emptySection).effectiveStages == [warmup, strength])
        let appended = updated.replacing(.wod, with: TrainingSection(text: updated.wod.text + "\n跳箱", unitStatus: .notApplicable))
        #expect(Array(appended.effectiveStages.dropLast()) == updated.effectiveStages)
        #expect(appended.effectiveStages.last?.text == "跳箱")
    }

    @Test func adviceSendsOnlyThreeSectionProjection() throws {
        let content = TrainingContent.fromStages([
            WorkoutStage(id: "warm-a", title: "热身", text: "口令 54321", isWarmup: true),
            WorkoutStage(id: "wod-b", title: "Part B", partRole: .wod, text: "12 min AMRAP"),
        ])
        let request = try AdviceRequest(version: Fixture.version, content: content, subjects: [], currentAbilities: [],
            profile: Fixture.profile, aiEnabled: true,
            consent: AIConsent(courseParsing: false, abilityRecommendations: true, bodyInformation: false, providerModelTraining: false))
        let bytes = try JSONEncoder().encode(request)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let course = try #require(json["content"] as? [String: Any])
        #expect(Set(course.keys) == ["strengthAndSkill", "wod", "conditioning"])
        #expect(!String(decoding: bytes, as: UTF8.self).contains("54321"))
        let result = try AdviceValidator.validate(Data(#"{"version":3,"parts":{"wod":"注意配速"}}"#.utf8), request: request)
        #expect(result.originalContent == content)
    }

    @Test func stagesProjectIntoLegacySections() throws {
        let stages = [
            WorkoutStage(id: "warm", title: "热身", partRole: .wod, text: "轻松慢跑", isWarmup: true),
            WorkoutStage(id: "a", title: "Part A", partRole: .wod, text: "12' AMRAP", timer: .amrap(minutes: 12)),
            WorkoutStage(id: "b", title: "Part B", partRole: .strengthAndSkill, text: "前蹲 70"),
            WorkoutStage(id: "c", title: "Part C", partRole: .wod, text: "壶铃摆荡 16kg"),
        ]
        let content = try roundTrip(TrainingContent.fromStages(stages, defaultWeightUnit: .lb))
        #expect(content.stages == stages)
        #expect(content.effectiveStages == stages)
        #expect(content[.wod].text == "12' AMRAP\n\n壶铃摆荡 16kg")
        #expect(content.wod.unitStatus == .explicitInText)
        #expect(content.strengthAndSkill.text == "前蹲 70")
        #expect(content.strengthAndSkill.defaultWeightUnit == .lb)
        #expect(content.conditioning.text.isEmpty)
        #expect(content.freezingWeightUnit(.kg).effectiveStages == stages)
        #expect(content.normalizingUnitStatus().effectiveStages == stages)

        let v1 = Data("""
        {"strengthAndSkill":{"text":" ","unitStatus":"unspecified"},
         "wod":{"text":"EMOM 10","unitStatus":"notApplicable"},
         "conditioning":{"text":"跑步","unitStatus":"notApplicable"}}
        """.utf8)
        let legacy = try JSONDecoder().decode(TrainingContent.self, from: v1)
        #expect(legacy.stages == nil)
        #expect(legacy.effectiveStages.map(\.id) == ["wod", "conditioning"])
        #expect(legacy.effectiveStages.first?.timer == .emom(everySeconds: 60, rounds: 10))
        let emptyStages = TrainingContent(strengthAndSkill: legacy.strengthAndSkill, wod: legacy.wod,
            conditioning: legacy.conditioning, stages: [])
        #expect(emptyStages.effectiveStages == legacy.effectiveStages)
    }

    @Test func planSchedulingAndAttachmentsRoundTrip() throws {
        let tomorrow = try CalendarDay(year: 2026, month: 10, day: 1)
        let later = try CalendarDay(year: 2026, month: 10, day: 2)
        let original = Fixture.plan
        let adjusted = RecommendationSet(items: [], insufficient: [], freshness: .current,
            generation: .completed, introduction: "降低今日强度")
        let scheduled = try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: Fixture.day,
            content: original.content, watchSync: .notRequested, recommendations: original.recommendations,
            scheduledDay: tomorrow, whiteboardImages: [ImageID(UUID())],
            boxReference: BoxPlanReference(boxID: "box", boxName: "测试馆", trackName: "晚班", versionNumber: 2,
                shareCode: "ABCDE", revisionNote: "更新重量"), adjustedRecommendations: adjusted)
        #expect(original.effectiveScheduledDay == original.enteredOn)
        let initial = TrainingPreparation(draft: Fixture.draft, pendingPlan: original, queuedPlans: [scheduled])
        let rotated = try roundTrip(initial.selectingPlan(for: tomorrow))
        #expect(rotated.pendingPlan == scheduled)
        #expect(rotated.queuedPlans == [original])
        #expect(rotated.selectingPlan(for: Fixture.day) == initial)
        let unmatched = rotated.selectingPlan(for: later)
        #expect(unmatched.pendingPlan == nil)
        #expect(unmatched.queuedPlans == [original, scheduled])

        let updated = try scheduled.withSyncStatus(.acknowledged(version: scheduled.version), recommendations: adjusted)
        #expect(updated.scheduledDay == tomorrow && updated.whiteboardImages == scheduled.whiteboardImages)
        #expect(updated.boxReference == scheduled.boxReference && updated.adjustedRecommendations == adjusted)
        let v1Plan = try editingJSON(scheduled) { json in
            for key in ["scheduledDay", "whiteboardImages", "boxReference", "adjustedRecommendations"] {
                json.removeValue(forKey: key)
            }
        }
        let old = try JSONDecoder().decode(ConfirmedPlan.self, from: v1Plan)
        #expect(old.scheduledDay == nil && old.whiteboardImages.isEmpty)
        #expect(old.boxReference == nil && old.adjustedRecommendations == nil)
        let v1Preparation = try editingJSON(initial) { $0.removeValue(forKey: "queuedPlans") }
        let oldPreparation = try JSONDecoder().decode(TrainingPreparation.self, from: v1Preparation)
        #expect(oldPreparation.pendingPlan == original && oldPreparation.queuedPlans.isEmpty)

        func library(_ preparation: TrainingPreparation, retired: [RetiredPlan] = []) -> LocalData {
            LocalData(trainings: [], deletedTrainings: [], abilities: Fixture.abilities, personalProfile: Fixture.profile,
                preparation: preparation, retiredPlans: retired, aiConsent: Fixture.consent,
                displayPreferences: DisplayPreferences(weightUnit: .kg))
        }
        let bytes = try BackupService.export(library(TrainingPreparation(draft: nil, pendingPlan: nil, queuedPlans: [updated])))
        let backup = try BackupService.decode(bytes)
        let empty = TrainingPreparation(draft: nil, pendingPlan: nil)
        #expect(try BackupService.merge(backup, into: library(empty)).data.preparation.queuedPlans == [
            updated.withSyncStatus(.notRequested)
        ])
        let retired = RetiredPlan(id: updated.id, version: updated.version, reason: .used)
        #expect(try BackupService.merge(backup, into: library(empty, retired: [retired])).data.preparation.queuedPlans.isEmpty)
    }

    @Test func durationSeparatesTransitionAndPauses() throws {
        let segments = try [
            TimedSegment(part: .wod, interval: Fixture.interval(0, 10), stageID: "a"),
            TimedSegment(part: .wod, interval: Fixture.interval(10, 20), kind: .transition),
            TimedSegment(part: .strengthAndSkill, interval: Fixture.interval(20, 30), stageID: "b"),
            TimedSegment(part: .wod, interval: Fixture.interval(30, 40), stageID: "c"),
        ]
        let pauses = try [ActivePause(interval: Fixture.interval(8, 12)), ActivePause(interval: Fixture.interval(11, 23))]
        let base = try Fixture.training()
        let images = [ImageID(UUID())]
        let snapshot = TrainingStartSnapshot(planID: base.startSnapshot.planID, planVersion: base.startSnapshot.planVersion,
            enteredOn: base.startSnapshot.enteredOn, content: base.startSnapshot.content,
            recommendations: base.startSnapshot.recommendations, whiteboardImages: images)
        let conclusion = TrainingConclusion.ended(at: Fixture.date.addingTimeInterval(40), health: .notRequested)
        let completion = SessionCompletion(id: base.id, startedAt: Fixture.date, snapshot: snapshot,
            segments: segments, pauses: pauses, conclusion: conclusion, rounds: [])
        let record = try roundTrip(completion.makeRecord(heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: base.activeEnergy, notes: base.notes, localSave: .saved, phoneSync: .notRequested))
        #expect(record.whiteboardImages == images)
        #expect(completion.activeWorkoutDuration == 25 && completion.transitionDuration == 0)
        #expect(completion.totalDuration == 25)
        #expect(record.activeWorkoutDuration == 25 && record.transitionDuration == 0)
        let crossBoundary = try ActivePause(interval: Fixture.interval(12, 17))
        let partialPause = SessionCompletion(id: base.id, startedAt: Fixture.date, snapshot: snapshot,
            segments: segments, pauses: [crossBoundary], conclusion: conclusion, rounds: [])
        let partialRecord = try partialPause.makeRecord(heartRate: record.heartRate, activeEnergy: record.activeEnergy,
            notes: record.notes, localSave: .saved, phoneSync: .notRequested)
        #expect(partialPause.activeWorkoutDuration == 30 && partialPause.transitionDuration == 5)
        #expect(partialPause.totalDuration == 35)
        #expect(partialRecord.activeWorkoutDuration == 30 && partialRecord.transitionDuration == 5)
        let review = try TrainingStatistics.review(for: partialRecord, calendar: Calendar(identifier: .gregorian))
        #expect(review.duration == .available(seconds: 30, completeness: .complete))

        let overlapping = try TimedSegment(part: .wod, interval: Fixture.interval(9, 20), kind: .transition)
        let gapped = try TimedSegment(part: .wod, interval: Fixture.interval(11, 20), kind: .transition)
        for invalid in [overlapping, gapped] {
            #expect(throws: ContractError.self) {
                try TrainingRecord(id: base.id, startedAt: Fixture.date, conclusion: conclusion,
                    segments: [segments[0], invalid, segments[2], segments[3]], pauses: [],
                    heartRate: record.heartRate, activeEnergy: record.activeEnergy, startSnapshot: snapshot,
                    notes: record.notes, localSave: .saved, phoneSync: .notRequested)
            }
        }
    }

    @Test func recordDefaultsAndCopies() throws {
        let base = try Fixture.training()
        let v1 = try editingJSON(base) { json in
            for key in ["wodScore", "prHighlights", "whiteboardImages", "heartRateSource", "isFreeWorkout"] {
                json.removeValue(forKey: key)
            }
            var segments = json["segments"] as? [[String: Any]] ?? []
            for index in segments.indices { segments[index].removeValue(forKey: "kind") }
            json["segments"] = segments
        }
        let old = try JSONDecoder().decode(TrainingRecord.self, from: v1)
        #expect(old == base && old.segments.allSatisfy { $0.kind == .active && $0.stageID == nil })
        #expect(old.wodScore == nil && old.prHighlights.isEmpty && old.whiteboardImages.isEmpty)
        #expect(old.heartRateSource == nil && !old.isFreeWorkout)

        let record = try TrainingRecord(id: base.id, startedAt: base.startedAt, conclusion: base.conclusion,
            segments: base.segments, pauses: base.pauses, heartRate: base.heartRate, activeEnergy: base.activeEnergy,
            startSnapshot: base.startSnapshot, notes: base.notes, localSave: base.localSave, phoneSync: base.phoneSync,
            wodScore: WODScore(value: .forTime(seconds: 684), scaling: .rx, rpe: 8, benchmarkID: "test"),
            prHighlights: [PRHighlight(title: "完赛", previousBest: "12:00", newBest: "11:24", deltaText: "-36 秒")],
            whiteboardImages: [ImageID(UUID())], heartRateSource: .bleStrap(name: "测试心率带", batteryPercent: 64),
            isFreeWorkout: true)
        _ = try roundTrip(record)
        let compact = try record.replacingHeartRate(record.heartRate.compacted(summary: .noData,
            completeness: .incomplete, sampleCount: record.heartRate.samples.count))
        #expect(compact.heartRate.isSharded)
        #expect(try compact.replacingHeartRate(record.heartRate) == record)
        let delivered = try record.deliveryCopy(localSave: .saved, phoneSync: .acknowledged)
        #expect(try delivered.deliveryCopy(localSave: record.localSave, phoneSync: record.phoneSync) == record)
        for source in [HeartRateSourceMetadata.appleWatch, .bleStrap(name: "测试心率带", batteryPercent: nil), .none] {
            _ = try roundTrip(source)
        }
    }

    @Test func scoresFormatAndCompareWithinWorkouts() throws {
        func score(_ value: WODScoreValue, scaling: WorkoutScaling = .rx, benchmark: String? = nil) -> WODScore {
            WODScore(value: value, scaling: scaling, benchmarkID: benchmark)
        }
        let amrap = score(.amrap(rounds: 5, extraReps: 8))
        let finished = score(.forTime(seconds: 684))
        let capped = score(.timeCapped(capSeconds: 900, completedReps: 82, remainingNote: "剩 8 次"))
        let emom = score(.emom(completedRounds: 8, totalRounds: 10, peakWeightKg: 52.5))
        #expect(amrap.formattedText == "5 轮 + 8 次 · Rx")
        #expect(finished.formattedText == "11:24 · Rx")
        #expect(capped.formattedText == "CAP 15:00 (82 reps)")
        #expect(emom.formattedText == "8/10 轮 · 52.5 kg · Rx")
        #expect(amrap.isBetter(than: score(.amrap(rounds: 5, extraReps: 7))) == true)
        #expect(amrap.isBetter(than: score(.amrap(rounds: 6, extraReps: 0))) == false)
        #expect(amrap.isBetter(than: score(amrap.value, scaling: .scaled)) == nil)
        #expect(amrap.isBetter(than: score(amrap.value, benchmark: "another")) == nil)
        #expect(finished.isBetter(than: amrap) == nil)
        #expect(finished.isBetter(than: score(.forTime(seconds: 685))) == true)
        #expect(finished.isBetter(than: capped) == true)
        #expect(capped.isBetter(than: finished) == false)
        #expect(capped.isBetter(than: score(.timeCapped(capSeconds: 900, completedReps: 80, remainingNote: nil))) == true)
        #expect(capped.isBetter(than: score(.timeCapped(capSeconds: 600, completedReps: 80, remainingNote: nil))) == nil)
        #expect(emom.isBetter(than: score(.emom(completedRounds: 7, totalRounds: 10, peakWeightKg: 60))) == true)
        #expect(emom.isBetter(than: score(.emom(completedRounds: 8, totalRounds: 10, peakWeightKg: 50))) == true)
        #expect(emom.isBetter(than: score(.emom(completedRounds: 8, totalRounds: 12, peakWeightKg: 50))) == nil)
        for value in [amrap, finished, capped, emom] {
            #expect(value.isBetter(than: value) == false)
            _ = try roundTrip(value)
        }
    }

    @Test func skillTiersBridgeLegacyMastery() throws {
        let v1 = Data(#"{"mastery":"can","level":null}"#.utf8)
        let old = try JSONDecoder().decode(SkillPerformance.self, from: v1)
        #expect(old.tier == nil && old.mastery == .can && old.effectiveTier == .fatigueUnbroken)
        #expect(SkillPerformance(mastery: .cannot, level: nil).effectiveTier == .unmastered)
        #expect(SkillPerformance(mastery: .unknown, level: nil).effectiveTier == .unmastered)
        let single = SkillPerformance(mastery: .can, level: .continuousRepetitions(try RepetitionCount(2)))
        #expect(single.effectiveTier == .singleBreakthrough)
        for (tier, mastery) in zip(SkillMasteryTier.allCases, [SkillMastery.cannot, .cannot, .can, .can]) {
            let value = try roundTrip(SkillPerformance(tier: tier))
            #expect(value.tier == tier && value.effectiveTier == tier && value.mastery == mastery)
        }
    }

    @Test func customMovementsValidateSearchAndMerge() throws {
        let custom = CustomMovementDefinition(id: MovementID(rawValue: "custom.workout-row"), chineseName: "台阶划船",
            englishName: "Platform Row", aliases: ["PLR"], category: "技巧", capability: .skill(preset: nil))
        let duplicate = CustomMovementDefinition(id: custom.id, chineseName: "备份动作名",
            englishName: custom.englishName, category: custom.category, capability: custom.capability)
        let new = CustomMovementDefinition(id: MovementID(rawValue: "custom.other"), chineseName: "新动作",
            englishName: "", aliases: [" "], category: "力量", capability: .strength)
        let catalog = try MovementCatalog(customMovements: [custom])
        #expect(catalog.search("plr").map(\.id) == [custom.id])
        #expect(catalog.search("台阶").map(\.id) == [custom.id])
        #expect(catalog.search("platform row").map(\.id) == [custom.id])
        let oldProfile = try JSONDecoder().decode(AbilityProfile.self,
            from: Data(#"{"records":[],"selections":[],"deletedRecordIDs":[]}"#.utf8))
        #expect(oldProfile.customMovements.isEmpty)

        var editor = try AbilityProfileEditor(catalog: catalog)
        let review = try editor.review(movementID: custom.id, performance: .skill(SkillPerformance(tier: .assisted)),
            performedOn: nil, enteredOn: Fixture.day)
        try editor.confirm(review, makeCurrent: true)
        #expect(editor.profile.customMovements == [custom])
        let restoredEditor = try AbilityProfileEditor(profile: editor.profile, catalog: MovementCatalog())
        #expect(restoredEditor.currentRecordsForRecommendation == [review.record])
        let parser = LocalAbilityTextParser(catalog: try MovementCatalog(customMovements: [custom, new]))
        let parsed = parser.parse([AbilityTextSource(id: "source", text: "PLR 能做；80kg")])
        #expect(parsed.map(\.movementIDs) == [[custom.id], []])
        let incoming = try AbilityProfile(records: [], selections: [], deletedRecordIDs: [], customMovements: [duplicate, new])
        let source = try BackupContents(trainings: [], deletedTrainings: [], abilities: incoming,
            personalProfile: Fixture.profile, pendingPlan: nil, retiredPlans: [])
        let local = LocalData(trainings: [], deletedTrainings: [], abilities: editor.profile, personalProfile: Fixture.profile,
            preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [], aiConsent: Fixture.consent,
            displayPreferences: DisplayPreferences(weightUnit: .kg))
        let merged = try BackupService.merge(roundTrip(BackupFile(contents: source)), into: local)
        #expect(merged.data.abilities.customMovements == [custom, new])
        #expect(merged.data.abilities.records == editor.profile.records)
        #expect(try BackupService.decode(BackupService.export(merged.data)).contents.abilities == merged.data.abilities)

        let content = TrainingContent.fromStages([WorkoutStage(id: "a", title: "Part A", partRole: .wod, text: "PLR")])
        let subject = AdviceSubject(id: "plr", part: .wod, movement: custom.id, original: "PLR")
        let plan = try ConfirmedPlan(id: Fixture.planID, version: Fixture.version, enteredOn: Fixture.day, content: content,
            watchSync: .notRequested, recommendations: Fixture.recommendations, subjects: [subject],
            customMovements: [custom])
        #expect(try roundTrip(plan.withSyncStatus(.acknowledged(version: plan.version))).subjects == [subject])
        #expect(throws: ContractError.self) {
            try ConfirmedPlan(id: Fixture.planID, version: Fixture.version, enteredOn: Fixture.day, content: content,
                watchSync: .notRequested, recommendations: Fixture.recommendations, subjects: [subject])
        }
    }
}
