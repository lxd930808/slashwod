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
    public var onReachabilityChange: (@MainActor () -> Void)?
    public var onReachable: (@MainActor () -> Void)?
    public var receiveHealthDeletion: (@MainActor (SessionID, HealthWorkoutID?) async throws -> HealthDeletionStatus)?
    public var receiveContinuation: (@MainActor (SyncPacket) throws -> SyncPacket?)?
    public var receiveRecord: (@MainActor (SyncPacket) throws -> SyncPacket?)?
    public var receiveFreeWorkoutStart: (@MainActor (SessionID, ConfirmedPlan) async -> Bool)?
    public var receiveWorkoutStart: (@MainActor (SessionID, PlanID, PlanVersionID) async -> Bool)?
    public var receivePlan: (@MainActor (ConfirmedPlanTransfer) async throws -> SyncPacket?)?
    public var preparePlanTransfer: (@MainActor (SyncPacket) throws -> ConfirmedPlanTransfer)?
    public var reportIssue: (@MainActor (OperationFailure) -> Void)?
    public var receivePlanReceipt: (@MainActor (SyncPacket) -> Void)?
    public var canReceivePlan: @MainActor () -> Bool = { true }
    public var supportsBackgroundPlans: Bool { true }
    private lazy var backgroundPlans: BackgroundPlanChannel = {
        let value = BackgroundPlanChannel(session: WCPlanSession(session))
        value.receivePlan = { [weak self] transfer in try await self?.receivePlan?(transfer) }
        value.canReceivePlan = { [weak self] in self?.canReceivePlan() == true }
        value.reportIssue = { [weak self] issue in self?.reportIssue?(issue) }
        return value
    }()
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
        if case .plan = packet.message.payload {
            guard WCSession.isSupported() else { completion(.notSent(.explained("此设备不支持 WatchConnectivity"))); return }
            do {
                guard let preparePlanTransfer else { throw SyncError.identityMismatch }
                backgroundPlans.send(try preparePlanTransfer(packet), completion: completion)
            } catch { completion(.notSent(.explained("课表发送准备或持久化失败"))) }
            return
        }
        guard isReachable else {
            completion(.notSent(.explained("请在手表上操作")))
            return
        }
        let data: Data
        do {
            data = try JSONEncoder().encode(packet)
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

    private struct WorkoutStartRequest: Codable, Equatable, Sendable {
        let kind: String
        let nonce: UUID
        let sentAt: Date
        let session: SessionID
        let plan: PlanID
        let version: PlanVersionID
    }

    /// Immediate request only. If delivery is uncertain the caller waits for the verified mirror.
    public func startWorkoutOnWatch(session id: SessionID, plan: ConfirmedPlan) async -> Bool {
        guard isReachable, plan.watchSync == .acknowledged(version: plan.version) else { return false }
        let request = WorkoutStartRequest(kind: "workout-start-v1", nonce: UUID(), sentAt: .now,
            session: id, plan: plan.id, version: plan.version)
        guard let data = try? JSONEncoder().encode(request) else { return false }
        return await withCheckedContinuation { continuation in
            session.sendMessageData(data, replyHandler: { @Sendable data in
                continuation.resume(returning: (try? JSONDecoder().decode(WorkoutStartRequest.self, from: data)) == request)
            }, errorHandler: { @Sendable _ in continuation.resume(returning: false) })
        }
    }

    private struct FreeWorkoutStartRequest: Codable, Equatable, Sendable {
        let kind: String
        let session: SessionID
        let sentAt: Date
        let day: CalendarDay
        let planID: PlanID
        let version: PlanVersionID
    }

    public func startFreeWorkoutOnWatch(session id: SessionID, plan: ConfirmedPlan) async -> Bool {
        guard isReachable, plan.isFreeWorkout else { return false }
        let request = FreeWorkoutStartRequest(kind: "free-workout-start-v1", session: id, sentAt: .now,
            day: plan.enteredOn, planID: plan.id, version: plan.version)
        guard let data = try? JSONEncoder().encode(request) else { return false }
        return await withCheckedContinuation { continuation in
            session.sendMessageData(data, replyHandler: { @Sendable data in
                continuation.resume(returning: (try? JSONDecoder().decode(FreeWorkoutStartRequest.self, from: data)) == request)
            }, errorHandler: { @Sendable _ in continuation.resume(returning: false) })
        }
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
            guard let self else { return }
            self.onReachabilityChange?()
            guard self.isReachable else { return }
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
                if let request = try? JSONDecoder().decode(FreeWorkoutStartRequest.self, from: messageData),
                   request.kind == "free-workout-start-v1" {
                    let isFresh = abs(request.sentAt.timeIntervalSinceNow) < 15
                    guard isFresh,
                          let plan = try? ConfirmedPlan.freeWorkout(on: request.day, id: request.planID, version: request.version, mirrored: true),
                          await receiveFreeWorkoutStart?(request.session, plan) == true else { reply.call(Data()); return }
                    reply.call(messageData)
                    return
                }
                if let start = try? JSONDecoder().decode(WorkoutStartRequest.self, from: messageData),
                   start.kind == "workout-start-v1" {
                    let isFresh = abs(start.sentAt.timeIntervalSinceNow) < 15
                    if isFresh, await receiveWorkoutStart?(start.session, start.plan, start.version) == true {
                        reply.call(messageData)
                    } else { reply.call(Data()) }
                    return
                }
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
                if case .receipt = packet.message.payload {
                    receivePlanReceipt?(packet)
                    reply.call(messageData)
                    return
                }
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
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.backgroundPlans.activationCompleted()
                self.onReachabilityChange?()
                if self.isReachable { self.onReachable?() }
            }
            return
        }
        Task { @MainActor [weak self] in self?.backgroundPlans.activationFailed(); self?.reportIssue?(.explained("WatchConnectivity 激活失败")) }
    }

    public func retryReceivedPlanContext() async { await backgroundPlans.retryReceivedContext() }

    nonisolated public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext["slashwod.plan.v1"] as? Data else { return }
        Task { @MainActor [weak self] in await self?.backgroundPlans.receiveContext(data) }
    }
    nonisolated public func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let data = userInfo["slashwod.plan-receipt.v1"] as? Data else { return }
        Task { @MainActor [weak self] in
            guard let packet = try? JSONDecoder().decode(SyncPacket.self, from: data),
                  packet.channel == .preparation, case .receipt = packet.message.payload else { return }
            self?.receivePlanReceipt?(packet)
        }
    }

    #if os(iOS)
    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.activate() } // 只注册新配对会话，不发送历史请求
    }
    #endif
}

