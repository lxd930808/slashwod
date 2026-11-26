import Foundation
import SlashWODCore

@MainActor
public protocol WorkoutMirrorChannel: AnyObject {
    var isReachable: Bool { get }
    var onData: (@MainActor (Data) -> Void)? { get set }
    var onDisconnect: (@MainActor () -> Void)? { get set }
    func send(_ data: Data, completion: @escaping @MainActor @Sendable (Bool) -> Void)
}

/// 每个 HealthKit 原生实例对应一次协商代次；系统发送成功不等于执行回执。
@MainActor
public final class WorkoutMirrorTransport: DeviceSyncTransport {
    public let channel: SyncChannel
    public var isReachable: Bool { !disconnected && wire.isReachable }
    private let wire: any WorkoutMirrorChannel
    private var disconnected = false
    private var replies: [MessageID: @MainActor @Sendable (SyncTransportResult) -> Void] = [:]
    public init(instance: UUID, wire: any WorkoutMirrorChannel) { channel = .mirror(instance: instance); self.wire = wire }
    public func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        guard isReachable, packet.channel == channel else { completion(.notSent(.explained("请在手表上操作"))); return }
        do {
            let data = try JSONEncoder().encode(WorkoutMirrorFrame.packet(packet))
            replies[packet.message.id] = completion // 只保留回调，不保存可重放的命令内容。
            wire.send(data) { sent in
                if !sent { completion(.unconfirmed(.explained("镜像发送结果未确认"))) }
            }
        } catch { completion(.notSent(.explained("镜像编码失败"))) }
    }
    func receive(_ packet: SyncPacket) {
        guard isReachable, packet.channel == channel, case .receipt(let id, _) = packet.message.payload else { return }
        // T06 接纳前校验身份、版本与序号；保留回调以接收后续有效回执。
        replies[id]?(.reply(packet))
    }
    func disconnect() { disconnected = true; replies.removeAll() }
}

public enum WorkoutMirrorFrame: Codable, Sendable {
    case hello(instance: UUID)
    case snapshot(instance: UUID, revision: UInt64, journal: WorkoutJournal, lastHeartRate: HeartRateSample?, activeEnergy: EstimatedActiveEnergy? = nil)
    case packet(SyncPacket)
}

/// 连接、对齐和断连均直接使用 T06；每个新 HealthKit 实例分配新的手机随机标识。
@MainActor
public final class WorkoutMirrorBinding {
    public var onChange: (@MainActor () -> Void)?
    public private(set) var heartRateChangedInLastSnapshot = false
    public private(set) var latestHeartRate: HeartRateSample?
    public private(set) var latestActiveEnergy: EstimatedActiveEnergy?
    public private(set) var lastIssue: String?
    private let wire: any WorkoutMirrorChannel
    private let coordinator: SyncCoordinator
    private let receiver: SyncReceiver
    private let controller: WorkoutController?
    private var transport: WorkoutMirrorTransport?
    private var instance: UUID?
    private var usedInstances: Set<UUID> = []
    private var revision: UInt64 = 0
    private var receivedRevision: UInt64 = 0
    private var connected = true
    public var isReachable: Bool { connected && wire.isReachable }
    private let clock: @MainActor () -> Date

