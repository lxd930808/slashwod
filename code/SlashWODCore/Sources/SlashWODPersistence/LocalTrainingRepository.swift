import Combine
import Foundation
import SlashWODCore
import Observation

/// 存储状态与领域训练状态分离。此类从不调用 reducer，也不重新计时。
@MainActor
@Observable public final class LocalTrainingRepository: TrainingReviewRepository, HealthTrainingRepository, SettingsRepository {
    private let store: any PersistenceDocumentStore
    private let heartRateLoadCalendar: Calendar?
    private let shardStore: (any HeartRateSampleShardStore)?
    private let thumbnails: WhiteboardThumbnails?
    private var document: PersistenceDocument
    private let commits = PassthroughSubject<Void, Never>()
    public var didCommit: AnyPublisher<Void, Never> { commits.eraseToAnyPublisher() }
    @ObservationIgnored private var committedBytes: Data?

    /// initialData 只用于真正的新库；调用方显式提供资料与授权初值，不创建默认成功记录。
    public init(store: any PersistenceDocumentStore, initialData: LocalData, heartRateLoadCalendar: Calendar? = nil,
                shardStore: (any HeartRateSampleShardStore)? = nil, thumbnails: WhiteboardThumbnails? = nil) throws {
        self.heartRateLoadCalendar = heartRateLoadCalendar
        self.store = store
        self.shardStore = shardStore
        self.thumbnails = thumbnails
        committedBytes = try store.read()
        if let committedBytes {
            document = try DocumentCodec.decode(committedBytes)
        } else {
            guard initialData.trainings.isEmpty else { throw PersistenceError.invalidSaveState }
            document = PersistenceDocument(contents: initialData)
            _ = try DocumentCodec.encode(document)
        }
        if shardStore != nil, document.contents.trainings.contains(where: Self.hasInlineSavedSamples) {
            // 分片或主库提交失败时继续使用原文档；下次打开可安全重试。
            try? persistWithShards(document)
        }
    }

    public func snapshot() -> PersistenceDocument { document }

    public func detailedRecord(id: SessionID) -> TrainingRecord? {
        guard let record = try? find(id) else { return nil }
        return (try? hydrate(record)) ?? record
    }

    public func pendingTrainings() -> [TrainingRecord] {
        document.contents.trainings.filter { $0.localSave != .saved }
    }

    /// 读实际存储，不把当前进程里的 failed/deferred 副本冒充磁盘恢复点。
    public func durableRecord(id: SessionID) throws -> TrainingRecord? {
        guard let bytes = try store.read(),
              let record = try DocumentCodec.decode(bytes).contents.trainings.first(where: { $0.id == id }) else { return nil }
        return try hydrate(record)
    }

    @discardableResult
    public func stage(_ incoming: TrainingRecord) throws -> TrainingRecord {
        var record = incoming
        let prior = document.contents.trainings.first { $0.id == incoming.id }
        // Watch 回传已确认收件，旧表端记录可能没有来源。手机独立计时以开练日志为准。
        let watch = incoming.phoneSync == .acknowledged || incoming.heartRateSource == nil || incoming.heartRateSource == .appleWatch
        if incoming.startSnapshot.preWorkoutCheckIn == nil, watch {
            let value = prior == nil ? PreWorkoutCheckIn.frozen(in: document.contents.preWorkoutCheckIns,
                at: incoming.startedAt, calendar: heartRateLoadCalendar ?? .current) : prior?.startSnapshot.preWorkoutCheckIn
            if let value {
                record = try incoming.deliveryCopy(localSave: incoming.localSave, phoneSync: incoming.phoneSync,
                    snapshot: incoming.startSnapshot.withCheckIn(value))
            }
        }
        guard record.localSave == .notSaved else { throw PersistenceError.invalidSaveState }
        guard !document.contents.deletedTrainings.contains(where: { $0.id == record.id }) else {
            throw PersistenceError.identityConflict(record.id)
        }
        if let stored = prior {
            let existing = try hydrate(stored)
            if try existing.deliveryCopy(localSave: .notSaved, phoneSync: existing.phoneSync, heartRateLoad: .some(record.heartRateLoad)) == record {
                // 重复交付不自动重试失败或倒退 saved/deferred。
                return existing
            }
            if let enriched = try existing.restoringCloudOmissions(from: record, calendar: heartRateLoadCalendar,
                profile: document.contents.personalProfile, history: document.contents.trainings) {
                try persistTraining(enriched)
                return enriched
            }
            throw PersistenceError.identityConflict(record.id)
        }
        // 仅 iPhone 组合根启用：新身份首个恢复点与冻结依据一次提交。
        // 已有旧身份在上面的幂等分支返回，绝不按今天的设置补算。
        let staged: TrainingRecord
        if let calendar = heartRateLoadCalendar {
            let reference = HeartRateLoad.maximum(profile: document.contents.personalProfile,
                records: document.contents.trainings.filter { $0.startedAt <= record.startedAt } + [record],
                at: record.startedAt, calendar: calendar)
            let frozen = HeartRateLoadSnapshot(record: record, reference: reference)
            staged = try record.deliveryCopy(localSave: record.localSave, phoneSync: record.phoneSync, heartRateLoad: .some(frozen))
        } else { staged = record }
        do {
            try persist(document.replacing(staged))
            return staged
        } catch {
            throw retainFailure(staged, cause: error)
        }
    }

