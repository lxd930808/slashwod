import Foundation
import SlashWODCore
import Observation

/// 存储状态与领域训练状态分离。此类从不调用 reducer，也不重新计时。
@MainActor
@Observable public final class LocalTrainingRepository: TrainingReviewRepository, HealthTrainingRepository, SettingsRepository {
    private let store: any PersistenceDocumentStore
    private let heartRateLoadCalendar: Calendar?
    private var document: PersistenceDocument
    @ObservationIgnored private var committedBytes: Data?

    /// initialData 只用于真正的新库；调用方显式提供资料与授权初值，不创建默认成功记录。
    public init(store: any PersistenceDocumentStore, initialData: LocalData, heartRateLoadCalendar: Calendar? = nil) throws {
        self.heartRateLoadCalendar = heartRateLoadCalendar
        self.store = store
        committedBytes = try store.read()
        if let committedBytes {
            document = try DocumentCodec.decode(committedBytes)
        } else {
            guard initialData.trainings.isEmpty else { throw PersistenceError.invalidSaveState }
            document = PersistenceDocument(contents: initialData)
            _ = try DocumentCodec.encode(document)
        }
    }

    public func snapshot() -> PersistenceDocument { document }

    public func pendingTrainings() -> [TrainingRecord] {
        document.contents.trainings.filter { $0.localSave != .saved }
    }

    /// 读实际存储，不把当前进程里的 failed/deferred 副本冒充磁盘恢复点。
    public func durableRecord(id: SessionID) throws -> TrainingRecord? {
        guard let bytes = try store.read() else { return nil }
        return try DocumentCodec.decode(bytes).contents.trainings.first { $0.id == id }
    }

    @discardableResult
    public func stage(_ record: TrainingRecord) throws -> TrainingRecord {
        guard record.localSave == .notSaved else { throw PersistenceError.invalidSaveState }
        guard !document.contents.deletedTrainings.contains(where: { $0.id == record.id }) else {
            throw PersistenceError.identityConflict(record.id)
        }
        if let existing = document.contents.trainings.first(where: { $0.id == record.id }) {
            guard try existing.deliveryCopy(localSave: .notSaved, phoneSync: existing.phoneSync, heartRateLoad: .some(record.heartRateLoad)) == record else {
                throw PersistenceError.identityConflict(record.id)
            }
            // 重复提交同一完成结果是幂等的；不会自动重试失败或倒退 saved/deferred。
            return existing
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
        if record.localSave == .saved { return record }
        do {
            // 必须先确保持有完整结论的恢复点；包含只在内存保留的失败记录。
            let saving = try record.withLocalSave(.saving)
            try persist(document.replacing(saving))
            let saved = try record.withLocalSave(.saved)
            try persist(document.replacing(saved))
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
        let updated = try TrainingRecord(id: original.id, startedAt: original.startedAt,
            conclusion: original.conclusion, segments: original.segments, pauses: original.pauses,
            heartRate: original.heartRate, activeEnergy: original.activeEnergy, startSnapshot: original.startSnapshot,
            notes: notes, localSave: original.localSave, phoneSync: original.phoneSync, rounds: original.rounds, strengthLog: original.strengthLog, heartRateLoad: original.heartRateLoad)
        try persist(document.replacing(updated))
        return updated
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
        try persist(document.replacing(updated))
        return updated
    }

    public func saveConfirmedAbilities(_ profile: AbilityProfile, expecting: AbilityProfile) throws {
        guard document.contents.abilities == expecting else { throw PersistenceError.concurrentModification }
        _ = try AbilityProfileEditor(profile: profile, catalog: MovementCatalog())
        try persist(document.replacing(abilities: profile))
    }

    /// 只能由 T06 已核实 applied 的记录交付回调调用。
    public func confirmPhoneDelivery(_ id: SessionID) throws {
        let record = try find(id)
        guard record.localSave == .saved else { throw PersistenceError.invalidSaveState }
        if record.phoneSync == .acknowledged { return }
        try persist(document.replacing(record.deliveryCopy(localSave: .saved, phoneSync: .acknowledged)))
    }

    public func updateHealth(_ status: EndedHealthWriteStatus, for id: SessionID) throws {
        let original = try find(id)
        guard let end = original.endedAt, original.localSave == .saved else { throw PersistenceError.invalidSaveState }
        let updated = try TrainingRecord(id: original.id, startedAt: original.startedAt,
            conclusion: .ended(at: end, health: status), segments: original.segments, pauses: original.pauses,
            heartRate: original.heartRate, activeEnergy: original.activeEnergy, startSnapshot: original.startSnapshot,
            notes: original.notes, localSave: original.localSave, phoneSync: original.phoneSync, rounds: original.rounds, strengthLog: original.strengthLog, heartRateLoad: original.heartRateLoad)
        try persist(document.replacing(updated))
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
            preparation: TrainingPreparation(draft: d.preparation.draft, pendingPlan: pending), retiredPlans: retired,
            deletedTrainings: d.deletedTrainings + [DeletedTraining(id: id, healthDeletion: status)]))
    }

    public func updateHealthDeletion(_ status: HealthDeletionStatus, for id: SessionID) throws {
        guard document.contents.deletedTrainings.contains(where: { $0.id == id }) else { throw PersistenceError.recordNotFound(id) }
        let deleted = document.contents.deletedTrainings.map { $0.id == id ? DeletedTraining(id: id, healthDeletion: status) : $0 }
        try persist(document.replacing(deletedTrainings: deleted))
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

    public func exportBackup() throws -> Data { try BackupService.export(document.contents) }

    /// T18 在用户选择文件并确认恢复后调用；解码/合并/原子提交全部成功才报告完成。
    public func importBackup(_ bytes: Data) throws -> [String] {
        let result = try BackupService.merge(BackupService.decode(bytes), into: document.contents, isNewLibrary: committedBytes == nil)
        try persist(PersistenceDocument(contents: result.data))
        return result.notices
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
