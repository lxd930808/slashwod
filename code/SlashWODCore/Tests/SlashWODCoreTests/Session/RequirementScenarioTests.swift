import Foundation
import SlashWODCore
import Testing

@Test("18:00 开始热身，18:10 开始力量并启动记录，本次记录从 18:10 开始，不补入前面的 10 分钟热身。")
func warmupIsNotRecorded() throws {
    var d = SessionDriver()
    try d.command(.selectStart(.strengthAndSkill), 0)
    #expect(d.state.startedAt == nil)
    #expect(d.state.openSegment == nil)
    #expect(d.state.phase == .ready)
    try d.start(600)
    let end = try d.end(1200, 1200)
    #expect(end.startedAt == SessionFixture.at(600))
    #expect(end.totalDuration == 600)
}

@Test("在 iPhone 录入并确认当天训练、内容同步到 Watch 后，将手机放在一旁，用户仍可在 Watch 上发起开始并记录训练。")
func watchStartsIndependently() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.advance(to: .wod), 600)
    let end = try d.end(900, 901)
    #expect(end.id == Fixture.session)
    #expect(end.totalDuration == 901)
    #expect(end.snapshot.recommendations == Fixture.recommendations)
}

@Test("手机已有当天训练、手表尚未收到时，不能启动训练，应提示先完成同步；同步完成后，两端均可发起开始。不能用手表里的旧训练内容冒充当天内容已就绪。")
func syncIsRequiredForLinkedStart() throws {
    for sync in [PlanSyncStatus.notRequested, .awaitingAcknowledgement(Fixture.messageID), .failed(.unknown)] {
        var d = SessionDriver(plan: try SessionFixture.plan(sync: sync))
        for source in [SessionControlSource.watch, .phone(watchReachable: true)] {
            d.rejects(.start(id: Fixture.session, authorization: .ready), 0, .planNotSynced(sync), source: source)
        }
        try d.event(.prepare(SessionFixture.plan()), 1)
        d.rejects(.start(id: Fixture.session, authorization: .ready), 2, .watchUnavailable,
                  source: .phone(watchReachable: false))
        try d.command(.start(id: Fixture.session, authorization: .ready), 2, source: .phone(watchReachable: true))
        #expect(d.state.snapshot?.planVersion == Fixture.version)
    }
    #expect(throws: (any Error).self) {
        try SessionFixture.plan(sync: .acknowledged(version: PlanVersionID(Fixture.planID.rawValue)))
    }
}

@Test("用户拒绝体能训练写入授权后尝试开始，App 不启动记录，提示缺少的授权及开启路径；完成授权后可正常开始。此时用户仍能在 iPhone 录入课表、维护能力档案并查看历史训练。")
func requiredAuthorizationGatesOnlyStart() throws {
    var d = SessionDriver()
    let before = d.state
    d.rejects(.start(id: Fixture.session, authorization: .missingRequired("体能训练写入")), 0,
              .missingAuthorization("体能训练写入"))
    #expect(d.state == before)
    try d.event(.browse(.wod), 1)
    try d.event(.prepare(SessionFixture.plan()), 2)
    try d.start(3)
    #expect(d.state.startedAt == SessionFixture.at(3))
}

@Test("课表有力量／技巧、WOD、素质，用户选 WOD 并开始后，第一个实际记录的阶段是 WOD；课表只有 WOD 与素质时，默认起始部分为 WOD。")
func selectedOrFirstNonemptyPartStarts() throws {
    var d = SessionDriver()
    try d.command(.selectStart(.wod), 0)
    #expect(d.state.phase == .ready)
    try d.start(1)
    let end = try d.end(10, 11)
    #expect(end.segments.map(\.part) == [.wod])
    var sparse = SessionDriver(plan: try SessionFixture.plan(parts: [.wod, .conditioning]))
    #expect(sparse.state.selectedStart == .wod)
    sparse.rejects(.selectStart(.strengthAndSkill), 0, .emptyPart(.strengthAndSkill))
    try sparse.start()
    #expect(sparse.state.currentPart == .wod)
}

@Test("力量／技巧阶段中浏览 WOD 内容，仍在记录力量／技巧；正式切到 WOD 后，整堂训练记录继续，并留下阶段切换时间。")
func browsingDoesNotSwitch() throws {
    var d = SessionDriver()
    try d.start()
    let original = d.state
    let browse = try d.event(.browse(.wod), 300)
    #expect(d.state == original)
    #expect(browse.segments.removed.isEmpty && browse.segments.appended.isEmpty)
    let switchResult = try d.command(.advance(to: .wod), 600)
    #expect(switchResult.segments.appended.first?.interval.end == SessionFixture.at(600))
    #expect(d.state.openSegment?.startedAt == SessionFixture.at(600))
    #expect(d.state.id == Fixture.session)
    let switched = d.state
    try d.event(.browse(.strengthAndSkill), 700)
    #expect(d.state == switched)
}

