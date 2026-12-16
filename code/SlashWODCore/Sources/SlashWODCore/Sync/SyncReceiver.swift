import Foundation

/// 独立的同步账本格式，不改 T02 PersistenceDocument。应使用专属 document store。
private struct SyncInboxDocument: Codable {
    var version = 1
    var entries: [Entry] = []
    var acceptedPlan: ConfirmedPlan?
    var acceptedSession: SessionID?

    struct Entry: Codable {
        let packet: SyncPacket
        /// nil 是已预留但结果不明，重启/重复投递不得再次执行。
        var receipt: CommandReceipt?
    }
}

/// 接收处理与持久化去重。仅 command 交给 T07 执行器；本层不调用设备 API。
/// 先持久预留 ID，再执行一次；结果与 ID 原子落盘后才发回执。
/// 两次写之间崩溃/写失败保留未决，绝不通过重放副作用来猜测结果。
@MainActor
public final class SyncReceiver {
    public private(set) var channel: SyncChannel
    public private(set) var context: MessageContext
    public private(set) var isAligned: Bool
    private let store: any PersistenceDocumentStore
    private var raw: Data?
    private var inbox: SyncInboxDocument
    private var instances: Set<UUID> = []
    private var disconnected = false
    private var applying = false

    public init(channel: SyncChannel, sessionID: SessionID, planVersion: PlanVersionID,
                store: any PersistenceDocumentStore) throws {
        self.channel = channel
        self.context = MessageContext(sessionID: sessionID, planVersion: planVersion, handledMessageIDs: [])
        self.isAligned = channel == .preparation
        self.store = store
        raw = try store.read()
        if let raw {
            let header = try JSONDecoder().decode(InboxHeader.self, from: raw)
            guard header.version == 1 else { throw SyncError.unsupportedInboxVersion(header.version) }
            inbox = try JSONDecoder().decode(SyncInboxDocument.self, from: raw)
            guard Set(inbox.entries.map { $0.packet.message.id }).count == inbox.entries.count else {
                throw SyncError.invalidInbox
            }
        } else { inbox = SyncInboxDocument() }
        if case .mirror(let instance) = channel { instances.insert(instance) }
    }

    private struct InboxHeader: Decodable { let version: Int }

    /// 仅返回当前预期会话/版本已持久接收的课表，不用旧槽伪装新版就绪。
    public var acceptedPlan: ConfirmedPlan? {
        guard inbox.acceptedSession == context.sessionID,
              inbox.acceptedPlan?.version == context.planVersion else { return nil }
        return inbox.acceptedPlan
    }

    /// T11/T07 在准备阶段确认当前拟用会话与版本；不得从任意晚到包反推当前版本。
    public func expectPreparation(sessionID: SessionID, planVersion: PlanVersionID) throws {
        guard channel == .preparation else { throw SyncError.wrongChannel }
        context = MessageContext(sessionID: sessionID, planVersion: planVersion, handledMessageIDs: [])
    }

    public func replaceMirror(instance: UUID) throws {
        guard case .mirror = channel else { throw SyncError.wrongChannel }
        guard instances.insert(instance).inserted else { throw SyncError.reusedMirrorInstance }
        channel = .mirror(instance: instance)
        isAligned = false
        disconnected = false
    }

    public func alignMirror(instance: UUID, sessionID: SessionID, planVersion: PlanVersionID) throws {
        guard !disconnected, channel == .mirror(instance: instance), sessionID == context.sessionID,
              planVersion == context.planVersion else { throw SyncError.identityMismatch }
        isAligned = true
    }

    public func disconnectMirror(instance: UUID) {
        guard channel == .mirror(instance: instance) else { return }
        isAligned = false
        disconnected = true
    }

