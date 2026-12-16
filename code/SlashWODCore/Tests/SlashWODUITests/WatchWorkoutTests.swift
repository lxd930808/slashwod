import Foundation
import SlashWODCore
import SlashWODUI
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SlashWODPersistenceTestSupport
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#endif

@MainActor private final class WatchUIRig {
    let disk = FaultInjectingDocumentStore.Disk()
    let device = FakeWorkoutDevice()
    let plan: ConfirmedPlan
    let id = SessionID(UUID())
    var controller: WorkoutController
    static func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + seconds) }
    init(sync: PlanSyncStatus? = nil, emptyFirst: Bool = false, emptyAll: Bool = false) throws {
        let version = PlanVersionID(UUID())
        let section = TrainingSection(text: "虚构课表 5 × 5", unitStatus: .unspecified)
        let empty = TrainingSection(text: " \n ", unitStatus: .notApplicable)
        plan = try ConfirmedPlan(id: PlanID(UUID()), version: version,
            enteredOn: CalendarDay(year: 2026, month: 9, day: 21),
            content: TrainingContent(strengthAndSkill: emptyFirst || emptyAll ? empty : section,
                wod: emptyAll ? empty : section, conditioning: emptyAll ? empty : section),
            watchSync: sync ?? .acknowledged(version: version),
            recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested))
        controller = try WorkoutController(plan: plan, device: device,
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: disk)))
    }
    var view: WatchWorkoutPresentation { WatchWorkoutPresentation(controller: controller, hasPreparedIdentity: true) }
    func start() async throws { try await controller.start(id: id, at: Self.date(0)) }
    func proof(_ seconds: Double) -> WorkoutEvidence {
        WorkoutEvidence(identity: WorkoutIdentity(id: id, version: plan.version, startedAt: Self.date(0)),
            timing: controller.state.timing, through: Self.date(seconds))
    }
    func command(_ command: WatchWorkoutCommand, _ seconds: Double) async throws {
        device.proof = proof(seconds)
        try await command.perform(on: controller, at: Self.date(seconds))
    }
    func checkpoint(_ seconds: Double) throws {
        device.proof = proof(seconds); try controller.checkpoint(at: Self.date(seconds))
    }
    func restart() throws {
        controller = try WorkoutController(plan: plan, device: device,
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: disk)))
    }
}

