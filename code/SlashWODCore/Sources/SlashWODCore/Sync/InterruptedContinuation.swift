import Foundation

/// Watch 当前不可恢复中断的直接后继；旧记录仅作关联证据及独立归档，绝不成为新 journal。
public struct InterruptedContinuation: Codable, Equatable, Sendable {
    public let previous: TrainingRecord
    public let session: SessionID
    public let plan: ConfirmedPlan

    public init(previous: TrainingRecord, session: SessionID, plan: ConfirmedPlan) throws {
        self.previous = try previous.deliveryCopy(localSave: .saved, phoneSync: .notRequested)
        self.session = session; self.plan = plan
        guard previous.localSave == .saved else { throw PersistenceError.invalidSaveState }
        try validate()
    }
    public func validate() throws {
        let snapshot = previous.startSnapshot
        guard previous.id != session, previous.localSave == .saved, previous.conclusion.isInterrupted,
              plan.watchSync == .acknowledged(version: plan.version),
              plan.id == snapshot.planID, plan.version == snapshot.planVersion,
              plan.enteredOn == snapshot.enteredOn, plan.content == snapshot.content,
              plan.recommendations == snapshot.recommendations else { throw SyncError.identityMismatch }
    }
}

/// 复用原 phone-mirror-context 文件；旧格式只有 plan/session，新增关联账本可缺省。
/// 当前身份与已消费的中断来源同一次提交，晚到重试不得把镜像退回旧会话。
@MainActor
public final class PhoneSessionAssociation {
    public struct Context: Codable, Equatable, Sendable {
        public let plan: ConfirmedPlan
        public let session: SessionID
        public init(plan: ConfirmedPlan, session: SessionID) { self.plan = plan; self.session = session }
    }
    private struct Document: Codable {
        let plan: ConfirmedPlan
        let session: SessionID
        var continuations: [InterruptedContinuation]?
    }
    private let store: any PersistenceDocumentStore
    private var raw: Data?
    private var document: Document?
    public var current: Context? { document.map { Context(plan: $0.plan, session: $0.session) } }
    public init(store: any PersistenceDocumentStore) throws {
        self.store = store; raw = try store.read()
        document = try raw.map { try JSONDecoder().decode(Document.self, from: $0) }
    }
    public func establish(_ context: Context) throws {
        if current == context { return }
        guard !(document?.continuations ?? []).contains(where: {
            $0.previous.id == context.session || $0.session == context.session
        }) else { throw SyncError.identityMismatch }
        try commit(Document(plan: context.plan, session: context.session, continuations: document?.continuations))
    }
    /// 以已核验的 Watch 开练快照固定建议；手机后来生成或未确认送达的附件不能替代它。
    public func trainingDidStart(_ snapshot: TrainingStartSnapshot, session: SessionID,
                                freeze: (TrainingStartSnapshot) throws -> Void) throws {
        guard let current, current.session == session,
              current.plan.id == snapshot.planID, current.plan.version == snapshot.planVersion,
              current.plan.content == snapshot.content, current.plan.enteredOn == snapshot.enteredOn else {
            throw SyncError.identityMismatch
        }
        try freeze(snapshot)
        let frozen = try ConfirmedPlan(id: snapshot.planID, version: snapshot.planVersion, enteredOn: snapshot.enteredOn,
            content: snapshot.content, watchSync: .acknowledged(version: snapshot.planVersion), recommendations: snapshot.recommendations)
        if frozen != current.plan {
            try commit(Document(plan: frozen, session: session, continuations: document?.continuations))
        }
    }

    /// 在 T06 接收路径内调用。保存旧记录失败或关联落盘失败均不回 applied。
    public func accept(_ notice: InterruptedContinuation,
                       preservePrevious: (TrainingRecord) throws -> Void) throws {
        try notice.validate()
        if let existing = document?.continuations?.first(where: { $0.previous.id == notice.previous.id || $0.session == notice.session }) {
            guard existing == notice else { throw SyncError.identityMismatch }
            return
        }
        guard !(document?.continuations ?? []).contains(where: { $0.previous.id == notice.session }),
              let current, current.session == notice.previous.id,
              current.plan.id == notice.plan.id, current.plan.version == notice.plan.version,
              current.plan.content == notice.plan.content, current.plan.enteredOn == notice.plan.enteredOn,
              current.plan.recommendations == notice.plan.recommendations else { throw SyncError.identityMismatch }
        // 源身份只可消费一次；历史记录不能通过此入口获得新身份。
        try preservePrevious(notice.previous)
        try commit(Document(plan: notice.plan, session: notice.session,
            continuations: (document?.continuations ?? []) + [notice]))
    }
    private func commit(_ next: Document) throws {
        let bytes = try JSONEncoder().encode(next)
        try store.replace(with: bytes, expecting: raw)
        raw = bytes; document = next
    }
}
