import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
@testable import SlashWODUI
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SwiftUI
import Testing

@MainActor private final class B06Clock {
    var now = Date(timeIntervalSince1970: 1_790_000_000)
}

@MainActor private final class B06Feedback: WorkoutRestFeedback {
    private(set) var alerts = 0
    func restTimerDidExpire() { alerts += 1 }
}

@MainActor private final class B06Rig {
    static let start = Date(timeIntervalSince1970: 1_790_000_000)
    let id = SessionID(UUID())
    let plan: ConfirmedPlan
    let device = FakeWorkoutDevice()
    let disk = FaultInjectingDocumentStore.Disk()
    let clock = B06Clock()
    let feedback = B06Feedback()
    let repository: LocalTrainingRepository
    let controller: WorkoutController

    init(free: Bool = false, plates: Bool = false) throws {
        let day = try CalendarDay(year: 2026, month: 9, day: 1)
        let version = PlanVersionID(UUID())
        if free {
            plan = try .freeWorkout(on: day)
        } else {
            let content = TrainingContent.fromStages([
                    WorkoutStage(id: "a", title: "Part A · Clean", partRole: .strengthAndSkill, text: "E2MOM × 6\n2 Cleans"),
                    WorkoutStage(id: "b", title: "Part B · WOD", partRole: .wod, text: "12' AMRAP\nRow and thrusters"),
                    WorkoutStage(id: "c", title: "Part C · WOD", partRole: .wod, text: "For Time\nBurpees"),
                    WorkoutStage(id: "d", title: "Part D · Core", partRole: .conditioning, text: "3 Sets\n15 Sit-ups")
                ])
            let items = plates ? [try #require(StagePlates(stage: content.effectiveStages[0], bar: .men, targetKg: 100, warmups: 3))] : nil
            plan = try ConfirmedPlan(id: PlanID(UUID()), version: version, enteredOn: day, content: content,
                watchSync: .acknowledged(version: version),
                recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current,
                    generation: .completed, partTexts: .init(wod: "划船配速 2:05，火箭推下调至 35 kg")), coursePlates: items)
        }
        repository = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: .init()), initialData: WFixture.initial)
        controller = try WorkoutController(plan: plan, device: device,
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: disk)),
            repository: repository, routinePersistInterval: 5, restFeedback: feedback, clock: { [clock] in clock.now })
    }

    var presentation: WatchWorkoutPresentation {
        WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: !plan.isFreeWorkout)
    }
    func date(_ seconds: Double) -> Date { Self.start.addingTimeInterval(seconds) }
    func start() async throws { try await controller.start(id: id, at: Self.start) }
    func command(_ command: WatchWorkoutCommand, at seconds: Double) async throws {
        prove(seconds)
        try await command.perform(on: controller, at: date(seconds))
    }
    func prove(_ seconds: Double) {
        clock.now = date(seconds)
        device.proof = WorkoutEvidence(identity: WorkoutIdentity(id: id, version: plan.version, startedAt: Self.start),
            timing: controller.state.timing, through: clock.now)
    }
    func reload() throws -> WorkoutJournal {
        try #require(try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: disk)).load())
    }
}

@MainActor @Suite("B06 Watch 会话和界面")
struct B06WatchFreeAndTransitionTests {
    @Test("配重操作离线落盘，重放保持进度且不记正式组")
    func plateJournal() async throws {
        let rig = try B06Rig(plates: true)
        try await rig.start()
        let guide = try #require(rig.presentation.state.plateGuide)
        #expect(!rig.presentation.canCompleteStrengthSet)
        try await rig.command(.plateStep(guide.command(.next)), at: 3)
        let restored = try rig.reload().replay()
        #expect(restored.plateGuide == rig.presentation.state.plateGuide)
        #expect(restored.plateGuide?.change.after.totalKg == 60)
        #expect(restored.lastStrengthSetCompletedAt == nil)
    }