/// 单独持有 WCSession，避免 transport → channel → transport 的引用环。
@MainActor private final class WCPlanSession: PlanConnectivitySession {
    private let session: WCSession
    private static let planKey = "slashwod.plan.v1"
    private static let receiptKey = "slashwod.plan-receipt.v1"
    init(_ session: WCSession) { self.session = session }
    var isReachable: Bool { isActivated && session.isReachable }
    var isActivated: Bool { WCSession.isSupported() && session.activationState == .activated }
    var planAvailabilityIssue: String? {
        #if os(iOS)
        if !session.isPaired { return "尚未配对 Apple Watch" }
        if !session.isWatchAppInstalled { return "请先在 Apple Watch 安装 SlashWOD" }
        #endif
        return nil
    }
    var receivedPlanContext: Data? { session.receivedApplicationContext[Self.planKey] as? Data }
    func updatePlanContext(_ data: Data) throws {
        var context = session.applicationContext
        context[Self.planKey] = data
        try session.updateApplicationContext(context)
    }
    func sendPlanData(_ data: Data, completion: @escaping @MainActor @Sendable (Result<Data, Error>) -> Void) {
        session.sendMessageData(data, replyHandler: { @Sendable data in
            Task { @MainActor in completion(.success(data)) }
        }, errorHandler: { @Sendable error in
            Task { @MainActor in completion(.failure(error)) }
        })
    }
    func enqueuePlanReceipt(_ data: Data) {
        guard isActivated else { return }
        // 重复启动／重复上下文不无限重复入队；队列成功也不替代手机领域核对。
        let receipt = try? JSONDecoder().decode(SyncPacket.self, from: data)
        guard !session.outstandingUserInfoTransfers.contains(where: {
            guard let bytes = $0.userInfo[Self.receiptKey] as? Data else { return false }
            return (try? JSONDecoder().decode(SyncPacket.self, from: bytes)) == receipt
        }) else { return }
        session.transferUserInfo([Self.receiptKey: data])
    }
}

/// ObjC delegate 的 reply block 无 Sendable 注解；不可变封装只跨到 MainActor 调用一次。
private final class ReplyHandler: @unchecked Sendable {
    private let body: (Data) -> Void
    init(_ body: @escaping (Data) -> Void) { self.body = body }
    func call(_ data: Data) { body(data) }
}
#endif
