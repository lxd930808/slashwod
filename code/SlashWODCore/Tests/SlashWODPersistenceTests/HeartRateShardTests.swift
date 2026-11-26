import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import Testing

@Suite("B01 心率分片") @MainActor
struct HeartRateShardTests {
    @Test("主库仅保存摘要，月度统计无需分片，详情与持久核对恢复原始曲线")
    func savesCompactRecordAndHydratesDetails() throws {
        let store = PFixture.fake()
        let shards = InMemoryHeartRateSampleShardStore()
        let repository = try makeRepository(store, shards)
        let original = try record()
        try repository.stage(original)
        let saved = try repository.retry(id: original.id)
        let compact = try #require(repository.snapshot().contents.trainings.first)
        let bytes = try #require(store.disk.bytes)
        let persisted = try #require(DocumentCodec.decode(bytes).contents.trainings.first)
        #expect(compact == persisted)
        #expect(persisted.heartRate.samples.isEmpty)
        #expect(persisted.heartRate.shardedSampleCount == original.heartRate.samples.count)
        let inlineBytes = try DocumentCodec.encode(repository.snapshot().withTrainings([saved]))
        #expect(bytes.count * 5 < inlineBytes.count)

        let fullReview = try TrainingStatistics.heartRate(for: saved)
        #expect(fullReview.runs.count == 2)
        shards.failReads = true
        let summaryReview = try TrainingStatistics.heartRate(for: compact)
        #expect(summaryReview.summary == fullReview.summary)
        #expect(summaryReview.completeness == .complete)
        #expect(summaryReview.gaps == fullReview.gaps)
        #expect(summaryReview.runs.isEmpty)
        #expect(!compact.isDataIncomplete)
        let inlinePeak = try #require(HeartRateLoad.reliablePeak([saved]))
        #expect(HeartRateLoad.reliablePeak([compact]) == inlinePeak)
        let calendar = Calendar(identifier: .gregorian)
        let day = try original.attributionDay(in: calendar)
        let month = try YearMonth(year: day.year, month: day.month)
        let inlineMonthly = try TrainingStatistics.monthly(records: [saved], month: month, calendar: calendar)
        let compactMonthly = try TrainingStatistics.monthly(records: [compact], month: month, calendar: calendar)
        #expect(inlineMonthly.summary == compactMonthly.summary)
        #expect(inlineMonthly.wodTypeCounts == compactMonthly.wodTypeCounts)

        shards.failReads = false
        let detailed = try #require(repository.detailedRecord(id: original.id))
        #expect(detailed == saved)
        #expect(detailed.heartRate.samples == original.heartRate.samples)
        #expect(try TrainingStatistics.heartRate(for: detailed) == fullReview)
        #expect(try repository.durableRecord(id: original.id) == saved)
        #expect(try repository.stage(original) == saved)

        shards.failWrites = true
        let notes = TrainingNotes(strengthAndSkill: nil, wod: "更新后的补记", conditioning: nil)
        let edited = try repository.saveNotes(notes, for: saved.id, expecting: saved.notes)
        #expect(edited.heartRate == saved.heartRate)
        #expect(repository.detailedRecord(id: saved.id)?.notes == notes)
        #expect(repository.snapshot().contents.trainings.first?.heartRate.isSharded == true)
    }

    @Test("v1 内联 JSON 自动迁移，重启后读回完整样本和缺口")
    func migratesV1AndReopens() throws {
        let gap = HeartRateGap(interval: try RecordedInterval(start: PFixture.start.addingTimeInterval(-10),
                                                            end: PFixture.start.addingTimeInterval(10)))
        let original = try record(status: .saved, gaps: [gap])
        let pending = try record(id: SessionID(UUID()), status: .deferred(.unknown))
        let store = try legacyStore([original, pending])
        let v1Bytes = try #require(store.disk.bytes)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shards = FileHeartRateSampleShardStore(directory: directory)
        #expect(try shards.readSamples(for: original.id) == nil)

        let migrated = try makeRepository(store, shards)
        let compact = try #require(migrated.snapshot().contents.trainings.first)
        #expect(compact.heartRate.isSharded)
        #expect(compact.heartRate.gaps == original.heartRate.gaps)
        let fullReview = try TrainingStatistics.heartRate(for: original)
        let summaryReview = try TrainingStatistics.heartRate(for: compact)
        #expect(summaryReview.gaps.first?.interval.start == original.startedAt)
        #expect(summaryReview.gaps == fullReview.gaps)
        #expect(summaryReview.summary == fullReview.summary)
        #expect(summaryReview.completeness == .incomplete)
        #expect(migrated.pendingTrainings() == [pending])
        #expect(store.disk.bytes != v1Bytes)
        #expect(try shards.readSamples(for: original.id) == original.heartRate.samples)

        let reopenedStore = FaultInjectingDocumentStore(disk: store.disk)
        let reopened = try makeRepository(reopenedStore, FileHeartRateSampleShardStore(directory: directory))
        #expect(reopenedStore.attempts.isEmpty)
        #expect(reopened.snapshot() == migrated.snapshot())
        #expect(reopened.detailedRecord(id: original.id) == original)
    }

