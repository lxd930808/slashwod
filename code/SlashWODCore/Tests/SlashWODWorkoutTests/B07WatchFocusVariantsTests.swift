import Foundation
import SlashWODConnectivity
import SlashWODCore
import SlashWODPersistenceTestSupport
@testable import SlashWODUI
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SwiftUI
import Testing

@Suite("B07 Watch 赛制、Split 和心率区间")
struct B07WatchFocusVariantsTests {
    struct Boundary: Sendable {
        let spec: StageTimerSpec
        let before: TimeInterval
        let after: TimeInterval
        let remaining: TimeInterval
        let progress: Double
        let round: Int?
        let interval: LiveStageTimer.Interval?
        let cue: LiveStageTimer.Cue
    }

    @Test("跨暂停的有效时间驱动赛制、进度和一次性触感", arguments: [
        Boundary(spec: .amrap(minutes: 2), before: 109, after: 110.25, remaining: 10,
                 progress: 110.25 / 120, round: nil, interval: nil, cue: .finalCountdown(10)),
        Boundary(spec: .forTime(capMinutes: 2), before: 109, after: 110, remaining: 10,
                 progress: 110.0 / 120, round: nil, interval: nil, cue: .capWarning),
        Boundary(spec: .emom(everySeconds: 60, rounds: 5), before: 59.5, after: 60, remaining: 60,
                 progress: 0.2, round: 2, interval: nil, cue: .intervalStart(2)),
        Boundary(spec: .emom(everySeconds: 120, rounds: 6), before: 119.5, after: 120, remaining: 120,
                 progress: 1.0 / 6, round: 2, interval: nil, cue: .intervalStart(2)),
        Boundary(spec: .tabata(workSeconds: 20, restSeconds: 10, rounds: 8), before: 19, after: 20, remaining: 10,
                 progress: 1.0 / 12, round: 1, interval: .rest, cue: .tabataRest(1)),
        Boundary(spec: .tabata(workSeconds: 20, restSeconds: 10, rounds: 8), before: 29, after: 30, remaining: 20,
                 progress: 0.125, round: 2, interval: .work, cue: .intervalStart(2))
    ])
    func timerAcrossPause(_ boundary: Boundary) throws {
        var state = TrainingSessionState(plan: try plan([.init(id: "wod", title: "WOD", partRole: .wod, text: "Row",
                                                               timer: boundary.spec)]))
        func advance(_ event: SessionEvent, at seconds: TimeInterval) throws {
            state = try TrainingSessionStateMachine.reduce(state, event: event, at: date(seconds)).state
        }
        try advance(.command(.start(id: .init(UUID()), authorization: .ready), source: .watch), at: 0)
        try advance(.command(.pause, source: .watch), at: boundary.before)
        try advance(.checkpoint, at: boundary.before + 30)
        let paused = try #require(state.liveStageTimer)
        #expect(paused.elapsed == boundary.before)
        #expect(paused.feedback(after: boundary.before) == nil)
        try advance(.command(.resume, source: .watch), at: boundary.before + 42)
        #expect(state.liveStageTimer == paused)
        try advance(.checkpoint, at: boundary.after + 42)
        let timer = try #require(state.liveStageTimer)
        #expect(timer.elapsed == boundary.after)
        #expect(timer.remainingSeconds == boundary.remaining)
        #expect(timer.round == boundary.round)
        #expect(timer.interval == boundary.interval)
        #expect(abs((timer.progress ?? -1) - boundary.progress) < 0.00001)
        #expect(timer.feedback(after: paused.elapsed) == boundary.cue)
        #expect(timer.feedback(after: timer.elapsed) == nil)
    }

