import Foundation
import Testing
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODHealthTestSupport

@MainActor @Suite("T16 健康写入与删除") struct HealthLifecycleTests {
    private func setup(interrupted: Bool = false) throws -> (LocalTrainingRepository, FakeHealthService, FaultInjectingDocumentStore, HealthCoordinator) {
        let repo = try PFixture.repository(PFixture.fake())
        try repo.stage(PFixture.record(conclusion: interrupted ? .interrupted(recordedThrough: PFixture.end) : .ended(at: PFixture.end, health: .notRequested)))
        try repo.retry(id: PFixture.id)
        let health = FakeHealthService(), journal = PFixture.fake()
        return (repo, health, journal, try HealthCoordinator(repository: repo, service: health, journalStore: journal))
    }
    @Test("正常结束按授权写入，仅确认回执可显示已保存") func normalEndAuthorizedSave() async throws {
        let (repo, health, _, coordinator) = try setup()
        try await coordinator.localTrainingEnded(PFixture.id)
        let id = try #require(health.workouts[PFixture.id])
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .saved(id))
        #expect(health.savedRecord?.pauses == repo.snapshot().contents.trainings[0].pauses)
        try await coordinator.retryRecoverableWrites()
        #expect(health.saveCalls == 1)
    }
    @Test("写权限被拒仍保留 App 记录；设置恢复权限后自动补存") func deniedPermissionPreservesLocalRecord() async throws {
        let (repo, health, _, coordinator) = try setup()
        health.authorization = .needsAuthorization
        try await coordinator.localTrainingEnded(PFixture.id)
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .needsAuthorization)
        #expect(repo.snapshot().contents.trainings[0].localSave == .saved)
        #expect(health.saveCalls == 0)
        health.authorization = .authorized
        try await coordinator.retryRecoverableWrites()
        #expect(health.workouts.count == 1)
    }
    @Test("明确写入失败自动补存，不生成重复健康条目") func recoverableFailureRetriesWithoutDuplicates() async throws {
        let (repo, health, _, coordinator) = try setup()
        health.saveOutcomes = [.failure, .success]
        try await coordinator.localTrainingEnded(PFixture.id)
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .retryPending(.unknown))
        try await coordinator.retryRecoverableWrites()
        try await coordinator.retryRecoverableWrites()
        #expect(health.saveCalls == 2 && health.workouts.count == 1)
    }
    @Test("结果不明不冒报成功；重启核对已提交条目而不重写") func unknownCommittedReconcilesAfterRestart() async throws {
        let (repo, health, journal, coordinator) = try setup()
        health.saveOutcomes = [.unknown(committed: true)]
        try await coordinator.localTrainingEnded(PFixture.id)
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .awaitingConfirmation)
        let restarted = try HealthCoordinator(repository: repo, service: health, journalStore: journal)
        try await restarted.retryRecoverableWrites()
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .saved(try #require(health.workouts[PFixture.id])))
        #expect(health.saveCalls == 1 && health.workouts.count == 1)
    }
    @Test("结果未知且查不到不证明不存在，不重写") func unknownUnobservableNeverBlindlyResaves() async throws {
        let (repo, health, _, coordinator) = try setup()
        health.saveOutcomes = [.unknown(committed: false)]
        try await coordinator.localTrainingEnded(PFixture.id)
        for _ in 0..<3 { try await coordinator.retryRecoverableWrites() }
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .awaitingConfirmation)
        #expect(health.saveCalls == 1)
    }
    @Test("中断记录永不触发健康写入") func interruptedNeverWritesHealth() async throws {
        let (repo, health, _, coordinator) = try setup(interrupted: true)
        try await coordinator.localTrainingEnded(PFixture.id)
        try await coordinator.retryRecoverableWrites()
        #expect(health.saveCalls == 0)
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .notApplicable)
    }
    @Test("写入预留落盘失败不得调用健康") func journalFailurePreventsSideEffect() async throws {
        let (repo, health, journal, coordinator) = try setup()
        journal.writes = [.succeed, .fail]
        await #expect(throws: PersistenceError.storageUnavailable) { try await coordinator.localTrainingEnded(PFixture.id) }
        #expect(health.saveCalls == 0)
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .notRequested)
    }
    @Test("删除仅精确关联本 App 条目，不删其他来源或同时间记录") func deletionOnlyExactOwnWorkout() async throws {
        let (repo, health, _, coordinator) = try setup()
        try await coordinator.localTrainingEnded(PFixture.id)
        let otherID = SessionID(UUID())
        _ = await health.save(try PFixture.record(id: otherID, status: .saved))
        let foreign = HealthWorkoutID(UUID()); health.otherSourceWorkouts.insert(foreign)
        try await coordinator.deleteTraining(PFixture.id)
        #expect(repo.snapshot().contents.trainings.isEmpty)
        #expect(repo.snapshot().contents.deletedTrainings[0].healthDeletion == .deleted)
        #expect(health.workouts[otherID] != nil && health.otherSourceWorkouts.contains(foreign))
        try await coordinator.retryRecoverableWrites()
        #expect(health.workouts[PFixture.id] == nil)
    }
    @Test("健康删除失败仍先删 App 并排除统计，保留手动重试") func deletionFailurePersistsTombstoneAndRetry() async throws {
        let (repo, health, journal, coordinator) = try setup()
        try await coordinator.localTrainingEnded(PFixture.id)
        health.deletionFails = true
        try await coordinator.deleteTraining(PFixture.id)
        #expect(repo.snapshot().contents.trainings.isEmpty)
        #expect(coordinator.pendingDeletions.count == 1)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let stats = try TrainingStatistics.monthly(records: repo.snapshot().contents.trainings,
            month: YearMonth(year: 2026, month: 9), calendar: calendar)
        #expect(stats.recordsByDay.isEmpty)
        let restarted = try HealthCoordinator(repository: repo, service: health, journalStore: journal)
        health.deletionFails = false
        try await restarted.retryDeletion(PFixture.id)
        #expect(restarted.pendingDeletions.isEmpty)
        #expect(repo.snapshot().contents.trainings.isEmpty)
    }
    @Test("关联无法确认不冒报健康已删除") func deletionAssociationUnknownRetainsRetry() async throws {
        let (repo, health, _, coordinator) = try setup()
        try await coordinator.localTrainingEnded(PFixture.id)
        health.associationUnknown = true
        try await coordinator.deleteTraining(PFixture.id)
        #expect(repo.snapshot().contents.trainings.isEmpty)
        #expect(coordinator.pendingDeletions.count == 1 && health.workouts.count == 1)
    }
    @Test("保存等待期间删除，晚到成功被清理且不复活") func deletionDuringInFlightSave() async throws {
        let (repo, health, _, coordinator) = try setup()
        health.suspendSave = true
        let saving = Task { try await coordinator.localTrainingEnded(PFixture.id) }
        while health.saveCalls == 0 { await Task.yield() }
        try await coordinator.deleteTraining(PFixture.id)
        #expect(repo.snapshot().contents.trainings.isEmpty)
        health.resumeSave()
        try await saving.value
        #expect(repo.snapshot().contents.trainings.isEmpty && health.workouts.isEmpty)
        #expect(repo.snapshot().contents.deletedTrainings[0].healthDeletion == .deleted)
    }
    @Test("删除后单独确认的能力及当前选择保留") func deletionPreservesConfirmedAbilities() async throws {
        let (repo, _, _, coordinator) = try setup()
        let ability = try BFixture.ability()
        let profile = try AbilityProfile(records: [ability], selections: [AbilitySelection(key: ability.key, current: .selected(ability.id))], deletedRecordIDs: [])
        try repo.saveConfirmedAbilities(profile, expecting: repo.snapshot().contents.abilities)
        try await coordinator.deleteTraining(PFixture.id)
        #expect(repo.snapshot().contents.abilities == profile)
    }
    @Test("健康成功后本机提交失败，重启核对/提交状态不重写", arguments: [false, true])
    func successFollowedByPersistenceFailureDoesNotDuplicate(journalFails: Bool) async throws {
        let store = PFixture.fake(), repo = try PFixture.repository(store)
        try repo.stage(PFixture.record()); try repo.retry(id: PFixture.id)
        let health = FakeHealthService(), journal = PFixture.fake()
        let coordinator = try HealthCoordinator(repository: repo, service: health, journalStore: journal)
        if journalFails { journal.writes = [.succeed, .succeed, .fail] }
        else { store.writes = [.succeed, .fail] }
        await #expect(throws: PersistenceError.storageUnavailable) { try await coordinator.localTrainingEnded(PFixture.id) }
        #expect(repo.snapshot().contents.trainings[0].healthWrite == .awaitingConfirmation)
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        let restarted = try HealthCoordinator(repository: reopened, service: health, journalStore: FaultInjectingDocumentStore(disk: journal.disk))
        try await restarted.retryRecoverableWrites()
        #expect(health.saveCalls == 1 && health.workouts.count == 1)
        #expect(reopened.snapshot().contents.trainings[0].healthWrite == .saved(try #require(health.workouts[PFixture.id])))
    }
    @Test("删除墓碑落盘失败不调用健康，不误报 App 已删") func deletionStorageFailureHasNoHealthSideEffect() async throws {
        let store = PFixture.fake(), repo = try PFixture.repository(store)
        try repo.stage(PFixture.record()); try repo.retry(id: PFixture.id)
        let health = FakeHealthService(), coordinator = try HealthCoordinator(repository: repo, service: health, journalStore: PFixture.fake())
        store.writes = [.fail]
        await #expect(throws: PersistenceError.storageUnavailable) { try await coordinator.deleteTraining(PFixture.id) }
        #expect(repo.snapshot().contents.trainings.count == 1 && health.deleteCalls == 0)
    }
    @Test("手机断连删除不冒报健康成功，所有者取消补存后才能确认") func disconnectedOwnerDeletionWaitsForAcknowledgement() async throws {
        let (watchRepo, native, _, watch) = try setup()
        native.saveOutcomes = [.failure, .success]
        try await watch.localTrainingEnded(PFixture.id)
        let phoneRepo = try PFixture.repository(PFixture.fake())
        _ = try phoneRepo.importBackup(watchRepo.exportBackup())
        let wire = FakeOwnerDeletionTransport(owner: watch, repository: watchRepo)
        let phone = try HealthCoordinator(repository: phoneRepo, service: OwnerHealthDeletionService(transport: wire), journalStore: PFixture.fake())
        wire.connected = false
        try await phone.deleteTraining(PFixture.id)
        #expect(phoneRepo.snapshot().contents.trainings.isEmpty && phone.pendingDeletions.count == 1)
        // 断连期间所有者可能完成旧补存，但手机仍明确报告健康未删。
        try await watch.retryRecoverableWrites()
        #expect(native.workouts.count == 1)
        wire.connected = true
        try await phone.retryDeletion(PFixture.id)
        #expect(phone.pendingDeletions.isEmpty && native.workouts.isEmpty)
        try await watch.retryRecoverableWrites()
        #expect(native.saveCalls == 2 && watchRepo.snapshot().contents.trainings.isEmpty)
        try await phone.retryDeletion(PFixture.id)
        #expect(native.deleteCalls == 1)
    }
    @Test("删除明确未提交的补存任务，取消后不再补写") func deletionCancelsKnownUncommittedRetry() async throws {
        let (repo, service, _, coordinator) = try setup()
        service.saveOutcomes = [.failure]
        try await coordinator.localTrainingEnded(PFixture.id)
        try await coordinator.deleteTraining(PFixture.id)
        #expect(repo.snapshot().contents.deletedTrainings[0].healthDeletion == .notApplicable)
        try await coordinator.retryRecoverableWrites()
        #expect(service.saveCalls == 1 && service.deleteCalls == 0)
    }
    @Test("错误的 workout UUID 不匹配，不触碰健康条目") func wrongWorkoutIdentityNeverDeletes() async throws {
        let (_, health, _, coordinator) = try setup()
        try await coordinator.localTrainingEnded(PFixture.id)
        let expected = HealthWorkoutID(UUID())
        let status = await health.delete(session: PFixture.id, expected: expected)
        #expect(status == .awaitingConfirmation(workout: expected) && health.workouts.count == 1)
    }

}