    @Test("迁移失败时原主库保留全部样本，下次打开重试", arguments: [false, true])
    func failedMigrationRetainsOriginalBytes(failShardWrite: Bool) throws {
        let originals = try [record(status: .saved), record(id: SessionID(UUID()), status: .saved)]
        let store = try legacyStore(originals)
        let originalBytes = store.disk.bytes
        let shards = InMemoryHeartRateSampleShardStore()
        if failShardWrite { shards.failWrites = true }
        else { store.writes = [.fail] }

        let repository = try makeRepository(store, shards)
        #expect(store.disk.bytes == originalBytes)
        #expect(repository.snapshot().contents.trainings == originals)
        #expect(repository.detailedRecord(id: originals[0].id) == originals[0])

        shards.failWrites = false
        let restarted = try makeRepository(FaultInjectingDocumentStore(disk: store.disk), shards)
        #expect(restarted.snapshot().contents.trainings.allSatisfy { $0.heartRate.isSharded })
        #expect(originals.compactMap { restarted.detailedRecord(id: $0.id) } == originals)
    }

    @Test("救援记录含原始样本，分片写入恢复后可重试")
    func failedSaveRetainsRecoverableInlineSamples() throws {
        let store = PFixture.fake()
        let shards = InMemoryHeartRateSampleShardStore()
        let repository = try makeRepository(store, shards)
        let original = try record()
        try repository.stage(original)
        shards.failWrites = true

        let error = try captureSaveError { _ = try repository.retry(id: original.id) }
        #expect(error.recoveryAvailable && error.latestStatusPersisted)
        let restarted = try makeRepository(FaultInjectingDocumentStore(disk: store.disk), shards)
        #expect(restarted.pendingTrainings().first?.localSave == .failed(.unknown))
        #expect(try restarted.durableRecord(id: original.id)?.heartRate == original.heartRate)

        shards.failWrites = false
        let saved = try restarted.retry(id: original.id)
        #expect(saved.heartRate == original.heartRate)
        #expect(restarted.snapshot().contents.trainings.first?.heartRate.isSharded == true)
        #expect(restarted.detailedRecord(id: original.id) == saved)
    }

    @Test("分片缺失或损坏时详情保留摘要，导出拒绝缺少曲线的备份")
    func unreadableShardKeepsSummary() throws {
        let store = PFixture.fake()
        let shards = InMemoryHeartRateSampleShardStore()
        let repository = try makeRepository(store, shards)
        let original = try record()
        try repository.stage(original)
        let saved = try repository.retry(id: original.id)
        let compact = try #require(repository.snapshot().contents.trainings.first)

        shards.failReads = true
        #expect(repository.detailedRecord(id: original.id) == compact)
        shards.failReads = false
        try shards.writeSamples(Array(saved.heartRate.samples.prefix(1)), for: saved.id)
        #expect(repository.detailedRecord(id: original.id) == compact)
        var conflicting = saved.heartRate.samples
        conflicting[1] = try HeartRateSample(timestamp: conflicting[0].timestamp,
                                              beatsPerMinute: conflicting[1].beatsPerMinute)
        try shards.writeSamples(conflicting, for: saved.id)
        #expect(repository.detailedRecord(id: original.id) == compact)
        try shards.deleteSamples(for: original.id)
        let detail = try #require(repository.detailedRecord(id: original.id))
        let review = try TrainingStatistics.heartRate(for: detail)
        #expect(detail == compact)
        #expect(try review.summary == TrainingStatistics.heartRate(for: saved).summary)
        #expect(review.runs.isEmpty)
        #expect(throws: PersistenceError.storageUnavailable) { try repository.durableRecord(id: original.id) }
        #expect(throws: PersistenceError.storageUnavailable) { try repository.exportBackup() }
    }

