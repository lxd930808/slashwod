import Foundation
import Testing
import SlashWODCore
import SlashWODWorkout
import SlashWODWorkoutTestSupport
import SlashWODPersistenceTestSupport
import SlashWODPersistence
import SlashWODSyncTestSupport
import SlashWODConnectivity
import SlashWODUI

enum WFixture {
    static func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "77000000-0000-0000-0000-%012d", n))! }
    static let id = SessionID(uuid(1))
    static let version = PlanVersionID(uuid(2))
    static func at(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_789_927_200 + n) }
    static var initial: LocalData {
        LocalData(trainings: [], deletedTrainings: [], abilities: try! AbilityProfile(records: [], selections: [], deletedRecordIDs: []),
            personalProfile: PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
            preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [],
            aiConsent: AIConsent(courseParsing: false, abilityRecommendations: false, bodyInformation: false, providerModelTraining: false),
            displayPreferences: DisplayPreferences(weightUnit: .kg))
    }
    static func plan() throws -> ConfirmedPlan {
        let text = TrainingSection(text: "虚构训练", unitStatus: .unspecified)
        return try ConfirmedPlan(id: PlanID(uuid(3)), version: version,
            enteredOn: CalendarDay(year: 2026, month: 9, day: 20),
            content: TrainingContent(strengthAndSkill: text, wod: text, conditioning: text),
            watchSync: .acknowledged(version: version),
            recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested))
    }
}
@MainActor final class WorkoutRig {
    let disk = FaultInjectingDocumentStore.Disk()
    let device = FakeWorkoutDevice()
    let storage: FaultInjectingDocumentStore
    let repository: LocalTrainingRepository
    var controller: WorkoutController!
    var now = WFixture.at(0)
    init(routinePersistInterval: TimeInterval = 0) throws {
        storage = FaultInjectingDocumentStore(disk: disk)
        repository = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: .init()), initialData: WFixture.initial)
        controller = try WorkoutController(plan: WFixture.plan(), device: device,
            store: WorkoutJournalStore(store: storage), repository: repository,
            routinePersistInterval: routinePersistInterval, clock: { [weak self] in self!.now })
    }
    func start() async throws { try await controller.start(id: WFixture.id, at: WFixture.at(0)) }
    func proof(_ n: Double) -> WorkoutEvidence {
        WorkoutEvidence(identity: WorkoutIdentity(id: WFixture.id, version: WFixture.version, startedAt: WFixture.at(0)),
                        timing: controller.state.timing, through: WFixture.at(n))
    }
    func prove(_ n: Double) { now = WFixture.at(n); device.proof = proof(n) }
    func restart() throws {
        controller = try WorkoutController(plan: WFixture.plan(), device: device,
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: disk)), clock: { [weak self] in self!.now })
    }
}

