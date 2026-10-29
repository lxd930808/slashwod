import Foundation
import Testing
import SlashWODCore
import SlashWODWorkout
import SlashWODPersistence
import SlashWODPersistenceTestSupport

@MainActor @Suite("049 轮次日志与恢复")
struct WorkoutRoundTests {
    @Test("重启重放与系统恢复不重复计数，不产生 HealthKit 效果")
    func replayAndRecoveryKeepRounds() async throws {
        let r = try WorkoutRig(); try await r.start()
        for time: Double in [10, 20, 30] {
            r.prove(time); try await r.controller.countRound(at: WFixture.at(time))
        }
        r.prove(40); try await r.controller.undoLastRound(at: WFixture.at(40))
        let expected = r.controller.state.rounds
        #expect(expected.count == 2 && r.device.effects.count == 1)
        try r.restart()
        #expect(r.controller.state.rounds == expected && !r.controller.state.canUndoLastRound)
        r.device.recoveredProof = r.proof(60)
        try await r.controller.handleActiveWorkoutRecovery(at: WFixture.at(60))
        #expect(r.controller.state.rounds == expected && r.device.effects.count == 1)
        r.prove(70); try await r.controller.countRound(at: WFixture.at(70))
        r.prove(80); try await r.controller.requestEnd(at: WFixture.at(80))
        r.prove(90); try await r.controller.confirmEnd(at: WFixture.at(90))
        let record = try #require(try r.controller.completedRecord())
        #expect(record.rounds?.count == 3)
        try r.restart()
        #expect(try r.controller.completedRecord()?.rounds == record.rounds)
        #expect(r.device.effects.count == 2)
    }

    @Test("轮次保存失败不公布成功，重试与冷启动只有一次")
    func failedRoundWriteIsAtomic() async throws {
        let r = try WorkoutRig(); try await r.start(); r.prove(10)
        r.storage.writes = [.fail]
        await #expect(throws: WorkoutDeviceError.roundSaveFailed) { try await r.controller.countRound(at: WFixture.at(10)) }
        #expect(r.controller.state.rounds.isEmpty && !r.controller.requiresRecovery)
        #expect(r.controller.lastIssue == "轮次保存失败，请重试。")
        try await r.controller.countRound(at: WFixture.at(10))
        #expect(r.controller.lastIssue == nil)
        r.prove(20); r.storage.writes = [.fail]
        await #expect(throws: WorkoutDeviceError.roundSaveFailed) { try await r.controller.undoLastRound(at: WFixture.at(20)) }
        #expect(r.controller.state.currentRoundCount == 1 && r.controller.state.canUndoLastRound)
        try r.restart()
        #expect(r.controller.state.currentRoundCount == 1)
        #expect(r.device.effects.count == 1)
    }

    @Test("处理中拒绝计数及撤销，暂停拒绝计数且不写日志")
    func busyAndPauseDoNotCount() async throws {
        let r = try WorkoutRig(); try await r.start(); r.prove(10)
        r.device.holdNextEffect = true
        let pause = Task { try await r.controller.pause(at: WFixture.at(10)) }
        await r.device.waitForHeldEffect()
        await #expect(throws: WorkoutDeviceError.busy) { try await r.controller.countRound(at: WFixture.at(10)) }
        await #expect(throws: WorkoutDeviceError.busy) { try await r.controller.undoLastRound(at: WFixture.at(10)) }
        r.device.completeHeldEffect(); try await pause.value
        let entries = r.controller.journal.entries
        await #expect(throws: SessionRejection.roundWhilePaused) { try await r.controller.countRound(at: WFixture.at(20)) }
        #expect(r.controller.journal.entries == entries && r.controller.state.rounds.isEmpty)
    }
}