@Test("力量／技巧阶段从 18:00 开始，18:20 练完，休息准备至 18:25 才正式进入 WOD，则力量／技巧阶段总时长为 25 分钟，WOD 从 18:25 起记录。")
func preparationBelongsToPreviousStage() throws {
    var d = SessionDriver()
    try d.start()
    try d.event(.checkpoint, 1200)
    #expect(d.state.timing == .running)
    try d.command(.advance(to: .wod), 1500)
    let end = try d.end(1800, 1800)
    #expect(end.segments[0].totalDuration(excluding: end.pauses) == 25 * 60)
    #expect(end.segments[1].interval.start == SessionFixture.at(1500))
    #expect(end.totalDuration == 1800)
}

@Test("力量／技巧阶段可直接进入素质，过程中不生成 WOD 分段；误切后通过撤销恢复误切前的记录状态，不留下虚假的新训练阶段。")
func skipAndUndoLeaveNoFakeStage() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.advance(to: .conditioning), 600)
    #expect(try d.state.recordedSegments().map(\.part) == [.strengthAndSkill])
    try d.event(.checkpoint, 660)
    #expect(try d.state.recordedSegments().map(\.part) == [.strengthAndSkill, .conditioning])
    let undo = try d.command(.undoLastSwitch, 700)
    #expect(undo.segments.removed.map(\.part) == [.strengthAndSkill])
    let end = try d.end(800, 800)
    #expect(end.segments.map(\.part) == [.strengthAndSkill])
    #expect(end.totalDuration == 800)
}

@Test("力量／技巧误切到 WOD，30 秒后撤销且期间未暂停，这 30 秒归回力量／技巧；若力量／技巧已切到 WOD，随后又切到素质，只能撤销最近的 WOD → 素质，不能接着撤销更早的力量／技巧 → WOD。")
func undoOnlyLatestSwitchAndReattributeThirtySeconds() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.advance(to: .wod), 600)
    try d.command(.undoLastSwitch, 630)
    #expect(try d.state.recordedDuration() == 630)
    #expect(try d.state.recordedSegments().map(\.part) == [.strengthAndSkill])
    try d.command(.advance(to: .wod), 700)
    try d.command(.advance(to: .conditioning), 800)
    try d.command(.undoLastSwitch, 900)
    d.rejects(.undoLastSwitch, 901, .noSwitchToUndo)
    let end = try d.end(1000, 1000)
    #expect(end.segments.map(\.part) == [.strengthAndSkill, .wod])
    #expect(end.segments[1].interval.start == SessionFixture.at(700))
    #expect(end.segments[1].totalDuration(excluding: end.pauses) == 300)
}

@Test("某阶段从 18:00 到 18:20，其中主动暂停 5 分钟，则阶段计入时长为 15 分钟；点击继续后仍在该阶段，历史与月度统计不重复新增一次训练。")
func fiveMinutePauseLeavesFifteenMinutes() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.pause, 300)
    try d.command(.resume, 600)
    #expect(d.state.currentPart == .strengthAndSkill)
    #expect(d.state.id == Fixture.session)
    let end = try d.end(1200, 1200)
    #expect(end.totalDuration == 900)
    #expect(end.segments.count == 1)
    #expect(end.pauses.first?.interval == (try RecordedInterval(start: SessionFixture.at(300), end: SessionFixture.at(600))))
}

@Test("两端正常通信时，从任一端暂停后显示同一次训练已暂停，继续后恢复原阶段；手机断连时尝试暂停或继续，只提示到手表操作，恢复连接不会自动执行该次失败操作。")
func pauseSourcesAndDisconnectedCommandsAreNotQueued() throws {
    for source in [SessionControlSource.watch, .phone(watchReachable: true)] {
        var d = SessionDriver()
        try d.start()
        d.rejects(.pause, 10, .watchUnavailable, source: .phone(watchReachable: false))
        try d.event(.checkpoint, 20)
        #expect(d.state.timing == .running)
        try d.command(.pause, 30, source: source)
        d.rejects(.resume, 40, .watchUnavailable, source: .phone(watchReachable: false))
        try d.event(.checkpoint, 50)
        #expect(d.state.timing == .paused)
        try d.command(.resume, 60, source: source)
        #expect(d.state.currentPart == .strengthAndSkill && d.state.id == Fixture.session)
    }
}

