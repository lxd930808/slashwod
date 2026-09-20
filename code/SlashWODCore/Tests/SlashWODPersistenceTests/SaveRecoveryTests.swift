import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import Testing

@Suite("T05 保存失败、检查点与重启恢复") @MainActor
struct SaveRecoveryTests {
    @Test("19:00 结束后保存失败，19:05 重试仍只有一条记录且结束时刻不变")
    func failedSaveRetryKeepsOneRecordAndOriginalEnd() throws {
        let store = PFixture.fake()
        let repository: any TrainingRepository = try PFixture.repository(store)
        let original = try PFixture.record()
        try repository.stage(original)
        store.writes = [.succeed, .fail, .succeed]
        let error = try captureSaveError { _ = try repository.retry(id: original.id) }
        #expect(error.recoveryAvailable && error.latestStatusPersisted)
        #expect(repository.pendingTrainings().first?.localSave == .failed(.unknown))
        // 重试 API 不接收时间，等待的 5 分钟无从改写结束结论。
        let retried = try repository.retry(id: original.id)
        #expect(repository.snapshot().contents.trainings.count == 1)
        #expect(retried.endedAt == original.endedAt)
        #expect(retried.segments == original.segments)
        #expect(retried.localSave == .saved)
        #expect(retried.healthWrite == original.healthWrite)
        #expect(retried.phoneSync == .notRequested)
        #expect(try repository.durableRecord(id: original.id) == retried)
        #expect(repository.pendingTrainings().isEmpty)
    }

