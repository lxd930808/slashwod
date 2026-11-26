import Foundation
import SlashWODCore

/// 配对伴侣 App 的确认传输信封；不改变 T02 消息或 T06 方向内序号。
/// revision 由手机独立账本落盘后分配，UUID 版本不参与排序。
public struct ConfirmedPlanTransfer: Codable, Equatable, Sendable {
    public let format: Int
    public let source: UUID
    public let revision: UInt64
    public let packet: SyncPacket
    /// 只传已计算的区间参考值，配对摘要不包含出生年月或历史样本。
    public let maximumHeartRate: HeartRateValue?

    public init(source: UUID, revision: UInt64, packet: SyncPacket, maximumHeartRate: HeartRateValue? = nil) {
        format = 1; self.source = source; self.revision = revision; self.packet = packet
        self.maximumHeartRate = maximumHeartRate
    }

    fileprivate var plan: ConfirmedPlan? {
        guard format == 1, revision > 0, packet.channel == .preparation, packet.sequence > 0,
              case .plan(let plan) = packet.message.payload,
              plan.version == packet.message.planVersion else { return nil }
        return plan
    }
}

/// 仅由手机组合根在发送已确认的当前待练课表时调用；不是离线发送队列。
@MainActor
public final class PhonePlanConfirmationOrder {
    private struct Entry: Codable {
        let session: SessionID
        let version: PlanVersionID
        let revision: UInt64
    }
    private struct Document: Codable {
        var format = 1
        var source = UUID()
        var entries: [Entry] = []
    }
    private let store: any PersistenceDocumentStore
    private var raw: Data?
    private var document: Document

    public init(store: any PersistenceDocumentStore) throws {
        self.store = store
        raw = try store.read()
        document = try raw.map { try JSONDecoder().decode(Document.self, from: $0) } ?? Document()
        guard document.format == 1 else { throw SyncError.invalidInbox }
    }

    /// 手机进程重建后保留会话身份，递增既有传输批次；新 sender 的序号可从 1 开始。
    /// 旧批次晚到仍被 Watch 的持久 revision 拒绝；不是重新确认或自动开练。
    public func resumePreparation(session: SessionID, version: PlanVersionID) throws {
        if document.entries.contains(where: { $0.version == version }), document.entries.last?.version != version {
            throw SyncError.identityMismatch
        }
        let last = document.entries.last?.revision ?? 0
        guard last < UInt64.max else { throw SyncError.invalidSequence }
        var next = document
        next.entries.append(Entry(session: session, version: version, revision: last + 1))
        let data = try JSONEncoder().encode(next)
        try store.replace(with: data, expecting: raw)
        raw = data; document = next
    }

    public func transfer(_ packet: SyncPacket, currentPlan: ConfirmedPlan?,
                         maximumHeartRate: HeartRateValue? = nil) throws -> ConfirmedPlanTransfer {
        guard packet.channel == .preparation, packet.sequence > 0,
              case .plan(let plan) = packet.message.payload, let currentPlan,
              plan.id == currentPlan.id, plan.version == currentPlan.version,
              plan.version == packet.message.planVersion,
              plan.content == currentPlan.content, plan.enteredOn == currentPlan.enteredOn else {
            throw SyncError.identityMismatch
        }
        // 旧版本即使被旧备份重新传入也不分配更大的顺序。
        if document.entries.contains(where: { $0.version == plan.version }),
           document.entries.last?.version != plan.version { throw SyncError.identityMismatch }
        if let entry = document.entries.last(where: {
            $0.session == packet.message.sessionID && $0.version == plan.version
        }) {
            return ConfirmedPlanTransfer(source: document.source, revision: entry.revision, packet: packet,
                                         maximumHeartRate: maximumHeartRate)
        }
        let last = document.entries.last?.revision ?? 0
        guard last < UInt64.max else { throw SyncError.invalidSequence }
        var next = document
        next.entries.append(Entry(session: packet.message.sessionID, version: plan.version, revision: last + 1))
        let data = try JSONEncoder().encode(next)
        try store.replace(with: data, expecting: raw)
        raw = data; document = next
        return ConfirmedPlanTransfer(source: next.source, revision: last + 1, packet: packet,
                                     maximumHeartRate: maximumHeartRate)
    }
}

/// 只接收 WC 配对通道的确认信封。先比较持久顺序，再落盘当前身份，最后调用原 T06 接收器。
/// 训练是否可换槽由组合根在调用前检查；本层不改变任何训练状态。
@MainActor
public final class WatchPlanPreparation {
    private struct Document: Codable {
        var format = 1
        var current: ConfirmedPlanTransfer
        var retiredVersions: Set<PlanVersionID> = []
        var consumedVersions: Set<PlanVersionID>?
    }
    private let store: any PersistenceDocumentStore
    private let inboxStore: (ConfirmedPlanTransfer) throws -> any PersistenceDocumentStore
    private var raw: Data?
    private var document: Document?
    public private(set) var receiver: SyncReceiver?