    @Test("倒数每秒、整点、关门和迟到的提醒边界")
    func timerEndpoints() {
        let amrap = StageTimerSpec.amrap(minutes: 1)
        for remaining in (1...10).reversed() {
            let second = Double(60 - remaining)
            #expect(LiveStageTimer(spec: amrap, elapsed: second).feedback(after: second - 1) == .finalCountdown(remaining))
        }
        let cap = LiveStageTimer(spec: .forTime(capMinutes: 1), elapsed: 60)
        #expect(cap.isFinished && cap.remainingSeconds == 0 && cap.progress == 1)
        #expect(cap.feedback(after: 59.5) == .finished)
        let afterCap = LiveStageTimer(spec: .forTime(capMinutes: 1), elapsed: 65)
        #expect(afterCap.elapsed == 65 && afterCap.remainingSeconds == 0 && afterCap.feedback(after: 59) == nil)
        let emom = StageTimerSpec.emom(everySeconds: 120, rounds: 6)
        #expect(LiveStageTimer(spec: emom, elapsed: 0).feedback(after: nil) == .intervalStart(1))
        #expect(LiveStageTimer(spec: emom, elapsed: 408).remainingSeconds == 72)
        let end = LiveStageTimer(spec: emom, elapsed: 720)
        #expect(end.round == 6 && end.rounds == 6 && end.remainingSeconds == 0 && end.progress == 1)
        #expect(end.feedback(after: 719) == .finished)
        let tabataEnd = LiveStageTimer(spec: .tabata(workSeconds: 20, restSeconds: 10, rounds: 8), elapsed: 240)
        #expect(tabataEnd.isFinished && tabataEnd.interval == nil && tabataEnd.round == 8)
        #expect(tabataEnd.feedback(after: 239) == .finished)
        for spec in [StageTimerSpec.free, .forTime(capMinutes: nil), .emom(everySeconds: 0, rounds: 3)] {
            let timer = LiveStageTimer(spec: spec, elapsed: 122)
            #expect(timer.elapsed == 122 && timer.remainingSeconds == nil && timer.progress == nil)
            #expect(timer.feedback(after: 121) == nil)
        }
    }

    @Test("最近一轮净耗时及相对上一轮的 +6s 和 -3s")
    func lapSplits() throws {
        let segment = OpenSessionSegment(part: .wod, startedAt: date(20), stageID: "b")
        let pauses = [ActivePause(interval: try RecordedInterval(start: date(40), end: date(60))),
                      ActivePause(interval: try RecordedInterval(start: date(170), end: date(180)))]
        let first = TrainingRound(part: .wod, timestamp: date(152), stageID: "b")
        let second = TrainingRound(part: .wod, timestamp: date(280), stageID: "b")
        let third = TrainingRound(part: .wod, timestamp: date(395), stageID: "b")
        let unrelated = TrainingRound(part: .wod, timestamp: date(350), stageID: "c")
        func split(_ rounds: [TrainingRound], through end: Double = 450) -> LiveLapSplit? {
            LiveLapSplit(rounds: rounds, segment: segment, through: date(end), pauses: pauses)
        }
        #expect(split([unrelated]) == nil)
        #expect(split([first])?.seconds == 112 && split([first])?.delta == nil)
        #expect(split([first, second, unrelated, third], through: 300)?.seconds == 118)
        #expect(split([first, second])?.delta == 6)
        #expect(split([first, second, unrelated, third])?.seconds == 115)
        #expect(split([first, second, unrelated, third])?.delta == -3)
    }

