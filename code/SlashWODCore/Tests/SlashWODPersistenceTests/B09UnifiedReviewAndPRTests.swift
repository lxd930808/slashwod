import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import Testing

@Suite("B09 练后复盘与个人纪录")
struct B09UnifiedReviewAndPRTests {
    private static let stages = [
        WorkoutStage(id: "warmup", title: "热身", text: "划船热身", isWarmup: true),
        WorkoutStage(id: "strength", title: "力量", partRole: .strengthAndSkill, text: "前蹲 1 × 1"),
        WorkoutStage(id: "wod", title: "主训练", partRole: .wod, text: "For Time\n前蹲与引体共 90 次", timer: .forTime(capMinutes: 15)),
        WorkoutStage(id: "core", title: "核心", partRole: .conditioning, text: "平板支撑")
    ]
    private static let historyDate = PFixture.start.addingTimeInterval(-86400)
    private static let notes = TrainingNotes(strengthAndSkill: "成功 95 kg", wod: "最后一轮拆组", conditioning: nil)

    @Test func oneRepMaxUsesHeaviestCompletedSetAndHistoricalBest() throws {
        let catalog = try MovementCatalog()
        let (movement, profile) = try liftProfile(catalog)
        let record = try workout()
        let heavier = try entry(movement, weight: 95)
        let log = try StrengthLog.confirm(entries: [heavier, entry(movement, weight: 85), entry(movement, weight: 105, reps: 3)],
            profile: profile, previous: nil, at: record.recordedThrough)
        let highlights = PRDetector.detect(record: record, strengthLog: log, wodScore: nil, profile: profile, history: [], catalog: catalog)
        let pr = try #require(highlights.first)
        #expect(highlights.count == 1)
        #expect(pr.movementID == movement)
        #expect(pr.previousBest == "90 kg")
        #expect(pr.newBest == "95 kg")
        #expect(pr.deltaText == "+5 kg")
        #expect(pr.strengthPerformance == .oneRepMax(weight: heavier.weight))
        #expect(PRDetector.detect(record: record, strengthLog: log, wodScore: nil,
                                  profile: profile, history: [], catalog: catalog) == highlights)
    }

    @Test func earlierConfirmedLiftCountsEvenWhenItsPRWasNotSynced() throws {
        let catalog = try MovementCatalog()
        let (movement, profile) = try liftProfile(catalog)
        let old = try workout(start: Self.historyDate)
        let oldLog = try StrengthLog.confirm(entries: [entry(movement, weight: 100)], profile: profile, previous: nil, at: old.recordedThrough)
        let oldReview = CompletionReview(notes: old.notes, strengthLog: oldLog, wodScore: nil, prHighlights: [], rpe: nil)
        let history = [try old.deliveryCopy(localSave: .saved, phoneSync: .notRequested, review: oldReview)]
        let record = try workout()
        let next = try StrengthLog.confirm(entries: [entry(movement, weight: 95)], profile: profile, previous: nil, at: record.recordedThrough)
        #expect(PRDetector.detect(record: record, strengthLog: next, wodScore: nil,
            profile: profile, history: history, catalog: catalog).isEmpty)
    }

    @Test(arguments: [
        (WODScoreValue.forTime(seconds: 630), WODScoreValue.forTime(seconds: 610), "−20 秒"),
        (.timeCapped(capSeconds: 900, completedReps: 82, remainingNote: nil), .forTime(seconds: 899), "首次按时完赛"),
        (.timeCapped(capSeconds: 900, completedReps: 82, remainingNote: nil),
         .timeCapped(capSeconds: 900, completedReps: 87, remainingNote: nil), "+5 次"),
        (.amrap(rounds: 5, extraReps: 14), .amrap(rounds: 6, extraReps: 2), "+1 轮")
    ])
    func comparesWODResults(previous: WODScoreValue, next: WODScoreValue, delta: String) throws {
        let record = try workout()
        let baseline = WODScore(value: previous, scaling: .rx)
        let score = WODScore(value: next, scaling: .rx, stageID: "wod")
        let history = [try workout(start: Self.historyDate, score: baseline)]
        let catalog = try MovementCatalog()
        let highlights = PRDetector.detect(record: record, strengthLog: nil, wodScore: score,
            profile: PFixture.initial.abilities, history: history, catalog: catalog)
        #expect(highlights.count == 1)
        #expect(highlights.first?.deltaText == delta)
        #expect(highlights.first?.previousBest == baseline.formattedText)
        #expect(highlights.first?.newBest == score.formattedText)
        let scaled = WODScore(value: next, scaling: .scaled)
        #expect(PRDetector.detect(record: record, strengthLog: nil, wodScore: scaled,
            profile: PFixture.initial.abilities, history: history, catalog: catalog).isEmpty)
    }

    @Test func benchmarkMatchesAcrossChangedTextAndUsesBestCompletedResult() throws {
        let catalog = try MovementCatalog()
        let record = try workout()
        let score = WODScore(value: .forTime(seconds: 610), scaling: .rx, benchmarkID: "example")
        let history = [
            try workout(start: Self.historyDate, score: .init(value: .forTime(seconds: 670), scaling: .rx, benchmarkID: "example")),
            try workout(start: Self.historyDate, score: .init(value: .forTime(seconds: 630), scaling: .rx, benchmarkID: "EXAMPLE"),
                        wodText: "旧版白板正文"),
            try workout(start: Self.historyDate, score: .init(value: .forTime(seconds: 600), scaling: .rx, benchmarkID: "example"),
                        interrupted: true),
            try workout(start: Self.historyDate, score: .init(value: .forTime(seconds: 500), scaling: .scaled, benchmarkID: "example")),
            try workout(start: Self.historyDate, score: .init(value: .forTime(seconds: 410), scaling: .rx, benchmarkID: "other"))
        ]
        let highlights = PRDetector.detect(record: record, strengthLog: nil, wodScore: score,
            profile: PFixture.initial.abilities, history: history, catalog: catalog)
        #expect(highlights.first?.previousBest == "10:30 · Rx")
        #expect(highlights.first?.deltaText == "−20 秒")
    }

    @Test func formLocksCapConvertsRemainingAndChecksEMOMCounts() throws {
        let record = try workout()
        var draft = WODScoreDraft(record: record, stage: Self.stages[2])
        #expect(draft.format == .forTime)
        #expect(draft.lockedCapSeconds == 900)
        #expect(draft.totalReps == "90")
        draft.scaling = .rx
        draft.capped = true
        draft.capEntry = .remaining
        draft.remainingReps = "8"
        #expect(try draft.score(rpe: 9).value == .timeCapped(capSeconds: 900, completedReps: 82, remainingNote: "差 8 次"))
        draft.remainingReps = "0"
        #expect(throws: ContractError.self) { try draft.score(rpe: 9) }

        draft.capped = false
        draft.minutes = "15"
        draft.seconds = "1"
        #expect(throws: ContractError.self) { try draft.score(rpe: nil) }
        draft.seconds = "0"
        #expect(try draft.score(rpe: 8).value == .forTime(seconds: 900))
        let distance = WorkoutStage(id: "wod", title: "For Time", partRole: .wod, text: "For Time Cap 15\n共 400 米")
        #expect(WODScoreDraft(record: record, stage: distance).totalReps.isEmpty)
        let legacyCap = WorkoutStage(id: "wod", title: "For Time", partRole: .wod, text: "For Time · Cap 15min",
            timer: .forTime(capMinutes: nil))
        #expect(WODScoreDraft(record: record, stage: legacyCap).lockedCapSeconds == 900)

        let stage = WorkoutStage(id: "wod", title: "EMOM", partRole: .wod, text: "E2MOM 10")
        var emom = WODScoreDraft(record: record, stage: stage)
        #expect(emom.format == .emom)
        #expect(emom.recordedRounds == 2)
        #expect(emom.rounds.isEmpty)
        emom.scaling = .scaled
        emom.rounds = "11"
        #expect(throws: ContractError.self) { try emom.score(rpe: nil) }
        emom.rounds = "9"
        emom.peakWeight = "92.5"
        #expect(try emom.score(rpe: 9).value == .emom(completedRounds: 9, totalRounds: 10, peakWeightKg: 92.5))
    }

    @Test @MainActor func bindingKeepsTransitionsRoundsAndTheExistingHeartRateShard() throws {
        let shards = InMemoryHeartRateSampleShardStore()
        let store = PFixture.fake()
        let repository = try LocalTrainingRepository(store: store, initialData: PFixture.initial, shardStore: shards)
        let original = try workout(free: true, status: .notSaved)
        try repository.stage(original)
        let saved = try repository.retry(id: original.id)
        let plan = try course()
        let normal = try FreeWorkoutBinder.alignSegments(record: saved, plan: plan, swapped: false)
        let swapped = try FreeWorkoutBinder.alignSegments(record: saved, plan: plan, swapped: true)

        #expect(normal.segments.map(\.stageID) == ["strength", "free-1", "wod"])
        #expect(swapped.segments.map(\.stageID) == ["wod", "free-1", "strength"])
        #expect(normal.rounds?.map(\.stageID) == ["strength", "wod", "wod"])
        #expect(swapped.rounds?.map(\.part) == [.wod, .strengthAndSkill, .strengthAndSkill])
        #expect(swapped.rounds?.map(\.timestamp) == saved.rounds?.map(\.timestamp))
        let rounds = try #require(swapped.rounds)
        #expect(rounds[2].timestamp.timeIntervalSince(rounds[1].timestamp) == 40)
        #expect(swapped.segments[1] == saved.segments[1])
        #expect(swapped.segments.map(\.interval) == saved.segments.map(\.interval))
        #expect(swapped.transitionDuration == 30)
        #expect(swapped.activeWorkoutDuration == saved.activeWorkoutDuration)
        #expect(swapped.startSnapshot.planVersion == plan.version)
        #expect(!swapped.isFreeWorkout)

        let bound = try repository.bindFreeWorkout(saved.id, to: plan, swapped: true)
        #expect(bound == swapped)
        #expect(repository.snapshot().contents.trainings.first?.heartRate.isSharded == true)
        let restored = try #require(try repository.durableRecord(id: saved.id))
        #expect(restored.heartRate == saved.heartRate)
        let secondSegment = restored.segments[2].interval
        #expect(restored.heartRate.samples.filter { $0.timestamp >= secondSegment.start && $0.timestamp < secondSegment.end }
            .map(\.beatsPerMinute) == [165, 170])
    }

    @Test @MainActor func watchCanRetryItsReceiptAfterPhoneBindingAndReview() throws {
        let repository = try PFixture.repository(PFixture.fake())
        let inbox = PFixture.fake()
        let free = try workout(free: true)
        try repository.savePreWorkoutCheckIn(.tired, at: free.startedAt)
        try repository.savePreWorkoutCheckIn(.great, at: free.startedAt.addingTimeInterval(1))
        let receiver = try SyncReceiver(channel: .preparation, sessionID: free.id,
            planVersion: free.startSnapshot.planVersion, store: inbox)
        let packet = SyncPacket(channel: .preparation, sequence: 1, message: try DeviceMessage(id: MessageID(UUID()),
            sessionID: free.id, planVersion: free.startSnapshot.planVersion, payload: .record(free)))
        inbox.writes = [.succeed, .fail]
        #expect(throws: PersistenceError.storageUnavailable) {
            try receiver.receiveRecord(packet, repository: repository)
        }
        let bound = try repository.bindFreeWorkout(free.id, to: course(), swapped: true)
        #expect(bound.startSnapshot.preWorkoutCheckIn?.feeling == .tired)
        let coordinator = UnifiedCompletionCoordinator(repository: repository, catalog: try MovementCatalog(), calendar: .current)
        let result = try coordinator.save(record: bound, notes: Self.notes, entries: [],
            wodScore: .init(value: .forTime(seconds: 95), scaling: .scaled), rpe: 8, syncAbilities: false)
        let reply = try #require(try receiver.receiveRecord(packet, repository: repository))
        guard case .receipt(_, .applied) = reply.message.payload else {
            Issue.record("补绑后必须能重试 Watch 回执")
            return
        }
        #expect(try repository.durableRecord(id: free.id) == result.record)
        #expect(result.record.startSnapshot.preWorkoutCheckIn?.feeling == .tired)
        #expect(result.record.completionRPE == 8)
    }

    @Test @MainActor func completionAndAbilityUpdateCommitTogetherAndNotesEditsDoNotCelebrateAgain() throws {
        let store = PFixture.fake()
        let repository = try PFixture.repository(store)
        let catalog = try MovementCatalog()
        let (movement, profile) = try liftProfile(catalog)
        try repository.saveConfirmedAbilities(profile, expecting: PFixture.initial.abilities)
        let old = try workout(start: Self.historyDate, score: .init(value: .forTime(seconds: 650), scaling: .rx), status: .notSaved)
        try repository.stage(old)
        try repository.retry(id: old.id)
        let original = try workout(status: .notSaved)
        try repository.stage(original)
        let saved = try repository.retry(id: original.id)
        let coordinator = UnifiedCompletionCoordinator(repository: repository, catalog: catalog, calendar: .current)
        let entries = try [entry(movement, weight: 95)]
        let score = WODScore(value: .forTime(seconds: 620), scaling: .rx, rpe: 8, stageID: "wod")

        store.writes = [.partialWrite]
        #expect(throws: PersistenceError.storageUnavailable) {
            try coordinator.save(record: saved, notes: Self.notes, entries: entries, wodScore: score, rpe: 8, syncAbilities: true)
        }
        #expect(repository.snapshot().contents.abilities == profile)
        #expect(try repository.durableRecord(id: saved.id) == saved)

        let attempts = store.attempts.count
        let result = try coordinator.save(record: saved, notes: Self.notes, entries: entries, wodScore: score, rpe: 8, syncAbilities: true)
        #expect(store.attempts.count == attempts + 1)
        #expect(result.newHighlights.count == 2)
        #expect(result.updatedAbilities)
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        let record = try #require(try reopened.durableRecord(id: saved.id))
        #expect(record.notes == Self.notes)
        #expect(record.strengthLog?.entries == entries)
        #expect(record.wodScore == score)
        #expect(record.completionRPE == 8)
        #expect(record.prHighlights == result.newHighlights)
        let abilities = reopened.snapshot().contents.abilities
        let reference = try #require(try OneRepMaxResolver.resolve(movement, profile: abilities))
        #expect(reference.weight.value == 95)
        #expect(abilities.records.count == profile.records.count + 1)

        let editedNotes = TrainingNotes(strengthAndSkill: "新补记", wod: Self.notes.wod, conditioning: nil)
        let edited = try coordinator.save(record: record, notes: editedNotes, entries: entries,
            wodScore: score, rpe: 8, syncAbilities: true)
        #expect(edited.newHighlights.isEmpty)
        #expect(edited.record.prHighlights == record.prHighlights)
        #expect(!edited.updatedAbilities)
    }

    @Test @MainActor func delayedSyncIsIdempotentAndRejectsStaleReview() throws {
        let repository = try PFixture.repository(PFixture.fake())
        let catalog = try MovementCatalog()
        let (movement, profile) = try liftProfile(catalog)
        try repository.saveConfirmedAbilities(profile, expecting: PFixture.initial.abilities)
        let original = try workout(status: .notSaved)
        try repository.stage(original)
        let saved = try repository.retry(id: original.id)
        let coordinator = UnifiedCompletionCoordinator(repository: repository, catalog: catalog, calendar: .current)
        let entries = try [entry(movement, weight: 95)]
        let result = try coordinator.save(record: saved, notes: Self.notes, entries: entries,
            wodScore: nil, rpe: nil, syncAbilities: false)
        #expect(repository.snapshot().contents.abilities == profile)
        #expect(throws: PersistenceError.concurrentModification) {
            try coordinator.save(record: saved, notes: saved.notes, entries: entries,
                wodScore: nil, rpe: nil, syncAbilities: true)
        }
        #expect(try coordinator.syncHighlights(for: result.record))
        #expect(try !coordinator.syncHighlights(for: result.record))
        #expect(repository.snapshot().contents.abilities.records.count == profile.records.count + 1)
    }

    private func liftProfile(_ catalog: MovementCatalog) throws -> (MovementID, AbilityProfile) {
        let movement = try #require(catalog.movements.first { $0.englishName.caseInsensitiveCompare("Front Squat") == .orderedSame }).id
        var editor = try AbilityProfileEditor(catalog: catalog)
        for weight in [90, 85] {
            let review = try editor.review(movementID: movement,
                performance: .strength(.oneRepMax(weight: Weight(value: Decimal(weight), unit: .kg))),
                performedOn: PFixture.day, enteredOn: PFixture.day)
            try editor.confirm(review, makeCurrent: true)
        }
        return (movement, editor.profile)
    }

    private func entry(_ movement: MovementID, weight: Decimal, reps: Int = 1) throws -> StrengthLogEntry {
        try StrengthLogEntry(movement: movement, weight: Weight(value: weight, unit: .kg),
            repetitions: RepetitionCount(reps), sets: 1)
    }

    private func course(wodText: String? = nil) throws -> ConfirmedPlan {
        var stages = Self.stages
        if let wodText { stages[2].text = wodText }
        return try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: PFixture.day,
            content: .fromStages(stages), watchSync: .notRequested, recommendations: PFixture.recommendation)
    }

    private func workout(start: Date = PFixture.start, score: WODScore? = nil, free: Bool = false,
                         status: LocalSaveStatus = .saved, wodText: String? = nil, interrupted: Bool = false) throws -> TrainingRecord {
        let plan = try free ? ConfirmedPlan.freeWorkout(on: PFixture.day) : course(wodText: wodText)
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        let first: TrainingPart = free ? .conditioning : .strengthAndSkill
        let second: TrainingPart = free ? .conditioning : .wod
        let firstID = free ? "free-1" : "strength"
        let secondID = free ? "free-2" : "wod"
        let segments = try [
            TimedSegment(part: first, interval: RecordedInterval(start: at(0), end: at(100)), stageID: firstID),
            TimedSegment(part: first, interval: RecordedInterval(start: at(100), end: at(130)), kind: .transition, stageID: firstID),
            TimedSegment(part: second, interval: RecordedInterval(start: at(130), end: at(250)), stageID: secondID)
        ]
        let rounds = [
            TrainingRound(part: first, timestamp: at(70), stageID: firstID),
            TrainingRound(part: second, timestamp: at(160), stageID: secondID),
            TrainingRound(part: second, timestamp: at(200), stageID: secondID)
        ]
        let samples = try [20.0, 116, 150, 190].enumerated().map { index, offset in
            try HeartRateSample(timestamp: at(offset), beatsPerMinute: [125.0, 110, 165, 170][index])
        }
        return try TrainingRecord(id: SessionID(UUID()), startedAt: start,
            conclusion: interrupted ? .interrupted(recordedThrough: at(250)) : .ended(at: at(250), health: .notRequested),
            segments: segments, pauses: [.init(interval: RecordedInterval(start: at(30), end: at(45)))],
            heartRate: .init(samples: samples, gaps: []), activeEnergy: .init(kilocalories: nil, completeness: .missingSamples),
            startSnapshot: .init(planID: plan.id, planVersion: plan.version, enteredOn: plan.enteredOn,
                content: plan.content, recommendations: plan.recommendations, isFreeWorkout: free),
            notes: .init(strengthAndSkill: nil, wod: nil, conditioning: nil), localSave: status,
            phoneSync: .notRequested, rounds: rounds, wodScore: score, heartRateSource: .appleWatch, isFreeWorkout: free)
    }
}