    @discardableResult
    public func retry(id: SessionID) throws -> TrainingRecord {
        let record = try find(id)
        if record.localSave == .saved { return (try? hydrate(record)) ?? record }
        do {
            // 必须先确保持有完整结论的恢复点；包含只在内存保留的失败记录。
            let saving = try record.withLocalSave(.saving)
            try persist(document.replacing(saving))
            let saved = try record.withLocalSave(.saved)
            try persistTraining(saved, retiringQueuedPlan: true)
            return saved
        } catch {
            throw retainFailure(record, cause: error)
        }
    }

    @discardableResult
    public func deferSave(id: SessionID) throws -> TrainingRecord {
        let record = try find(id)
        let failure: OperationFailure
        switch record.localSave {
        case .failed(let value), .deferred(let value): failure = value
        case .notSaved, .saving: failure = .unknown // 重启时提交未确认，不推断成功。
        case .saved: throw PersistenceError.invalidSaveState
        }
        let deferred = try record.withLocalSave(.deferred(failure))
        do {
            try persist(document.replacing(deferred))
            return deferred
        } catch {
            // 用户明确的稍后处理选择保留在内存；错误说明磁盘上的状态可能较旧。
            document = document.replacing(deferred)
            throw saveError(for: deferred, cause: error, statusPersisted: false)
        }
    }

    public func savePreparation(_ preparation: TrainingPreparation, retiredPlans: [RetiredPlan]) throws {
        try persist(document.replacing(preparation: preparation, retiredPlans: retiredPlans))
    }

    @discardableResult
    public func saveNotes(_ notes: TrainingNotes, for id: SessionID, expecting: TrainingNotes) throws -> TrainingRecord {
        let original = try find(id)
        guard original.localSave == .saved else { throw PersistenceError.invalidSaveState }
        guard original.notes == expecting else { throw PersistenceError.concurrentModification }
        let updated = try original.deliveryCopy(localSave: original.localSave, phoneSync: original.phoneSync, notes: notes)
        try persistTraining(updated)
        return (try? hydrate(updated)) ?? updated
    }

    @discardableResult
    public func saveStrengthLog(_ log: StrengthLog?, for id: SessionID, expecting: StrengthLog?) throws -> TrainingRecord {
        let original = try find(id)
        guard original.localSave == .saved,
              original.hasStrengthAndSkillSegment else {
            throw PersistenceError.invalidSaveState
        }
        guard original.strengthLog == expecting else { throw PersistenceError.concurrentModification }
        let updated = try original.deliveryCopy(localSave: original.localSave, phoneSync: original.phoneSync, strengthLog: .some(log))
        try persistTraining(updated)
        return (try? hydrate(updated)) ?? updated
    }

    @discardableResult
    public func saveCompletionReview(_ review: CompletionReview, for id: SessionID,
        expecting: CompletionReview, startSnapshot: TrainingStartSnapshot,
        abilities: AbilityProfile?, expectingAbilities: AbilityProfile) throws -> TrainingRecord {
        let original = try find(id)
        guard original.localSave == .saved else { throw PersistenceError.invalidSaveState }
        guard CompletionReview(record: original) == expecting, original.startSnapshot == startSnapshot,
              document.contents.abilities == expectingAbilities else { throw PersistenceError.concurrentModification }
        guard review.strengthLog == nil || review.strengthLog == original.strengthLog || original.hasStrengthAndSkillSegment else {
            throw PersistenceError.invalidSaveState
        }
        if let abilities {
            _ = try AbilityProfileEditor(profile: abilities, catalog: MovementCatalog(customMovements: abilities.customMovements))
        }
        let updated = try original.deliveryCopy(localSave: .saved, phoneSync: original.phoneSync, review: review)
        try persist(document.replacing(updated).replacing(abilities: abilities))
        return (try? hydrate(updated)) ?? updated
    }

