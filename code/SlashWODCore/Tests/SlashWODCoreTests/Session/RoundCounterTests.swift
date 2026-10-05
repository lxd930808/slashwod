import Foundation
import SlashWODCore
import Testing

@Suite("049 轮次状态规则")
struct RoundCounterTests {
    @Test("开始或切换瞬间的轮次可保留到中断记录，不伪造正时长尾段", arguments: [false, true])
    func roundAtZeroLengthTail(switchPart: Bool) throws {
        var d = SessionDriver(); try d.start()
        let time: Double = switchPart ? 10 : 0
        if switchPart { try d.command(.advance(to: .wod), time) }
        try d.command(.countRound, time)
        try d.event(.interruptionDetected(evidence: .appLastKnownOnly), 20)
        try d.event(.recoveryFailed, 30)
        let record = try #require(d.state.completion).makeRecord(heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
            notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil), localSave: .notSaved, phoneSync: .notRequested)
        #expect(record.rounds?.count == 1)
        #expect(record.recordedThrough == SessionFixture.at(time))
        #expect(record.segments.count == (switchPart ? 1 : 0))
    }

    @Test("所有正式部分各从零开始，只能撤销最近一次计数")
    func countsByPartAndSingleUndo() throws {
        var d = SessionDriver()
        d.rejects(.countRound, 0, .notStarted)
        try d.start()
        var time: Double = 10
        for part in TrainingPart.allCases {
            if part != .strengthAndSkill { try d.command(.advance(to: part), time); time += 1 }
            #expect(d.state.currentRoundCount == 0 && !d.state.canUndoLastRound)
            try d.command(.countRound, time); time += 1
            try d.command(.countRound, time); time += 1
            #expect(d.state.currentRoundCount == 2)
            try d.command(.undoLastRound, time); time += 1
            #expect(d.state.currentRoundCount == 1)
            d.rejects(.undoLastRound, time, .noRoundToUndo)
            try d.command(.countRound, time); time += 1
            #expect(d.state.currentRoundCount == 2 && d.state.canUndoLastRound)
        }
        let completion = try d.end(time, time + 1)
        #expect(completion.rounds.count == 6)
        #expect(TrainingPart.allCases.allSatisfy { part in completion.rounds.filter { $0.part == part }.count == 2 })
        d.rejects(.countRound, time + 2, .sessionFinished)
    }

    @Test("暂停、手机命令、结束确认、恢复核对期间拒绝计数，原轮次不变")
    func rejectsUnavailableControls() throws {
        var d = SessionDriver(); try d.start(); try d.command(.countRound, 10)
        d.rejects(.countRound, 11, .phoneRoundNotEnabled, source: .phone(watchReachable: true))
        try d.command(.pause, 20)
        d.rejects(.countRound, 21, .roundWhilePaused)
        d.rejects(.undoLastRound, 21, .roundWhilePaused)
        try d.command(.resume, 30)
        try d.command(.requestEnd, 40)
        d.rejects(.countRound, 41, .policyNotDefined(.controlsDuringEndConfirmation))
        try d.command(.cancelEnd, 50)
        try d.event(.interruptionDetected(evidence: .appLastKnownOnly), 60)
        d.rejects(.countRound, 61, .recoveryPending)
        #expect(d.state.rounds == [TrainingRound(part: .strengthAndSkill, timestamp: SessionFixture.at(10))])
    }

    @Test("撤销误切将该段轮次随时间归回，重进下一部分仍从零计数")
    func undoSwitchKeepsRoundTimeline() throws {
        var d = SessionDriver(); try d.start(); try d.command(.countRound, 10)
        try d.command(.advance(to: .wod), 20)
        d.rejects(.undoLastRound, 21, .noRoundToUndo)
        try d.command(.countRound, 30)
        try d.command(.undoLastSwitch, 40)
        #expect(d.state.currentRoundCount == 2)
        #expect(d.state.rounds.map(\.timestamp) == [SessionFixture.at(10), SessionFixture.at(30)])
        try d.command(.advance(to: .wod), 50)
        #expect(d.state.currentRoundCount == 0)
        #expect(try d.end(60, 70).rounds.map(\.part) == [.strengthAndSkill, .strengthAndSkill])
    }

    @Test("恢复沿用原轮次；无法恢复后的续练保留旧记录，新会话不复制轮次")
    func recoveryAndContinuation() throws {
        var d = SessionDriver(); try d.start(); try d.command(.countRound, 10)
        try d.event(.interruptionDetected(evidence: .appLastKnownOnly), 20)
        try d.event(.recover(id: Fixture.session, planVersion: Fixture.version, timing: .running), 30)
        #expect(d.state.currentRoundCount == 1)
        try d.command(.countRound, 40)
        try d.event(.interruptionDetected(evidence: .appLastKnownOnly), 50)
        try d.event(.recoveryFailed, 60)
        let result = try d.event(.prepareContinuation(watchSync: .acknowledged(version: Fixture.version)), 70)
        #expect(result.retainedInterruption?.rounds.count == 2)
        #expect(d.state.rounds.isEmpty)
        try d.start(80, id: SessionFixture.secondID)
        try d.command(.countRound, 90)
        #expect(try d.end(100, 110).rounds.count == 1)
    }
}