    /// nil 表示结果不明或连接已失效，不生成虚假 rejected/applied。
    public func receive(_ packet: SyncPacket,
                        apply: @MainActor (SessionCommand) async -> CommandReceipt?) async throws -> SyncPacket? {
        guard packet.channel == channel, isAligned else { return nil }
        let message = packet.message
        let current = MessageContext(sessionID: context.sessionID, planVersion: context.planVersion,
                                     handledMessageIDs: Set(inbox.entries.map { $0.packet.message.id }))
        switch message.disposition(for: current) {
        case .wrongSession: return try reply(packet, .rejected(.explained("会话不匹配")))
        case .stalePlanVersion: return try reply(packet, .rejected(.explained("课表版本已过期")))
        case .duplicate:
            let entry = inbox.entries.first { $0.packet.message.id == message.id }!
            guard entry.packet == packet else { return try reply(packet, .rejected(.explained("消息身份冲突"))) }
            return try entry.receipt.map { try reply(packet, $0) }
        case .eligible: break
        }
        guard packet.sequence > 0 else { throw SyncError.invalidSequence }
        if case .mirror = channel {
            let last = inbox.entries.filter { $0.packet.channel == channel }
                .map { $0.packet.sequence }.max() ?? 0
            if packet.sequence <= last {
                return try commitRejection(packet, .explained("消息乱序，未执行"))
            }
        }
        switch (channel, message.payload) {
        case (.preparation, .plan(let plan)):
            // 同一课表的建议附件也按 T06 序号递增，不能用旧包覆盖新建议。
            let last = inbox.entries.filter { entry in
                guard case .plan = entry.packet.message.payload else { return false }
                return entry.packet.message.sessionID == message.sessionID && entry.packet.message.planVersion == message.planVersion
            }.map { $0.packet.sequence }.max() ?? 0
            guard packet.sequence > last else { return try commitRejection(packet, .explained("建议更新已过期")) }
            if let acceptedPlan {
                guard acceptedPlan.id == plan.id, acceptedPlan.content == plan.content,
                      acceptedPlan.enteredOn == plan.enteredOn else { throw SyncError.identityMismatch }
            }
            // acceptedPlan 与 applied 回执同一原子提交。收到就绪标记也不直接信任。
            var next = inbox
            next.acceptedPlan = try plan.withSyncStatus(.acknowledged(version: plan.version))
            next.acceptedSession = message.sessionID
            next.entries.append(.init(packet: packet, receipt: .applied))
            try commit(next)
            return try reply(packet, .applied)
        case (.mirror, .command(let command)):
            // await 允许 actor 重入。并发的新指令明确拒绝，不放入等待前一条完成的队列。
            guard !applying else {
                return try commitRejection(packet, .explained("前一操作尚未完成，请核对手表状态"))
            }
            var reserved = inbox
            reserved.entries.append(.init(packet: packet, receipt: nil))
            try commit(reserved) // 未能预留时绝不执行
            applying = true
            defer { applying = false }
            let result = await apply(command)
            // 处理器返回 nil 表示副作用未确认；留预留记录，禁止重复执行。
            guard let result else { return nil }
            var completed = inbox
            let index = completed.entries.firstIndex { $0.packet.message.id == message.id }!
            completed.entries[index].receipt = result
            try commit(completed)
            // await 期间可能换过实例。可以保存旧结果，但不投递到新实例。
            guard channel == packet.channel, isAligned else { return nil }
            return try reply(packet, result)
        default:
            return try commitRejection(packet, .explained("消息不属于此传输通道"))
        }
    }

    /// 历史记录接收使用独立的 session/version 接收器，不改变当前训练的控制关联。
    /// 记录是幂等数据写入，不沿用不可重放的设备命令预留执行规则。
    public func receiveRecord(_ packet: SyncPacket, repository: any TrainingRepository) throws -> SyncPacket? {
        guard channel == .preparation, packet.channel == channel,
              case .record(let record) = packet.message.payload else { throw SyncError.wrongChannel }
        guard record.id == context.sessionID, record.startSnapshot.planVersion == context.planVersion,
              packet.message.sessionID == record.id, packet.message.planVersion == record.startSnapshot.planVersion,
              record.localSave == .saved else { throw SyncError.identityMismatch }
        guard packet.sequence > 0 else { throw SyncError.invalidSequence }
        if let entry = inbox.entries.first(where: { $0.packet.message.id == packet.message.id }) {
            guard entry.packet == packet else { return try reply(packet, .rejected(.explained("消息身份冲突"))) }
            if let receipt = entry.receipt { return try reply(packet, receipt) }
        }
        // 新消息 ID 的主动重试也必须匹配第一次交付的完整快照。
        if let original = inbox.entries.first(where: { if case .record = $0.packet.message.payload { true } else { false } }) {
            guard original.packet.message.payload == packet.message.payload else {
                return try reply(packet, .rejected(.explained("训练记录身份冲突")))
            }
            if original.receipt == .applied {
                return try reply(packet, .applied) // 不覆盖手机之后的补记，也不复活已删除的记录。
            }
        } else {
            var reserved = inbox
            reserved.entries.append(.init(packet: packet, receipt: nil))
            try commit(reserved)
        }
        let staged = try record.deliveryCopy(localSave: .notSaved, phoneSync: .acknowledged)
        // 若训练库先于回执账本提交，核对实测内容后补发回执，保留手机上的复盘与补绑。
        if let durable = try repository.durableRecord(id: record.id), durable.localSave == .saved,
           try matchesDeliveredRecord(staged, durable: durable) {
            // 已持久化，可直接补写回执。
        } else {
            _ = try repository.stage(staged)
            _ = try repository.retry(id: record.id)
        }
        guard try repository.durableRecord(id: record.id)?.localSave == .saved else {
            throw PersistenceError.storageUnavailable
        }
        var completed = inbox
        let index = completed.entries.firstIndex { if case .record = $0.packet.message.payload { true } else { false } }!
        completed.entries[index].receipt = .applied
        try commit(completed)
        return try reply(packet, .applied)
    }