    @Test("正式保存前结束结论已持久化；仅检查点成功不冒报已保存")
    func endIsDurableBeforeFinalSave() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let record = try PFixture.record()
        try repository.stage(record)
        #expect(store.attempts.count == 1)
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.pendingTrainings() == [record])
        #expect(try restarted.durableRecord(id: record.id)?.endedAt == record.endedAt)
        #expect(restarted.snapshot().contents.trainings.first?.localSave == .notSaved)
    }

    @Test("稍后处理后离开并重启仍可查询待处理、重试，不等于保存或删除")
    func deferredSurvivesRestartAndHasRetryEntry() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        try repository.stage(PFixture.record())
        store.writes = [.succeed, .fail, .succeed]
        _ = try captureSaveError { _ = try repository.retry(id: PFixture.id) }
        try repository.deferSave(id: PFixture.id)
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.pendingTrainings().first?.localSave == .deferred(.unknown))
        #expect(restarted.snapshot().contents.deletedTrainings.isEmpty)
        #expect(restarted.snapshot().contents.trainings.count == 1)
        #expect(try restarted.retry(id: PFixture.id).localSave == .saved)
        #expect(restarted.snapshot().contents.trainings.count == 1)
        #expect(restarted.snapshot().contents.trainings.first?.endedAt == PFixture.end)
    }

    @Test("部分写入失败回滚，重启读到完整失败记录，重试不重复")
    func partialWriteIsNotPublishedAndRestartRecovers() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        try repository.stage(PFixture.record())
        store.writes = [.succeed, .partialWrite, .succeed]
        _ = try captureSaveError { _ = try repository.retry(id: PFixture.id) }
        #expect(store.discardedPartialWrite != nil)
        #expect(throws: PersistenceError.invalidDocument) {
            try DocumentCodec.decode(try #require(store.discardedPartialWrite))
        }
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.pendingTrainings().first?.localSave == .failed(.unknown))
        #expect(restarted.pendingTrainings().first?.endedAt == PFixture.end)
        try restarted.retry(id: PFixture.id)
        #expect(restarted.snapshot().contents.trainings.count == 1)
    }

    @Test("连失败状态也写不入时，旧 saving 检查点重启仍待处理，不默认成功")
    func failedStatusWriteLeavesUnconfirmedCheckpointRecoverable() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        try repository.stage(PFixture.record())
        store.writes = [.succeed, .fail, .fail]
        let error = try captureSaveError { _ = try repository.retry(id: PFixture.id) }
        #expect(error.recoveryAvailable && !error.latestStatusPersisted)
        #expect(repository.pendingTrainings().first?.localSave == .failed(.unknown))
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.pendingTrainings().first?.localSave == .saving)
        #expect(restarted.pendingTrainings().first?.endedAt == PFixture.end)
        try restarted.retry(id: PFixture.id)
        #expect(restarted.snapshot().contents.trainings.count == 1)
    }

    @Test("检查点完全写不入时仅内存保留，明确重启无保障；本进程仍能重试")
    func totalStorageFailureIsExplicitlyVolatile() throws {
        let store = PFixture.fake()
        store.writes = [.fail, .fail]
        let repository = try PFixture.repository(store)
        let error = try captureSaveError { _ = try repository.stage(PFixture.record()) }
        #expect(!error.recoveryAvailable && !error.latestStatusPersisted)
        #expect(repository.pendingTrainings().first?.localSave == .failed(.unknown))
        #expect(try repository.durableRecord(id: PFixture.id) == nil)
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.pendingTrainings().isEmpty) // 不承诺未落盘的数据可在重启后恢复。
        #expect(try repository.retry(id: PFixture.id).localSave == .saved)
        #expect(repository.snapshot().contents.trainings.count == 1)
    }

    @Test("首次检查点失败后救援检查点保留失败状态，不能直接跳过为成功")
    func rescueCheckpointNeverClaimsFinalSuccess() throws {
        let store = PFixture.fake()
        store.writes = [.fail, .succeed]
        let repository = try PFixture.repository(store)
        let error = try captureSaveError { _ = try repository.stage(PFixture.record()) }
        #expect(error.recoveryAvailable && error.latestStatusPersisted)
        #expect(try repository.durableRecord(id: PFixture.id)?.localSave == .failed(.unknown))
        #expect(store.attempts.count == 2)
    }

    @Test("稍后处理状态写入失败仍保留内存入口，并如实说明磁盘状态较旧")
    func deferralFailureDoesNotHidePendingRecord() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        try repository.stage(PFixture.record())
        store.writes = [.fail]
        let error = try captureSaveError { _ = try repository.deferSave(id: PFixture.id) }
        #expect(error.recoveryAvailable && !error.latestStatusPersisted)
        #expect(repository.pendingTrainings().first?.localSave == .deferred(.unknown))
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(restarted.pendingTrainings().first?.localSave == .notSaved)
        #expect(try restarted.retry(id: PFixture.id).localSave == .saved)
    }

    @Test("重复完成结果与重复重试幂等；同身份不同结论不能覆盖结束时间")
    func duplicateSubmissionIsIdempotentAndConflictRejected() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let record = try PFixture.record()
        try repository.stage(record)
        try repository.stage(record)
        let saved = try repository.retry(id: record.id)
        let count = store.attempts.count
        #expect(try repository.stage(record) == saved)
        #expect(try repository.retry(id: record.id) == saved)
        #expect(store.attempts.count == count)
        let conflict = try PFixture.record(conclusion: .ended(at: PFixture.end.addingTimeInterval(300), health: .notRequested))
        #expect(throws: PersistenceError.identityConflict(record.id)) { try repository.stage(conflict) }
        #expect(throws: PersistenceError.invalidSaveState) { try repository.stage(saved) }
        #expect(throws: PersistenceError.invalidSaveState) { try repository.deferSave(id: record.id) }
        #expect(repository.snapshot().contents.trainings == [saved])
    }

    @Test("无法恢复的中断保留可靠截止、分段、暂停及缺失，另开记录不覆盖")
    func interruptionAndNewSessionRemainIndependent() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let interrupted = try PFixture.record(conclusion: .interrupted(recordedThrough: PFixture.start.addingTimeInterval(600)))
        try repository.stage(interrupted)
        store.writes = [.fail, .succeed]
        _ = try captureSaveError { _ = try repository.retry(id: interrupted.id) }
        let restarted = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        let saved = try restarted.retry(id: interrupted.id)
        #expect(saved.endedAt == nil)
        #expect(saved.recordedThrough == interrupted.recordedThrough)
        #expect(saved.segments == interrupted.segments && saved.pauses == interrupted.pauses)
        #expect(saved.heartRate == interrupted.heartRate && saved.activeEnergy == interrupted.activeEnergy)
        #expect(saved.isDataIncomplete && saved.healthWrite == .notApplicable)
        let nextID = SessionID(UUID())
        try restarted.stage(PFixture.record(id: nextID))
        try restarted.retry(id: nextID)
        #expect(restarted.snapshot().contents.trainings.count == 2)
        #expect(try restarted.durableRecord(id: interrupted.id) == saved)
    }
    @Test("T03 确认结束结果先入检查点，保存失败及稍后重试均不让状态机重新计时")
    func sessionCompletionPersistsWithoutRetiming() throws {
        var state = TrainingSessionState(plan: PFixture.plan)
        state = try TrainingSessionStateMachine.reduce(state,
            event: .command(.start(id: PFixture.id, authorization: .ready), source: .watch),
            at: PFixture.start).state
        state = try TrainingSessionStateMachine.reduce(state,
            event: .command(.requestEnd, source: .watch), at: PFixture.end.addingTimeInterval(-5)).state
        state = try TrainingSessionStateMachine.reduce(state,
            event: .command(.confirmEnd, source: .watch), at: PFixture.end).state
        let completion = try #require(state.completion)
        let record = try completion.makeRecord(heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
            notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil),
            localSave: .notSaved, phoneSync: .notRequested)
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        try repository.stage(record)
        store.writes = [.succeed, .fail, .succeed]
        _ = try captureSaveError { _ = try repository.retry(id: record.id) }
        try repository.deferSave(id: record.id)
        let saved = try repository.retry(id: record.id)
        #expect(state.phase == .finished)
        #expect(saved.endedAt == completion.conclusion.endedAt)
        #expect(saved.segments == completion.segments)
        #expect(saved.segments.reduce(0) { $0 + $1.totalDuration(excluding: saved.pauses) } == completion.totalDuration)
        #expect(throws: SessionRejection.sessionFinished) {
            try TrainingSessionStateMachine.reduce(state, event: .checkpoint, at: PFixture.end.addingTimeInterval(300))
        }
    }

}