@Test("WOD 阶段意外退出后成功恢复，仍为同一条训练的 WOD 阶段；退出前已暂停且系统状态可核实时，恢复后仍暂停，不擅自继续计时。")
func recoveryPreservesRunningAndPausedSession() throws {
    for paused in [false, true] {
        var d = SessionDriver()
        try d.start()
        try d.command(.advance(to: .wod), 600)
        if paused { try d.command(.pause, 650) }
        let before = d.state
        try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(700))), 800)
        try d.event(.recover(id: Fixture.session, planVersion: Fixture.version,
                             timing: paused ? .paused : .running), 900)
        #expect(d.state.id == before.id && d.state.startedAt == before.startedAt)
        #expect(d.state.snapshot == before.snapshot && d.state.closedSegments == before.closedSegments)
        #expect(d.state.currentPart == .wod && d.state.timing == before.timing)
        #expect(d.state.pauseStartedAt == before.pauseStartedAt)
        #expect(try d.state.recordedDuration() == (paused ? 650 : 900))
        let end = try d.end(950, 1000)
        #expect(end.conclusion == .ended(at: SessionFixture.at(1000), health: .notRequested))
        #expect(end.totalDuration == (paused ? 650 : 1000))
    }
}

@Test("WOD 阶段无法恢复时，用户沿用课表并选择从 WOD 开始新记录，无需重新拍照或填写；旧中断记录仍可回看，新记录从新的实际开始时点计时，中间缺失时间不计入任何一条记录。")
func immediateContinuationCreatesIndependentRecord() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.advance(to: .wod), 600)
    try d.command(.pause, 650)
    try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(700))), 800)
    try d.event(.recoveryFailed, 900)
    let old = try #require(d.state.completion)
    let ready = try d.event(.prepareContinuation(watchSync: .notRequested), 1000)
    #expect(ready.retainedInterruption == old)
    #expect(d.state.phase == .ready && d.state.id == nil && d.state.startedAt == nil)
    #expect(d.state.closedSegments.isEmpty && d.state.pauses.isEmpty && d.state.completion == nil)
    d.rejects(.start(id: SessionFixture.secondID, authorization: .ready), 1001, .planNotSynced(.notRequested))
    let plan = try #require(d.state.plan)
    try d.event(.prepare(ConfirmedPlan(id: plan.id, version: plan.version, enteredOn: plan.enteredOn,
        content: plan.content, watchSync: .acknowledged(version: plan.version), recommendations: plan.recommendations)), 1002)
    try d.command(.selectStart(.wod), 1003)
    d.rejects(.start(id: Fixture.session, authorization: .ready), 1004, .reusedSessionID)
    try d.start(1100, id: SessionFixture.secondID)
    let new = try d.end(1200, 1200)
    #expect(old.id != new.id && old.snapshot == new.snapshot)
    #expect(old.totalDuration == 650 && new.totalDuration == 100)
    #expect(new.startedAt == SessionFixture.at(1100))
    #expect(new.segments.map(\.part) == [.wod] && new.pauses.isEmpty)
    #expect(ready.retainedInterruption == old)
}

@Test("已有部分阶段与心率数据，会话恢复失败后仍可回看已保存内容，并明确识别中断及数据不完整；缺失区间不补造，另开的训练不覆盖这条记录。")
func failedRecoveryPreservesTimelineAndSuppliedSamples() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.advance(to: .wod), 600)
    try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(900))), 1000)
    try d.event(.recoveryFailed, 1100)
    let end = try #require(d.state.completion)
    let heartRate = HeartRateSeries(samples: [try HeartRateSample(timestamp: SessionFixture.at(100), beatsPerMinute: 120)],
        gaps: [HeartRateGap(interval: try RecordedInterval(start: SessionFixture.at(200), end: SessionFixture.at(300)))])
    let record = try end.makeRecord(heartRate: heartRate,
        activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
        notes: Fixture.notes, localSave: .notSaved, phoneSync: .notRequested)
    #expect(record.isDataIncomplete && record.conclusion.isInterrupted)
    #expect(record.heartRate == heartRate && record.segments.map(\.part) == [.strengthAndSkill, .wod])
    #expect(record.localSave == .notSaved)
    try d.event(.prepareContinuation(watchSync: .acknowledged(version: Fixture.version)), 1200)
    try d.start(1300, id: SessionFixture.secondID)
    #expect(record.heartRate == heartRate && record.id == Fixture.session)
    #expect(d.state.closedSegments.isEmpty)
}

@Test("最后可靠计时截至 18:30，18:40 打开 App 且确认无法恢复会话，保留截至 18:30 的时长与已有数据，不把未知的 10 分钟加入；仍显示中断及不完整状态。")
func interruptionStopsAt1830NotReopening1840() throws {
    var d = SessionDriver()
    try d.start()
    try d.command(.pause, 600)
    try d.command(.resume, 900)
    try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(1800))), 2400)
    try d.event(.recoveryFailed, 2400)
    let end = try #require(d.state.completion)
    #expect(end.conclusion == .interrupted(recordedThrough: SessionFixture.at(1800)))
    #expect(end.conclusion.endedAt == nil && end.totalDuration == 1500)
    #expect(end.segments.last?.interval.end == SessionFixture.at(1800))
}

