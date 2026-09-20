import Testing
import SlashWODCore
import SlashWODWorkout
import SlashWODHealthTestSupport
import SlashWODPersistenceTestSupport

@MainActor @Suite("T16 训练完成接线") struct WorkoutHealthIntegrationTests {
    @Test("本机正常结束保存后写健康，重复完成不回退状态或重写") func endCompletionWritesOnce() async throws {
        let rig = try WorkoutRig(), service = FakeHealthService()
        let coordinator = try HealthCoordinator(repository: rig.repository, service: service,
            journalStore: FaultInjectingDocumentStore(disk: .init()))
        rig.controller.onLocalCompletion = { id in try? await coordinator.localTrainingEnded(id) }
        try await rig.start()
        rig.prove(10); try await rig.controller.requestEnd(at: WFixture.at(10))
        rig.prove(20); try await rig.controller.confirmEnd(at: WFixture.at(20))
        let workout = try #require(service.workouts[WFixture.id])
        #expect(try rig.controller.completedRecord()?.healthWrite == .saved(workout))
        try rig.controller.preserveCompletion()
        await rig.controller.completeEnd()
        #expect(service.saveCalls == 1)
        #expect(try rig.repository.durableRecord(id: WFixture.id)?.healthWrite == .saved(workout))
    }
}