    @discardableResult
    public func bindFreeWorkout(_ id: SessionID, to plan: ConfirmedPlan, swapped: Bool,
                                photo: Data? = nil) throws -> TrainingRecord {
        let original = try find(id)
        guard original.localSave == .saved else { throw PersistenceError.invalidSaveState }
        let updated = try FreeWorkoutBinder.alignSegments(record: original, plan: plan, swapped: swapped)
        var archivedImage: ImageID?
        if let photo {
            guard let thumbnails, plan.whiteboardImages.count == 1, let image = plan.whiteboardImages.first,
                  !document.contents.trainings.contains(where: { $0.whiteboardImages.contains(image) }) else {
                throw PersistenceError.invalidSaveState
            }
            try thumbnails.archive(photo, id: image)
            archivedImage = image
        }
        do { try persist(document.replacing(updated)) }
        catch {
            if let archivedImage { try? thumbnails?.remove(archivedImage) }
            throw error
        }
        return (try? hydrate(updated)) ?? updated
    }

    public func saveConfirmedAbilities(_ profile: AbilityProfile, expecting: AbilityProfile) throws {
        guard document.contents.abilities == expecting else { throw PersistenceError.concurrentModification }
        _ = try AbilityProfileEditor(profile: profile, catalog: MovementCatalog(customMovements: profile.customMovements))
        try persist(document.replacing(abilities: profile))
    }

    /// 只能由 T06 已核实 applied 的记录交付回调调用。
    public func confirmPhoneDelivery(_ id: SessionID) throws {
        let record = try find(id)
        guard record.localSave == .saved else { throw PersistenceError.invalidSaveState }
        if record.phoneSync == .acknowledged { return }
        try persistTraining(record.deliveryCopy(localSave: .saved, phoneSync: .acknowledged))
    }

    public func updateHealth(_ status: EndedHealthWriteStatus, for id: SessionID) throws {
        let original = try find(id)
        guard let end = original.endedAt, original.localSave == .saved else { throw PersistenceError.invalidSaveState }
        let updated = try original.deliveryCopy(localSave: original.localSave, phoneSync: original.phoneSync,
            conclusion: .ended(at: end, health: status))
        try persistTraining(updated)
    }

    public func deleteTraining(id: SessionID, status: HealthDeletionStatus) throws {
        if document.contents.deletedTrainings.contains(where: { $0.id == id }) { return }
        let record = document.contents.trainings.first { $0.id == id }
        var retired = document.contents.retiredPlans
        if let record, !retired.contains(where: { $0.id == record.startSnapshot.planID }) {
            retired.append(RetiredPlan(id: record.startSnapshot.planID, version: record.startSnapshot.planVersion, reason: .used))
        }
        let d = document.contents
        let pending = d.preparation.pendingPlan?.id == record?.startSnapshot.planID ? nil : d.preparation.pendingPlan
        try persist(document.replacing(trainings: d.trainings.filter { $0.id != id },
            preparation: TrainingPreparation(draft: d.preparation.draft, pendingPlan: pending,
                queuedPlans: d.preparation.queuedPlans.filter { $0.id != record?.startSnapshot.planID }), retiredPlans: retired,
            deletedTrainings: d.deletedTrainings + [DeletedTraining(id: id, healthDeletion: status)]))
        try? shardStore?.deleteSamples(for: id)
        if let record, let thumbnails {
            let current = document.contents
            let plans = current.preparation.queuedPlans + [current.preparation.pendingPlan].compactMap { $0 }
            let references = Set(plans.flatMap(\.whiteboardImages) + current.trainings.flatMap {
                $0.whiteboardImages + $0.startSnapshot.whiteboardImages
            })
            for image in Set(record.whiteboardImages + record.startSnapshot.whiteboardImages).subtracting(references) {
                try? thumbnails.remove(image)
            }
        }
    }