@Test("无法恢复的中断记录在 App 中可回看、按有效数据参与统计，且不会因该中断记录新建健康训练补存任务；健康状态不得显示为“已保存到健康”。")
func interruptedConclusionCannotClaimHealthSave() throws {
    var d = SessionDriver()
    try d.start()
    try d.event(.interruptionDetected(evidence: .deviceConfirmedThrough(SessionFixture.at(600))), 700)
    try d.event(.recoveryFailed, 800)
    let end = try #require(d.state.completion)
    #expect(end.totalDuration == 600)
    #expect(end.conclusion.healthWrite == .notApplicable)
    #expect(end.conclusion.isInterrupted)
    d.rejects(.confirmEnd, 900, .sessionFinished)
    #expect(d.state.completion == end)
}

@Test("点击“结束训练”不会直接结束；选择“继续训练”后仍可继续当前训练；选择“确认结束”才提交结束操作。")
func twoStepEndAndCancelFromEitherDevice() throws {
    for source in [SessionControlSource.watch, .phone(watchReachable: true)] {
        var d = SessionDriver()
        try d.start()
        try d.command(.requestEnd, 600, source: source)
        #expect(d.state.phase == .active && d.state.completion == nil && d.state.endConfirmationPending)
        try d.command(.cancelEnd, 700, source: source)
        #expect(d.state.phase == .active && !d.state.endConfirmationPending)
        try d.command(.requestEnd, 800, source: source)
        try d.command(.confirmEnd, 900, source: source)
        #expect(d.state.completion?.conclusion.endedAt == SessionFixture.at(900))
        #expect(d.state.id == Fixture.session)
    }
}

@Test("手机与手表断连时尝试从手机结束，手机显示上述提示；恢复连接不会仅因该次失败操作自动结束训练。")
func disconnectedPhoneEndCannotFinishLater() throws {
    var d = SessionDriver()
    try d.start()
    d.rejects(.requestEnd, 600, .watchUnavailable, source: .phone(watchReachable: false))
    try d.event(.checkpoint, 700)
    #expect(!d.state.endConfirmationPending && d.state.completion == nil)
    try d.command(.requestEnd, 800, source: .phone(watchReachable: true))
    d.rejects(.confirmEnd, 900, .watchUnavailable, source: .phone(watchReachable: false))
    try d.event(.checkpoint, 1000)
    #expect(d.state.phase == .active && d.state.completion == nil)
    try d.command(.confirmEnd, 1100)
    #expect(d.state.completion?.conclusion.endedAt == SessionFixture.at(1100))
}

@Test("未暂停时 19:00:00 点击“结束训练”，19:00:05 确认，期间 5 秒计入训练；已暂停时执行同样操作不增加训练时长。")
func confirmationTimeCountsOnlyWhenRunning() throws {
    for paused in [false, true] {
        var d = SessionDriver()
        try d.start()
        if paused { try d.command(.pause, 3500) }
        let end = try d.end(3600, 3605)
        #expect(end.conclusion.endedAt == SessionFixture.at(3605))
        #expect(end.totalDuration == (paused ? 3500 : 3605))
        #expect(end.segments.last?.interval.end == SessionFixture.at(3605))
        if paused { #expect(end.pauses.last?.interval.end == SessionFixture.at(3605)) }
    }
}

@Test("19:00 已实际结束训练，随后本地保存失败，页面显示“重试”和“稍后处理”；用户 19:05 重试成功，仍只保存原来的一次训练，结束时间仍为 19:00，不计入等待的 5 分钟。选择稍后处理不会被当作删除或保存成功。")
func saveRetryCannotExtendFinishedTimeline() throws {
    var d = SessionDriver()
    try d.start()
    let end = try d.end(3599, 3600)
    for save in [LocalSaveStatus.failed(.unknown), .deferred(.unknown), .saved] {
        let record = try end.makeRecord(heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
            notes: Fixture.notes, localSave: save, phoneSync: .notRequested)
        #expect(record.id == Fixture.session && record.endedAt == SessionFixture.at(3600))
        #expect(record.localSave == save && record.segments == end.segments)
    }
    d.rejects(.checkpoint, 3900, .sessionFinished)
    d.rejects(.start(id: SessionFixture.secondID, authorization: .ready), 3900, .sessionFinished)
    #expect(d.state.completion == end && end.totalDuration == 3600)
}
