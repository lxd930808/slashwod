import Foundation
import Combine

/// 只传健康所有者已确认的终态。无法用此消息表达“猜测已保存”。不携带训练控制。
public struct ConfirmedHealthUpdate: Codable, Equatable, Sendable {
    public let kind: String
    public let session: SessionID
    public let planVersion: PlanVersionID
    public let startedAt: Date
    public let workout: HealthWorkoutID
    public init?(record: TrainingRecord) {
        guard record.localSave == .saved, case .saved(let workout) = record.healthWrite else { return nil }
        kind = "confirmed-health-v1"; session = record.id
        planVersion = record.startSnapshot.planVersion; startedAt = record.startedAt; self.workout = workout
    }
    /// 健康字段单独提交，不触碰补记、当前课表或训练过程。已删除记录直接消费，不复活。
    @MainActor public func receive(repository: any HealthTrainingRepository) throws -> Bool {
        guard kind == "confirmed-health-v1" else { throw SyncError.identityMismatch }
        if repository.snapshot().contents.deletedTrainings.contains(where: { $0.id == session }) { return true }
        guard let record = try repository.durableRecord(id: session), record.localSave == .saved else { return false }
        guard record.startSnapshot.planVersion == planVersion, record.startedAt == startedAt,
              !record.conclusion.isInterrupted else { throw SyncError.identityMismatch }
        if case .saved(let existing) = record.healthWrite {
            guard existing == workout else { throw SyncError.identityMismatch }
            return true
        }
        try repository.updateHealth(.saved(workout), for: session)
        return try repository.durableRecord(id: session)?.healthWrite == .saved(workout)
    }
}

@MainActor public protocol HealthStatusTransport: AnyObject {
    func sendHealthUpdate(_ update: ConfirmedHealthUpdate) async -> Bool
}

/// 独立持久数据出站箱。重复/回执丢失可幂等重试，与 T06 控制命令完全分离。
@MainActor public final class HealthStatusDelivery: ObservableObject {
    private struct Entry: Codable { let update: ConfirmedHealthUpdate; var confirmed: Bool }
    private struct Document: Codable { var version = 1; var entries: [Entry] = [] }
    @Published public private(set) var pendingCount = 0
    @Published public private(set) var issue: String?
    private let store: any PersistenceDocumentStore
    private let transport: any HealthStatusTransport
    private var raw: Data?
    private var document: Document
    private var busy = false
    public init(store: any PersistenceDocumentStore, transport: any HealthStatusTransport) throws {
        self.store = store; self.transport = transport
        raw = try store.read()
        document = try raw.map { try JSONDecoder().decode(Document.self, from: $0) } ?? Document()
        guard document.version == 1 else { throw SyncError.invalidInbox }
        pendingCount = document.entries.filter { !$0.confirmed }.count
    }
    public func retain(_ record: TrainingRecord) throws {
        guard let update = ConfirmedHealthUpdate(record: record) else { return }
        if let existing = document.entries.first(where: { $0.update.session == record.id }) {
            guard existing.update == update else { throw SyncError.identityMismatch }
            return
        }
        var next = document; next.entries.append(Entry(update: update, confirmed: false)); try commit(next)
    }
    public func retry() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        for update in document.entries.filter({ !$0.confirmed }).map(\.update) {
            guard await transport.sendHealthUpdate(update) else { continue }
            do {
                var next = document
                if let index = next.entries.firstIndex(where: { $0.update == update }) { next.entries[index].confirmed = true }
                try commit(next); issue = nil
            } catch { issue = "健康状态回传尚未确认，稍后可重试。" }
        }
    }
    private func commit(_ next: Document) throws {
        let bytes = try JSONEncoder().encode(next)
        try store.replace(with: bytes, expecting: raw)
        raw = bytes; document = next; pendingCount = next.entries.filter { !$0.confirmed }.count
    }
}