@MainActor private final class FakeOwnerDeletionTransport: HealthDeletionTransport {
    let owner: HealthCoordinator
    let repository: LocalTrainingRepository
    var connected = true
    init(owner: HealthCoordinator, repository: LocalTrainingRepository) { self.owner = owner; self.repository = repository }
    func deleteOnOwner(session: SessionID, expected: HealthWorkoutID?) async -> HealthDeletionStatus {
        guard connected else { return .awaitingConfirmation(workout: expected) }
        do {
            try await owner.deleteTraining(session, expected: expected)
            return repository.snapshot().contents.deletedTrainings.first { $0.id == session }?.healthDeletion ?? .awaitingConfirmation(workout: expected)
        } catch { return .awaitingConfirmation(workout: expected) }
    }
}

@MainActor @Suite("T19 持久健康删除事项")
struct T19DeletionPersistenceTests {
    @Test("D06 App删除且健康失败后重开仓储仍可重试，不恢复训练或误报完成")
    func deletionQueueSurvivesRepositoryReopen() async throws {
        let store = PFixture.fake()
        let repo = try PFixture.repository(store)
        try repo.stage(PFixture.record())
        try repo.retry(id: PFixture.id)
        let journal = PFixture.fake(), service = FakeHealthService()
        let health = try HealthCoordinator(repository: repo, service: service, journalStore: journal)
        try await health.localTrainingEnded(PFixture.id)
        service.deletionFails = true
        try await health.deleteTraining(PFixture.id)
        let reopened = try PFixture.repository(store)
        let resumed = try HealthCoordinator(repository: reopened, service: service, journalStore: journal)
        #expect(reopened.snapshot().contents.trainings.isEmpty)
        #expect(resumed.pendingDeletions.map(\.id) == [PFixture.id])
        #expect(!TrainingDeletionText.healthResult(resumed.pendingDeletions[0].healthDeletion).contains("已确认删除"))
        service.deletionFails = false
        try await resumed.retryDeletion(PFixture.id)
        #expect(resumed.pendingDeletions.isEmpty)
        #expect(reopened.snapshot().contents.deletedTrainings[0].healthDeletion == .deleted)
        #expect(reopened.snapshot().contents.trainings.isEmpty)
    }
}
