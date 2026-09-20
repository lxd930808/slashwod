import Foundation
import SlashWODCore
import Testing

@Test("撤销不设秒数限制，误切至撤销期间的主动暂停仍扣除")
func unlimitedUndoPreservesPauses() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.advance(to: .wod), 600)
    try d.command(.pause, 700)
    try d.command(.resume, 1000)
    try d.command(.pause, 4000)
    try d.command(.undoLastSwitch, 5000)
    #expect(d.state.timing == .paused && d.state.currentPart == .strengthAndSkill)
    #expect(d.state.pauseStartedAt == SessionFixture.at(4000))
    d.rejects(.undoLastSwitch, 5001, .noSwitchToUndo)
    try d.command(.resume, 5100)
    let end = try d.end(5500, 5500)
    #expect(end.segments.map(\.part) == [.strengthAndSkill])
    #expect(end.totalDuration == 5500 - 300 - 1100)
    #expect(end.pauses.count == 2)
}

@Test("取消结束只关闭确认界面，不自动解除已有暂停")
func cancelEndKeepsPause() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.pause, 600)
    try d.command(.requestEnd, 700)
    try d.command(.cancelEnd, 800)
    #expect(d.state.timing == .paused && d.state.pauseStartedAt == SessionFixture.at(600))
    #expect(!d.state.endConfirmationPending && d.state.phase == .active)
    #expect(try d.state.recordedDuration() == 600)
    try d.command(.resume, 900)
    let end = try d.end(1000, 1005)
    #expect(end.totalDuration == 705)
}

@Test("正常组间休息和心率缺失不自动暂停，缺心率不提前截断可靠计时")
func noHeartRateDoesNotPauseOrTruncate() throws {
    var d = SessionDriver()
    try d.start()
    let before = d.state
    try d.event(.heartRateUnavailable, 100)
    #expect(d.state == before)
    try d.event(.checkpoint, 600)
    try d.command(.advance(to: .wod), 1200)
    try d.event(.heartRateUnavailable, 1500)
    try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(1800))), 2400)
    try d.event(.recoveryFailed, 2400)
    #expect(d.state.completion?.totalDuration == 1800)
    #expect(d.state.completion?.pauses.isEmpty == true)
    #expect(d.state.completion?.segments.map(\.part) == [.strengthAndSkill, .wod])
}

@Test("未确认、空课表、空部分、重复开始、未开始时操作均明确拒绝")
func preparationAndLifecycleRejections() throws {
    let missing = SessionDriver(plan: nil)
    missing.rejects(.start(id: Fixture.session, authorization: .ready), 0, .planNotConfirmed)
    missing.rejects(.selectStart(.wod), 0, .planNotConfirmed)
    missing.rejects(.browse(.wod), 0, .planNotConfirmed)
    let empty = SessionDriver(plan: try SessionFixture.plan(parts: []))
    empty.rejects(.start(id: Fixture.session, authorization: .ready), 0, .noTrainingContent)
    var d = SessionDriver(plan: try SessionFixture.plan(parts: [.strengthAndSkill, .conditioning]))
    for command in [SessionAction.pause, .resume, .requestEnd, .confirmEnd, .cancelEnd, .undoLastSwitch, .advance(to: .conditioning)] {
        d.rejects(command, 0, .notStarted)
    }
    d.rejects(.checkpoint, 0, .notStarted)
    d.rejects(.heartRateUnavailable, 0, .notStarted)
    d.rejects(.browse(.wod), 0, .emptyPart(.wod))
    try d.start()
    d.rejects(.start(id: Fixture.session, authorization: .ready), 1, .alreadyStarted)
    d.rejects(.selectStart(.conditioning), 1, .alreadyStarted)
    d.rejects(.prepare(try SessionFixture.plan()), 1, .alreadyStarted)
    d.rejects(.advance(to: .wod), 1, .emptyPart(.wod))
    d.rejects(.advance(to: .strengthAndSkill), 1, .samePart)
    d.rejects(.advance(to: .conditioning), 0, .zeroLengthStage)
    try d.command(.advance(to: .conditioning), 10)
    d.rejects(.advance(to: .strengthAndSkill), 20, .cannotMoveBackwards)
    #expect(d.state.currentPart == .conditioning)
}