    @Test("导出可与内联备份互通，导入重试与重复恢复保留同一份曲线")
    func backupRoundTripAcrossShardStores() throws {
        let source = try makeRepository(PFixture.fake(), InMemoryHeartRateSampleShardStore())
        let original = try record()
        try source.stage(original)
        let saved = try source.retry(id: original.id)
        let backup = try source.exportBackup()
        #expect(try BackupService.decode(backup).contents.trainings == [saved])
        #expect(try BackupService.export(source.snapshot().withTrainings([saved]).contents) == backup)

        let targetStore = PFixture.fake()
        let targetShards = InMemoryHeartRateSampleShardStore()
        let target = try makeRepository(targetStore, targetShards)
        targetShards.failWrites = true
        #expect(throws: PersistenceError.storageUnavailable) { try target.importBackup(backup) }
        #expect(targetStore.disk.bytes == nil)
        #expect(target.snapshot().contents.trainings.isEmpty)

        targetShards.failWrites = false
        _ = try target.importBackup(backup)
        #expect(target.snapshot().contents.trainings.first?.heartRate.isSharded == true)
        #expect(try targetShards.readSamples(for: saved.id) == original.heartRate.samples)
        #expect(target.detailedRecord(id: saved.id) == saved)
        #expect(try target.importBackup(backup).contains { $0.contains("重复记录") })
        #expect(try BackupService.decode(target.exportBackup()).contents.trainings == [saved])
    }

    @Test("过期的库实例导入失败时，已提交训练的分片仍保留原始样本")
    func staleImportCannotOverwriteCommittedShard() throws {
        let store = PFixture.fake()
        let shards = InMemoryHeartRateSampleShardStore()
        let current = try makeRepository(store, shards)
        let stale = try makeRepository(store, shards)
        let saved = try record(status: .saved)
        let differentSamples = try saved.heartRate.samples.map {
            try HeartRateSample(timestamp: $0.timestamp, beatsPerMinute: $0.beatsPerMinute + 1)
        }
        let different = try saved.replacingHeartRate(saved.heartRate.hydrated(samples: differentSamples))
        let baseline = current.snapshot()
        _ = try current.importBackup(BackupService.export(baseline.withTrainings([saved]).contents))
        let conflictingBackup = try BackupService.export(baseline.withTrainings([different]).contents)

        #expect(throws: PersistenceError.concurrentModification) { try stale.importBackup(conflictingBackup) }
        #expect(try current.durableRecord(id: saved.id) == saved)
    }

    @Test("删除主库失败时分片仍可读取，成功后清理")
    func deletesShardOnlyAfterMainCommit() throws {
        let store = PFixture.fake()
        let shards = InMemoryHeartRateSampleShardStore()
        let repository = try makeRepository(store, shards)
        let original = try record()
        try repository.stage(original)
        let saved = try repository.retry(id: original.id)
        store.writes = [.fail]
        #expect(throws: PersistenceError.storageUnavailable) {
            try repository.deleteTraining(id: saved.id, status: .notApplicable)
        }
        #expect(repository.detailedRecord(id: saved.id) == saved)
        try repository.deleteTraining(id: saved.id, status: .notApplicable)
        #expect(repository.detailedRecord(id: saved.id) == nil)
        #expect(try shards.readSamples(for: saved.id) == nil)
        #expect(repository.snapshot().contents.deletedTrainings.first?.id == saved.id)
    }

    private func legacyStore(_ records: [TrainingRecord]) throws -> FaultInjectingDocumentStore {
        let document = PersistenceDocument(contents: PFixture.initial).withTrainings(records)
        let bytes = try DocumentCodec.encode(document)
        return FaultInjectingDocumentStore(disk: .init(bytes: bytes))
    }

    private func record(id: SessionID = PFixture.id, status: LocalSaveStatus = .notSaved,
                        gaps: [HeartRateGap] = []) throws -> TrainingRecord {
        let fixture = try PFixture.record(id: id, status: status, rounds: [
            TrainingRound(part: .wod, timestamp: PFixture.start.addingTimeInterval(90))
        ])
        let samples = try (0...1800).map { offset in
            try HeartRateSample(timestamp: fixture.startedAt.addingTimeInterval(Double(offset)),
                                beatsPerMinute: Double(120 + offset % 50))
        }
        return try fixture.replacingHeartRate(HeartRateSeries(samples: samples, gaps: gaps))
    }

    private func makeRepository(_ store: any PersistenceDocumentStore,
                                _ shards: any HeartRateSampleShardStore) throws -> LocalTrainingRepository {
        try LocalTrainingRepository(store: store, initialData: PFixture.initial, shardStore: shards)
    }
}

private extension PersistenceDocument {
    func withTrainings(_ records: [TrainingRecord]) -> PersistenceDocument {
        let local = contents
        return PersistenceDocument(contents: LocalData(trainings: records, deletedTrainings: local.deletedTrainings,
            abilities: local.abilities, personalProfile: local.personalProfile, preparation: local.preparation,
            retiredPlans: local.retiredPlans, aiConsent: local.aiConsent, displayPreferences: local.displayPreferences))
    }
}