    @Test("心率各区间边界、语义色、个人最大心率和默认值")
    func heartRateZones() throws {
        let maximum = try HeartRateValue(200)
        let cases: [(Double, LiveHeartRateZone)] = [
            (70, .one), (119.99, .one), (120, .two), (139.99, .two), (140, .three),
            (159.99, .three), (160, .four), (179.99, .four), (180, .five), (205, .five)
        ]
        for (bpm, zone) in cases {
            #expect(LiveHeartRateZone(bpm: bpm, maximum: maximum) == zone)
        }
        #expect(Set(LiveHeartRateZone.allCases.map(\.color)).count == 5)
        #expect(LiveHeartRateZone(bpm: 171, maximum: nil) == .five)
        #expect(LiveHeartRateZone(bpm: nil, maximum: maximum) == nil)
        #expect(LiveHeartRateZone(bpm: 0, maximum: nil) == nil)
        let profile = PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil,
                                      bodyWeight: nil, manualMaximumHeartRate: maximum)
        #expect(LiveHeartRateZone.reference(profile: profile, records: [], at: date(0), calendar: .current) == maximum)
    }

    @Test("配对课表传输可携带参考最大心率，旧信封仍能解码")
    @MainActor func pairedMaximumHeartRate() async throws {
        let course = try plan([.init(id: "wod", title: "WOD", partRole: .wod, text: "Row")])
        let packet = SyncPacket(channel: .preparation, sequence: 1,
            message: try DeviceMessage(id: .init(UUID()), sessionID: .init(UUID()),
                planVersion: course.version, payload: .plan(course)))
        let maximum = try HeartRateValue(202)
        let order = try PhonePlanConfirmationOrder(store: FaultInjectingDocumentStore(disk: .init()))
        let envelope = try order.transfer(packet, currentPlan: course, maximumHeartRate: maximum)
        let store = FaultInjectingDocumentStore(disk: .init())
        let inbox = FaultInjectingDocumentStore(disk: .init())
        let watch = try WatchPlanPreparation(store: store, inboxStore: { _ in inbox })
        _ = try await watch.receive(envelope)
        let restored = try WatchPlanPreparation(store: store, inboxStore: { _ in inbox })
        #expect(restored.current?.maximumHeartRate == maximum)

        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? [String: Any])
        legacy.removeValue(forKey: "maximumHeartRate")
        let decoded = try JSONDecoder().decode(ConfirmedPlanTransfer.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.packet == packet && decoded.maximumHeartRate == nil)
    }
}

