import Foundation

/// 手机专用课表出站证据。先落盘再发送；不包含训练指令，也不随备份导入。
@MainActor public final class PlanDeliveryLedger {
    public struct Entry: Codable {
        public let packet: SyncPacket
        public let preserveCourseSync: Bool
        public var status: PlanSyncStatus
    }
    private struct Document: Codable { var format = 1; var entries: [Entry] = [] }
    private let store: any PersistenceDocumentStore
    private var raw: Data?
    public private(set) var entries: [Entry]

    public init(store: any PersistenceDocumentStore) throws {
        self.store = store
        raw = try store.read()
        let document = try raw.map { try JSONDecoder().decode(Document.self, from: $0) } ?? Document()
        guard document.format == 1, Set(document.entries.map { $0.packet.message.id }).count == document.entries.count,
              document.entries.allSatisfy({ $0.packet.channel == .preparation && $0.packet.sequence > 0 && $0.packet.plan != nil }) else {
            throw SyncError.invalidInbox
        }
        entries = document.entries
    }
    public func entries(for plan: ConfirmedPlan, session: SessionID) -> [Entry] {
        entries.filter {
            let p = $0.packet.plan
            return $0.packet.message.sessionID == session && p?.id == plan.id && p?.version == plan.version
                && p?.content == plan.content && p?.enteredOn == plan.enteredOn
        }
    }
    public func session(for plan: ConfirmedPlan) -> SessionID? {
        guard let last = entries.last, let p = last.packet.plan,
              p.id == plan.id, p.version == plan.version, p.content == plan.content, p.enteredOn == plan.enteredOn else { return nil }
        return last.packet.message.sessionID
    }
    func retain(_ packet: SyncPacket, preserveCourseSync: Bool) throws {
        guard let plan = packet.plan else { throw SyncError.wrongChannel }
        var next = entries(for: plan, session: packet.message.sessionID)
        next.append(Entry(packet: packet, preserveCourseSync: preserveCourseSync,
                          status: .awaitingAcknowledgement(packet.message.id)))
        try commit(next)
    }
    func setStatus(_ status: PlanSyncStatus, id: MessageID) throws {
        guard let index = entries.firstIndex(where: { $0.packet.message.id == id }) else { throw SyncError.identityMismatch }
        var next = entries; next[index].status = status
        try commit(next)
    }
    private func commit(_ entries: [Entry]) throws {
        let data = try JSONEncoder().encode(Document(entries: entries))
        try store.replace(with: data, expecting: raw)
        raw = data; self.entries = entries
    }
}
private extension SyncPacket {
    var plan: ConfirmedPlan? {
        guard case .plan(let plan) = message.payload, plan.version == message.planVersion else { return nil }
        return plan
    }
}