@MainActor struct WorkoutRequirementsTests {
    @Test func soloStartReplaysConfirmedFeelingWithoutReadingLaterChanges() async throws {
        // WorkoutRig 初始化会写入 Watch 日志，手机独立计时使用自己的日志槽。
        let disk = FaultInjectingDocumentStore.Disk()
        let repository = try LocalTrainingRepository(store: FaultInjectingDocumentStore(disk: .init()),
            initialData: WFixture.initial)
        let engine = try WorkoutController(plan: WFixture.plan(), device: FakeWorkoutDevice(),
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: disk)),
            repository: repository, phoneSolo: true, clock: { WFixture.at(0) })
        let start = WFixture.at(0)
        try repository.savePreWorkoutCheckIn(.okay, at: start)
        try await engine.start(id: WFixture.id, at: start)
        let frozen = try #require(engine.state.snapshot)
        let day = try PreWorkoutCheckIn.localDay(at: start, calendar: .current)
        #expect(frozen.preWorkoutCheckIn == PreWorkoutCheckIn(day: day, feeling: .okay, recordedAt: start))

        try repository.savePreWorkoutCheckIn(.tired, at: WFixture.at(10))
        let history = repository.snapshot().contents.preWorkoutCheckIns
        #expect(PreWorkoutCheckIn.latest(in: history, on: day)?.feeling == .tired)
        #expect(engine.state.snapshot == frozen)

        let reopened = try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: disk))
        let journal = try #require(try reopened.load())
        #expect(journal.phoneSolo == true)
        let replayed = try journal.replay()
        #expect(replayed.id == WFixture.id)
        #expect(replayed.startedAt == start)
        #expect(replayed.snapshot == frozen)
    }

    @Test func repeatedSensorSamplesDoNotWriteOrNotify() async throws {
        let r = try WorkoutRig()
        try await r.start()
        let heartRate = try HeartRateSample(timestamp: WFixture.at(2), beatsPerMinute: 140)
        let energy = try WorkoutEnergySample(id: WFixture.uuid(20),
            interval: RecordedInterval(start: WFixture.at(1), end: WFixture.at(2)), kilocalories: 2)
        var changes = 0
        r.controller.onChange = { changes += 1 }
        let writes = r.storage.attempts.count

        r.device.emit(.heartRate(heartRate))
        r.device.emit(.energy(energy))
        #expect(r.storage.attempts.count == writes + 2)
        #expect(changes == 2)

        r.device.emit(.heartRate(heartRate))
        r.device.emit(.energy(energy))
        r.device.emit(.energy(try WorkoutEnergySample(id: energy.id, interval: energy.interval, kilocalories: 3)))
        #expect(r.storage.attempts.count == writes + 2)
        #expect(changes == 2)
        #expect(r.controller.journal.energy == [energy])

        let earlier = try HeartRateSample(timestamp: WFixture.at(1), beatsPerMinute: 130)
        r.device.emit(.heartRate(earlier))
        #expect(r.controller.journal.heartRate == [heartRate, earlier])
        #expect(r.controller.latestHeartRate == heartRate)
        try r.restart()
        #expect(r.controller.latestHeartRate == heartRate)
    }

    @Test(arguments: [false, true])
    func routineWritesCoalesceUntilTimedOrForcedSave(explicitFlush: Bool) async throws {
        let r = try WorkoutRig(routinePersistInterval: 5)
        try await r.start()
        let writes = r.storage.attempts.count
        func emitSamples(at second: Double) throws {
            r.device.emit(.heartRate(try HeartRateSample(timestamp: WFixture.at(second), beatsPerMinute: 140 + second)))
            if explicitFlush {
                r.device.emit(.energyTotal(.init(startedAt: WFixture.at(0), through: WFixture.at(second),
                    kilocalories: Decimal(second))))
            } else {
                r.device.emit(.energy(try WorkoutEnergySample(id: WFixture.uuid(20 + Int(second)),
                    interval: RecordedInterval(start: WFixture.at(second - 1), end: WFixture.at(second)), kilocalories: 1)))
            }
        }

        for second in [1.0, 2, 3, 4] {
            r.prove(second)
            try r.controller.checkpoint(at: r.now)
            try emitSamples(at: second)
            #expect(r.controller.state.reliableThrough == WFixture.at(second))
            #expect(r.controller.latestHeartRate?.timestamp == WFixture.at(second))
            #expect(try r.controller.recordedActiveEnergy().kilocalories == Decimal(second))
            #expect(r.storage.attempts.count == writes)
        }

        r.prove(5)
        try r.controller.checkpoint(at: r.now)
        #expect(r.storage.attempts.count == writes + 1)
        let checkpoint = try #require(try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: r.disk)).load())
        #expect(try checkpoint.replay().reliableThrough == WFixture.at(5))
        #expect(checkpoint.heartRate.count == 4)
        #expect(checkpoint.energy.count == 4)

        r.prove(6)
        try r.controller.checkpoint(at: r.now)
        try emitSamples(at: 6)
        #expect(r.storage.attempts.count == writes + 1)
        if explicitFlush {
            try r.controller.flushPendingJournal()
        } else {
            try await r.controller.countRound(at: r.now)
        }
        try r.controller.flushPendingJournal()
        #expect(r.storage.attempts.count == writes + 2)

        let savedJournal = r.controller.journal
        try r.restart()
        #expect(r.controller.journal == savedJournal)
        #expect(r.controller.state.reliableThrough == WFixture.at(6))
        #expect(r.controller.state.currentRoundCount == (explicitFlush ? 0 : 1))
        r.device.recoveredProof = r.proof(6)
        try await r.controller.handleActiveWorkoutRecovery(at: r.now)
        #expect(!r.controller.requiresRecovery)
        #expect(r.controller.latestHeartRate?.timestamp == WFixture.at(6))
        #expect(try r.controller.recordedActiveEnergy().kilocalories == (explicitFlush ? 6 : 5))
    }

    @Test func bufferedSamplesSurviveCheckpointWriteFailure() async throws {
        let r = try WorkoutRig(routinePersistInterval: 5)
        try await r.start()
        r.prove(2)
        try r.controller.checkpoint(at: r.now)
        let sample = try HeartRateSample(timestamp: r.now, beatsPerMinute: 130)
        r.device.emit(.heartRate(sample))
        r.device.emit(.energyTotal(.init(startedAt: WFixture.at(0), through: r.now, kilocalories: 2)))

        r.prove(5)
        r.storage.writes = [.fail, .succeed, .succeed]
        #expect(throws: PersistenceError.storageUnavailable) { try r.controller.checkpoint(at: r.now) }
        #expect(r.device.abandonCalls == 1)
        let saved = try #require(try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: r.disk)).load())
        #expect(try saved.replay().completion?.conclusion == .interrupted(recordedThrough: WFixture.at(5)))
        #expect(saved.heartRate == [sample])
        #expect(saved.energy.count == 1)
    }

    @Test func flushWhileRecoveryRequiredPreservesPendingOperationOnDisk() async throws {
        let r = try WorkoutRig(routinePersistInterval: 5)
        try await r.start()
        r.prove(2)
        try r.controller.checkpoint(at: r.now)

        r.prove(3)
        // 仅预留写入成功，暂停结果与随后尝试保存的中断状态均写入失败。
        r.storage.writes = [.succeed, .fail, .fail]
        await #expect(throws: PersistenceError.storageUnavailable) {
            try await r.controller.pause(at: r.now)
        }
        try #require(r.controller.requiresRecovery)
        try #require(r.controller.journal.pending == nil)
        let recoveryPoint = try #require(try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: r.disk)).load())
        try #require(recoveryPoint.pending?.input == .pause)
        #expect(recoveryPoint.pending?.date == r.now)
        #expect(try recoveryPoint.replay().reliableThrough == WFixture.at(2))
        let writes = r.storage.attempts.count

        try r.controller.flushPendingJournal()

        #expect(r.storage.attempts.count == writes)
        #expect(try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: r.disk)).load() == recoveryPoint)
    }

    @Test func cachedEnergyTracksSamplesTimingAndPauses() async throws {
        let r = try WorkoutRig(routinePersistInterval: 5)
        try await r.start()
        func check(_ expected: Decimal?, completeness: EnergyCompleteness = .missingSamples) throws {
            let state = r.controller.state
            let interval = try RecordedInterval(start: #require(state.startedAt), end: #require(state.reliableThrough))
            let samples = try r.controller.journal.energy.map {
                try EstimatedActivitySample(interval: $0.interval, kilocalories: $0.kilocalories)
            }
            let uncached = try TrainingStatistics.activeEnergy(samples: samples, during: interval,
                pauses: state.recordedPauses(), coverage: .incomplete).recordValue()
            #expect(uncached.kilocalories == expected)
            #expect(uncached.completeness == completeness)
            #expect(try r.controller.recordedActiveEnergy() == uncached)
            #expect(try r.controller.recordedActiveEnergy() == uncached)
        }
        func emit(_ id: Int, from start: Double, through end: Double, kilocalories: Decimal) throws {
            r.device.emit(.energy(try WorkoutEnergySample(id: WFixture.uuid(id),
                interval: RecordedInterval(start: WFixture.at(start), end: WFixture.at(end)), kilocalories: kilocalories)))
        }

        r.prove(2); try r.controller.checkpoint(at: r.now)
        try check(nil)
        try emit(20, from: 0, through: 2, kilocalories: 1.25)
        try check(1.25)
        try emit(21, from: 2, through: 4, kilocalories: 2.5)
        try check(1.25)
        r.prove(4); try r.controller.checkpoint(at: r.now)
        try check(3.75)
        try emit(22, from: 4, through: 7, kilocalories: 10)
        r.prove(5); try await r.controller.pause(at: r.now)
        try check(3.75)
        r.prove(7); try r.controller.checkpoint(at: r.now)
        try check(3.75, completeness: .cannotSeparateActivePauses)
        r.prove(8); try await r.controller.resume(at: r.now)
        try check(3.75, completeness: .cannotSeparateActivePauses)
        try emit(23, from: 8, through: 9, kilocalories: 0.5)
        r.prove(9); try r.controller.checkpoint(at: r.now)
        try check(4.25, completeness: .cannotSeparateActivePauses)
        try emit(24, from: 8, through: 9, kilocalories: 1)
        #expect(throws: StatisticsError.overlappingEnergySamples) { try r.controller.recordedActiveEnergy() }
    }

    @Test(arguments: [WorkoutAuthorization.healthDataUnavailable, .workoutWriteDenied, .workoutWriteNotDetermined])
    func noAuthorizationBypass(permission: WorkoutAuthorization) async throws {
        let r = try WorkoutRig(); r.device.permission = permission
        await #expect(throws: WorkoutDeviceError.authorization(permission)) { try await r.controller.start(id: WFixture.id, at: WFixture.at(0)) }
        await #expect(throws: SessionRejection.notStarted) { try await r.controller.advance(to: .wod, at: WFixture.at(1)) }
        try r.controller.checkpoint(at: WFixture.at(100))
        #expect(r.device.effects.isEmpty)
        #expect(r.controller.state.phase == .ready)
        #expect(r.controller.state.startedAt == nil)
        #expect(r.controller.state.reliableThrough == nil)
        #expect(permission.guidance != nil)
        await #expect(throws: WorkoutDeviceError.authorization(permission)) {
            try await r.device.perform(.begin(WorkoutIdentity(id: WFixture.id, version: WFixture.version, startedAt: WFixture.at(0)), .wod), at: WFixture.at(0))
        }
    }
    @Test func deniedRequestDoesNotPretendToReprompt() async throws {
        let r = try WorkoutRig(); r.device.permission = .workoutWriteDenied
        #expect(try await r.controller.requestAuthorization() == .workoutWriteDenied)
        #expect(r.device.authorizationRequests == 0)
        r.device.permission = .workoutWriteNotDetermined; r.device.authorizationResult = .workoutWriteDenied
        #expect(try await r.controller.requestAuthorization() == .workoutWriteDenied)
        await #expect(throws: WorkoutDeviceError.authorization(.workoutWriteDenied)) { try await r.start() }
    }
    @Test func failedNativeStartNeverStartsTimer() async throws {
        let r = try WorkoutRig(); r.device.nextFailure = .startFailed
        await #expect(throws: WorkoutDeviceError.startFailed) { try await r.start() }
        #expect(r.controller.state.phase == .ready)
        #expect(r.controller.state.reliableThrough == nil)
        #expect(r.device.mirroringCalls == 0)
    }
    @Test func noEvidenceDoesNotExtendToDiscovery() async throws {
        let r = try WorkoutRig(); try await r.start()
        r.prove(30); try r.controller.checkpoint(at: WFixture.at(30))
        r.now = WFixture.at(600); r.device.proof = nil
        r.device.emit(.failed(.anotherWorkoutStarted))
        let record = try #require(try r.controller.completedRecord())
        #expect(record.conclusion == .interrupted(recordedThrough: WFixture.at(30)))
        #expect(record.segments.reduce(0) { $0 + $1.totalDuration(excluding: record.pauses) } == 30)
        #expect(record.conclusion.healthWrite == .notApplicable)
        #expect(r.controller.state.phase == .finished)
    }
    @Test func latestHeartRateIsNotContinuityEvidence() async throws {
        let r = try WorkoutRig(); try await r.start()
        r.prove(30); try r.controller.checkpoint(at: WFixture.at(30))
        r.device.emit(.heartRate(try HeartRateSample(timestamp: WFixture.at(590), beatsPerMinute: 120)))
        r.now = WFixture.at(600); r.device.emit(.failed(.anotherWorkoutStarted))
        let record = try #require(try r.controller.completedRecord())
        #expect(record.recordedThrough == WFixture.at(30))
        #expect(record.heartRate.samples.isEmpty)
    }
    @Test func lockedQueryDoesNotEndSessionOrBlockSave() async throws {
        let r = try WorkoutRig(); try await r.start(); r.device.locked = true; r.device.query()
        #expect(r.controller.state.phase == .active)
        r.prove(10); try await r.controller.requestEnd(at: WFixture.at(10))
        r.prove(20); try await r.controller.confirmEnd(at: WFixture.at(20))
        #expect(try r.repository.durableRecord(id: WFixture.id)?.localSave == .saved)
        #expect(try r.controller.completedRecord()?.recordedThrough == WFixture.at(20))
        #expect(r.device.effects.last == .end)
    }
    @Test(arguments: [false, true]) func recoverOnlyFromReturnedSession(paused: Bool) async throws {
        let r = try WorkoutRig(); try await r.start()
        if paused { r.prove(10); try await r.controller.pause(at: WFixture.at(10)) }
        r.prove(30); try r.controller.checkpoint(at: WFixture.at(30))
        let before = r.controller.state
        try r.restart()
        #expect(r.controller.requiresRecovery)
        #expect(r.device.recoveryCalls == 0) // 打开应用未调用恢复，也未宣称恢复成功。
        r.device.recoveredProof = r.proof(600)
        try await r.controller.handleActiveWorkoutRecovery(at: WFixture.at(600))
        #expect(r.controller.state.id == before.id)
        #expect(r.controller.state.currentPart == before.currentPart)
        #expect(r.controller.state.timing == before.timing)
        #expect(r.controller.state.reliableThrough == WFixture.at(600))
        #expect(r.controller.journal.gaps.last?.interval.start == WFixture.at(30))
        #expect(r.device.effects.count == (paused ? 2 : 1)) // 不重放、不重新开始或继续。
    }
    @Test(arguments: [false, true]) func recoveryNilOrErrorIsIncomplete(error: Bool) async throws {
        let r = try WorkoutRig(); try await r.start(); r.prove(30); try r.controller.checkpoint(at: WFixture.at(30))
        try r.restart()
        if error { r.device.recoveryError = .unavailable }
        try await r.controller.handleActiveWorkoutRecovery(at: WFixture.at(600))
        #expect(r.controller.state.completion?.conclusion == .interrupted(recordedThrough: WFixture.at(30)))
        #expect(r.device.effects.count == 1)
        let restored = try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: r.disk)).load()
        #expect(try restored?.replay().completion == r.controller.state.completion)
    }
    @Test func wrongRecoveryIdentityCannotExtendRecord() async throws {
        let r = try WorkoutRig(); try await r.start(); try r.restart()
        r.device.recoveredProof = WorkoutEvidence(identity: WorkoutIdentity(id: SessionID(WFixture.uuid(99)), version: WFixture.version,
            startedAt: WFixture.at(0)), timing: .running, through: WFixture.at(600))
        try await r.controller.handleActiveWorkoutRecovery(at: WFixture.at(600))
        #expect(r.controller.state.completion?.conclusion == .interrupted(recordedThrough: WFixture.at(0)))
    }
    @Test func ordinaryLaunchCannotClaimRecovery() async throws {
        let r = try WorkoutRig(); try await r.start(); try r.restart()
        r.device.recoveredProof = r.proof(600)
        try r.controller.finishUnrecoverableLaunch(at: WFixture.at(600))
        #expect(r.device.recoveryCalls == 0)
        #expect(r.controller.state.completion?.conclusion.isInterrupted == true)
    }
    @Test func stagePauseResumeUndoAndEndFollowT03() async throws {
        let r = try WorkoutRig(); try await r.start()
        r.prove(10); try await r.controller.switchToNextPart(at: WFixture.at(10))
        #expect(r.controller.state.currentPart == .wod)
        r.prove(20); try await r.controller.undo(at: WFixture.at(20))
        #expect(r.controller.state.currentPart == .strengthAndSkill)
        #expect(r.controller.state.closedSegments.isEmpty)
        r.prove(30); try await r.controller.pause(at: WFixture.at(30))
        r.prove(60); try await r.controller.resume(at: WFixture.at(60))
        r.prove(70); try await r.controller.requestEnd(at: WFixture.at(70))
        #expect(r.device.effects.last == .resume)
        r.prove(80); try await r.controller.confirmEnd(at: WFixture.at(80))
        #expect(r.controller.state.completion?.totalDuration == 50)
        #expect(Array(r.device.effects.dropFirst()) == [.advance(.wod), .undo(.strengthAndSkill), .pause, .resume, .end])
        #expect(try r.controller.journal.replay() == r.controller.state)
    }
    @Test("已删除的上次训练不阻止 Watch 接收下一份课表")
    func deletedCompletedWorkoutCanBeReplaced() async throws {
        let r = try WorkoutRig(); try await r.start()
        r.prove(10); try await r.controller.requestEnd(at: WFixture.at(10))
        r.prove(20); try await r.controller.confirmEnd(at: WFixture.at(20))
        #expect(r.controller.completionSaveStatus == .saved)
        try r.repository.deleteTraining(id: WFixture.id, status: .notApplicable)
        #expect(try r.controller.completedRecord() == nil)
        try WatchCompletionReplacement.prepare(r.controller, repository: r.repository)
    }
    @Test("删除旧训练后，新课表仍能持久接收并显示待练入口")
    func deletedWorkoutDoesNotBlockNewPreparationReceipt() async throws {
        let r = try WorkoutRig(); try await r.start()
        r.prove(10); try await r.controller.requestEnd(at: WFixture.at(10))
        r.prove(20); try await r.controller.confirmEnd(at: WFixture.at(20))
        try r.repository.deleteTraining(id: WFixture.id, status: .notApplicable)

        let old = try WFixture.plan()
        let plan = try ConfirmedPlan(id: PlanID(WFixture.uuid(40)), version: PlanVersionID(WFixture.uuid(41)),
            enteredOn: old.enteredOn, content: old.content, watchSync: .notRequested,
            recommendations: old.recommendations)
        let session = SessionID(WFixture.uuid(42))
        let packet = SyncPacket(channel: .preparation, sequence: 1,
            message: try DeviceMessage(id: MessageID(WFixture.uuid(43)), sessionID: session,
                planVersion: plan.version, payload: .plan(plan)))
        let order = try PhonePlanConfirmationOrder(store: FaultInjectingDocumentStore(disk: .init()))
        let transfer = try order.transfer(packet, currentPlan: plan)
        let watch = try WatchPlanPreparation(store: FaultInjectingDocumentStore(disk: .init()),
            inboxStore: { _ in FaultInjectingDocumentStore(disk: .init()) })
        let receipt = try #require(await watch.receive(transfer))
        try WatchCompletionReplacement.prepare(r.controller, repository: r.repository)
        let accepted = try #require(watch.acceptedPlan)
        let next = try WorkoutController(plan: accepted, device: FakeWorkoutDevice(),
            store: WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: .init())), repository: r.repository)
        #expect(receipt.message.planVersion == accepted.version)
        #expect(WatchWorkoutPresentation(controller: next, hasPreparedIdentity: true).screen == .start)
        #expect(r.repository.snapshot().contents.deletedTrainings.contains(where: { $0.id == WFixture.id }))
    }
    @Test func nativeSystemPauseUsesEventDate() async throws {
        let r = try WorkoutRig(); try await r.start(); r.now = WFixture.at(100)
        r.device.emit(.timingChanged(.paused, WFixture.at(10)))
        #expect(r.controller.state.pauseStartedAt == WFixture.at(10))
        #expect(r.controller.state.timing == .paused)
    }
    @Test func phoneStartRemainsDisabled() async throws {
        let r = try WorkoutRig()
        let receipt = await r.controller.applyRemote(.start(part: .wod))
        guard case .rejected = receipt else { Issue.record("手机开练不得执行"); return }
        #expect(r.device.effects.isEmpty)
    }
    @Test func writeAheadFailurePreventsSystemEffect() async throws {
        let r = try WorkoutRig(); r.storage.writes = [.fail]
        await #expect(throws: PersistenceError.storageUnavailable) { try await r.start() }
        #expect(r.device.effects.isEmpty)
    }
    @Test func uncommittedEffectCannotReplayAfterCrash() async throws {
        let r = try WorkoutRig(); try await r.start(); r.prove(10)
        r.storage.writes = [.succeed, .fail, .fail]
        await #expect(throws: (any Error).self) { try await r.controller.pause(at: WFixture.at(10)) }
        try r.restart()
        r.device.recoveredProof = r.proof(600)
        try await r.controller.handleActiveWorkoutRecovery(at: WFixture.at(600))
        #expect(r.device.effects.filter { $0 == .pause }.count == 1)
        #expect(r.controller.state.completion?.conclusion.isInterrupted == true)
    }
    @Test func missingAndPauseCrossingEnergyNotZeroOrOvercounted() async throws {
        let r = try WorkoutRig(); try await r.start()
        r.device.emit(.energy(try WorkoutEnergySample(id: WFixture.uuid(20), interval: RecordedInterval(start: WFixture.at(1), end: WFixture.at(5)), kilocalories: 5)))
        r.device.emit(.energy(try WorkoutEnergySample(id: WFixture.uuid(21), interval: RecordedInterval(start: WFixture.at(5), end: WFixture.at(15)), kilocalories: 100)))
        r.prove(10); try await r.controller.pause(at: WFixture.at(10))
        r.prove(20); try await r.controller.resume(at: WFixture.at(20))
        r.prove(30); try await r.controller.requestEnd(at: WFixture.at(30))
        r.prove(40); try await r.controller.confirmEnd(at: WFixture.at(40))
        let record = try #require(try r.controller.completedRecord())
        #expect(record.heartRate.samples.isEmpty)
        #expect(record.activeEnergy.kilocalories == 5)
        #expect(record.activeEnergy.completeness == .cannotSeparateActivePauses)
    }
    @Test func remoteEndKeepsMirrorUntilReceiptAndFinalSnapshot() async throws {
        let r = try WorkoutRig(); try await r.start(); r.prove(20)
        var finalSnapshotSubmitted = false
        r.controller.onFinalSnapshot = {
            #expect(r.device.endCleanupCalls == 0)
            #expect(r.controller.state.phase == .finished)
            finalSnapshotSubmitted = true
        }
        #expect(await r.controller.applyRemote(.confirmEnd) == .applied)
        #expect(r.device.endCleanupCalls == 0) // T06 尚需持久化并发送回执。
        await r.controller.completeEnd()
        #expect(finalSnapshotSubmitted)
        #expect(r.device.endCleanupCalls == 1)
        #expect(r.controller.state.completion?.conclusion.recordedThrough == WFixture.at(20))
    }
    @Test func checkpointWriteFailureStopsDeviceAndPreservesConfirmedTime() async throws {
        let r = try WorkoutRig(); try await r.start(); r.prove(10)
        r.storage.writes = [.fail, .succeed, .succeed]
        #expect(throws: PersistenceError.storageUnavailable) { try r.controller.checkpoint(at: WFixture.at(10)) }
        #expect(r.device.abandonCalls == 1)
        #expect(r.controller.state.completion?.conclusion == .interrupted(recordedThrough: WFixture.at(10)))
        let saved = try WorkoutJournalStore(store: FaultInjectingDocumentStore(disk: r.disk)).load()
        #expect(try saved?.replay().completion == r.controller.state.completion)
    }
    @Test func receiptWaitsForNativeConfirmationAndConcurrentControlIsRejected() async throws {
        let r = try WorkoutRig(); try await r.start(); r.prove(10)
        r.device.holdNextEffect = true
        let operation = Task { await r.controller.applyRemote(.pause) }
        await r.device.waitForHeldEffect()
        #expect(r.controller.state.timing == .running)
        #expect(r.controller.journal.pending != nil)
        await #expect(throws: WorkoutDeviceError.busy) { try await r.controller.advance(to: .wod, at: WFixture.at(10)) }
        r.device.completeHeldEffect()
        #expect(await operation.value == .applied)
        #expect(r.controller.state.timing == .paused)
        #expect(r.controller.journal.pending == nil)
    }
    @Test func invalidCheckpointProofDoesNotAdvanceTime() async throws {
        let r = try WorkoutRig(); try await r.start()
        r.device.proof = WorkoutEvidence(identity: WorkoutIdentity(id: WFixture.id, version: WFixture.version, startedAt: WFixture.at(0)),
            timing: .paused, through: WFixture.at(100))
        #expect(throws: WorkoutDeviceError.operationUnconfirmed) { try r.controller.checkpoint(at: WFixture.at(100)) }
        #expect(r.controller.state.reliableThrough == WFixture.at(0))
    }
}