    public init(wire: any WorkoutMirrorChannel, coordinator: SyncCoordinator, receiver: SyncReceiver,
                watchController: WorkoutController? = nil, clock: @escaping @MainActor () -> Date = Date.init) {
        self.clock = clock
        self.wire = wire; self.coordinator = coordinator; self.receiver = receiver; controller = watchController
        wire.onData = { [weak self] data in self?.receive(data) }
        wire.onDisconnect = { [weak self] in self?.disconnect() }
        watchController?.onFinalSnapshot = { [weak self] in await self?.publishFinalSnapshot() }
    }
    public func beginPhoneHandshake(instance: UUID = UUID()) {
        guard controller == nil, self.instance == nil else { return }
        self.instance = instance
        send(.hello(instance: instance))
    }
    public func retryAlignment() {
        guard connected, controller == nil, let instance else { return }
        send(.hello(instance: instance))
    }
    public func publishWatchSnapshot(checkpointIfNeeded: Bool = true) {
        guard connected, let controller, let instance else { return }
        guard controller.state.phase == .active || controller.state.phase == .finished,
              !controller.requiresRecovery else { return }
        // 通告活跃状态前验证系统连续运行证据，不从心率推断。
        do {
            if checkpointIfNeeded && controller.state.phase == .active { try controller.checkpoint(at: clock()) }
            var stateOnly = controller.journal
            stateOnly.heartRate = []; stateOnly.gaps = []; stateOnly.energy = []
            revision += 1
            send(.snapshot(instance: instance, revision: revision, journal: stateOnly,
                           lastHeartRate: controller.latestHeartRate ?? controller.journal.heartRate.last,
                           activeEnergy: try controller.recordedActiveEnergy()))
        } catch { lastIssue = "训练状态尚未核实，未发送对齐。" }
    }
    private func attach(_ instance: UUID, state: TrainingSessionState) throws {
        try coordinator.validateRemoteState(state)
        guard !usedInstances.contains(instance) else { throw SyncError.reusedMirrorInstance }
        if let old = self.transport { old.disconnect() }
        let next = WorkoutMirrorTransport(instance: instance, wire: wire)
        try coordinator.attachMirror(next)
        if receiver.channel != .mirror(instance: instance) { try receiver.replaceMirror(instance: instance) }
        guard let id = state.id, let version = state.snapshot?.planVersion else { throw SyncError.identityMismatch }
        try receiver.alignMirror(instance: instance, sessionID: id, planVersion: version)
        usedInstances.insert(instance); transport = next; self.instance = instance
        // 先完成实例接线；生命周期落盘失败后，同实例的新快照仍可重试核对。
        try coordinator.alignMirror(instance: instance, state: state)
    }
    private func receive(_ data: Data) {
        guard connected else { return }
        defer { onChange?() }
        do {
            switch try JSONDecoder().decode(WorkoutMirrorFrame.self, from: data) {
            case .hello(let nonce):
                guard let controller, !controller.requiresRecovery else { return }
                if controller.state.phase == .active { try controller.checkpoint(at: clock()) }
                guard controller.state.phase == .active || controller.state.phase == .finished else { return }
                if instance != nonce || transport == nil { try attach(nonce, state: controller.state) }
                publishWatchSnapshot(checkpointIfNeeded: false)
            case .snapshot(let nonce, let revision, let journal, let heartRate, let energy):
                guard controller == nil, nonce == instance, journal.pending == nil, revision > receivedRevision else { return }
                let state = try journal.replay()
                if transport == nil { try attach(nonce, state: state) }
                else { try coordinator.alignMirror(instance: nonce, state: state) }
                receivedRevision = revision
                // 历史读数携带原时间；对齐成功不能证明读数为最新。
                let previousHeartRate = latestHeartRate
                if let heartRate, let start = state.startedAt, let cutoff = state.reliableThrough,
                   heartRate.timestamp >= start, heartRate.timestamp <= cutoff { latestHeartRate = heartRate }
                else { latestHeartRate = nil }
                heartRateChangedInLastSnapshot = latestHeartRate != nil && latestHeartRate != previousHeartRate
                latestActiveEnergy = energy
            case .packet(let packet):
                guard packet.channel == transport?.channel else { return }
                if case .receipt = packet.message.payload { transport?.receive(packet); return }
                guard let controller else { return }
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        if let response = try await self.receiver.receive(packet, apply: { await controller.applyRemote($0) }) {
                            guard self.connected, self.transport?.channel == packet.channel else {
                                await controller.completeEnd(); return
                            }
                            await self.submitBeforeClose(.packet(response))
                            if controller.state.phase == .active { self.publishWatchSnapshot(checkpointIfNeeded: false) }
                        }
                    } catch { self.lastIssue = "镜像指令未确认：\(error)" }
                    await controller.completeEnd()
                }
            }
        } catch { lastIssue = "镜像状态未通过校验：\(error)" }
    }
    private func publishFinalSnapshot() async {
        guard connected, wire.isReachable, let controller, let instance, controller.state.phase == .finished else { return }
        var stateOnly = controller.journal
        stateOnly.heartRate = []; stateOnly.gaps = []; stateOnly.energy = []
        revision += 1
        let energy = try? controller.recordedActiveEnergy()
        await submitBeforeClose(.snapshot(instance: instance, revision: revision, journal: stateOnly,
            lastHeartRate: controller.latestHeartRate ?? controller.journal.heartRate.last, activeEnergy: energy))
    }
    private func submitBeforeClose(_ frame: WorkoutMirrorFrame) async {
        guard connected, wire.isReachable, let data = try? JSONEncoder().encode(frame) else { return }
        // 等待传输完成仅保证顺序，不证明远端已接收。
        await withCheckedContinuation { continuation in
            wire.send(data) { _ in continuation.resume() }
        }
    }
    public func markDataNotUpdated() {
        if let instance { coordinator.markMirrorDataNotUpdated(instance: instance) }
        onChange?()
    }
    public func disconnect() {
        connected = false
        transport?.disconnect()
        if let instance { coordinator.disconnectMirror(instance: instance); receiver.disconnectMirror(instance: instance) }
        onChange?()
    }
    private func send(_ frame: WorkoutMirrorFrame) {
        do { wire.send(try JSONEncoder().encode(frame)) { _ in } }
        catch { lastIssue = "镜像数据编码失败" }
    }
}