@MainActor @Suite("B07 Watch 中页")
struct B07WatchFocusViewTests {
    @Test("E2MOM 完成按组记录，暂停期间冻结，开表后可完成下一组")
    func strengthSetWorkflow() async throws {
        let rig = try Rig()
        try await rig.start()
        #expect(rig.view.focusMode == .strength && rig.view.focusStrengthTarget?.text == "82.5 kg")
        #expect(rig.view.strengthSets?.number == 1 && rig.view.strengthSets?.total == 6)
        try rig.checkpoint(46)
        let previousRate = try HeartRateSample(timestamp: date(46), beatsPerMinute: 174)
        rig.device.emit(.heartRate(previousRate))
        #expect(rig.view.focusHeartRate == previousRate)
        try await rig.command(.completeStrengthSet, at: 48)
        #expect(rig.view.focusHeartRate == nil)
        try rig.checkpoint(48.5)
        let recoveryRate = try HeartRateSample(timestamp: date(48.5), beatsPerMinute: 150)
        rig.device.emit(.heartRate(recoveryRate))
        #expect(rig.view.focusHeartRate == recoveryRate)
        #expect(rig.view.strengthSets?.resting == true && rig.view.focusTimer?.remainingSeconds == 72)
        await #expect(throws: SessionRejection.strengthSetUnavailable) {
            try await rig.command(.completeStrengthSet, at: 49)
        }
        try await rig.command(.pause, at: 58)
        try rig.checkpoint(100)
        #expect(rig.view.focusTimer?.remainingSeconds == 62 && rig.view.strengthSets?.canComplete == false)
        try await rig.command(.resume, at: 118)
        try rig.checkpoint(180)
        #expect(rig.view.strengthSets?.number == 2 && rig.view.strengthSets?.canComplete == true)
        try await rig.command(.completeStrengthSet, at: 181)
        #expect(rig.view.state.rounds.isEmpty)
        let journal = try #require(try rig.store.load())
        #expect(try journal.replay() == rig.controller.state)
        try await rig.command(.finishCurrentStageAndEnterTransition, at: 185)
        #expect(rig.view.screen == .transition)
        try await rig.command(.startNextActiveSegment, at: 190)
        #expect(rig.view.focusMode == .wod && rig.view.lapSplit == nil)
    }

    @Test("无赛制定时力量组完成后开始 90 秒有效休息")
    func untimedStrengthRest() async throws {
        let rig = try Rig(strength: .free)
        try await rig.start()
        try await rig.command(.completeStrengthSet, at: 30)
        #expect(rig.view.strengthSets?.rest?.remainingSeconds == 90)
        try await rig.command(.pause, at: 60)
        try await rig.command(.resume, at: 120)
        try rig.checkpoint(179)
        #expect(rig.view.strengthSets?.rest?.remainingSeconds == 1)
        try rig.checkpoint(180)
        #expect(rig.view.strengthSets?.rest?.feedback(after: 89) == .finished)
        #expect(rig.view.strengthSets?.number == 2 && rig.view.strengthSets?.canComplete == true)
    }

    @Test("整点暂停不重复震动，恢复时发出跨越的提醒")
    func stageFeedbackCursor() async throws {
        let rig = try Rig()
        var cursor = LiveStageFeedbackCursor()
        try await rig.start()
        #expect(cursor.update(using: rig.view.state, canPlay: true) == .intervalStart(1))
        try rig.checkpoint(119)
        #expect(cursor.update(using: rig.view.state, canPlay: true) == nil)
        try await rig.command(.pause, at: 120)
        try rig.checkpoint(180)
        #expect(cursor.update(using: rig.view.state, canPlay: true) == nil)
        try await rig.command(.resume, at: 200)
        #expect(cursor.update(using: rig.view.state, canPlay: true) == .intervalStart(2))
        #expect(cursor.update(using: rig.view.state, canPlay: true) == nil)
        #expect(cursor.update(using: rig.view.state, canPlay: false) == nil)
        #expect(cursor.update(using: rig.view.state, canPlay: true) == nil)
    }

    @Test("课表休息长度从完成本组起算，组数完成后停止接收")
    func prescribedStrengthRest() async throws {
        let rig = try Rig(strength: .restCountdown(seconds: 60), strengthText: "2 组 × 3 次前蹲")
        var cursor = LiveStageFeedbackCursor()
        try await rig.start()
        #expect(cursor.update(using: rig.view.state, canPlay: true) == nil)
        try rig.checkpoint(60)
        #expect(cursor.update(using: rig.view.state, canPlay: true) == nil)
        try await rig.command(.completeStrengthSet, at: 70)
        #expect(rig.view.strengthSets?.rest?.remainingSeconds == 60)
        #expect(cursor.update(using: rig.view.state, canPlay: true) == nil)
        try rig.checkpoint(130)
        #expect(cursor.update(using: rig.view.state, canPlay: true) == .finished)
        #expect(cursor.update(using: rig.view.state, canPlay: true) == nil)
        #expect(rig.view.strengthSets?.number == 2 && rig.view.strengthSets?.total == 2)
        try await rig.command(.completeStrengthSet, at: 135)
        try rig.checkpoint(195)
        #expect(rig.view.strengthSets?.number == 2 && !rig.view.canCompleteStrengthSet)
    }

    @Test("力量角色上的 AMRAP 与 For Time 仍呈现 WOD 计轮")
    func strengthRoleWithCompetitionTimer() {
        for timer in [StageTimerSpec.amrap(minutes: 5), .forTime(capMinutes: 10)] {
            #expect(LiveFocusMode(isFreeWorkout: false, part: .strengthAndSkill, timer: timer) == .wod)
        }
    }

    #if os(macOS)
    @Test("中页 WOD、E2MOM 与自由分段的状态切换和离屏渲染",
          arguments: [DynamicTypeSize.large, .accessibility3])
    func focusRenders(_ textSize: DynamicTypeSize) async throws {
        func render(_ presentation: WatchWorkoutPresentation) throws {
            let view = WatchWorkoutView(presentation: presentation, command: { _ in }, start: {}, checkSync: {},
                continueInterrupted: {}, retrySave: {}, requestAuthorization: {})
                .frame(width: 170)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, textSize)
            let bitmap = try #require(ImageRenderer(content: view).cgImage)
            #expect(bitmap.width == 170 && bitmap.height >= 130)
        }

        let rig = try Rig()
        try await rig.start()
        try await rig.command(.completeStrengthSet, at: 48)
        #expect(rig.view.focusMode == .strength)
        try render(rig.view)
        try await rig.command(.advanceStage("wod"), at: 70)
        try await rig.command(.countRound, at: 182)
        try await rig.command(.countRound, at: 300)
        let sample = try HeartRateSample(timestamp: date(300), beatsPerMinute: 174)
        rig.device.emit(.heartRate(sample))
        #expect(rig.view.focusMode == .wod && rig.view.lapSplit?.delta == 6)
        #expect(rig.view.focusHeartRateZone == .five)
        try render(rig.view)
        try rig.checkpoint(316)
        #expect(rig.view.focusHeartRate == nil && rig.view.focusHeartRateZone == nil)
        try await rig.command(.undoLastRound, at: 317)
        #expect(rig.view.lapSplit?.seconds == 112 && rig.view.lapSplit?.delta == nil)

        let free = try Rig(free: true)
        try await free.start()
        try await free.command(.countRound, at: 20)
        #expect(free.view.focusMode == .free && free.view.state.currentRoundCount == 1)
        try render(free.view)
        try await free.command(.startNextActiveSegment, at: 30)
        try free.checkpoint(42)
        #expect(free.view.focusMode == .free && free.view.currentStageID == "2")
        #expect(free.view.state.currentRoundCount == 0 && free.view.totalDuration == 42)
        #expect(free.view.focusTimer?.elapsed == 12)
        try render(free.view)
    }
    #endif
}