@Test("非法暂停继续、重复结束请求、未请求就确认或取消均有可区分原因")
func pauseAndConfirmationRejections() throws {
    var d = SessionDriver()
    try d.start()
    d.rejects(.resume, 10, .notPaused)
    d.rejects(.undoLastSwitch, 10, .noSwitchToUndo)
    d.rejects(.confirmEnd, 10, .endNotRequested)
    d.rejects(.cancelEnd, 10, .endNotRequested)
    try d.command(.pause, 20)
    d.rejects(.pause, 30, .alreadyPaused)
    d.rejects(.advance(to: .wod), 30, .policyNotDefined(.advanceWhilePaused))
    try d.command(.requestEnd, 40)
    d.rejects(.requestEnd, 50, .endAlreadyRequested)
    for command in [SessionAction.pause, .resume, .undoLastSwitch, .advance(to: .wod)] {
        d.rejects(command, 50, .policyNotDefined(.controlsDuringEndConfirmation))
    }
    let before = d.state
    try d.event(.browse(.wod), 60)
    #expect(d.state == before)
    try d.command(.confirmEnd, 70)
    for command in [SessionAction.pause, .resume, .requestEnd, .confirmEnd, .cancelEnd, .undoLastSwitch, .advance(to: .wod)] {
        d.rejects(command, 80, .sessionFinished)
    }
    d.rejects(.prepareContinuation(watchSync: .acknowledged(version: Fixture.version)), 80, .noInterruptedSession)
}

@Test("时刻必须有限且不倒退，非法输入不留下分段、暂停或部分状态变更")
func invalidTimesAreAtomicRejections() throws {
    var d = SessionDriver()
    try d.start(100)
    let before = d.state
    d.rejects(.pause, 99, .timeMovedBackwards)
    for value in [Double.nan, Double.infinity, -Double.infinity] {
        #expect(throws: SessionRejection.invalidTime) {
            try TrainingSessionStateMachine.reduce(d.state, event: .command(.pause, source: .watch),
                                                    at: Date(timeIntervalSinceReferenceDate: value))
        }
    }
    #expect(d.state == before)
    // 同一输入得到同一输出，调用不改变传入值。
    let a = try TrainingSessionStateMachine.reduce(before, event: .command(.pause, source: .watch), at: SessionFixture.at(200))
    let b = try TrainingSessionStateMachine.reduce(before, event: .command(.pause, source: .watch), at: SessionFixture.at(200))
    #expect(a == b && d.state == before)
}

@Test("调用方只有 App 侧最后已知时刻时，记录不会延伸到发现中断的时刻")
func appLastKnownInterruptionDoesNotExtendToDetectionTime() throws {
    for paused in [false, true] {
        var d = SessionDriver()
        try d.start()
        try d.command(.advance(to: .wod), 1200)
        if paused { try d.command(.pause, 1500) }
        try d.event(.checkpoint, 1800)
        let segments = try d.state.recordedSegments()
        let pauses = try d.state.recordedPauses()
        try d.event(.interruptionDetected(evidence: .appLastKnownOnly), 2400)
        #expect(d.state.reliableThrough == SessionFixture.at(1800))
        #expect(try d.state.recordedSegments() == segments)
        #expect(try d.state.recordedPauses() == pauses)
        try d.event(.recoveryFailed, 2500)
        let completion = try #require(d.state.completion)
        #expect(completion.conclusion == .interrupted(recordedThrough: SessionFixture.at(1800)))
        #expect(completion.segments == segments && completion.pauses == pauses)
        #expect(completion.totalDuration == (paused ? 1500 : 1800))
    }
}

@Test("设备明确证实的中断截止可等于已知时刻、过去时刻或发现时刻，但不得截掉已确认数据")
func deviceConfirmedInterruptionPreservesReliableBounds() throws {
    for cutoff in [1800.0, 2100, 2400] {
        var d = SessionDriver()
        try d.start()
        try d.event(.checkpoint, 1800)
        d.rejects(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(1799))),
                  2400, .invalidReliableTime)
        try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(cutoff))), 2400)
        try d.event(.recoveryFailed, 2500)
        #expect(d.state.completion?.conclusion.recordedThrough == SessionFixture.at(cutoff))
        #expect(d.state.completion?.totalDuration == cutoff)
    }
}