    public func updateHealthDeletion(_ status: HealthDeletionStatus, for id: SessionID) throws {
        guard document.contents.deletedTrainings.contains(where: { $0.id == id }) else { throw PersistenceError.recordNotFound(id) }
        let deleted = document.contents.deletedTrainings.map { $0.id == id ? DeletedTraining(id: id, healthDeletion: status) : $0 }
        try persist(document.replacing(deletedTrainings: deleted))
    }

    public func savePreWorkoutCheckIn(_ feeling: PreWorkoutFeeling, at date: Date = .now,
                                      calendar: Calendar = .current) throws {
        let value = try PreWorkoutCheckIn(day: PreWorkoutCheckIn.localDay(at: date, calendar: calendar),
            feeling: feeling, recordedAt: date)
        try persist(document.replacing(preWorkoutCheckIns: document.contents.preWorkoutCheckIns + [value]))
    }

    public func saveAIConsent(_ consent: AIConsent) throws {
        try persist(document.replacing(aiConsent: consent))
    }
    public func savePersonalProfile(_ profile: PersonalProfile, expecting: PersonalProfile) throws {
        guard document.contents.personalProfile == expecting else { throw PersistenceError.concurrentModification }
        try persist(document.replacing(personalProfile: profile))
    }
    public func saveDisplayPreferences(_ preferences: DisplayPreferences) throws {
        try persist(document.replacing(displayPreferences: preferences))
    }

    public func exportBackup() throws -> Data {
        let saved = try document.contents.trainings.filter { $0.localSave == .saved }.map { try hydrate($0) }
        return try BackupService.export(document.replacing(trainings: saved).contents)
    }

    /// T18 在用户选择文件并确认恢复后调用；解码/合并/原子提交全部成功才报告完成。
    public func importBackup(_ bytes: Data) throws -> [String] {
        try mergeBackup(BackupService.decode(bytes), restoringPersonalProfile: true).notices
    }

    func cloudSyncBackup() throws -> BackupFile {
        let contents = document.contents
        let trainings = try contents.trainings.filter { $0.localSave == .saved }.map { try $0.forCloudSync() }
        return BackupFile(contents: try BackupContents(
            trainings: trainings,
            deletedTrainings: contents.deletedTrainings.map { DeletedTraining(id: $0.id, healthDeletion: .notApplicable) },
            abilities: contents.abilities,
            personalProfile: PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
            pendingPlan: contents.preparation.pendingPlan?.cloudSyncCopy(),
            retiredPlans: contents.retiredPlans,
            queuedPlans: contents.preparation.queuedPlans.map { try $0.cloudSyncCopy() }, preWorkoutCheckIns: []))
    }

    func mergeCloudSyncBackup(_ backup: BackupFile, updating unchanged: Set<SessionID>) throws -> Bool {
        try mergeBackup(backup, restoringPersonalProfile: false, updating: unchanged).changed
    }

    private func mergeBackup(_ backup: BackupFile, restoringPersonalProfile: Bool, updating unchanged: Set<SessionID> = []) throws -> (changed: Bool, notices: [String]) {
        guard !backup.contents.trainings.contains(where: { $0.heartRate.isSharded }) else {
            throw PersistenceError.invalidDocument
        }
        // 同一训练的备份是内联形态。只水合参与身份比较的本机分片，提交时沿用原分片引用。
        let incomingByID = Dictionary(uniqueKeysWithValues: backup.contents.trainings.map { ($0.id, $0) })
        let incomingIDs = Set(incomingByID.keys)
        let existingShards = Dictionary(uniqueKeysWithValues: document.contents.trainings
            .filter { $0.heartRate.isSharded && incomingIDs.contains($0.id) }.map { ($0.id, $0) })
        let comparable = try document.contents.trainings.map { record in
            guard let incoming = incomingByID[record.id] else { return record }
            if restoringPersonalProfile {
                if let enriched = try record.restoringCloudOmissions(from: incoming, calendar: heartRateLoadCalendar,
                    profile: document.contents.personalProfile, history: document.contents.trainings) { return enriched }
                if existingShards[record.id] != nil { return (try? hydrate(record)) ?? record }
            } else if unchanged.contains(record.id), record.matchesTiming(of: incoming) {
                return try record.deliveryCopy(localSave: .saved, phoneSync: record.phoneSync, review: CompletionReview(record: incoming))
            }
            return record
        }
        let result = try BackupService.merge(backup, into: document.replacing(trainings: comparable).contents,
                                             isNewLibrary: restoringPersonalProfile && committedBytes == nil)
        let merged = result.data.trainings.map { record in
            restoringPersonalProfile ? existingShards[record.id] ?? record : record
        }
        let next = PersistenceDocument(contents: result.data).replacing(trainings: merged)
        if !restoringPersonalProfile && next == document { return (false, result.notices) }
        try persistWithShards(next)
        return (true, result.notices)
    }