@MainActor struct WatchWorkoutViewTests {
    @Test("成功开始清除同步提示，失败则保留；其他类别始终保留")
    func successfulStartClearsOnlyPreparationNotice() async throws {
        let r = try WatchUIRig()
        let feedback = WatchWorkoutFeedback()
        feedback.report(SessionRejection.planNotConfirmed, category: .start)
        for category in WatchWorkoutFeedback.Category.allCases where category != .preparation && category != .start {
            feedback[category] = "仍需处理"
        }
        r.device.permission = .workoutWriteDenied
        await #expect(throws: WorkoutDeviceError.authorization(.workoutWriteDenied)) {
            try await feedback.start { try await r.start() }
        }
        #expect(feedback[.start] != nil)
        #expect(r.controller.state.phase == .ready)
        r.device.permission = .available
        try await feedback.start { try await r.start() }
        #expect(feedback[.start] == nil)
        #expect(feedback[.operation] == nil && feedback[.authorization] == nil)
        #expect(r.view.screen == .live)
        for category in [WatchWorkoutFeedback.Category.storage, .health, .recovery, .continuation, .delivery] {
            #expect(feedback[category] == "仍需处理")
        }
    }

    @Test("无已核实的续练准备身份时回到 blocked，不假装正在同步")
    func unverifiedContinuationDoesNotPretendToSync() throws {
        let r = try WatchUIRig()
        let view = WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: false,
            hasNewerPreparation: WatchWorkoutPresentation.hasNewerPreparation(
                currentSession: r.id, preparedSession: nil))
        #expect(view.screen == .blocked)
        #expect(!view.canStart)
    }

    @Test("操作拒绝与等待时保留提示，切换暂停继续结束成功后清除操作类")
    func successfulCommandsClearOnlyOperationNotice() async throws {
        let r = try WatchUIRig(); try await r.start()
        let feedback = WatchWorkoutFeedback()
        for category in [WatchWorkoutFeedback.Category.storage, .health, .recovery, .continuation] {
            feedback[category] = "仍需处理"
        }
        feedback[.operation] = "旧操作提示"
        await #expect(throws: SessionRejection.samePart) {
            try await feedback.perform { try await r.command(.advanceTo(.strengthAndSkill), 1) }
        }
        #expect(feedback[.operation] == "旧操作提示")
        feedback.report(SessionRejection.samePart)
        try await feedback.perform { try await r.command(.switchPart, 2) }
        #expect(feedback[.operation] == nil)

        feedback.report(SessionRejection.zeroLengthStage)
        r.device.holdNextEffect = true
        let pause = Task { try await feedback.perform { try await r.command(.pause, 3) } }
        await r.device.waitForHeldEffect()
        #expect(feedback[.operation] != nil)
        r.device.completeHeldEffect()
        try await pause.value
        #expect(feedback[.operation] == nil)
        for (index, command) in [WatchWorkoutCommand.resume, .requestEnd, .cancelEnd, .requestEnd, .confirmEnd].enumerated() {
            feedback[.operation] = "旧操作提示"
            try await feedback.perform { try await r.command(command, Double(index + 4)) }
            #expect(feedback[.operation] == nil)
        }
        for category in [WatchWorkoutFeedback.Category.storage, .health, .recovery, .continuation] {
            #expect(feedback[category] == "仍需处理")
        }
    }

    @Test("只有明确不同的新准备会话才进入待安装同步状态")
    func newerPreparationRequiresTwoKnownDifferentSessions() throws {
        let r = try WatchUIRig()
        let current = SessionID(UUID()), prepared = SessionID(UUID())
        let cases: [(SessionID?, SessionID?, Bool)] = [
            (nil, nil, false), (current, nil, false), (nil, prepared, false),
            (current, current, false), (current, prepared, true)
        ]
        for (current, prepared, expected) in cases {
            let newer = WatchWorkoutPresentation.hasNewerPreparation(currentSession: current, preparedSession: prepared)
            #expect(newer == expected)
            let view = WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: false,
                hasNewerPreparation: newer)
            #expect(view.screen == (expected ? .syncing : .blocked))
            #expect(!view.canStart)
        }
        let failed = WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: false,
            hasNewerPreparation: true, preparationFailed: true)
        #expect(failed.screen == .blocked)
    }

    @Test("同步展示不会覆盖活动训练、恢复核对或保存失败页")
    func syncingDoesNotMaskTrainingOrRecovery() async throws {
        let r = try WatchUIRig()
        func view() -> WatchWorkoutPresentation {
            WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: false,
                isSynchronizing: true, hasNewerPreparation: true)
        }
        try await r.start()
        #expect(view().screen == .live)
        try r.checkpoint(20)
        try r.restart()
        #expect(view().screen == .recovering)
        try await r.controller.handleActiveWorkoutRecovery(at: WatchUIRig.date(30))
        #expect(view().screen == .interrupted)
        let completed = try WatchUIRig()
        try await completed.start()
        try await completed.command(.requestEnd, 20)
        try await completed.command(.confirmEnd, 21)
        let finished = WatchWorkoutPresentation(controller: completed.controller, hasPreparedIdentity: false,
            isSynchronizing: true, hasNewerPreparation: true)
        #expect(finished.screen == .finished)
        #expect(!finished.showsUnsyncedHome(completionToShow: nil, disposition: .unresolved))
    }

    @Test("049 计数及撤销在同一时刻也改变视图输入，不能依赖计时刷新")
    func roundsChangeViewInputs() async throws {
        let r = try WatchUIRig(); try await r.start(); try r.checkpoint(10)
        func makeView() -> WatchWorkoutView {
            WatchWorkoutView(presentation: r.view, command: { _ in }, start: {}, checkSync: {},
                             continueInterrupted: {}, retrySave: {}, requestAuthorization: {})
        }
        let before = makeView()
        #expect(r.view.canCountRound && !r.view.canUndoRound)
        try await r.command(.countRound, 10)
        let counted = makeView()
        #expect(before != counted && r.view.state.currentRoundCount == 1)
        #expect(r.view.canUndoRound)
        try await r.command(.countRound, 10)
        let countedAgain = makeView()
        #expect(counted != countedAgain && r.view.state.currentRoundCount == 2)
        try await r.command(.undoLastRound, 10)
        #expect(countedAgain != makeView() && r.view.state.currentRoundCount == 1)
        #expect(!r.view.canUndoRound)
        try await r.command(.pause, 20)
        #expect(!r.view.canCountRound && !r.view.canUndoRound)
    }

    /// 真机日志：控制器已 active，但同一控制器引用使 SwiftUI 认为视图输入未变，开始页不刷新。
    @Test("045 开始后视图输入必须变化，SwiftUI 才会重绘为训练中")
    func startChangesViewInputs() async throws {
        let r = try WatchUIRig()
        let noop: (WatchWorkoutCommand) -> Void = { _ in }
        func makeView() -> WatchWorkoutView {
            WatchWorkoutView(presentation: r.view, command: noop, start: {}, checkSync: {},
                             continueInterrupted: {}, retrySave: {}, requestAuthorization: {})
        }
        let before = makeView()
        #expect(before == makeView())
        try await r.start()
        #expect(r.view.screen == .live)
        #expect(before != makeView())
    }

    @Test("045 第一次开始即进入处理态，重复开始不创建会话，首个回调后开始计时")
    func firstStartIsVisibleAndOnlyRunsOnce() async throws {
        let r = try WatchUIRig()
        r.device.holdNextEffect = true
        let first = Task { try await r.view.start(id: r.id, at: WatchUIRig.date(0)) }
        await r.device.waitForHeldEffect()
        #expect(r.view.isProcessing)
        #expect(r.view.operationLabel == "正在开始…")
        #expect(r.view.screen == .start)
        try await r.view.start(id: r.id, at: WatchUIRig.date(0))
        r.device.completeHeldEffect()
        try await first.value
        #expect(!r.view.isProcessing)
        #expect(r.controller.state.phase == .active)
        #expect(r.device.effects.count == 1)
        try r.checkpoint(1)
        #expect(r.view.totalDuration == 1)
    }

    @Test("045 首次开始失败恢复可操作状态，权限初次读取不缓存且不绕过授权")
    func startFailureAndAuthorizationRemainExplicit() async throws {
        let r = try WatchUIRig()
        r.device.permission = .workoutWriteNotDetermined
        await #expect(throws: WorkoutDeviceError.authorization(.workoutWriteNotDetermined)) {
            try await r.view.start(id: r.id, at: WatchUIRig.date(0))
        }
        #expect(r.device.effects.isEmpty)
        r.device.permission = .available
        r.device.nextFailure = .startFailed
        await #expect(throws: WorkoutDeviceError.startFailed) {
            try await r.view.start(id: r.id, at: WatchUIRig.date(0))
        }
        #expect(!r.view.isProcessing && r.view.canStart)
        try await r.view.start(id: r.id, at: WatchUIRig.date(0))
        #expect(r.controller.state.phase == .active)
    }

    @Test("045 首次切换等待系统时立即通知界面，重复屏幕／Action 命令不报错且只切一次")
    func firstSwitchProvidesFeedbackAndCoalescesRepeatedInput() async throws {
        let r = try WatchUIRig()
        try await r.start()
        var changes = 0
        r.controller.onChange = { changes += 1 }
        r.device.holdNextEffect = true
        let first = Task { try await r.command(.switchPart, 10) }
        await r.device.waitForHeldEffect()
        #expect(changes > 0, "系统回调前必须通知界面显示处理中")
        #expect(r.view.isProcessing && r.view.operationLabel == "正在切换…")
        #expect(!r.view.canCountRound)
        try await r.command(.countRound, 10)
        try await r.command(.undoLastRound, 10)
        #expect(r.controller.state.rounds.isEmpty)
        do { try await r.command(.switchPart, 10) }
        catch { Issue.record("重复点击不应产生错误：\(error)") }
        r.device.completeHeldEffect()
        try await first.value
        #expect(r.controller.state.currentPart == .wod)
        #expect(r.device.effects.filter { if case .advance = $0 { true } else { false } }.count == 1)
    }

    @Test("未同步的所有状态均无开始入口", arguments: [PlanSyncStatus.notRequested,
        .awaitingAcknowledgement(MessageID(UUID())), .failed(.explained("虚构失败"))])
    func unsyncedNeverOffersStart(sync: PlanSyncStatus) async throws {
        let r = try WatchUIRig(sync: sync)
        #expect(r.view.screen == .blocked)
        #expect(!r.view.canStart)
        await #expect(throws: SessionRejection.planNotSynced(sync)) { try await r.start() }
        #expect(r.device.effects.isEmpty)
    }
    @Test("没有课表、旧就绪标签但未核实身份、全空课表均不能开始")
    func missingIdentityCannotUseOldPlan() throws {
        #expect(WatchWorkoutPresentation(controller: nil, hasPreparedIdentity: false).screen == .blocked)
        let r = try WatchUIRig()
        let old = WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: false)
        #expect(!old.canStart)
        #expect(old.screen == .blocked)
        #expect(try WatchUIRig(emptyAll: true).view.screen == .blocked)
    }
    @Test("完成摘要关闭后回未同步首页；活动与中断不被遮盖")
    func completedSessionReturnsToUnsyncedHome() async throws {
        let r = try WatchUIRig()
        #expect(!r.view.showsUnsyncedHome(completionToShow: nil, disposition: .saved))
        try await r.start()
        try r.checkpoint(20)
        try await r.command(.requestEnd, 21)
        try await r.command(.confirmEnd, 22)
        #expect(r.view.screen == .finished)
        #expect(!r.view.showsUnsyncedHome(completionToShow: r.id, disposition: .saved))
        #expect(!r.view.showsUnsyncedHome(completionToShow: nil, disposition: .unresolved))
        #expect(r.view.showsUnsyncedHome(completionToShow: nil, disposition: .saved))
        #expect(r.view.showsUnsyncedHome(completionToShow: nil, disposition: .deleted))

        let interrupted = try WatchUIRig()
        try await interrupted.start()
        try interrupted.checkpoint(20)
        try interrupted.restart()
        try await interrupted.controller.handleActiveWorkoutRecovery(at: WatchUIRig.date(60))
        #expect(interrupted.view.screen == .interrupted)
        #expect(!interrupted.view.showsUnsyncedHome(completionToShow: nil, disposition: .saved))
    }
    @Test("完成导航覆盖正常结束、恢复直接完成、冷启动与中断")
    func completionNavigationTransitions() {
        let id = SessionID(UUID())
        #expect(WatchCompletionNavigation.visibleCompletion(current: nil, from: .active, to: .finished, sessionID: id, interrupted: false) == id)
        #expect(WatchCompletionNavigation.visibleCompletion(current: nil, from: .awaitingRecovery, to: .finished, sessionID: id, interrupted: false) == id)
        #expect(WatchCompletionNavigation.visibleCompletion(current: nil, from: nil, to: .finished, sessionID: id, interrupted: false) == nil)
        #expect(WatchCompletionNavigation.visibleCompletion(current: nil, from: .awaitingRecovery, to: .finished, sessionID: id, interrupted: true) == nil)
        #expect(WatchCompletionNavigation.visibleCompletion(current: id, from: .finished, to: .ready, sessionID: id, interrupted: false) == nil)
        #expect(WatchCompletionDisposition.resolve(localSave: .saved, deleted: false) == .saved)
        #expect(WatchCompletionDisposition.resolve(localSave: nil, deleted: true) == .deleted)
        #expect(WatchCompletionDisposition.resolve(localSave: .failed(.explained("虚构失败")), deleted: false) == .unresolved)
    }
    @Test("某部分没有建议时不出现孤立说明；过期建议保留提醒")
    func adviceOnlyAppearsWithRelevantContent() throws {
        let r = try WatchUIRig()
        let basis = try RecommendationBasis(usedMaterials: [
            .course(version: r.plan.version, part: .wod, section: r.plan.content[.wod])
        ])
        let set = RecommendationSet(items: [PersonalRecommendation(part: .wod, text: "虚构建议", basis: basis)],
            insufficient: [], freshness: .outdated, generation: .completed)
        let strength = WatchPartAdvice(set, part: .strengthAndSkill)
        #expect(!strength.hasContent)
        let wod = WatchPartAdvice(set, part: .wod)
        #expect(wod.hasContent && wod.isOutdated && wod.items.count == 1)
    }
    @Test("默认首个有内容部分；选择不开始、不产生分段")
    func startSelectionUsesController() async throws {
        let r = try WatchUIRig(emptyFirst: true)
        #expect(r.view.screen == .start)
        #expect(r.view.state.availableParts == [.wod, .conditioning])
        #expect(r.view.state.selectedStart == .wod)
        try await r.command(.selectStart(.conditioning), 0)
        #expect(r.view.state.selectedStart == .conditioning)
        #expect(r.device.effects.isEmpty)
        await #expect(throws: SessionRejection.emptyPart(.strengthAndSkill)) {
            try await r.command(.selectStart(.strengthAndSkill), 0)
        }
        try await r.start()
        #expect(r.view.screen == .live)
        #expect(r.view.state.currentPart == .conditioning)
        #expect(r.view.nextPart == nil)
    }
    @Test("映射直接读取控制器，浏览和重复读取不改变时间线")
    func projectionNeverMaintainsTrainingState() async throws {
        let r = try WatchUIRig(); let presentation = r.view
        try await r.start(); try r.checkpoint(30)
        let before = r.controller.state
        #expect(presentation.screen == .live)
        #expect(presentation.totalDuration == 30)
        #expect(presentation.stageDuration == 30)
        _ = presentation.state.availableParts.map { presentation.state.plan?.content[$0] }
        _ = presentation.heartRate; _ = presentation.activeEnergy
        #expect(r.controller.state == before)
    }
    @Test("唯一切换命令调用 T07，一次切换一个边界；撤销后不连续撤销")
    func oneSwitchCommandAndSingleUndo() async throws {
        let r = try WatchUIRig(); try await r.start()
        #expect(r.view.nextPart == .wod)
        try await r.command(.switchPart, 10)
        #expect(r.view.screen == .switched)
        #expect(r.view.state.currentPart == .wod)
        #expect(r.view.canUndo)
        #expect(r.device.effects == [.begin(WorkoutIdentity(id: r.id, version: r.plan.version, startedAt: WatchUIRig.date(0)), .strengthAndSkill), .advance(.wod)])
        #expect(r.controller.journal.entries.filter { if case .advance = $0.input { true } else { false } }.count == 1)
        try r.checkpoint(1000) // 不限秒数，不自行隐藏撤销。
        #expect(r.view.canUndo)
        try await r.command(.undo, 1010)
        #expect(r.view.screen == .live)
        #expect(!r.view.canUndo)
        #expect(r.view.state.closedSegments.isEmpty)
        #expect(r.view.totalDuration == 1010)
        await #expect(throws: SessionRejection.noSwitchToUndo) { try await r.command(.undo, 1020) }
    }
    @Test("暂停、继续与暂停后取消结束均来自 T03", arguments: [false, true])
    func twoStepEndPreservesTiming(paused: Bool) async throws {
        let r = try WatchUIRig(); try await r.start()
        if paused {
            try await r.command(.pause, 10)
            #expect(r.view.screen == .paused)
            #expect(r.view.nextPart == nil)
        }
        try await r.command(.requestEnd, 20)
        #expect(r.view.screen == .end)
        #expect(r.view.state.phase == .active)
        #expect(!r.device.effects.contains(.end))
        #expect(r.view.nextPart == nil && !r.view.canUndo)
        #expect(r.view.endExplanation.contains(paused ? "仍保持暂停" : "计时仍在继续"))
        try r.checkpoint(30)
        #expect(r.view.totalDuration == (paused ? 10 : 30))
        try await r.command(.cancelEnd, 40)
        #expect(r.view.screen == (paused ? .paused : .live))
        #expect(r.view.state.timing == (paused ? .paused : .running))
        if paused {
            try await r.command(.resume, 50)
            #expect(r.view.screen == .live)
            #expect(r.view.state.currentPart == .strengthAndSkill)
        }
        try await r.command(.requestEnd, 60)
        try await r.command(.confirmEnd, 70)
        #expect(r.view.screen == .finished)
        #expect(r.view.state.completion?.conclusion.recordedThrough == WatchUIRig.date(70))
        #expect(r.device.effects.filter { $0 == .end }.count == 1)
    }
    @Test("心率缺失为暂无数据而非零；读数保持真实值及时间")
    func missingHeartRateUsesT01() async throws {
        let r = try WatchUIRig(); try await r.start(); try r.checkpoint(30)
        #expect(r.view.heartRate == nil)
        #expect(NoDataLabel().text == "暂无数据")
        #expect(!NoDataLabel().text.contains("0"))
        #expect(r.view.totalDuration == 30)
        #expect(r.view.activeEnergy?.kilocalories == nil)
        #expect(EstimatedTitleLabel("活动热量").text == "活动热量（估算）")
        let sample = try HeartRateSample(timestamp: WatchUIRig.date(31), beatsPerMinute: 123)
        r.device.emit(.heartRate(sample))
        #expect(r.view.heartRate == sample)
        r.device.emit(.heartRate(try HeartRateSample(timestamp: WatchUIRig.date(10), beatsPerMinute: 100)))
        #expect(r.view.heartRate == sample) // 不用到达顺序冒充采样顺序。
        try await r.command(.switchPart, 40)
        #expect(r.view.state.currentPart == .wod)
    }

    @Test func sensorChangesInvalidatePresentationWithoutCheckpoint() async throws {
        let r = try WatchUIRig()
        try await r.start()
        try r.checkpoint(10)
        let initial = r.view
        #expect(initial == r.view)

        let heartRate = try HeartRateSample(timestamp: WatchUIRig.date(9), beatsPerMinute: 128)
        r.device.emit(.heartRate(heartRate))
        let withHeartRate = r.view
        #expect(initial != withHeartRate)
        #expect(withHeartRate.heartRate == heartRate)
        #expect(withHeartRate == r.view)

        let interval = try RecordedInterval(start: WatchUIRig.date(0), end: WatchUIRig.date(9))
        r.device.emit(.energy(try WorkoutEnergySample(id: UUID(), interval: interval, kilocalories: 2.5)))
        let withEnergy = r.view
        #expect(withHeartRate != withEnergy)
        #expect(withEnergy.activeEnergy?.kilocalories == 2.5)
        #expect(withEnergy == r.view)
    }

    @Test func returningWithChangedAuthorizationInvalidatesStartPage() throws {
        let r = try WatchUIRig()
        r.device.permission = .workoutWriteDenied
        let denied = r.view
        #expect(denied == r.view)
        r.device.permission = .available
        #expect(denied != r.view)
    }
    @Test("成功恢复保留原训练和暂停状态；普通启动不冒报恢复", arguments: [false, true])
    func recoveryIsNotANewSession(paused: Bool) async throws {
        let r = try WatchUIRig(); try await r.start(); try await r.command(.switchPart, 10)
        if paused { try await r.command(.pause, 20) }
        try r.checkpoint(30); try r.restart()
        #expect(r.view.screen == .recovering)
        #expect(!r.view.didRecover)
        r.device.recoveredProof = r.proof(60)
        try await r.controller.handleActiveWorkoutRecovery(at: WatchUIRig.date(60))
        #expect(r.view.didRecover)
        #expect(r.view.state.id == r.id)
        #expect(r.view.state.currentPart == .wod)
        #expect(r.view.state.timing == (paused ? .paused : .running))
        #expect(r.view.screen == (paused ? .paused : .switched))
        #expect(r.device.effects.filter { if case .begin = $0 { true } else { false } }.count == 1)
    }
    @Test("中断续练只沿用课表；无当前接收事实仍阻止开始", arguments: [false, true])
    func continuationIsIndependent(verified: Bool) async throws {
        let r = try WatchUIRig(); try await r.start(); try r.checkpoint(30); try r.restart()
        try await r.controller.handleActiveWorkoutRecovery(at: WatchUIRig.date(60))
        #expect(r.view.screen == .interrupted)
        #expect(!r.view.didRecover)
        let old = r.controller.state
        let plan = try WorkoutContinuation.plan(from: r.controller, acceptedPlan: verified ? r.plan : nil, at: WatchUIRig.date(70))
        let next = try WorkoutController(plan: plan, device: FakeWorkoutDevice(),
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init())))
        let currentPreparation = SessionID(UUID())
        let view = WatchWorkoutPresentation(controller: next, hasPreparedIdentity: verified,
            hasNewerPreparation: WatchWorkoutPresentation.hasNewerPreparation(
                currentSession: currentPreparation, preparedSession: verified ? currentPreparation : nil))
        #expect(view.screen == (verified ? .start : .blocked))
        #expect(view.state.closedSegments.isEmpty && view.state.pauses.isEmpty)
        #expect(next.journal.heartRate.isEmpty && next.journal.energy.isEmpty)
        #expect(view.state.id == nil)
        #expect(r.controller.state == old)
        #expect(old.completion?.conclusion == .interrupted(recordedThrough: WatchUIRig.date(30)))
        if verified {
            let id = SessionID(UUID())
            try await next.start(id: id, at: WatchUIRig.date(80))
            #expect(next.state.id != old.id)
            #expect(next.state.startedAt == WatchUIRig.date(80))
            #expect(try next.state.recordedDuration() == 0)
        }
    }
    @Test("不同版本的接收课表不能为中断续练授予同步资格")
    func continuationRejectsUnrelatedSync() async throws {
        let r = try WatchUIRig(); try await r.start(); try r.checkpoint(30); try r.restart()
        try await r.controller.handleActiveWorkoutRecovery(at: WatchUIRig.date(60))
        let unrelated = try WatchUIRig().plan
        let plan = try WorkoutContinuation.plan(from: r.controller, acceptedPlan: unrelated, at: WatchUIRig.date(70))
        #expect(plan.watchSync == .notRequested)
        #expect(plan.version == r.plan.version)
    }
    @Test("设备尚未确认暂停时仍显示原状态；重复操作不提前生成界面状态")
    func pendingDeviceEffectDoesNotOptimisticallyChangeUI() async throws {
        let r = try WatchUIRig(); try await r.start()
        r.device.proof = r.proof(10); r.device.holdNextEffect = true
        let pending = Task { try await WatchWorkoutCommand.pause.perform(on: r.controller, at: WatchUIRig.date(10)) }
        await r.device.waitForHeldEffect()
        #expect(r.view.screen == .live)
        #expect(r.view.isProcessing)
        try await r.command(.switchPart, 10) // 045：处理中的额外输入忽略，不延迟切换。
        #expect(r.view.state.currentPart == .strengthAndSkill)
        r.device.completeHeldEffect()
        try await pending.value
        #expect(r.view.screen == .paused)
        #expect(r.device.effects.filter { $0 == .pause }.count == 1)
    }
    @Test("普通启动无回调持续待核对，明确不可恢复回调才转中断且截止不延长")
    func ordinaryLaunchWaitsForExplicitSystemResult() async throws {
        let r = try WatchUIRig(); try await r.start(); try r.checkpoint(30); try r.restart()
        let dispatch = WorkoutRecoveryDispatch()
        for _ in 0..<3 { #expect(dispatch.ordinaryLaunch(r.controller) == .awaitingSystemEvidence) }
        #expect(r.view.screen == .recovering)
        #expect(r.device.recoveryCalls == 0)
        #expect(r.controller.state.completion == nil)
        try await dispatch.systemCallback(r.controller, at: WatchUIRig.date(3600))
        #expect(r.view.screen == .interrupted)
        #expect(r.controller.state.completion?.conclusion.recordedThrough == WatchUIRig.date(30))
        #expect(r.controller.state.completion?.conclusion.isInterrupted == true)
        #expect(try r.controller.completedRecord()?.healthWrite == .notApplicable)
        try await dispatch.systemCallback(r.controller, at: WatchUIRig.date(3700))
        #expect(r.device.recoveryCalls == 1)
    }
    @Test("普通启动之后才到恢复回调，仍恢复同一训练，重复回调不再次恢复")
    func lateRecoveryCallbackUsesSameSession() async throws {
        let r = try WatchUIRig(); try await r.start(); try r.checkpoint(30); try r.restart()
        let dispatch = WorkoutRecoveryDispatch()
        #expect(dispatch.ordinaryLaunch(r.controller) == .awaitingSystemEvidence)
        r.device.recoveredProof = r.proof(60)
        try await dispatch.systemCallback(r.controller, at: WatchUIRig.date(60))
        #expect(r.view.screen == .live)
        #expect(r.controller.state.id == r.id)
        #expect(dispatch.ordinaryLaunch(r.controller) == .noRecoveryNeeded)
        try await dispatch.systemCallback(r.controller, at: WatchUIRig.date(70))
        #expect(r.device.recoveryCalls == 1)
    }
    #if os(macOS)
    @Test("29 状态核对：Watch 页面在真实逻辑宽度与辅助字号下不越界", arguments: [DynamicTypeSize.large, .accessibility3])
    func designWidthRendering(size: DynamicTypeSize) async throws {
        let r = try WatchUIRig()
        func render(_ name: String, _ presentation: WatchWorkoutPresentation, width: CGFloat = 205) throws {
            let content = WatchWorkoutView(presentation: presentation, command: { _ in }, start: {}, checkSync: {},
                continueInterrupted: {}, retrySave: {}, requestAuthorization: {})
                .padding(10).frame(width: width).background(SlashWODColor.background.color(for: .dark))
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content); renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(width * 2))
            #expect(image.height > 0)
            if let directory = ProcessInfo.processInfo.environment["SLASHWOD_DESIGN_SNAPSHOTS"] {
                let root = URL(fileURLWithPath: directory)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let bitmap = NSBitmapImageRep(cgImage: image)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: root.appendingPathComponent("\(name)-\(size == .large ? "default" : "accessibility").png"))
            }
        }
        try render("WBlocked", WatchWorkoutPresentation(controller: nil, hasPreparedIdentity: false))
        try render("WStart", r.view)
        let syncing = WatchWorkoutPresentation(controller: r.controller, hasPreparedIdentity: true, isSynchronizing: true)
        try render("WSyncing", syncing)
        try render("WSyncing-170pt", syncing, width: 170)
        try await r.start(); try r.checkpoint(18)
        try render("WLive", r.view)
        try render("WLive-170pt", r.view, width: 170)
        try await r.command(.countRound, 18)
        try render("WLive-round", r.view)
        try render("WLive-round-170pt", r.view, width: 170)
        let pausedStrength = try WatchUIRig()
        try await pausedStrength.start(); try await pausedStrength.command(.pause, 18)
        try render("WPausedStrength-170pt", pausedStrength.view, width: 170)
        try await r.command(.switchPart, 20); try r.checkpoint(25)
        try render("WSwitch", r.view)
        try await r.command(.pause, 30); try r.checkpoint(35)
        try render("WPaused", r.view)
        try render("WPaused-170pt", r.view, width: 170)
        try await r.command(.requestEnd, 40)
        try render("WEnd", r.view)
        try await r.command(.confirmEnd, 45)
        try render("WFinished", r.view)
        let interrupted = try WatchUIRig(); try await interrupted.start(); try interrupted.checkpoint(20); try interrupted.restart()
        try render("WRecovering", interrupted.view)
        try await interrupted.controller.handleActiveWorkoutRecovery(at: WatchUIRig.date(60))
        try render("WInterrupted", interrupted.view)

        let wod = try WatchUIRig(emptyFirst: true)
        try await wod.start()
        try await wod.command(.countRound, 12)
        try await wod.command(.countRound, 28)
        #expect(wod.view.focusMode == .wod)
        #expect(wod.view.lapSplit?.seconds == 16)
        #expect(wod.view.lapSplit?.delta == 4)
        #expect(wod.view.canUndoRound)
        try render("WOD-split-162pt", wod.view, width: 162)
        try await wod.command(.undoLastRound, 29)
        #expect(wod.view.state.currentRoundCount == 1)
        try await wod.command(.finishCurrentStageAndEnterTransition, 40)
        try wod.checkpoint(52)
        #expect(wod.view.screen == .transition)
        #expect(wod.view.transitionDuration == 12)
        #expect(wod.view.activeDuration == 40)
        #expect(!wod.view.canCountRound)
        #expect(wod.view.recoveryHeartRate == nil)
        for width: CGFloat in [162, 205] {
            try render("WTransition-\(Int(width))pt", wod.view, width: width)
        }
    }

    @MainActor private final class OfflinePreparation: DeviceSyncTransport {
        let channel = SyncChannel.preparation
        let isReachable = false
        func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
            completion(.notSent(.unknown))
        }
    }

    @Test("手机看板与镜像页在窄屏、横屏和辅助字号下只读呈现已核实状态",
          arguments: [DynamicTypeSize.large, .accessibility3])
    func phoneTrainingRendering(size: DynamicTypeSize) async throws {
        let rig = try WatchUIRig(emptyFirst: true)
        try await rig.start()
        try await rig.command(.countRound, 12)
        let instance = UUID()
        let wire = FakeWorkoutMirrorChannel()
        let coordinator = try SyncCoordinator(plan: rig.plan, sessionID: rig.id, preparation: OfflinePreparation())
        let receiver = try SyncReceiver(channel: .mirror(instance: instance), sessionID: rig.id,
            planVersion: rig.plan.version, store: FaultInjectingDocumentStore(disk: .init()))
        let binding = WorkoutMirrorBinding(wire: wire, coordinator: coordinator, receiver: receiver)
        let model = PhoneLiveWorkout()
        model.attach(binding, coordinator: coordinator)
        binding.beginPhoneHandshake(instance: instance)

        func publish(_ revision: UInt64) throws {
            let frame = WorkoutMirrorFrame.snapshot(instance: instance, revision: revision,
                journal: rig.controller.journal, lastHeartRate: nil)
            wire.deliver(try JSONEncoder().encode(frame))
            #expect(model.state == rig.controller.state)
        }

        func render<V: View>(_ view: V, in viewport: CGSize) throws {
            let content = view.frame(width: viewport.width, height: viewport.height)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == Int(viewport.width))
            #expect(image.height == Int(viewport.height))
        }

        func renderBoth() throws {
            let state = try #require(model.state)
            let sent = wire.submitted.count
            let kiosk = PhoneFloorKiosk(state: state, heartRate: model.recentHeartRate(), energy: model.energy,
                source: "Apple Watch 联动", controlsAvailable: model.kioskControlsAvailable,
                notice: model.disconnected ? model.heartRateNotice : nil,
                onAction: { _ in Issue.record("渲染不应触发训练指令") }, onClose: {})
            for viewport in [CGSize(width: 320, height: 568), CGSize(width: 393, height: 852),
                             CGSize(width: 568, height: 320)] {
                try render(kiosk, in: viewport)
                try render(PhoneLiveWorkoutView(model: model), in: viewport)
            }
            #expect(wire.submitted.count == sent)
            #expect(model.state == state)
        }

        try publish(1)
        #expect(model.kioskControlsAvailable)
        #expect(model.state?.currentRoundCount == 1)
        #expect(model.recentHeartRate() == nil)
        try renderBoth()
        try await rig.command(.pause, 20)
        try rig.checkpoint(35)
        try publish(2)
        #expect(model.controls == [.resume, .requestEnd])
        #expect(model.state?.liveStageTimer?.elapsed == 20)
        try renderBoth()
        wire.disconnect()
        #expect(model.disconnected)
        #expect(!model.kioskControlsAvailable)
        #expect(model.state?.currentPart == .wod)
        try renderBoth()
    }
    #endif

    @Test("Watch 按钮标签在普通和辅助字号下的渲染尺寸至少 52 pt", arguments: [DynamicTypeSize.large, .accessibility3])
    func watchButtonMinimumLayout(size: DynamicTypeSize) throws {
        let view = Button("暂停") {}.buttonStyle(WatchTrainingButtonStyle())
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width >= 52 && image.height >= 52)
        // 仅 macOS 静态渲染尺寸；不证明 watchOS 真实触控或 VoiceOver 手势。
    }
}