@Test("恢复必须核实会话身份、课表版本和原计时状态，不能把打开 App 当作恢复")
func recoveryRequiresMatchingEvidence() throws {
    var d = SessionDriver()
    try d.start()
    d.rejects(.recover(id: Fixture.session, planVersion: Fixture.version, timing: .running), 10, .recoveryNotPending)
    d.rejects(.recoveryFailed, 10, .recoveryNotPending)
    try d.command(.advance(to: .wod), 100)
    try d.command(.pause, 200)
    try d.event(.checkpoint, 300)
    for cutoff in [-1.0, 299, 401, .nan, .infinity] {
        d.rejects(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(cutoff))), 400, .invalidReliableTime)
    }
    try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(350))), 400)
    #expect(d.state.phase == .awaitingRecovery)
    #expect(try d.state.recordedDuration() == 200)
    d.rejects(.checkpoint, 410, .recoveryPending)
    d.rejects(.pause, 410, .recoveryPending)
    d.rejects(.start(id: SessionFixture.secondID, authorization: .ready), 410, .recoveryPending)
    d.rejects(.prepare(try SessionFixture.plan()), 410, .recoveryPending)
    d.rejects(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(410))), 410, .recoveryPending)
    d.rejects(.recover(id: SessionFixture.secondID, planVersion: Fixture.version, timing: .paused), 420, .recoveryIdentityMismatch)
    d.rejects(.recover(id: Fixture.session, planVersion: PlanVersionID(Fixture.planID.rawValue), timing: .paused), 420, .recoveryIdentityMismatch)
    d.rejects(.recover(id: Fixture.session, planVersion: Fixture.version, timing: .running), 420, .recoveryTimingMismatch)
    try d.event(.recoveryFailed, 500)
    #expect(d.state.completion?.totalDuration == 200)
    #expect(d.state.completion?.pauses.last?.interval.end == SessionFixture.at(350))
    #expect(d.state.completion?.conclusion.recordedThrough == SessionFixture.at(350))
}

@Test("中断续练只在中断结论后开放，必须核实同步版本，不自动开练")
func continuationGuards() throws {
    var d = SessionDriver()
    d.rejects(.prepareContinuation(watchSync: .notRequested), 0, .noInterruptedSession)
    try d.start()
    d.rejects(.prepareContinuation(watchSync: .notRequested), 1, .noInterruptedSession)
    try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(10))), 20)
    d.rejects(.prepareContinuation(watchSync: .notRequested), 21, .noInterruptedSession)
    try d.event(.recoveryFailed, 30)
    d.rejects(.prepareContinuation(watchSync: .acknowledged(version: PlanVersionID(Fixture.planID.rawValue))),
              31, .invalidContinuationSync)
    let result = try d.event(.prepareContinuation(watchSync: .acknowledged(version: Fixture.version)), 40)
    #expect(d.state.phase == .ready && d.state.completion == nil)
    #expect(result.retainedInterruption?.id == Fixture.session)
    d.rejects(.prepareContinuation(watchSync: .notRequested), 41, .noInterruptedSession)
}

@Test("零长度时间边界不伪造正时长分段或暂停，空中断不决定展示与计数")
func zeroLengthIntervalsAreNotFabricated() throws {
    var empty = SessionDriver()
    try empty.start()
    try empty.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(0))), 100)
    try empty.event(.recoveryFailed, 200)
    #expect(empty.state.completion?.segments.isEmpty == true)
    #expect(empty.state.completion?.totalDuration == 0)
    var d = SessionDriver()
    try d.start()
    try d.command(.pause, 0)
    try d.command(.resume, 0)
    #expect(d.state.pauses.isEmpty)
    try d.command(.advance(to: .wod), 100)
    let end = try d.end(100, 100)
    #expect(end.segments.map(\.part) == [.strengthAndSkill])
    #expect(end.totalDuration == 100)
}

@Test("开练时课表与建议冻结，晚到准备结果不能改写本次快照")
func startSnapshotCannotBeReplaced() throws {
    var d = SessionDriver()
    try d.start()
    let snapshot = d.state.snapshot
    d.rejects(.prepare(try SessionFixture.plan(parts: [.conditioning])), 10, .alreadyStarted)
    let end = try d.end(20, 30)
    #expect(end.snapshot == snapshot)
    #expect(end.snapshot.recommendations.freshness == .outdated)
    #expect(end.snapshot.recommendations.generation == .failed(.explained("测试用网络失败")))
}

@Test("多种合法阶段路径与暂停撤销组合都连续铺满，守恒扣除暂停且通过 T02 构造")
func timelineCombinationsPreserveCoverage() throws {
    let paths: [[TrainingPart]] = [[], [.wod], [.conditioning], [.wod, .conditioning]]
    for path in paths {
        for paused in [false, true] {
            for undo in [false, true] {
                var d = SessionDriver()
                try d.start()
                var time = 100.0
                for part in path {
                    try d.command(.advance(to: part), time)
                    time += 100
                }
                if paused {
                    try d.command(.pause, time)
                    try d.command(.resume, time + 50)
                }
                if undo && !path.isEmpty { try d.command(.undoLastSwitch, time + 60) }
                let end = try d.end(time + 100, time + 105)
                #expect(end.totalDuration == time + 105 - (paused ? 50 : 0))
                #expect(end.segments.first?.interval.start == SessionFixture.at(0))
                #expect(end.segments.last?.interval.end == SessionFixture.at(time + 105))
            }
        }
    }
}
