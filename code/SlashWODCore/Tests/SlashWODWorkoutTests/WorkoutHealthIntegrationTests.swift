import Testing
import SlashWODWorkoutTestSupport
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

@MainActor struct G04DeferredSaveTests {
    @Test("G04 稍后处理不是重试：持久待处理入口跨重启保留，后续重试不重计时")
    func deferredCompletionPersistsAcrossRestartWithoutRetrying() async throws {
        let repository = try FaultInjectingTrainingRepository(disk: .init(), initialData: WFixture.initial)
        let journalDisk = FaultInjectingDocumentStore.Disk(), device = FakeWorkoutDevice()
        let controller = try WorkoutController(plan: WFixture.plan(), device: device,
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: journalDisk)), repository: repository)
        try await controller.start(id: WFixture.id, at: WFixture.at(0))
        device.proof = WorkoutEvidence(identity: WorkoutIdentity(id: WFixture.id, version: WFixture.version, startedAt: WFixture.at(0)),
            timing: .running, through: WFixture.at(10))
        try await controller.requestEnd(at: WFixture.at(10))
        device.proof = WorkoutEvidence(identity: WorkoutIdentity(id: WFixture.id, version: WFixture.version, startedAt: WFixture.at(0)),
            timing: .running, through: WFixture.at(20))
        repository.store.writes = [.succeed, .fail, .succeed]
        await #expect(throws: (any Error).self) { try await controller.confirmEnd(at: WFixture.at(20)) }
        #expect(controller.state.phase == .finished)
        let before = device.effects
        try controller.deferCompletion()
        if case .deferred = controller.completionSaveStatus {} else { Issue.record("必须持久标记稍后处理") }
        let reopened = try FaultInjectingTrainingRepository(disk: repository.store.disk, initialData: WFixture.initial)
        #expect(reopened.pendingTrainings().map(\.id) == [WFixture.id])
        if case .deferred = try reopened.durableRecord(id: WFixture.id)?.localSave {} else { Issue.record("重启丢失待处理状态") }
        #expect(device.effects == before)
        try reopened.retry(id: WFixture.id)
        #expect(reopened.pendingTrainings().isEmpty)
        #expect(try reopened.durableRecord(id: WFixture.id)?.recordedThrough == WFixture.at(20))
    }
}