@MainActor struct G04SkipTests {
    @Test("G04 跳过直达任意后续非空部分，不产生中间阶段分段")
    func skippingDoesNotCreateIntermediateSegments() async throws {
        let r = try WatchUIRig(); try await r.start()
        #expect(r.view.laterParts == [.wod, .conditioning])
        try await r.command(.advanceTo(.conditioning), 30)
        #expect(r.controller.state.closedSegments.map(\.part) == [.strengthAndSkill])
        #expect(r.controller.state.currentPart == .conditioning)
        #expect(r.view.laterParts.isEmpty)
        try await r.command(.undo, 45)
        #expect(r.controller.state.currentPart == .strengthAndSkill)
        #expect(r.controller.state.closedSegments.isEmpty)
        #expect(r.view.totalDuration == 45)
    }
}

@Suite("043 按部分展示")
struct PartAdvicePresentationTests {
    @Test func eachPartUsesOnlyItsOwnTextAndOldParagraphRemainsVisible() {
        let advice = RecommendationSet(items: [], insufficient: [], freshness: .outdated, generation: .completed,
            partTexts: PartAdviceTexts(strengthAndSkill: "力量建议", wod: "WOD建议"))
        #expect(WatchPartAdvice(advice, part: .strengthAndSkill).introduction == "力量建议")
        #expect(WatchPartAdvice(advice, part: .wod).introduction == "WOD建议")
        #expect(!WatchPartAdvice(advice, part: .conditioning).hasContent)
        #expect(WatchPartAdvice(advice, part: .wod).isOutdated)
        let old = RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .completed, introduction: "旧版整体")
        for part in TrainingPart.allCases { #expect(WatchPartAdvice(old, part: part).introduction == "旧版整体") }
    }
}