@MainActor struct WorkoutFileStoreTests {
    @Test func realFileJournalRoundTripAndOldWriterConflict() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "workout.json")
        let first = try WorkoutJournalStore(store: WorkoutFileStore(url: url))
        let stale = try WorkoutJournalStore(store: WorkoutFileStore(url: url))
        #expect(try first.load() == nil)
        let journal = WorkoutJournal(plan: try WFixture.plan())
        try first.save(journal)
        let reopened = try WorkoutJournalStore(store: WorkoutFileStore(url: url))
        #expect(try reopened.load() == journal)
        #expect(throws: PersistenceError.concurrentModification) { try stale.save(journal) }
        #expect(try reopened.load()?.replay().phase == .ready)
    }
}

@MainActor struct LiveEnergyRegressionTests {
    @Test func liveTotalsPersistWithoutDoubleCountingOrUnrelatedSessions() async throws {
        let r = try WorkoutRig(); try await r.start()
        func emit(_ seconds: Double, _ value: Decimal, start: Date = WFixture.at(0)) {
            r.device.emit(.energyTotal(WorkoutEnergyTotal(startedAt: start, through: WFixture.at(seconds), kilocalories: value)))
        }
        r.prove(10); try r.controller.checkpoint(at: WFixture.at(10))
        emit(10, 2); emit(10, 2)
        #expect(try r.controller.recordedActiveEnergy().kilocalories == 2)
        emit(9, 1); emit(11, 0); emit(11, 200, start: WFixture.at(-10))
        #expect(r.controller.journal.energy.count == 1)
        r.prove(20); try r.controller.checkpoint(at: WFixture.at(20)); emit(20, 5)
        #expect(try r.controller.recordedActiveEnergy().kilocalories == 5)
        try r.restart()
        r.device.recoveredProof = r.proof(20)
        try await r.controller.handleActiveWorkoutRecovery(at: WFixture.at(20))
        emit(20, 5)
        r.prove(30); try r.controller.checkpoint(at: WFixture.at(30)); emit(30, 7)
        #expect(try r.controller.recordedActiveEnergy().kilocalories == 7)
    }
    @Test func missingAndPauseCrossingTotalsAreNotFabricated() async throws {
        let r = try WorkoutRig(); try await r.start()
        r.prove(10); try r.controller.checkpoint(at: WFixture.at(10))
        #expect(try r.controller.recordedActiveEnergy().kilocalories == nil)
        r.device.emit(.energyTotal(.init(startedAt: WFixture.at(0), through: WFixture.at(10), kilocalories: 2)))
        try await r.controller.pause(at: WFixture.at(10))
        r.prove(20); try await r.controller.resume(at: WFixture.at(20))
        r.prove(30); try r.controller.checkpoint(at: WFixture.at(30))
        r.device.emit(.energyTotal(.init(startedAt: WFixture.at(0), through: WFixture.at(30), kilocalories: 5)))
        #expect(try r.controller.recordedActiveEnergy().kilocalories == 2)
        #expect(try r.controller.recordedActiveEnergy().completeness == .cannotSeparateActivePauses)
        r.prove(40); try r.controller.checkpoint(at: WFixture.at(40))
        r.device.emit(.energyTotal(.init(startedAt: WFixture.at(0), through: WFixture.at(40), kilocalories: 6)))
        #expect(try r.controller.recordedActiveEnergy().kilocalories == 3)
    }
}
