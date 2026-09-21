import Foundation
import Combine

/// T06 的续练关联数据出站账本；只重试通知，不存储或重放训练控制。
@MainActor
public final class ContinuationDelivery: ObservableObject {
    public struct Item: Codable, Equatable {
        public let notice: InterruptedContinuation
        public fileprivate(set) var status: WatchToPhoneSyncStatus
    }
    @Published public private(set) var items: [Item]
    @Published public private(set) var issue: String?
    private let store: any PersistenceDocumentStore
    private let transport: any DeviceSyncTransport
    private var raw: Data?
    private var senders: [SessionID: SyncCoordinator] = [:]
    private var attempts: [SessionID: MessageID] = [:]
    public var pendingCount: Int { items.filter { $0.status != .acknowledged }.count }

    public init(store: any PersistenceDocumentStore, transport: any DeviceSyncTransport) throws {
        self.store = store; self.transport = transport; raw = try store.read()
        items = try raw.map { try JSONDecoder().decode([Item].self, from: $0) } ?? []
        for item in items { try item.notice.validate() }
    }
    public func retain(_ notice: InterruptedContinuation) throws {
        try notice.validate()
        if let old = items.first(where: { $0.notice.session == notice.session }) {
            guard old.notice == notice else { throw SyncError.identityMismatch }; return
        }
        try commit(items + [Item(notice: notice, status: .notRequested)])
    }
    /// 每条直接后继链按序交付；旧课表的未决通知不能阻塞另一份课表的新关联。
    public func retry() throws {
        let pendingSessions = Set(items.filter { $0.status != .acknowledged }.map { $0.notice.session })
        for index in items.indices where items[index].status != .acknowledged
            && !pendingSessions.contains(items[index].notice.previous.id) {
            try send(index: index)
        }
    }
    private func send(index: Int) throws {
        let notice = items[index].notice
        let next = try SyncCoordinator(plan: notice.plan, sessionID: notice.session, preparation: transport)
        let id = MessageID(UUID())
        try setStatus(.awaitingAcknowledgement(id), index: index)
        senders[notice.session] = next; attempts[notice.session] = id
        next.onDeliveryChange = { [weak self] message, delivery in
            guard let self, self.attempts[notice.session] == message else { return }
            do { try self.update(delivery, index: index) }
            catch { self.issue = "续练身份同步确认未能保存，请重试。" }
        }
        let result = try next.sendContinuation(notice, id: id)
        if attempts[notice.session] == id { try update(result, index: index) }
    }
    private func update(_ delivery: CommandDelivery, index: Int) throws {
        let status: WatchToPhoneSyncStatus
        switch delivery {
        case .awaitingAcknowledgement(let id): status = .awaitingAcknowledgement(id)
        case .failed(let failure), .confirmed(_, .rejected(let failure)): status = .failed(failure)
        case .confirmed(_, .applied): status = .acknowledged
        }
        try setStatus(status, index: index)
        issue = nil
        if status == .acknowledged {
            let session = items[index].notice.session
            attempts[session] = nil; senders[session] = nil
            // 只推进这个刚确认的直接后继，不隐式重发其他失败请求。
            for child in items.indices where items[child].status != .acknowledged
                && items[child].notice.previous.id == session { try send(index: child) }
        }
    }
    private func setStatus(_ status: WatchToPhoneSyncStatus, index: Int) throws {
        guard items[index].status != status else { return }
        var next = items; next[index].status = status; try commit(next)
    }
    private func commit(_ next: [Item]) throws {
        let bytes = try JSONEncoder().encode(next)
        try store.replace(with: bytes, expecting: raw)
        raw = bytes; items = next
    }
}
