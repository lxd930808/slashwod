import Foundation
import Combine
import SlashWODCore

/// 手机只投影 Watch 已核实的状态；菜单类型刻意不包含阶段切换。
@MainActor public final class PhoneLiveWorkout: ObservableObject {
    public enum Control: String, CaseIterable { case pause, resume, requestEnd }
    @Published public private(set) var state: TrainingSessionState?
    @Published public private(set) var connection = MirrorDataStatus.disconnected
    @Published public private(set) var heartRate: HeartRateSample?
    @Published public private(set) var heartRateChanged = false
    @Published public private(set) var energy: EstimatedActiveEnergy?
    @Published public private(set) var endConfirmation = false
    @Published public private(set) var notice: String?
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
        if self.coordinator?.sessionID != coordinator.sessionID { state = nil; endConfirmation = false }
        self.binding = binding; self.coordinator = coordinator
        binding.onChange = { [weak self] in self?.refresh() }
        coordinator.onDeliveryChange = { [weak self] _, delivery in self?.show(delivery); self?.refresh() }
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
    public func cancelEnd() { endConfirmation = false }
    public func confirmEnd() {
        guard endConfirmation else { return }
        endConfirmation = false
        send(.confirmEnd)
    }
    public func retryAlignment() { binding?.retryAlignment() }
    private func send(_ command: SessionCommand) {
        guard let coordinator else { return }
        do { show(try coordinator.sendCommand(command, id: MessageID(UUID()))) }
        catch { notice = "训练状态尚未核实，请在手表上操作。" }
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
