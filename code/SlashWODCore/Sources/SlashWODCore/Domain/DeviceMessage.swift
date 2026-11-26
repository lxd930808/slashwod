import Foundation

public enum SessionCommand: Codable, Equatable, Sendable {
    case start(part: TrainingPart)
    case advance(to: TrainingPart)
    case undoLastAdvance
    case countRound(stageStartedAt: Date)
    case undoLastRound(stageStartedAt: Date)
    case finishStage(stageStartedAt: Date)
    case startNextStage(transitionStartedAt: Date)
    case pause
    case resume
    /// 仅在用户于操作设备上确认后发送。
    case confirmEnd
}
public enum CommandReceipt: Codable, Equatable, Sendable {
    case applied
    case rejected(OperationFailure)
}
public enum DevicePayload: Codable, Equatable, Sendable {
    case plan(ConfirmedPlan)
    case command(SessionCommand)
    case receipt(replyTo: MessageID, result: CommandReceipt)
    case record(TrainingRecord)
    case continuation(InterruptedContinuation)
}
public struct DeviceMessage: Codable, Equatable, Sendable {
    public let id: MessageID
    public let sessionID: SessionID
    public let planVersion: PlanVersionID
    public let payload: DevicePayload

    public init(id: MessageID, sessionID: SessionID, planVersion: PlanVersionID, payload: DevicePayload) throws {
        switch payload {
        case .plan(let plan):
            guard plan.version == planVersion else { throw ContractError.invalidValue("plan envelope version mismatch") }
        case .record(let record):
            guard record.id == sessionID, record.startSnapshot.planVersion == planVersion else {
                throw ContractError.invalidValue("record envelope identity mismatch")
            }
        case .continuation(let notice):
            try notice.validate()
            guard notice.session == sessionID, notice.plan.version == planVersion else {
                throw ContractError.invalidValue("continuation envelope identity mismatch")
            }
        case .command, .receipt: break
        }
        self.id = id
        self.sessionID = sessionID
        self.planVersion = planVersion
        self.payload = payload
    }

    private enum CodingKeys: String, CodingKey { case id, sessionID, planVersion, payload }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: c.decode(MessageID.self, forKey: .id),
            sessionID: c.decode(SessionID.self, forKey: .sessionID),
            planVersion: c.decode(PlanVersionID.self, forKey: .planVersion),
            payload: c.decode(DevicePayload.self, forKey: .payload)
        )
    }
    /// 仅判断消息能否接收，不实现会话状态机或投递账本。
    /// T06 须原子保存已接收标识及处理结果，不排队延迟执行离线控制。
    public func disposition(for context: MessageContext) -> MessageDisposition {
        guard sessionID == context.sessionID else { return .wrongSession }
        guard planVersion == context.planVersion else { return .stalePlanVersion }
        guard !context.handledMessageIDs.contains(id) else { return .duplicate }
        return .eligible
    }
}

public struct MessageContext: Codable, Equatable, Sendable {
    public let sessionID: SessionID
    public let planVersion: PlanVersionID
    public let handledMessageIDs: Set<MessageID>

    public init(sessionID: SessionID, planVersion: PlanVersionID, handledMessageIDs: Set<MessageID>) {
        self.sessionID = sessionID
        self.planVersion = planVersion
        self.handledMessageIDs = handledMessageIDs
    }
}

public enum MessageDisposition: String, Codable, Sendable { case eligible, duplicate, wrongSession, stalePlanVersion }
public enum CommandDelivery: Codable, Equatable, Sendable {
    case awaitingAcknowledgement(MessageID)
    case confirmed(replyTo: MessageID, receipt: CommandReceipt)
    case failed(OperationFailure)
}
