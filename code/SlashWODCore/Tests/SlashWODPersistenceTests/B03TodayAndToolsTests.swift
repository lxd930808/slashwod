import Foundation
import Testing
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport

@Suite("B03 授权与多日排期") @MainActor struct B03TodayPersistenceTests {
    @Test func plateEditorFollowsAdviceWithoutLosingPendingChanges() throws {
        let rig = try Rig()
        let flow = try rig.capture()
        try flow.restorePendingConnection()
        let original = try #require(flow.pendingPlan)
        let stage = try #require(original.content.effectiveStages.first(where: StagePlates.offersAssistant))
        let item = try #require(StagePlates(stage: stage, bar: .women, targetKg: 75, warmups: 2, compact: true))
        for generation in [RecommendationGeneration.generating, .completed] {
            let updated = try ConfirmedPlan(id: original.id, version: original.version, enteredOn: original.enteredOn,
                content: original.content, watchSync: original.watchSync,
                recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: generation))
            rig.advice.restore(updated, subjects: [])
            flow.refreshConfirmedEffects()
            if generation == .generating {
                #expect(flow.plateSaveState(version: original.version) == .generating)
                #expect(throws: CaptureError.pendingPlanChanged) { try flow.setCoursePlates([item], version: original.version) }
            }
        }
        #expect(flow.plateSaveState(version: original.version) == .ready)
        try flow.setCoursePlates([item], version: original.version)
        #expect(flow.pendingPlan?.coursePlates == [item])
        #expect(flow.pendingPlan?.recommendations.generation == .completed)
        #expect(flow.plateSaveState(version: original.version) == .changed)
    }

    @Test func coursePlateVersionDelivery() throws {
        let rig = try Rig()
        let flow = try rig.capture()
        let original = try #require(flow.pendingPlan)
        let stage = try #require(original.content.effectiveStages.first { $0.partRole == .strengthAndSkill || $0.partRole == .wod })
        let item = try #require(StagePlates(stage: stage, bar: .women, targetKg: 75, warmups: 2))
        try flow.setCoursePlates([item], version: original.version)
        let packet = try #require(rig.transport.submitted.last)
        guard case .plan(let updated) = packet.message.payload else { Issue.record("未发送配重课表"); return }
        #expect(updated.coursePlates == [item])
        #expect(updated.version != original.version)
        #expect(updated.content == original.content)
        #expect(throws: CaptureError.pendingPlanChanged) { try flow.setCoursePlates([], version: original.version) }
        let repository = try PFixture.repository(FaultInjectingDocumentStore(disk: rig.store.disk))
        let reopened = try rig.capture(repository: repository)
        #expect(reopened.pendingPlan?.coursePlates == [item])
        reopened.isTrainingActive = { true }
        #expect(throws: CaptureError.workoutActive) { try reopened.setCoursePlates([], version: updated.version) }
    }

    @Test func quickConsentPersistsOneDecisionAcrossRestarts() throws {
        let rig = try Rig()
        let settings = try rig.settings()
        #expect(settings.needsQuickOnboarding)
        try settings.keepQuickAIOffline()
        let offline = try rig.settings()
        #expect(!offline.isEnabled && !offline.needsQuickOnboarding)
        #expect(offline.consent == SettingsCoordinator.noConsent)
        try offline.enableQuickAI(whiteboardImageUpload: true)
        let enabled = try rig.settings()
        #expect(enabled.isEnabled && !enabled.needsQuickOnboarding)
        #expect(enabled.consent.courseParsing && enabled.consent.abilityParsing && enabled.consent.abilityRecommendations)
        #expect(enabled.consent.whiteboardImageUpload)
        #expect(!enabled.consent.bodyInformation && !enabled.consent.recoveryWording && !enabled.consent.providerModelTraining)
        try enabled.setConsent(.whiteboardImageUpload, to: false)
        #expect(!(try rig.settings()).consent.whiteboardImageUpload)
        #expect(enabled.consent.abilityParsing)
    }

    @Test func futureQueuePersistsAndActivationAloneSendsToWatch() throws {
        let rig = try Rig()
        let today = PFixture.day
        let tomorrow = try CalendarDay(year: 2026, month: 9, day: 21)
        let later = try CalendarDay(year: 2026, month: 9, day: 23)
        let item = try #require(BenchmarkWODCatalog.search("Annie").first)
        let tomorrowPlan = try item.plan(enteredOn: today, scheduledDay: tomorrow)
        let laterPlan = try item.plan(enteredOn: today, scheduledDay: later)
        let flow = try rig.capture()

        _ = try flow.schedule(laterPlan, on: later, today: today)
        _ = try flow.schedule(tomorrowPlan, on: tomorrow, today: today)
        _ = try flow.schedule(tomorrowPlan, on: tomorrow, today: today)
        #expect(flow.queuedPlans.map(\.id) == [tomorrowPlan.id, laterPlan.id])
        #expect(flow.pendingPlan == PFixture.plan && rig.transport.submitted.isEmpty)

        let reopenedRepo = try PFixture.repository(FaultInjectingDocumentStore(disk: rig.store.disk))
        let reopened = try rig.capture(repository: reopenedRepo)
        #expect(reopened.queuedPlan(id: tomorrowPlan.id) == tomorrowPlan)
        #expect(reopened.pendingPlan == PFixture.plan && rig.transport.submitted.isEmpty)

        let current = try reopened.activateQueuedPlan(id: tomorrowPlan.id, today: today)
        #expect(current.id == tomorrowPlan.id && current.version != tomorrowPlan.version)
        #expect(reopened.pendingPlan?.effectiveScheduledDay == today)
        #expect(reopened.queuedPlans.map(\.id) == [PFixture.planID, laterPlan.id])
        #expect(rig.transport.submitted.count == 1)
        try reopened.setSessionCue("本次临场换动作", for: .wod, version: current.version)
        #expect(reopened.pendingPlan?.sessionCues?[.wod] == "本次临场换动作")
        let last = try #require(rig.transport.submitted.last)
        guard case .plan(let sent) = last.message.payload else { Issue.record("应交付课表提示"); return }
        #expect(sent.recommendations.partTexts?[.wod] == "本次临场换动作")
        #expect(reopened.pendingPlan?.recommendations.partTexts?[.wod] == nil)
        #expect(try reopened.activateQueuedPlan(id: tomorrowPlan.id, today: today).version == current.version)
        #expect(rig.transport.submitted.count == 2)
        try reopened.activateQueuedPlan(id: PFixture.planID, today: today)
        #expect(reopened.pendingPlan?.version != PFixture.version)
        #expect(reopened.queuedPlan(id: tomorrowPlan.id)?.sessionCues?[.wod] == "本次临场换动作")
        #expect(rig.transport.submitted.count == 3)
        let activeVersion = try #require(reopened.pendingPlan?.version)
        try reopened.setSessionCue("临场配重 60 kg", for: .strengthAndSkill, version: activeVersion)
        try reopened.setSessionScaling([.strengthAndSkill: "临场 Scaled 双哑铃前蹲"], version: activeVersion)
        #expect(reopened.pendingPlan?.sessionScaling == .scaled)
        #expect(reopened.pendingPlan?.sessionCue(for: .strengthAndSkill) == "临场配重 60 kg\n临场 Scaled 双哑铃前蹲")
        try reopened.setSessionScaling([:], version: activeVersion)
        #expect(reopened.pendingPlan?.sessionCue(for: .strengthAndSkill) == "临场配重 60 kg")
    }

    @Test func manualFutureDraftSurvivesRestartAndConfirmKeepsToday() throws {
        let rig = try Rig()
        let today = PFixture.day
        let later = try CalendarDay(year: 2026, month: 9, day: 23)
        let flow = try rig.capture()
        try flow.begin(on: today, scheduledDay: later)
        try flow.reviewLocalText("For Time\n10 跳箱")
        let reopened = try rig.capture()
        try reopened.resume()
        let plan = try reopened.confirm(today: today)
        #expect(plan.scheduledDay == later)
        #expect(plan.content.effectiveStages.first?.timer == .forTime(capMinutes: nil))
        #expect(reopened.pendingPlan == PFixture.plan && reopened.queuedPlans == [plan])
        #expect(rig.transport.submitted.isEmpty)
        let repeated = try reopened.repeatTraining(PFixture.record(status: .saved), on: today, today: today)
        #expect(repeated.id != PFixture.planID && repeated.content == PFixture.content)
        #expect(reopened.queuedPlans.count == 2 && rig.transport.submitted.count == 1)
    }

    @Test func offlineOCRKeepsAlternateReadingsAvailable() throws {
        let rig = try Rig()
        let flow = try rig.capture()
        try flow.begin(on: PFixture.day)
        try flow.reviewRecognizedText([
            .init(id: "a", occurrence: "one", text: "前蹲 60 kg", unitStatus: .explicitInText),
            .init(id: "b", occurrence: "one", text: "前蹲 80 kg", unitStatus: .explicitInText),
            .init(id: "c", occurrence: "two", text: "划船 500 m", unitStatus: .notApplicable)
        ])
        let candidate = try #require(flow.review?.candidates.first)
        #expect(candidate.sources.map(\.id) == ["a", "b"])
        #expect(flow.review?.reviewedUsingLocalOCR == true)
        try flow.resolve(candidate.id, sourceIDs: ["b"])
        #expect(flow.draft?.content.wod.text.contains("前蹲 80 kg") == true)
        #expect(flow.draft?.content.wod.text.contains("划船 500 m") == true)
        #expect(rig.ai.sentCount == 0 && rig.transport.submitted.isEmpty)
    }

    @Test func authorizationReceiptFailureRollsBackAllPurposes() throws {
        let rig = try Rig()
        let settings = try rig.settings()
        rig.receipt.writes = [.fail]
        #expect(throws: PersistenceError.storageUnavailable) {
            try settings.enableQuickAI(whiteboardImageUpload: true)
        }
        #expect(settings.needsQuickOnboarding && settings.consent == SettingsCoordinator.noConsent)
        #expect(rig.repo.snapshot().contents.aiConsent == SettingsCoordinator.noConsent)
    }

    @Test func lateWatchRecordRetiresOnlyExactQueuedVersion() throws {
        let rig = try Rig()
        let flow = try rig.capture()
        let today = PFixture.day
        let next = try #require(BenchmarkWODCatalog.search("Fran").first).plan(enteredOn: today, scheduledDay: today)
        let activated = try flow.schedule(next, on: today, today: today)
        #expect(flow.queuedPlan(id: PFixture.planID)?.version == PFixture.version)

        let record = try PFixture.record()
        try rig.repo.stage(record)
        #expect(flow.queuedPlan(id: PFixture.planID) != nil)
        try rig.repo.retry(id: record.id)
        #expect(flow.queuedPlan(id: PFixture.planID) == nil)
        #expect(flow.pendingPlan?.version == activated.version)
        #expect(rig.repo.snapshot().contents.retiredPlans.contains {
            $0.id == PFixture.planID && $0.version == PFixture.version && $0.reason == .used
        })
        #expect(throws: CaptureError.unavailablePlan) {
            try flow.activateQueuedPlan(id: PFixture.planID, today: today)
        }
    }

    @Test func removingQueuedPlanPersistsTombstoneAndPreservesPendingPlan() throws {
        let rig = try Rig()
        let flow = try rig.capture()
        let today = PFixture.day
        let tomorrow = try CalendarDay(year: 2026, month: 9, day: 21)
        let later = try CalendarDay(year: 2026, month: 9, day: 23)
        let item = try #require(BenchmarkWODCatalog.search("Annie").first)
        let tomorrowPlan = try item.plan(enteredOn: today, scheduledDay: tomorrow)
        let laterPlan = try item.plan(enteredOn: today, scheduledDay: later)
        _ = try flow.schedule(tomorrowPlan, on: tomorrow, today: today)
        _ = try flow.schedule(laterPlan, on: later, today: today)

        // 仅允许删除排期队列中的课表，不能删除当前激活的今日待练。
        #expect(throws: CaptureError.unavailablePlan) {
            try flow.removeQueuedPlan(id: PFixture.planID)
        }
        #expect(flow.pendingPlan == PFixture.plan && flow.queuedPlans.map(\.id) == [tomorrowPlan.id, laterPlan.id])

        // 训练进行中禁止修改排期队列。
        flow.isTrainingActive = { true }
        #expect(throws: CaptureError.workoutActive) {
            try flow.removeQueuedPlan(id: tomorrowPlan.id)
        }
        flow.isTrainingActive = { false }
        #expect(flow.queuedPlans.map(\.id) == [tomorrowPlan.id, laterPlan.id])

        // 持久化失败时不丢弃原排期。
        rig.store.writes = [.fail]
        #expect(throws: PersistenceError.storageUnavailable) {
            try flow.removeQueuedPlan(id: tomorrowPlan.id)
        }
        #expect(flow.queuedPlans.map(\.id) == [tomorrowPlan.id, laterPlan.id])

        // 正常删除排期队列项：记录墓碑、不发 Watch 消息、重启后仍保持删除。
        try flow.removeQueuedPlan(id: tomorrowPlan.id)
        #expect(flow.pendingPlan == PFixture.plan)
        #expect(flow.queuedPlans.map(\.id) == [laterPlan.id])
        #expect(rig.transport.submitted.isEmpty)
        #expect(rig.repo.snapshot().contents.retiredPlans.contains {
            $0.id == tomorrowPlan.id && $0.version == tomorrowPlan.version && $0.reason == .deleted
        })
        #expect(throws: CaptureError.unavailablePlan) {
            try flow.removeQueuedPlan(id: tomorrowPlan.id)
        }

        let reopenedRepo = try PFixture.repository(FaultInjectingDocumentStore(disk: rig.store.disk))
        let reopened = try rig.capture(repository: reopenedRepo)
        #expect(reopened.pendingPlan == PFixture.plan)
        #expect(reopened.queuedPlans.map(\.id) == [laterPlan.id])
        #expect(reopenedRepo.snapshot().contents.retiredPlans.contains {
            $0.id == tomorrowPlan.id && $0.reason == .deleted
        })
    }

    @MainActor private final class Rig {
        let store = PFixture.fake()
        let receipt = PFixture.fake()
        let repo: LocalTrainingRepository
        let transport = DeterministicSyncTransport(channel: .preparation)
        let files: LocalDraftFiles
        let ai: FakeAIGateway
        let advice: AdviceCoordinator

        init() throws {
            repo = try PFixture.repository(store)
            try repo.savePreparation(.init(draft: nil, pendingPlan: PFixture.plan), retiredPlans: [])
            files = try LocalDraftFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            let grant = AIConsentGrant(service: .deepseek, consent: SettingsCoordinator.noConsent)
            ai = FakeAIGateway(enabled: false, grant: grant)
            advice = AdviceCoordinator(gateway: ai.gateway, grant: grant, recommendationRevocation: .discardInFlight,
                abilities: PFixture.initial.abilities, profile: PFixture.initial.personalProfile)
        }

        func capture(repository: LocalTrainingRepository? = nil) throws -> CaptureCoordinator {
            CaptureCoordinator(repository: repository ?? repo, files: files, gateway: ai.gateway, transport: transport, advice: advice)
        }

        func settings() throws -> SettingsCoordinator {
            try SettingsCoordinator(repository: repo, receiptStore: receipt, service: .deepseek, advice: advice,
                recommendationRevocation: .discardInFlight, didChangeAdvice: {}, didImport: {})
        }
    }
}
