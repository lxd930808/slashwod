import Foundation
import Combine

/// T06 的记录交付接线：持久保留首次提交的完整快照，重试仍由 SyncCoordinator 发送。
/// 生命周期／可达事件可重试待确认数据，不保存或重放控制命令。独立 store 不能复用训练库文档槽。
@MainActor
public final class TrainingRecordDelivery: ObservableObject {
    public struct Item: Codable, Equatable, Identifiable {
        public var id: SessionID { record.id }
        public let record: TrainingRecord
        public fileprivate(set) var status: WatchToPhoneSyncStatus
    }
    private struct Document: Codable { var version = 1; var items: [Item] = [] }
    @Published public private(set) var items: [Item] = []
    @Published public private(set) var issue: String?
    public var onConfirmed: (@MainActor (SessionID) throws -> Void)?
    private let store: any PersistenceDocumentStore
    private let transport: any DeviceSyncTransport
    private var raw: Data?
    private var senders: [SessionID: SyncCoordinator] = [:]
    private var attempts: [SessionID: MessageID] = [:]
    private var inFlight: Set<SessionID> = []
    public var pendingItems: [Item] { items.filter { $0.status != .acknowledged } }

    public init(store: any PersistenceDocumentStore, transport: any DeviceSyncTransport) throws {
        guard transport.channel == .preparation else { throw SyncError.wrongChannel }
        self.store = store; self.transport = transport
        raw = try store.read()
        if let raw {
            let document = try JSONDecoder().decode(Document.self, from: raw)
            guard document.version == 1, Set(document.items.map(\.id)).count == document.items.count,
                  document.items.allSatisfy({ $0.record.localSave == .saved }) else { throw SyncError.invalidInbox }
            items = document.items
        } else { items = [] }
    }

    /// 仅在 T05 已保存后入账；第一次成功入账的快照冻结，健康补存不会改写在途 payload。
    /// 返回 false 只表示已有该身份；发送与保留分离，由 retryPending 重试未确认项。
    @discardableResult public func retain(_ record: TrainingRecord) throws -> Bool {
        guard record.localSave == .saved else { throw PersistenceError.invalidSaveState }
        if let existing = items.first(where: { $0.id == record.id }) {
            guard existing.record.startedAt == record.startedAt,
                  existing.record.recordedThrough == record.recordedThrough,
                  existing.record.startSnapshot == record.startSnapshot,
                  existing.record.segments == record.segments, existing.record.rounds == record.rounds, existing.record.pauses == record.pauses,
                  existing.record.heartRate == record.heartRate, existing.record.activeEnergy == record.activeEnergy,
                  existing.record.wodScore == record.wodScore, existing.record.prHighlights == record.prHighlights,
                  existing.record.whiteboardImages == record.whiteboardImages,
                  existing.record.heartRateSource == record.heartRateSource, existing.record.isFreeWorkout == record.isFreeWorkout,
                  existing.record.conclusion.isInterrupted == record.conclusion.isInterrupted else {
                throw PersistenceError.identityConflict(record.id)
            }
            return false
        }
        let snapshot = try record.deliveryCopy(localSave: .saved, phoneSync: .notRequested)
        try commit(items + [Item(record: snapshot, status: .notRequested)])
        return true
    }

    /// 从训练库补齐尚未入账的记录，再重发旧出站箱；兼容 v1，无需迁移或当前课表。
    /// 单条落盘失败不阻断其他记录；不可达时只保留，不循环重试。
    public func retryPending(retaining records: [TrainingRecord] = []) throws {
        var firstFailure: (any Error)?
        for record in records where record.localSave == .saved {
            do { try retain(record) }
            catch { if firstFailure == nil { firstFailure = error } }
        }
        if transport.isReachable {
            for id in pendingItems.map(\.id) {
                do { try retry(id) }
                catch { if firstFailure == nil { firstFailure = error } }
            }
        }
        if let firstFailure { throw firstFailure }
    }

