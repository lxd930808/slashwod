#if os(iOS) || os(watchOS)
import Foundation
@preconcurrency import WatchConnectivity
import SlashWODCore

/// 仅课表。没有 transferUserInfo / updateApplicationContext / 文件队列，也没有训练控制后备路径。
/// App 启动时保留一个实例，设置 receivePlan 后显式 activate；T11/T07 负责业务接线。
@MainActor
public final class WatchConnectivityPlanTransport: NSObject, DeviceSyncTransport, WCSessionDelegate {
    public let channel = SyncChannel.preparation
    public var receivePlan: (@MainActor (SyncPacket) async throws -> SyncPacket?)?
    public var reportIssue: (@MainActor (OperationFailure) -> Void)?
    private let session: WCSession

    public init(session: WCSession = .default) {
        self.session = session
        super.init()
    }

    public var isReachable: Bool {
        WCSession.isSupported() && session.activationState == .activated && session.isReachable
    }

    public func activate() {
        guard WCSession.isSupported() else { return }
        session.delegate = self
        session.activate()
    }

    public func send(_ packet: SyncPacket,
                     completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        guard packet.channel == .preparation, case .plan = packet.message.payload else {
            completion(.notSent(.explained("WatchConnectivity 只传输训练前课表")))
            return
        }
        guard isReachable else {
            completion(.notSent(.explained("请在手表上操作")))
            return
        }
        let data: Data
        do { data = try JSONEncoder().encode(packet) }
        catch { completion(.notSent(.explained("课表编码失败"))); return }
        session.sendMessageData(data, replyHandler: { @Sendable data in
            let result: SyncTransportResult
            do { result = .reply(try JSONDecoder().decode(SyncPacket.self, from: data)) }
            catch { result = .unconfirmed(.explained("无法验证课表回执")) }
            Task { @MainActor in completion(result) }
        }, errorHandler: { @Sendable _ in
            // Apple 的 errorHandler 同时覆盖发送失败与回执失败，不能据此确认“未送达”。
            Task { @MainActor in completion(.unconfirmed(.explained("课表尚未确认送达"))) }
        })
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                                    replyHandler: @escaping (Data) -> Void) {
        let reply = ReplyHandler(replyHandler)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let packet = try JSONDecoder().decode(SyncPacket.self, from: messageData)
                guard packet.channel == .preparation, case .plan = packet.message.payload,
                      let receivePlan else {
                    reportIssue?(.explained("收到不支持的课表消息"))
                    return
                }
                if let receipt = try await receivePlan(packet) {
                    reply.call(try JSONEncoder().encode(receipt))
                }
            } catch { reportIssue?(.explained("课表接收或持久化失败，未确认同步")) }
        }
    }

    nonisolated public func session(_ session: WCSession,
                                    activationDidCompleteWith activationState: WCSessionActivationState,
                                    error: (any Error)?) {
        guard error != nil else { return }
        Task { @MainActor [weak self] in self?.reportIssue?(.explained("WatchConnectivity 激活失败")) }
    }

    #if os(iOS)
    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.activate() } // 只注册新配对会话，不发送历史请求
    }
    #endif
}

/// ObjC delegate 的 reply block 无 Sendable 注解；不可变封装只跨到 MainActor 调用一次。
private final class ReplyHandler: @unchecked Sendable {
    private let body: (Data) -> Void
    init(_ body: @escaping (Data) -> Void) { self.body = body }
    func call(_ data: Data) { body(data) }
}
#endif
