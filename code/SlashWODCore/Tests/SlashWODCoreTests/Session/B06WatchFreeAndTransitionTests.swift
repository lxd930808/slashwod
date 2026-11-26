import Foundation
import SlashWODCore
import Testing

@Suite("B06 正式段与过渡计时")
struct B06SessionTests {
    @Test("拍表与再开段分离时间线，取消结束仍处于过渡")
    func finishAndResume() throws {
        var state = try TrainingSessionState(plan: SessionFixture.plan())
        func send(_ action: SessionAction, _ time: Double) throws {
            state = try TrainingSessionStateMachine.reduce(state, event: .command(action, source: .watch),
                at: SessionFixture.at(time)).state
        }

        try send(.selectStart(.wod), 0)
        try send(.start(id: Fixture.session, authorization: .ready), 0)
        try send(.pause, 30)
        try send(.resume, 45)
        try send(.countRound, 60)
        try send(.finishCurrentStageAndEnterTransition, 75)
        #expect(state.openSegment?.kind == .transition)
        #expect(state.closedSegments.map(\.kind) == [.active])
        #expect(state.closedSegments.first?.totalDuration(excluding: state.pauses) == 60)
        #expect(state.currentRoundCount == 1)
        #expect(!state.canUndoLastSwitch && !state.canUndoLastRound)
        #expect(throws: SessionRejection.stageAlreadyFinished) { try send(.countRound, 75) }
        #expect(throws: SessionRejection.stageAlreadyFinished) { try send(.advance(to: .conditioning), 75) }

        try send(.requestEnd, 90)
        #expect(throws: SessionRejection.policyNotDefined(.controlsDuringEndConfirmation)) {
            try send(.resumeFromTransition(to: .conditioning), 95)
        }
        try send(.cancelEnd, 100)
        #expect(state.openSegment?.kind == .transition && !state.endConfirmationPending)
        try send(.resumeFromTransition(to: .conditioning), 195)
        #expect(state.currentPart == .conditioning)
        #expect(state.openSegment?.kind == .active && !state.canUndoLastSwitch)
        try send(.requestEnd, 215)
        try send(.confirmEnd, 225)
        let completion = try #require(state.completion)
        #expect(completion.activeWorkoutDuration == 90)
        #expect(completion.transitionDuration == 120)
        #expect(completion.totalDuration == 210)
        #expect(completion.segments.map(\.kind) == [.active, .transition, .active])
        #expect(completion.rounds.count == 1)
    }

    @Test("自由训练可以反复分段、撤销误切，并从过渡开始下一自定义分段")
    func freeSegmentNumbers() throws {
        let plan = try ConfirmedPlan.freeWorkout(on: Fixture.day)
        var state = TrainingSessionState(plan: plan)
        func send(_ action: SessionAction, _ time: Double) throws {
            state = try TrainingSessionStateMachine.reduce(state, event: .command(action, source: .watch),
                at: SessionFixture.at(time)).state
        }

        #expect(plan.watchSync == .notRequested)
        try send(.start(id: Fixture.session, authorization: .ready), 0)
        try send(.countRound, 10)
        try send(.startNextActiveSegment, 10)
        try send(.countRound, 10)
        #expect(state.currentRoundCount == 1)
        try send(.undoLastSwitch, 15)
        #expect(state.currentRoundCount == 2)
        #expect(state.openSegment?.stageID == "1")
        try send(.startNextActiveSegment, 20)
        try send(.finishCurrentStageAndEnterTransition, 30)
        try send(.startNextActiveSegment, 50)
        try send(.startNextActiveSegment, 60)
        #expect(state.nextStage?.title == "Segment 5")
        try send(.requestEnd, 70)
        try send(.confirmEnd, 70)

        let completion = try #require(state.completion)
        let record = try completion.makeRecord(heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
            notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil),
            localSave: .notSaved, phoneSync: .notRequested)
        #expect(record.isFreeWorkout && record.startSnapshot.isFreeWorkout)
        #expect(record.segments.map(\.stageID) == ["1", "2", "2", "3", "4"])
        #expect(record.activeWorkoutDuration == 50 && record.transitionDuration == 20)
        #expect(try JSONDecoder().decode(TrainingRecord.self, from: JSONEncoder().encode(record)) == record)
    }
}
