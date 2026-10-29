import Foundation
import SlashWODCore

/// WCSession 的最小可注入边界；只封装课表上下文与课表回执。
@MainActor public protocol PlanConnectivitySession: AnyObject {
    var isActivated: Bool { get }
    var isReachable: Bool { get }
    var planAvailabilityIssue: String? { get }
    var receivedPlanContext: Data? { get }
    func updatePlanContext(_ data: Data) throws
    func sendPlanData(_ data: Data, completion: @escaping @MainActor @Sendable (Result<Data, Error>) -> Void)
    func enqueuePlanReceipt(_ data: Data)
}

@MainActor public final class BackgroundPlanChannel {
    public var receivePlan: ((ConfirmedPlanTransfer) async throws -> SyncPacket?)?
    public var canReceivePlan: () -> Bool = { true }
    public var reportIssue: ((OperationFailure) -> Void)?
    private let session: any PlanConnectivitySession
    private var waitingForActivation: (Data, @MainActor @Sendable (SyncTransportResult) -> Void)?
    private var processing = false
    private var latest: Data?

    public init(session: any PlanConnectivitySession) { self.session = session }

    public func send(_ transfer: ConfirmedPlanTransfer,
                     completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        do {
            let data = try JSONEncoder().encode(transfer)
            guard session.isActivated else {
                // 激活前只保留最新数据；手机出站账本已落盘。尚未提交系统不能显示“已发出”。
                waitingForActivation = (data, completion)
                return
            }
            sendEncoded(data, completion: completion)
        } catch { completion(.notSent(.explained("课表编码失败"))) }
    }
    public func activationCompleted() async {
        guard session.isActivated else { return }
        if let (data, completion) = waitingForActivation {
            waitingForActivation = nil
            sendEncoded(data, completion: completion)
        }
        await retryReceivedContext()
    }
    public func activationFailed() {
        waitingForActivation?.1(.notSent(.explained("WatchConnectivity 激活失败，请重试同步")))
        waitingForActivation = nil
    }
    private func sendEncoded(_ data: Data, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        if let issue = session.planAvailabilityIssue { completion(.notSent(.explained(issue))); return }
        do {
            // 实时发送也更新系统最新快照，避免先前的后台旧课表之后复活。
            try session.updatePlanContext(data)
        } catch {
            completion(.notSent(.explained("课表后台投递失败（可能超出大小限制），请重试：\(error.localizedDescription)")))
            return
        }
        guard session.isReachable else { completion(.backgroundQueued); return }
        session.sendPlanData(data) { result in
            switch result {
            case .success(let bytes):
                if let receipt = try? JSONDecoder().decode(SyncPacket.self, from: bytes) { completion(.reply(receipt)) }
                else { completion(.unconfirmed(.explained("无法验证同步回执"))) }
            case .failure:
                // 上下文已提交，即使实时链路随后断开，仍待后台领域回执。
                completion(.backgroundQueued)
            }
        }
    }
    public func retryReceivedContext() async {
        guard session.isActivated else { return }
        if let data = session.receivedPlanContext { await receiveContext(data) }
    }
    public func receiveContext(_ data: Data) async {
        latest = data
        guard !processing else { return }
        processing = true
        defer { processing = false }
        while let data = latest, canReceivePlan() {
            do {
                let transfer = try JSONDecoder().decode(ConfirmedPlanTransfer.self, from: data)
                guard let receivePlan else { return }
                if let receipt = try await receivePlan(transfer) { try sendReceipt(receipt) }
            } catch {
                reportIssue?(.explained("后台课表尚未确认，保留上下文以便稍后重试"))
                return
            }
            if latest == data { latest = nil }
        }
    }
    private func sendReceipt(_ receipt: SyncPacket) throws {
        let data = try JSONEncoder().encode(receipt)
        guard session.isActivated else { return } // receivedApplicationContext 可在下次激活重新核验并生成回执。
        if session.isReachable {
            session.sendPlanData(data) { [weak self] result in
                // 手机回显表示核对入口已处理；回显丢失可安全补发同一回执。
                if case .success(let echoed) = result,
                   (try? JSONDecoder().decode(SyncPacket.self, from: echoed)) == receipt { return }
                self?.session.enqueuePlanReceipt(data)
            }
        } else { session.enqueuePlanReceipt(data) }
    }
}
