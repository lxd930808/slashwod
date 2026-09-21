import Foundation

/// 发送方的确认账本。pending 只保留关联元数据，没有可供重放的 command/payload。
/// 所有成功都来自匹配的领域回执，transport 可达或系统发送完成均不是成功。
@MainActor
public final class SyncCoordinator {
    public var onDeliveryChange: (@MainActor (MessageID, CommandDelivery) -> Void)?
    public private(set) var plan: ConfirmedPlan
    public let sessionID: SessionID
    public private(set) var deliveries: [MessageID: CommandDelivery] = [:]
    public private(set) var retiredDeliveries: [MessageID: CommandDelivery] = [:]
    public private(set) var mirrorDataStatus: MirrorDataStatus = .disconnected
    public private(set) var remoteState: TrainingSessionState?
    public private(set) var lastTransportIssue: OperationFailure?

    private let preparation: any DeviceSyncTransport
    private var mirror: (any DeviceSyncTransport)?
    private var mirrorInstances: Set<UUID> = []
    private var usedIDs: Set<MessageID> = []
    private var generation: UInt64 = 0
    private var sequence: UInt64 = 0
    private struct Pending {
        let channel: SyncChannel
        let sequence: UInt64
        let version: PlanVersionID
        let generation: UInt64
        let isPlan: Bool
        let watchInstruction: String?
    }
    private var pending: [MessageID: Pending] = [:]

    public init(plan: ConfirmedPlan, sessionID: SessionID, preparation: any DeviceSyncTransport) throws {
        guard preparation.channel == .preparation else { throw SyncError.wrongChannel }
        // 不将备份或传入值上的历史 acknowledged 当成本次同步证据。
        self.plan = try plan.withSyncStatus(.notRequested)
        self.sessionID = sessionID
        self.preparation = preparation
    }

    public func replacePlan(_ plan: ConfirmedPlan) throws {
        guard mirror == nil else { throw SyncError.wrongChannel }
        self.plan = try plan.withSyncStatus(.notRequested)
    }

    public func attachMirror(_ transport: any DeviceSyncTransport) throws {
        guard case .mirror(let instance) = transport.channel else { throw SyncError.wrongChannel }
        guard mirrorInstances.insert(instance).inserted else { throw SyncError.reusedMirrorInstance }
        retireMirrorOperations()
        generation += 1
        mirror = transport
        remoteState = nil
        mirrorDataStatus = .awaitingAlignment
    }

    /// T07 在新实例上核实 Watch 的同一会话/版本及实际状态后调用。
    /// 对齐当前状态不等于证明旧指令执行成功，旧 delivery 不会转为 confirmed。
    public func alignMirror(instance: UUID, state: TrainingSessionState) throws {
        guard mirror?.channel == .mirror(instance: instance), mirror?.isReachable == true else {
            throw SyncError.alignmentRequired
        }
        guard state.id == sessionID, state.snapshot?.planVersion == plan.version,
              state.phase == .active || state.phase == .finished else { throw SyncError.identityMismatch }
        remoteState = state
        mirrorDataStatus = .aligned
    }

    public func disconnectMirror(instance: UUID) {
        guard mirror?.channel == .mirror(instance: instance) else { return }
        retireMirrorOperations()
        generation += 1
        mirror = nil
        remoteState = nil
        mirrorDataStatus = .disconnected
    }

    /// 只接收上层明确的“未更新”事实；本层没有超时阈值。
    public func markMirrorDataNotUpdated(instance: UUID) {
        guard mirror?.channel == .mirror(instance: instance) else { return }
        mirrorDataStatus = .notUpdated
    }

    @discardableResult
    public func sendPlan(id: MessageID) throws -> CommandDelivery {
        guard mirror == nil else { throw SyncError.wrongChannel }
        return try submit(.plan(plan), id: id, using: preparation, isPlan: true)
    }

    /// 完整记录仍走 T06 回执关联；结束后无需保留 HK 镜像会话。
    @discardableResult
    public func sendRecord(_ record: TrainingRecord, id: MessageID) throws -> CommandDelivery {
        guard record.id == sessionID, record.startSnapshot.planVersion == plan.version,
              record.localSave == .saved else { throw SyncError.identityMismatch }
        return try submit(.record(record), id: id, using: preparation, isPlan: false,
                          watchInstruction: "手机暂不可达，记录已保留，请稍后重试")
    }