    private func hydrate(_ record: TrainingRecord) throws -> TrainingRecord {
        guard record.heartRate.isSharded else { return record }
        guard let samples = try shardStore?.readSamples(for: record.id),
              samples.count == record.heartRate.shardedSampleCount else {
            throw PersistenceError.storageUnavailable
        }
        let hydrated = try record.replacingHeartRate(record.heartRate.hydrated(samples: samples))
        // 合法 JSON 也可能含冲突读数。此时详情仍可使用主库里已确认的摘要。
        guard (try? TrainingStatistics.heartRate(for: hydrated)) != nil else {
            throw PersistenceError.storageUnavailable
        }
        return hydrated
    }

    private nonisolated static func hasInlineSavedSamples(_ record: TrainingRecord) -> Bool {
        record.localSave == .saved && !record.heartRate.samples.isEmpty
    }

    private func compact(_ record: TrainingRecord) throws -> TrainingRecord {
        guard let shardStore, Self.hasInlineSavedSamples(record) else { return record }
        // 旧库中无法生成统计的记录仍按原样保存，保留原始样本供后续核查。
        guard let review = try? TrainingStatistics.heartRate(for: record) else { return record }
        let series = record.heartRate.compacted(summary: review.summary, completeness: review.completeness,
            sampleCount: record.heartRate.samples.count, sustainedPeak: HeartRateLoad.reliablePeak([record]))
        let compacted = try record.replacingHeartRate(series)
        try shardStore.writeSamples(record.heartRate.samples, for: record.id)
        return compacted
    }

    private func persistTraining(_ record: TrainingRecord, retiringQueuedPlan: Bool = false) throws {
        if shardStore != nil && Self.hasInlineSavedSamples(record) {
            try requireUnchangedDocument()
        }
        var next = document.replacing(try compact(record))
        let preparation = document.contents.preparation
        let snapshot = record.startSnapshot
        if retiringQueuedPlan,
           let plan = preparation.queuedPlans.first(where: { $0.id == snapshot.planID && $0.version == snapshot.planVersion }),
           plan.content == snapshot.content && plan.enteredOn == snapshot.enteredOn {
            let queue = preparation.queuedPlans.filter { $0.id != plan.id }
            let retired = document.contents.retiredPlans + [RetiredPlan(id: plan.id, version: plan.version, reason: .used)]
            next = next.replacing(preparation: .init(draft: preparation.draft, pendingPlan: preparation.pendingPlan,
                queuedPlans: queue), retiredPlans: retired)
        }
        try persist(next)
    }

    private func persistWithShards(_ next: PersistenceDocument) throws {
        if shardStore != nil, next.contents.trainings.contains(where: Self.hasInlineSavedSamples) {
            try requireUnchangedDocument()
        }
        let trainings = try next.contents.trainings.map { try compact($0) }
        try persist(next.replacing(trainings: trainings))
    }

    private func requireUnchangedDocument() throws {
        // 同一主 actor 上先核对基线，避免旧仓储在主库 CAS 拒绝前覆盖已引用的同名分片。
        guard try store.read() == committedBytes else { throw PersistenceError.concurrentModification }
    }

    private func find(_ id: SessionID) throws -> TrainingRecord {
        guard let record = document.contents.trainings.first(where: { $0.id == id }) else {
            throw PersistenceError.recordNotFound(id)
        }
        return record
    }

    private func persist(_ next: PersistenceDocument) throws {
        let bytes = try DocumentCodec.encode(next)
        try store.replace(with: bytes, expecting: committedBytes)
        committedBytes = bytes
        document = next
        commits.send()
    }