    public func retry(_ id: SessionID) throws {
        guard let item = items.first(where: { $0.id == id }) else { throw PersistenceError.recordNotFound(id) }
        guard item.status != .acknowledged, !inFlight.contains(id) else { return }
        let snapshot = item.record.startSnapshot
        let plan = try ConfirmedPlan(id: snapshot.planID, version: snapshot.planVersion, enteredOn: snapshot.enteredOn,
            content: snapshot.content, watchSync: .notRequested, recommendations: snapshot.recommendations)
        let sender = try SyncCoordinator(plan: plan, sessionID: id, preparation: transport)
        let messageID = MessageID(UUID())
        // 先落盘待确认，再触及传输；不能把仅在内存里的记录提交后标成已同步。
        try setStatus(.awaitingAcknowledgement(messageID), for: id)
        attempts[id] = messageID; senders[id] = sender
        inFlight.insert(id)
        sender.onDeliveryChange = { [weak self] receivedID, delivery in
            guard let self, attempts[id] == receivedID else { return }
            inFlight.remove(id)
            do { try update(delivery, for: id) }
            catch { issue = "同步确认未能保存，记录仍保留，请重试。" }
        }
        do {
            let result = try sender.sendRecord(item.record, id: messageID)
            if case .awaitingAcknowledgement = result {} else { inFlight.remove(id) }
            try update(result, for: id)
        } catch {
            inFlight.remove(id)
            throw error
        }
    }

    private func update(_ delivery: CommandDelivery, for id: SessionID) throws {
        let status: WatchToPhoneSyncStatus
        switch delivery {
        case .awaitingAcknowledgement(let message): status = .awaitingAcknowledgement(message)
        case .failed(let failure): status = .failed(failure)
        case .confirmed(_, .rejected(let failure)): status = .failed(failure)
        case .confirmed(_, .applied): status = .acknowledged
        }
        // 仓储更新失败时也保持待确认；不会丢弃完整待交付快照。
        if status == .acknowledged { try onConfirmed?(id) }
        try setStatus(status, for: id)
        issue = nil
    }
    private func setStatus(_ status: WatchToPhoneSyncStatus, for id: SessionID) throws {
        var next = items
        let index = next.firstIndex { $0.id == id }!
        guard next[index].status != status else { return }
        next[index].status = status
        try commit(next)
    }
    private func commit(_ next: [Item]) throws {
        let bytes = try JSONEncoder().encode(Document(items: next))
        try store.replace(with: bytes, expecting: raw)
        raw = bytes; items = next
    }
}

/// 复制保留冻结依据；手机维护的补记、力量核对、心率负荷可显式替换。
extension TrainingRecord {
    public func deliveryCopy(localSave: LocalSaveStatus, phoneSync: WatchToPhoneSyncStatus,
                             notes: TrainingNotes? = nil, strengthLog: StrengthLog?? = nil,
                             heartRateLoad: HeartRateLoadSnapshot?? = nil, heartRate: HeartRateSeries? = nil,
                             conclusion: TrainingConclusion? = nil,
                             review: CompletionReview? = nil, snapshot: TrainingStartSnapshot? = nil) throws -> TrainingRecord {
        try TrainingRecord(id: id, startedAt: startedAt, conclusion: conclusion ?? self.conclusion, segments: segments,
            pauses: pauses, heartRate: heartRate ?? self.heartRate, activeEnergy: activeEnergy, startSnapshot: snapshot ?? startSnapshot,
            notes: review?.notes ?? notes ?? self.notes, localSave: localSave, phoneSync: phoneSync, rounds: rounds,
            strengthLog: review == nil ? strengthLog ?? self.strengthLog : review?.strengthLog, heartRateLoad: heartRateLoad ?? self.heartRateLoad,
            wodScore: review == nil ? wodScore : review?.wodScore, prHighlights: review?.prHighlights ?? prHighlights, whiteboardImages: whiteboardImages,
            heartRateSource: heartRateSource, isFreeWorkout: isFreeWorkout, completionRPE: review == nil ? completionRPE : review?.rpe)
    }
}
