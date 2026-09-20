import Foundation

/// 只检查 workout 写权限，不推断读权限，也不将授权弹窗完成视为授权成功。
public enum HealthWriteAuthorization: Sendable { case authorized, needsAuthorization, unavailable }

@MainActor public protocol HealthService: AnyObject {
    func writeAuthorization() -> HealthWriteAuthorization
    /// 实现必须使用 session 身份 + 本 App 来源核对。nil 表示无法确认，不表示不存在。
    func confirmedWorkout(for session: SessionID, expected: HealthWorkoutID?) async -> HealthWorkoutID?
    /// 仅 saved 是已确认成功；明确未提交返回 retryPending；任何不明结果返回 awaitingConfirmation。
    func save(_ record: TrainingRecord) async -> EndedHealthWriteStatus
    /// 只删除身份和来源均已核实的 workout，不按时间匹配、不删除底层样本。
    func delete(session: SessionID, expected: HealthWorkoutID?) async -> HealthDeletionStatus
}

@MainActor public protocol HealthTrainingRepository: TrainingRepository {
    func updateHealth(_ status: EndedHealthWriteStatus, for id: SessionID) throws
    /// 必须原子移除训练并保留墓碑，能力不变。
    func deleteTraining(id: SessionID, status: HealthDeletionStatus) throws
    func updateHealthDeletion(_ status: HealthDeletionStatus, for id: SessionID) throws
}

/// 独立执行日志，绝不导入/导出到 BackupFile。不是 T02 领域 schema。
/// ready 仅来自本机正常结束；uncertain 必须核对，不能重放保存。
@MainActor public final class HealthCoordinator {
    private enum Attempt: Codable { case ready, uncertain, confirmed(HealthWorkoutID) }
    private struct Journal: Codable {
        var version = 1
        var attempts: [SessionID: Attempt] = [:]
    }
    private let repository: any HealthTrainingRepository
    private let service: any HealthService
    private let store: any PersistenceDocumentStore
    private var bytes: Data?
    private var journal: Journal
    private var busy: Set<SessionID> = []

    public init(repository: any HealthTrainingRepository, service: any HealthService,
                journalStore: any PersistenceDocumentStore) throws {
        self.repository = repository; self.service = service; store = journalStore
        bytes = try store.read()
        journal = try bytes.map { try JSONDecoder().decode(Journal.self, from: $0) } ?? Journal()
        guard journal.version == 1 else { throw PersistenceError.unsupportedVersion(journal.version) }
    }

    /// 仅由本机训练完成的组合根调用，禁止对备份或同步接收的训练调用。
    public func localTrainingEnded(_ id: SessionID) async throws {
        guard let record = record(id), record.localSave == .saved, !record.conclusion.isInterrupted,
              !isDeleted(id) else { return }
        if journal.attempts[id] == nil {
            if case .saved = record.healthWrite { return }
            try set(.ready, for: id)
        }
        try await process(id)
    }

    /// 前台恢复/本地保存成功后触发；不扫描备份健康状态，不轮询权限通知。
    public func retryRecoverableWrites() async throws {
        for id in Array(journal.attempts.keys) { try await process(id) }
    }

    public var pendingDeletions: [DeletedTraining] {
        repository.snapshot().contents.deletedTrainings.filter {
            switch $0.healthDeletion { case .awaitingConfirmation, .retryPending: true; default: false }
        }
    }

    public func deleteTraining(_ id: SessionID, expected: HealthWorkoutID? = nil) async throws {
        if let record = record(id) {
            let status: HealthDeletionStatus
            switch record.healthWrite {
            case .notApplicable: status = .notApplicable
            case .saved(let workout): status = .awaitingConfirmation(workout: workout)
            default:
                // 仅所有者的执行日志能证明明确未提交；备份的 notRequested 不能当证据。
                if case .ready? = journal.attempts[id], !busy.contains(id) { status = .notApplicable }
                else { status = .awaitingConfirmation(workout: nil) }
            }
            // 先提交墓碑，即使健康写入正在 await，也立即排除 App 统计。
            try repository.deleteTraining(id: id, status: status)
        } else if !isDeleted(id) {
            try repository.deleteTraining(id: id, status: .awaitingConfirmation(workout: expected))
        }
        try await retryDeletion(id)
    }

    public func retryDeletion(_ id: SessionID) async throws {
        guard !busy.contains(id), let deleted = tombstone(id) else { return }
        let expected: HealthWorkoutID?
        switch deleted.healthDeletion {
        case .notApplicable, .deleted: return
        case .awaitingConfirmation(let value), .retryPending(let value, _): expected = value
        }
        busy.insert(id); defer { busy.remove(id) }
        let status = await service.delete(session: id, expected: expected)
        try repository.updateHealthDeletion(status, for: id)
    }

    private func process(_ id: SessionID) async throws {
        guard !busy.contains(id), !isDeleted(id), let record = record(id), record.localSave == .saved,
              !record.conclusion.isInterrupted, let attempt = journal.attempts[id] else { return }
        busy.insert(id)
        do {
            let result: EndedHealthWriteStatus
            switch attempt {
            case .confirmed(let workout): result = .saved(workout)
            case .uncertain:
                if let workout = await service.confirmedWorkout(for: id, expected: nil) { result = .saved(workout) }
                else { result = .awaitingConfirmation }
            case .ready:
                switch service.writeAuthorization() {
                case .needsAuthorization: result = .needsAuthorization
                case .unavailable: result = .retryPending(.unknown)
                case .authorized:
                    // 双写顺序：日志先预留；任一步落盘失败都不发出健康写入。
                    try set(.uncertain, for: id)
                    try repository.updateHealth(.awaitingConfirmation, for: id)
                    result = await service.save(record)
                }
            }
            switch result {
            case .saved(let workout): try set(.confirmed(workout), for: id)
            case .retryPending, .needsAuthorization: try set(.ready, for: id)
            case .notRequested, .awaitingConfirmation: try set(.uncertain, for: id)
            }
            if isDeleted(id) {
                if case .saved(let workout) = result {
                    try repository.updateHealthDeletion(.awaitingConfirmation(workout: workout), for: id)
                }
            } else {
                try repository.updateHealth(result == .notRequested ? .awaitingConfirmation : result, for: id)
            }
        } catch { busy.remove(id); throw error }
        busy.remove(id)
        // 用户在保存等待中已请求删除：处理晚到结果，不复活 App 记录。
        if isDeleted(id) { try await retryDeletion(id) }
    }

    private func set(_ attempt: Attempt, for id: SessionID) throws {
        var next = journal; next.attempts[id] = attempt
        let data = try JSONEncoder().encode(next)
        try store.replace(with: data, expecting: bytes)
        bytes = data; journal = next
    }
    private func record(_ id: SessionID) -> TrainingRecord? { repository.snapshot().contents.trainings.first { $0.id == id } }
    private func tombstone(_ id: SessionID) -> DeletedTraining? { repository.snapshot().contents.deletedTrainings.first { $0.id == id } }
    private func isDeleted(_ id: SessionID) -> Bool { tombstone(id) != nil }
}
