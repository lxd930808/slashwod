import Foundation

/// D-03：准备阶段只走 WC；训练控制只走本次镜像实例。
/// instance 是双方握手确认的连接代次，不能用训练 sessionID 代替。
public enum SyncChannel: Codable, Equatable, Sendable {
    case preparation
    case mirror(instance: UUID)
}

/// 在 DeviceMessage 外增加传输元数据；AC-12 仅新增 continuation payload，旧消息编码不变。
/// sequence 由发送方提供，单个连接/发送方向内严格递增；不用于猜测课表版本大小。
public struct SyncPacket: Codable, Equatable, Sendable {
    public let channel: SyncChannel
    public let sequence: UInt64
    public let message: DeviceMessage

    public init(channel: SyncChannel, sequence: UInt64, message: DeviceMessage) {
        self.channel = channel
        self.sequence = sequence
        self.message = message
    }
}

public enum SyncTransportResult: Sendable {
    case reply(SyncPacket)
    /// 已交给系统的最新上下文，尚无领域回执。
    case backgroundQueued
    /// 仅当确定尚未提交传输、不会到达时使用。
    case notSent(OperationFailure)
    /// 已提交后的错误可能只是回执丢失，绝不能降格成失败。
    case unconfirmed(OperationFailure)
}

@MainActor
public protocol DeviceSyncTransport: AnyObject {
    var channel: SyncChannel { get }
    var isReachable: Bool { get }
    var supportsBackgroundPlans: Bool { get }
    /// 控制指令只发送本次请求；课表可使用独立的最新上下文后备通道。
    /// 回调可晚到或重复；调用方必须按实例、身份及版本过滤。
    func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void)
}

public enum SyncError: Error, Equatable {
    case wrongChannel, reusedMessageID, invalidSequence, identityMismatch
    case alignmentRequired, reusedMirrorInstance, invalidInbox, unsupportedInboxVersion(Int)
}

public enum MirrorDataStatus: Equatable, Sendable {
    /// aligned 仅证明会话状态已对齐，不证明心率读数的新鲜度。
    case disconnected, awaitingAlignment, aligned, notUpdated
}

extension ConfirmedPlan {
    func withSyncStatus(_ status: PlanSyncStatus) throws -> ConfirmedPlan {
        try ConfirmedPlan(id: id, version: version, enteredOn: enteredOn, content: content,
                          watchSync: status, recommendations: recommendations, subjects: subjects)
    }
}

public extension DeviceSyncTransport {
    var supportsBackgroundPlans: Bool { false }
}