    public init(store: any PersistenceDocumentStore,
                inboxStore: @escaping (ConfirmedPlanTransfer) throws -> any PersistenceDocumentStore) throws {
        self.store = store; self.inboxStore = inboxStore
        raw = try store.read()
        document = try raw.map { try JSONDecoder().decode(Document.self, from: $0) }
        if let document {
            guard document.format == 1, let plan = document.current.plan,
                  !document.retiredVersions.contains(plan.version) else { throw SyncError.invalidInbox }
            receiver = try makeReceiver(document.current)
        }
    }

    public var current: ConfirmedPlanTransfer? { document?.current }
    public var acceptedPlan: ConfirmedPlan? {
        guard let current, let plan = receiver?.acceptedPlan,
              receiver?.context.sessionID == current.packet.message.sessionID,
              plan.version == current.packet.message.planVersion,
              plan.id == current.plan?.id, plan.content == current.plan?.content else { return nil }
        return plan
    }
    /// 开练只依赖当前已确认内容。建议附件落盘/安装失败不能撤销旧课表的开练资格。
    public func confirmsCourse(_ plan: ConfirmedPlan?) -> Bool {
        guard let plan, let acceptedPlan else { return false }
        return plan.id == acceptedPlan.id && plan.version == acceptedPlan.version
            && plan.content == acceptedPlan.content && plan.enteredOn == acceptedPlan.enteredOn
            && plan.watchSync == .acknowledged(version: plan.version)
    }
    public func matches(_ plan: ConfirmedPlan?) -> Bool {
        guard let plan, let acceptedPlan else { return false }
        return acceptedPlan == plan
    }

    public func isObsolete(_ transfer: ConfirmedPlanTransfer) -> Bool {
        guard let document, transfer.source == document.current.source else { return false }
        return transfer.revision < document.current.revision
            || document.retiredVersions.contains(transfer.packet.message.planVersion)
            || document.consumedVersions?.contains(transfer.packet.message.planVersion) == true
    }

    /// 开练日志已持久化后冻结课表；旧上下文／晚到建议不能重新变成待练内容。
    public func markConsumed(_ version: PlanVersionID) throws {
        guard var next = document, next.current.packet.message.planVersion == version,
              next.consumedVersions?.contains(version) != true else { return }
        next.consumedVersions = (next.consumedVersions ?? []).union([version])
        let data = try JSONEncoder().encode(next)
        try store.replace(with: data, expecting: raw)
        raw = data; document = next
    }

    public func receive(_ transfer: ConfirmedPlanTransfer) async throws -> SyncPacket? {
        guard let plan = transfer.plan else { throw SyncError.identityMismatch }
        if document?.consumedVersions?.contains(plan.version) == true { return nil }
        if let document {
            let current = document.current
            // 不认识的手机安装账本不能覆盖已建立的来源；更换来源须另行明确迁移。
            guard transfer.source == current.source,
                  transfer.revision >= current.revision,
                  !document.retiredVersions.contains(plan.version) else { throw SyncError.identityMismatch }
            if transfer.revision == current.revision {
                guard transfer.packet.message.sessionID == current.packet.message.sessionID,
                      transfer.plan?.id == current.plan?.id,
                      transfer.plan?.version == current.plan?.version,
                      transfer.plan?.content == current.plan?.content,
                      transfer.plan?.enteredOn == current.plan?.enteredOn else { throw SyncError.identityMismatch }
            }
        }
        if document?.current.revision != transfer.revision {
            var next = Document(current: transfer, retiredVersions: document?.retiredVersions ?? [], consumedVersions: document?.consumedVersions)
            if let old = document?.current.plan, old.version != plan.version { next.retiredVersions.insert(old.version) }
            let data = try JSONEncoder().encode(next)
            try store.replace(with: data, expecting: raw)
            raw = data; document = next
            receiver = nil // 后续收件箱打开失败时，旧版本也不能冒充当前。
        }
        if receiver == nil { receiver = try makeReceiver(transfer) }
        guard let receiver else { throw SyncError.invalidInbox }
        return try await receiver.receive(transfer.packet) { _ in .rejected(.explained("准备通道不执行训练控制")) }
    }

    private func makeReceiver(_ transfer: ConfirmedPlanTransfer) throws -> SyncReceiver {
        try SyncReceiver(channel: .preparation, sessionID: transfer.packet.message.sessionID,
            planVersion: transfer.packet.message.planVersion, store: inboxStore(transfer))
    }
}
