#if os(iOS) || os(watchOS)
import Foundation
@preconcurrency import WatchConnectivity
import SlashWODCore

/// 课表与独立的健康删除核对；没有离线训练控制队列。健康删除不属于训练遥控指令。
/// App 启动时保留一个实例，设置 receivePlan 后显式 activate；T11/T07 负责业务接线。
@MainActor
public final class WatchConnectivityPlanTransport: NSObject, DeviceSyncTransport, HealthDeletionTransport, HealthStatusTransport, WCSessionDelegate {
    public let channel = SyncChannel.preparation
    public var receiveHealthUpdate: (@MainActor (ConfirmedHealthUpdate) throws -> Bool)?
    public var onReachable: (@MainActor () -> Void)?
    public var receiveHealthDeletion: (@MainActor (SessionID, HealthWorkoutID?) async throws -> HealthDeletionStatus)?
    public var receiveContinuation: (@MainActor (SyncPacket) throws -> SyncPacket?)?
    public var receiveRecord: (@MainActor (SyncPacket) throws -> SyncPacket?)?
    public var receivePlan: (@MainActor (ConfirmedPlanTransfer) async throws -> SyncPacket?)?
    public var preparePlanTransfer: (@MainActor (SyncPacket) throws -> ConfirmedPlanTransfer)?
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
        guard packet.channel == .preparation, Self.supports(packet.message.payload) else {
            completion(.notSent(.explained("WatchConnectivity 只传输课表、续练身份和完成记录")))
            return
        }
        guard isReachable else {
            completion(.notSent(.explained("请在手表上操作")))
            return
        }
        let data: Data
        do {
            if case .plan = packet.message.payload {
                guard let preparePlanTransfer else { throw SyncError.identityMismatch }
                data = try JSONEncoder().encode(preparePlanTransfer(packet))
            } else { data = try JSONEncoder().encode(packet) }
        }
        catch { completion(.notSent(.explained("同步消息编码失败"))); return }
        session.sendMessageData(data, replyHandler: { @Sendable data in
            let result: SyncTransportResult
            do { result = .reply(try JSONDecoder().decode(SyncPacket.self, from: data)) }
            catch { result = .unconfirmed(.explained("无法验证同步回执")) }
            Task { @MainActor in completion(result) }
        }, errorHandler: { @Sendable _ in
            // Apple 的 errorHandler 同时覆盖发送失败与回执失败，不能据此确认“未送达”。
            Task { @MainActor in completion(.unconfirmed(.explained("同步消息尚未确认送达"))) }
        })
    }

    private static func supports(_ payload: DevicePayload) -> Bool {
        switch payload { case .plan, .record, .continuation: true; case .command, .receipt: false }
    }

    public func sendHealthUpdate(_ update: ConfirmedHealthUpdate) async -> Bool {
        guard isReachable, let bytes = try? JSONEncoder().encode(update) else { return false }
        return await withCheckedContinuation { continuation in
            session.sendMessageData(bytes, replyHandler: { @Sendable data in
                // 回执必须回显完整身份及 workout，不能把别条记录的确认当成本条成功。
                continuation.resume(returning: (try? JSONDecoder().decode(ConfirmedHealthUpdate.self, from: data)) == update)
            }, errorHandler: { @Sendable _ in continuation.resume(returning: false) })
        }
    }
    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            guard let self, self.isReachable else { return }
            self.onReachable?() // 用于记录／关联／健康状态数据回传，不重放训练控制。
        }
    }

    private struct DeletionRequest: Codable {
        let kind: String
        let session: SessionID
        let expected: HealthWorkoutID?
    }
    public func deleteOnOwner(session id: SessionID, expected: HealthWorkoutID?) async -> HealthDeletionStatus {
        guard isReachable else {
            return .retryPending(workout: expected, failure: .explained("健康尚未删除，请连接原记录手表后手动重试"))
        }
        guard let data = try? JSONEncoder().encode(DeletionRequest(kind: "health-deletion-v1", session: id, expected: expected)) else {
            return .awaitingConfirmation(workout: expected)
        }
        return await withCheckedContinuation { continuation in
            session.sendMessageData(data, replyHandler: { @Sendable data in
                let status = (try? JSONDecoder().decode(HealthDeletionStatus.self, from: data)) ?? .awaitingConfirmation(workout: expected)
                continuation.resume(returning: status)
            }, errorHandler: { @Sendable _ in continuation.resume(returning: .awaitingConfirmation(workout: expected)) })
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                                    replyHandler: @escaping (Data) -> Void) {
        let reply = ReplyHandler(replyHandler)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if let update = try? JSONDecoder().decode(ConfirmedHealthUpdate.self, from: messageData), update.kind == "confirmed-health-v1" {
                    if try receiveHealthUpdate?(update) == true { reply.call(try JSONEncoder().encode(update)) }
                    else { reply.call(Data()) } // 记录未到或落盘未确认，保留出站箱。
                    return
                }
                if let deletion = try? JSONDecoder().decode(DeletionRequest.self, from: messageData), deletion.kind == "health-deletion-v1" {
                    let status: HealthDeletionStatus
                    if let receiveHealthDeletion { status = try await receiveHealthDeletion(deletion.session, deletion.expected) }
                    else { status = .awaitingConfirmation(workout: deletion.expected) }
                    reply.call(try JSONEncoder().encode(status))
                    return
                }
                if let transfer = try? JSONDecoder().decode(ConfirmedPlanTransfer.self, from: messageData) {
                    guard let receivePlan else { throw SyncError.wrongChannel }
                    if let receipt = try await receivePlan(transfer) {
                        reply.call(try JSONEncoder().encode(receipt))
                    }
                    return
                }
                let packet = try JSONDecoder().decode(SyncPacket.self, from: messageData)
                guard packet.channel == .preparation else { throw SyncError.wrongChannel }
                if case .continuation = packet.message.payload {
                    if let receipt = try receiveContinuation?(packet) { reply.call(try JSONEncoder().encode(receipt)) }
                    return
                }
                if case .record = packet.message.payload {
                    if let receipt = try receiveRecord?(packet) { reply.call(try JSONEncoder().encode(receipt)) }
                    return
                }
                // 无持久确认顺序的旧版裸课表不建立当前身份。
                throw SyncError.identityMismatch
            } catch { reportIssue?(.explained("消息接收或持久化失败，未确认同步")) }
        }
    }

    nonisolated public func session(_ session: WCSession,
                                    activationDidCompleteWith activationState: WCSessionActivationState,
                                    error: (any Error)?) {
        if error == nil {
            Task { @MainActor [weak self] in if self?.isReachable == true { self?.onReachable?() } }
            return
        }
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