    /// 只传关联数据，不包含开始／暂停／结束指令。仍由 T06 校验完整回执。
    @discardableResult
    public func sendContinuation(_ notice: InterruptedContinuation, id: MessageID) throws -> CommandDelivery {
        try notice.validate()
        guard notice.session == sessionID, notice.plan.version == plan.version else { throw SyncError.identityMismatch }
        return try submit(.continuation(notice), id: id, using: preparation, isPlan: false,
                          watchInstruction: "续练身份尚未同步到手机，请连接后重试")
    }

    @discardableResult
    public func sendCommand(_ command: SessionCommand, id: MessageID) throws -> CommandDelivery {
        guard let mirror, mirror.isReachable else {
            // 没有建立 pending，也没有调用 transport；ID 只记为已消费，防止迟到回执碰撞。
            try consume(id)
            let result = CommandDelivery.failed(.explained(Self.watchInstruction(command)))
            deliveries[id] = result
            return result
        }
        guard remoteState != nil, mirrorDataStatus != .awaitingAlignment else { throw SyncError.alignmentRequired }
        return try submit(.command(command), id: id, using: mirror, isPlan: false,
                          watchInstruction: Self.watchInstruction(command))
    }

    private static func watchInstruction(_ command: SessionCommand) -> String {
        command == .confirmEnd ? "请在手表上结束训练" : "请在手表上操作"
    }

    private func consume(_ id: MessageID) throws {
        guard usedIDs.insert(id).inserted else { throw SyncError.reusedMessageID }
    }

    private func submit(_ payload: DevicePayload, id: MessageID, using transport: any DeviceSyncTransport,
                        isPlan: Bool, watchInstruction: String? = nil) throws -> CommandDelivery {
        try consume(id)
        guard transport.isReachable else {
            let failure = OperationFailure.explained(watchInstruction ?? "请在手表上操作")
            deliveries[id] = .failed(failure)
            if isPlan { plan = try plan.withSyncStatus(.failed(failure)) }
            return deliveries[id]!
        }
        guard sequence < UInt64.max else { throw SyncError.invalidSequence }
        sequence += 1
        let message = try DeviceMessage(id: id, sessionID: sessionID, planVersion: plan.version, payload: payload)
        let packet = SyncPacket(channel: transport.channel, sequence: sequence, message: message)
        pending[id] = Pending(channel: packet.channel, sequence: sequence, version: plan.version,
                              generation: generation, isPlan: isPlan, watchInstruction: watchInstruction)
        deliveries[id] = .awaitingAcknowledgement(id)
        if isPlan { plan = try plan.withSyncStatus(.awaitingAcknowledgement(id)) }
        let sentGeneration = generation
        transport.send(packet) { [weak self] result in
            self?.receive(result, for: id, generation: sentGeneration)
        }
        return deliveries[id]!
    }

    private func receive(_ result: SyncTransportResult, for id: MessageID, generation: UInt64) {
        guard let request = pending[id], request.generation == generation else { return }
        if case .mirror = request.channel {
            guard self.generation == generation, mirror?.channel == request.channel else { return }
        }
        defer { if let delivery = deliveries[id] { onDeliveryChange?(id, delivery) } }
        switch result {
        case .unconfirmed(let issue):
            lastTransportIssue = issue // 保持 awaiting；连错误也不能证明请求未执行。
        case .notSent(let failure):
            let reported: OperationFailure = request.watchInstruction.map(OperationFailure.explained) ?? failure
            deliveries[id] = .failed(reported)
            updatePlanStatus(.failed(reported), request: request, id: id)
            pending[id] = nil
        case .reply(let packet):
            guard packet.channel == request.channel, packet.sequence == request.sequence,
                  packet.message.sessionID == sessionID, packet.message.planVersion == request.version,
                  case .receipt(let replyTo, let receipt) = packet.message.payload, replyTo == id else { return }
            deliveries[id] = .confirmed(replyTo: id, receipt: receipt)
            switch receipt {
            case .applied: updatePlanStatus(.acknowledged(version: request.version), request: request, id: id)
            case .rejected(let failure): updatePlanStatus(.failed(failure), request: request, id: id)
            }
            pending[id] = nil
        }
    }

    private func updatePlanStatus(_ status: PlanSyncStatus, request: Pending, id: MessageID) {
        guard request.isPlan, plan.version == request.version,
              plan.watchSync == .awaitingAcknowledgement(id) else { return }
        // 仍走 T02 的版本校验；这里的版本已由关联检查证明相等。
        do { plan = try plan.withSyncStatus(status) }
        catch { lastTransportIssue = .explained("课表回执版本校验失败") }
    }

    private func retireMirrorOperations() {
        for (id, item) in pending where item.channel != .preparation {
            retiredDeliveries[id] = deliveries.removeValue(forKey: id)
            pending[id] = nil
        }
    }
}