    @Test("未同步有自由开练入口，真实同步窗口内暂停两个开练入口")
    func freeEntryAndSyncGate() throws {
        let home = WatchWorkoutPresentation(controller: nil, hasPreparedIdentity: false, authorization: .available)
        #expect(home.screen == .blocked && home.canStartFree && !home.canStart)
        let r = try B06Rig()
        #expect(r.presentation.screen == .start && r.presentation.canStart && r.presentation.canStartFree)
        #expect(r.presentation.state.availableStages.compactMap(\.timer?.todayLabel) == ["E2MOM × 6", "12′ AMRAP", "For Time"])
        let syncing = WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: true, isSynchronizing: true)
        let pending = WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: false, hasNewerPreparation: true)
        let countdown = WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: true, isStarting: true, startCountdown: 2)
        #expect(syncing.screen == .syncing && !syncing.canStartFree && !syncing.canStart)
        #expect(pending.screen == .syncing && !pending.canStartFree)
        #expect(countdown.screen == .start && countdown.isProcessing && countdown.startCountdown == 2 && !countdown.canStartFree)
    }

    @Test("自由训练走同一个设备记录会话，关闭后可从本机日志重放")
    func freeWorkoutPersists() async throws {
        let r = try B06Rig(free: true)
        try await r.start()
        try await r.command(.switchPart, at: 10)
        try await r.command(.startNextActiveSegment, at: 25)
        try await r.command(.requestEnd, at: 29)
        try await r.command(.confirmEnd, at: 30)
        let record = try #require(try r.controller.completedRecord())
        #expect(record.isFreeWorkout)
        #expect(try r.repository.durableRecord(id: r.id)?.localSave == .saved)
        #expect(record.segments.map(\.stageID) == ["1", "2", "3"])
        #expect(record.activeWorkoutDuration == 30)
        #expect(r.device.effects == [.begin(WorkoutIdentity(id: r.id, version: r.plan.version, startedAt: B06Rig.start), .conditioning), .end])
        #expect(try r.reload().replay() == r.controller.state)
    }

    @Test("同类阶段可连续开练，拍表时的可用样本持久化，过渡读数独立")
    func transitionAndRecoverySample() async throws {
        let r = try B06Rig()
        try await r.command(.selectStartStage("b"), at: 0)
        try await r.start()
        try await r.command(.countRound, at: 30)
        let before = try HeartRateSample(timestamp: r.date(59), beatsPerMinute: 178)
        r.device.emit(.heartRate(before))
        try await r.command(.finishCurrentStageAndEnterTransition, at: 60)
        #expect(r.presentation.screen == .transition && !r.presentation.usesLivePages)
        #expect(r.presentation.lockedHeartRate == before && r.presentation.recoveryHeartRate == nil)
        #expect(r.presentation.lockedStage.map { r.presentation.roundCount(in: $0) } == 1)
        #expect(r.presentation.nextStage?.id == "c" && r.presentation.transitionDuration == 0)
        if case .finishCurrentStageAndEnterTransition(let saved)? = try r.reload().entries.last?.input {
            #expect(saved == before)
        } else { Issue.record("拍表日志未持久化") }

        let after = try HeartRateSample(timestamp: r.date(85), beatsPerMinute: 134)
        r.device.emit(.heartRate(after))
        r.prove(90)
        try r.controller.checkpoint(at: r.date(90))
        #expect(r.presentation.recoveryHeartRate == after && r.presentation.transitionDuration == 30)
        try await r.command(.requestEnd, at: 91)
        #expect(r.presentation.screen == .end && r.presentation.activeDuration == 60)
        try await r.command(.cancelEnd, at: 92)
        #expect(r.presentation.screen == .transition)
        try await r.command(.startNextActiveSegment, at: 180)
        #expect(r.presentation.screen == .live && r.presentation.usesLivePages)
        #expect(r.presentation.currentStageID == "c" && r.controller.state.currentRoundCount == 0)
        #expect(r.controller.state.closedSegments.map(\.kind) == [.active, .transition])
        try await r.command(.requestEnd, at: 200)
        try await r.command(.confirmEnd, at: 210)
        let record = try #require(try r.controller.completedRecord())
        #expect(record.activeWorkoutDuration == 90 && record.transitionDuration == 120)
    }

    @Test("组间倒计时可替换和取消，到期回调只触发一次", arguments: WorkoutRestPreset.allCases)
    func restTimer(_ preset: WorkoutRestPreset) async throws {
        let r = try B06Rig()
        try await r.start()
        try await r.command(.startRestTimer(.seconds120), at: 5)
        let prior = r.presentation
        try await r.command(.startRestTimer(preset), at: 6)
        let end = 6 + Double(preset.rawValue)
        #expect(r.controller.restTimerEndAt == r.date(end))
        #expect(r.presentation != prior)
        r.prove(end - 1)
        r.controller.checkRestTimer()
        #expect(r.feedback.alerts == 0)
        r.prove(end)
        r.controller.checkRestTimer()
        r.controller.checkRestTimer()
        #expect(r.controller.restTimerEndAt == nil && r.feedback.alerts == 1)
        try await r.command(.startRestTimer(preset), at: end + 1)
        try await r.command(.cancelRestTimer, at: end + 2)
        r.prove(end + 130)
        r.controller.checkRestTimer()
        #expect(r.feedback.alerts == 1 && r.controller.restTimerEndAt == nil)
    }

    @Test("旧日志缺省字段和旧输入仍可重放，新手表命令可往返")
    func decodesOldJSON() async throws {
        let r = try B06Rig()
        try await r.start()
        try await r.command(.switchPart, at: 15)
        let data = try JSONEncoder().encode(r.controller.journal)
        var document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var oldPlan = try #require(document["plan"] as? [String: Any])
        oldPlan.removeValue(forKey: "isFreeWorkout")
        document["plan"] = oldPlan
        let journal = try JSONDecoder().decode(WorkoutJournal.self, from: JSONSerialization.data(withJSONObject: document))
        #expect(try journal.replay() == r.controller.state)
        #expect(try JSONDecoder().decode(WorkoutInput.self, from: Data(#"{"pause":{}}"#.utf8)) == .pause)
        let command = WatchWorkoutCommand.resumeFromTransition(to: .conditioning)
        #expect(try JSONDecoder().decode(WatchWorkoutCommand.self, from: JSONEncoder().encode(command)) == command)
    }

    #if os(macOS)
    @Test("首屏、左右实练页、过渡与结束在 Watch 宽度下可以离屏渲染",
          arguments: [DynamicTypeSize.large, .accessibility3])
    func renderWatchViews(_ size: DynamicTypeSize) async throws {
        func screen(_ presentation: WatchWorkoutPresentation) -> WatchWorkoutView {
            WatchWorkoutView(presentation: presentation, command: { _ in }, start: {}, checkSync: {},
                continueInterrupted: {}, retrySave: {}, requestAuthorization: {}, startFree: {})
        }
        func render(_ view: some View) throws {
            let content = view.frame(width: 170).environment(\.dynamicTypeSize, size)
                .background(SlashWODColor.watchBackground.color(for: .dark))
            let image = try #require(ImageRenderer(content: content).cgImage)
            #expect(image.width == 170 && image.height > 0)
        }

        let r = try B06Rig()
        try render(screen(.init(controller: nil, hasPreparedIdentity: false, authorization: .available)))
        try render(screen(r.presentation))
        try await r.command(.selectStartStage("b"), at: 0)
        try await r.start()
        try await r.command(.startRestTimer(.seconds90), at: 1)
        for page in WatchWorkoutPresentation.LivePage.allCases {
            try render(screen(r.presentation).livePageContent(page))
        }
        try await r.command(.finishCurrentStageAndEnterTransition, at: 60)
        try render(screen(r.presentation))
        try await r.command(.requestEnd, at: 70)
        try render(screen(r.presentation))
    }
    #endif
}