private func date(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: 1_790_000_000 + seconds)
}

private func plan(_ stages: [WorkoutStage]) throws -> ConfirmedPlan {
    let version = PlanVersionID(UUID())
    return try ConfirmedPlan(id: PlanID(UUID()), version: version, enteredOn: CalendarDay(year: 2026, month: 9, day: 1),
        content: .fromStages(stages), watchSync: .acknowledged(version: version),
        recommendations: .init(items: [], insufficient: [], freshness: .current,
            generation: .completed, partTexts: .init(strengthAndSkill: "建议这次用 82.5 kg")))
}

@MainActor private final class Rig {
    let controller: WorkoutController
    let device = FakeWorkoutDevice()
    let store: WorkoutJournalStore
    let id = SessionID(UUID())
    let course: ConfirmedPlan

    init(free: Bool = false, strength: StageTimerSpec = .emom(everySeconds: 120, rounds: 6),
         strengthText: String = "2 前蹲 85 kg") throws {
        course = try free ? .freeWorkout(on: CalendarDay(year: 2026, month: 9, day: 1)) : plan([
            WorkoutStage(id: "strength", title: "力量", partRole: .strengthAndSkill, text: strengthText, timer: strength),
            WorkoutStage(id: "wod", title: "WOD", partRole: .wod, text: "Row\n10 TTB\n8 Thrusters (35 kg)",
                         timer: .amrap(minutes: 12))
        ])
        store = try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init()))
        controller = try WorkoutController(plan: course, device: device, store: store)
    }

    var view: WatchWorkoutPresentation { WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: true) }
    func start() async throws { try await controller.start(id: id, at: date(0)) }

    func command(_ command: WatchWorkoutCommand, at seconds: TimeInterval) async throws {
        prove(seconds)
        try await command.perform(on: controller, at: date(seconds))
    }

    func checkpoint(_ seconds: TimeInterval) throws {
        prove(seconds)
        try controller.checkpoint(at: date(seconds))
    }

    private func prove(_ seconds: TimeInterval) {
        device.proof = WorkoutEvidence(identity: .init(id: id, version: course.version, startedAt: date(0)),
            timing: controller.state.timing, through: date(seconds))
    }
}
