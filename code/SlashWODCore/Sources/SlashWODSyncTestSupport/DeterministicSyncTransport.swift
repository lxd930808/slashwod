import SlashWODCore

/// 显式脚本 + 手动推进；没有计时器、随机故障或 reconnect 自动 drain。
@MainActor
public final class DeterministicSyncTransport: DeviceSyncTransport {
    public enum Fault: Equatable {
        case deliver, notDelivered, replyLost, duplicate, hold
    }
    public let channel: SyncChannel
    public private(set) var isReachable = true
    public var faults: [Fault] = []
    public private(set) var submitted: [SyncPacket] = []
    public private(set) var delivered: [SyncPacket] = []
    public private(set) var discardedOnDisconnect = 0
    public var receiver: (@MainActor (SyncPacket) async throws -> SyncPacket?)?
    private struct Attempt {
        let packet: SyncPacket
        let fault: Fault
        let completion: @MainActor @Sendable (SyncTransportResult) -> Void
    }
    private var inFlight: [Attempt] = []
    public var inFlightCount: Int { inFlight.count }
    public var queuedForReconnectCount: Int { 0 }

    public init(channel: SyncChannel) { self.channel = channel }

    public func send(_ packet: SyncPacket,
                     completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        guard packet.channel == channel else { completion(.notSent(.explained("错误通道"))); return }
        guard isReachable else { completion(.notSent(.explained("不可达"))); return }
        submitted.append(packet)
        let fault = faults.isEmpty ? .deliver : faults.removeFirst()
        if fault == .notDelivered { completion(.notSent(.explained("注入：确定未送达"))); return }
        inFlight.append(Attempt(packet: packet, fault: fault, completion: completion))
    }

    /// index 显式控制交付顺序；hold 也只有调用此方法才会交付。
    public func deliver(at index: Int = 0) async throws {
        let attempt = inFlight.remove(at: index)
        guard isReachable else { attempt.completion(.unconfirmed(.unknown)); return }
        guard let receiver else { attempt.completion(.unconfirmed(.unknown)); return }
        do {
            delivered.append(attempt.packet)
            let reply = try await receiver(attempt.packet)
            if attempt.fault == .duplicate {
                delivered.append(attempt.packet)
                let repeated = try await receiver(attempt.packet)
                if let repeated { attempt.completion(.reply(repeated)) }
            }
            if attempt.fault == .replyLost {
                attempt.completion(.unconfirmed(.explained("注入：回执丢失")))
            } else if let reply { attempt.completion(.reply(reply)) }
        } catch {
            attempt.completion(.unconfirmed(.explained("接收或回执处理失败")))
            throw error
        }
    }

    public func disconnect() {
        isReachable = false
        let abandoned = inFlight
        inFlight.removeAll()
        discardedOnDisconnect += abandoned.count
        for attempt in abandoned { attempt.completion(.unconfirmed(.explained("中途断连"))) }
    }

    public func reconnect() { isReachable = true }

    /// 注入晚到/伪造/重复回调；不执行任何远端请求。
    public func injectReply(_ reply: SyncPacket, for index: Int = 0) {
        inFlight[index].completion(.reply(reply))
    }
}
