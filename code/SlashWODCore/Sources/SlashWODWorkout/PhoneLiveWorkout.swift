import Foundation
import Combine
import SlashWODCore

/// Watch 为镜像训练的权威来源。手机操作在确认后由快照投影。
@MainActor public final class PhoneLiveWorkout: ObservableObject {
    public enum Control: String, CaseIterable { case pause, resume, requestEnd }
    @Published public private(set) var state: TrainingSessionState?
    @Published public private(set) var connection = MirrorDataStatus.disconnected
    @Published public private(set) var heartRate: HeartRateSample?
    @Published public private(set) var heartRateChanged = false
    @Published public private(set) var energy: EstimatedActiveEnergy?
    @Published public private(set) var endConfirmation = false
    @Published public private(set) var notice: String?
    @Published public private(set) var roundOperationPending = false
    public var onActivityChange: (@MainActor (PhoneWorkoutActivitySnapshot?) -> Void)?
    private var kioskCommand: MessageID?
    private var heartbeat: Task<Void, Never>?
    private var lastAlignedCutoff: Date?
    private var coordinator: SyncCoordinator?
    private var binding: WorkoutMirrorBinding?

    public init() {}
    public var isActive: Bool { state?.phase == .active }
    public var controls: [Control] {
        guard isActive else { return [] }
        return [state?.timing == .paused ? .resume : .pause, .requestEnd]
    }
    public var disconnected: Bool { connection == .disconnected || connection == .awaitingAlignment }
    /// 不定义未经确认的“实时有效秒数”；所有数值标采样时间，旧值从不标实时。
    public var heartRateNotice: String {
        if disconnected { return "连接已断开，心率未更新" }
        if connection == .notUpdated || (heartRate != nil && !heartRateChanged) { return "心率未更新" }
        return heartRate == nil ? "心率暂无数据" : "最近读数，非持续实时值；未更新时请查看手表"
    }
    public func attach(_ binding: WorkoutMirrorBinding, coordinator: SyncCoordinator) {
        self.binding?.onChange = nil
        heartbeat?.cancel()
        kioskCommand = nil
        roundOperationPending = false
        lastAlignedCutoff = nil
        if self.coordinator?.sessionID != coordinator.sessionID { state = nil; endConfirmation = false }
        self.binding = binding; self.coordinator = coordinator
        binding.onChange = { [weak self] in self?.refresh() }
        coordinator.onDeliveryChange = { [weak self] id, delivery in
            self?.finishKioskCommand(id: id, delivery: delivery)
            self?.show(delivery)
            self?.refresh()
        }
        refresh()
    }
    private func refresh() {
        guard let coordinator else { return }
        connection = coordinator.mirrorDataStatus
        // 断连时保留最后已核实的阶段与计时，明确标为未更新，不能伪造继续计时。
        if let remote = coordinator.remoteState { state = remote }
        heartRate = binding?.latestHeartRate; energy = binding?.latestActiveEnergy
        heartRateChanged = binding?.heartRateChangedInLastSnapshot == true
        if disconnected { endConfirmation = false }
        if !isActive { endConfirmation = false }
        if disconnected { kioskCommand = nil; roundOperationPending = false }
        if !isActive || connection != .aligned {
            heartbeat?.cancel()
            heartbeat = nil
            lastAlignedCutoff = nil
        } else if lastAlignedCutoff != state?.reliableThrough || heartbeat == nil {
            lastAlignedCutoff = state?.reliableThrough
            heartbeat?.cancel()
            heartbeat = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.binding?.markDataNotUpdated()
            }
        }
        publishActivity()
    }
    public func perform(_ control: Control) {
        guard isActive else { return }
        if disconnected { notice = "手机暂时联系不上 Watch，请在手表上操作；恢复连接不会自动执行。"; return }
        switch control {
        case .pause: send(.pause)
        case .resume: send(.resume)
        case .requestEnd: endConfirmation = true
        }
    }
    public var kioskControlsAvailable: Bool { isActive && connection == .aligned && !roundOperationPending }
    public func recentHeartRate(at date: Date = .now) -> HeartRateSample? {
        guard connection == .aligned, state?.timing == .running, let heartRate,
              abs(date.timeIntervalSince(heartRate.timestamp)) <= 5 else { return nil }
        return heartRate
    }
    public func publishActivity() {
        onActivityChange?(state.flatMap {
            PhoneWorkoutActivitySnapshot(state: $0, bpm: recentHeartRate()?.beatsPerMinute, synchronized: connection == .aligned)
        })
    }
    public enum KioskControl { case countRound, undoLastRound, finishStage, startNextStage }

    public func performKiosk(_ control: KioskControl) {
        guard kioskControlsAvailable, let open = state?.openSegment else { return }
        switch control {
        case .countRound: send(.countRound(stageStartedAt: open.startedAt), kiosk: true)
        case .undoLastRound: send(.undoLastRound(stageStartedAt: open.startedAt), kiosk: true)
        case .finishStage: send(.finishStage(stageStartedAt: open.startedAt), kiosk: true)
        case .startNextStage: send(.startNextStage(transitionStartedAt: open.startedAt), kiosk: true)
        }
    }
    public func cancelEnd() { endConfirmation = false }
    public func confirmEnd() {
        guard endConfirmation else { return }
        endConfirmation = false
        send(.confirmEnd)
    }
    public func retryAlignment() { binding?.retryAlignment() }
    private func send(_ command: SessionCommand, kiosk: Bool = false) {
        guard let coordinator else { return }
        let id = MessageID(UUID())
        if kiosk { kioskCommand = id; roundOperationPending = true }
        do {
            let delivery = try coordinator.sendCommand(command, id: id)
            finishKioskCommand(id: id, delivery: delivery)
            show(delivery)
            if kiosk, case .awaitingAcknowledgement = delivery {
                Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    guard let self, self.kioskCommand == id else { return }
                    self.kioskCommand = nil
                    self.roundOperationPending = false
                    self.notice = "操作结果未确认，请先核对轮数或手表状态。"
                }
            }
        } catch {
            if kiosk { kioskCommand = nil; roundOperationPending = false }
            notice = "训练状态尚未核实，请在手表上操作。"
        }
    }
    private func finishKioskCommand(id: MessageID, delivery: CommandDelivery) {
        guard kioskCommand == id else { return }
        if case .awaitingAcknowledgement = delivery { return }
        kioskCommand = nil
        roundOperationPending = false
    }
    private func show(_ delivery: CommandDelivery) {
        switch delivery {
        case .awaitingAcknowledgement: notice = "操作结果待确认，请核对手表；不会自动重试。"
        case .failed: notice = "手机操作未成功，请在手表上操作；恢复连接不会自动执行。"
        case .confirmed(_, .rejected): notice = "手表未接受此操作，请在手表上核对。"
        case .confirmed(_, .applied): notice = "手表已确认操作，页面以同步回来的状态为准。"
        }
    }
}