    private func retainFailure(_ record: TrainingRecord, cause: any Error) -> any Error {
        do {
            let failed = try record.withLocalSave(.failed(.unknown))
            document = document.replacing(failed)
            // 保存失败状态是救援检查点，不重试正式 saved 提交，也不导航离开失败页。
            var statusPersisted = false
            do {
                try persist(document)
                statusPersisted = true
            } catch { /* 继续保留内存数据；原始失败与恢复保障通过 TrainingSaveError 返回。 */ }
            return saveError(for: failed, cause: cause, statusPersisted: statusPersisted)
        } catch { return error }
    }

    private func saveError(for record: TrainingRecord, cause: any Error, statusPersisted: Bool) -> TrainingSaveError {
        // 再读取实际存储；读取也失败时保守报告无法确认恢复，不依赖可能过时的缓存。
        let durable = try? durableRecord(id: record.id)
        let recoverable: Bool
        if let durable {
            recoverable = (try? durable.withLocalSave(.notSaved)) == (try? record.withLocalSave(.notSaved))
        } else {
            recoverable = false
        }
        return TrainingSaveError(cause: cause as? PersistenceError ?? .storageUnavailable,
            id: record.id, recoveryAvailable: recoverable, latestStatusPersisted: statusPersisted)
    }
}


private extension TrainingRecord {
    func matchesTiming(of other: Self) -> Bool {
        id == other.id && startedAt == other.startedAt && recordedThrough == other.recordedThrough
            && conclusion.isInterrupted == other.conclusion.isInterrupted
            && startSnapshot.omittingPersonalRecommendations() == other.startSnapshot.omittingPersonalRecommendations()
            && segments == other.segments && pauses == other.pauses && rounds == other.rounds
    }

    func restoringCloudOmissions(from incoming: Self, calendar: Calendar?,
                                 profile: PersonalProfile, history: [TrainingRecord]) throws -> Self? {
        guard localSave == .saved, phoneSync == .notRequested, matchesTiming(of: incoming),
              heartRate.samples.isEmpty, heartRate.gaps.isEmpty, !heartRate.isSharded,
              activeEnergy.kilocalories == nil, activeEnergy.completeness == .missingSamples,
              healthWrite == .notRequested || healthWrite == .notApplicable,
              !incoming.heartRate.samples.isEmpty || !incoming.heartRate.gaps.isEmpty || incoming.activeEnergy.kilocalories != nil
                    || incoming.healthWrite != healthWrite else { return nil }
        let load = incoming.heartRateLoad ?? calendar.map {
            HeartRateLoadSnapshot(record: incoming, reference: HeartRateLoad.maximum(profile: profile,
                records: history.filter { $0.startedAt <= incoming.startedAt } + [incoming],
                at: incoming.startedAt, calendar: $0))
        }
        return try TrainingRecord(id: id, startedAt: startedAt, conclusion: incoming.conclusion, segments: segments,
            pauses: pauses, heartRate: incoming.heartRate, activeEnergy: incoming.activeEnergy,
            startSnapshot: startSnapshot == startSnapshot.omittingPersonalRecommendations() ? incoming.startSnapshot : startSnapshot,
            notes: notes, localSave: .saved, phoneSync: incoming.phoneSync, rounds: rounds, strengthLog: strengthLog,
            heartRateLoad: load, wodScore: wodScore, prHighlights: prHighlights, whiteboardImages: whiteboardImages,
            heartRateSource: incoming.heartRateSource, isFreeWorkout: isFreeWorkout, completionRPE: completionRPE)
    }

    /// The iCloud projection excludes personal health information under App Review 5.1.3.
    /// A user-initiated local file backup continues to preserve the complete recording.
    func forCloudSync() throws -> TrainingRecord {
        let cloudConclusion: TrainingConclusion = switch conclusion {
        case .ended(let at, _): .ended(at: at, health: .notRequested)
        case .interrupted: conclusion
        }
        return try TrainingRecord(id: id, startedAt: startedAt, conclusion: cloudConclusion, segments: segments,
            pauses: pauses, heartRate: HeartRateSeries(samples: [], gaps: []),
            activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
            startSnapshot: startSnapshot.omittingPersonalRecommendations(), notes: notes, localSave: .saved, phoneSync: .notRequested,
            rounds: rounds, strengthLog: strengthLog, wodScore: wodScore, prHighlights: prHighlights,
            whiteboardImages: whiteboardImages, isFreeWorkout: isFreeWorkout, completionRPE: completionRPE)
    }
}