    private func matchesDeliveredRecord(_ staged: TrainingRecord, durable: TrainingRecord) throws -> Bool {
        guard durable.conclusion.isInterrupted == staged.conclusion.isInterrupted,
              durable.recordedThrough == staged.recordedThrough else { return false }
        // 只有手机补冻的自评允许缺席。来包已有自评时仍须匹配。
        if let value = staged.startSnapshot.preWorkoutCheckIn, value != durable.startSnapshot.preWorkoutCheckIn { return false }
        let comparable = try durable.deliveryCopy(localSave: .notSaved, phoneSync: .acknowledged,
            heartRateLoad: .some(staged.heartRateLoad), conclusion: staged.conclusion, review: CompletionReview(record: staged),
            snapshot: durable.startSnapshot.withCheckIn(staged.startSnapshot.preWorkoutCheckIn))
        if comparable == staged { return true }
        guard staged.isFreeWorkout, !durable.isFreeWorkout else { return false }
        return [false, true].contains { swapped in
            (try? FreeWorkoutBinder.alignSegments(record: staged, snapshot: comparable.startSnapshot, swapped: swapped)) == comparable
        }
    }

    /// 关联通知也是幂等数据写入。身份校验由持久的当前关联负责，不能信任裸入站快照。
    public func receiveContinuation(_ packet: SyncPacket, association: PhoneSessionAssociation,
                                    preservePrevious: (TrainingRecord) throws -> Void,
                                    configure: (PhoneSessionAssociation.Context) throws -> Void) throws -> SyncPacket {
        guard channel == .preparation, packet.channel == channel,
              case .continuation(let notice) = packet.message.payload,
              packet.message.sessionID == context.sessionID, notice.session == context.sessionID,
              packet.message.planVersion == context.planVersion, notice.plan.version == context.planVersion,
              packet.sequence > 0 else { throw SyncError.identityMismatch }
        if let entry = inbox.entries.first(where: { $0.packet.message.id == packet.message.id }), entry.packet != packet {
            throw SyncError.identityMismatch
        }
        try association.accept(notice, preservePrevious: preservePrevious)
        // 即便上次在落盘后、configure 前退出，本次仍完成绑定；旧通知只回执，不回退身份。
        if let current = association.current, current.session == notice.session { try configure(current) }
        if !inbox.entries.contains(where: { $0.packet.message.id == packet.message.id }) {
            var next = inbox
            next.entries.append(.init(packet: packet, receipt: .applied))
            try commit(next)
        }
        return try reply(packet, .applied)
    }

    private func commitRejection(_ packet: SyncPacket, _ failure: OperationFailure) throws -> SyncPacket {
        let result = CommandReceipt.rejected(failure)
        var next = inbox
        next.entries.append(.init(packet: packet, receipt: result))
        try commit(next)
        return try reply(packet, result)
    }

    private func commit(_ next: SyncInboxDocument) throws {
        let data = try JSONEncoder().encode(next)
        try store.replace(with: data, expecting: raw)
        raw = data
        inbox = next
    }

    private func reply(_ packet: SyncPacket, _ result: CommandReceipt) throws -> SyncPacket {
        // 回执 ID 复用请求 ID；收/发流分离，回执只由 sender 关联，不入 inbox。
        SyncPacket(channel: packet.channel, sequence: packet.sequence,
                   message: try DeviceMessage(id: packet.message.id, sessionID: packet.message.sessionID,
                       planVersion: packet.message.planVersion,
                       payload: .receipt(replyTo: packet.message.id, result: result)))
    }
}
