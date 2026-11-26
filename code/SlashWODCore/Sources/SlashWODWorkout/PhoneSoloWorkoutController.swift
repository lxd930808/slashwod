import Combine
import Foundation
import SlashWODCore

/// Optional system session. The journal and monotonic timestamps remain the source of training data.
@MainActor
public protocol PhoneWorkoutSystemSession: AnyObject {
    func requestAuthorization() async -> Bool
    var onEnergyTotal: (@MainActor (Decimal) -> Void)? { get set }
    func start(at date: Date, paused: Bool)
    func setPaused(_ paused: Bool)
    func stop()
}

public extension PhoneWorkoutSystemSession {
    func requestAuthorization() async -> Bool { false }
}

@MainActor
private final class PhoneTimerDevice: WorkoutSessionDevice {
    var eventHandler: (@MainActor (WorkoutDeviceEvent) -> Void)?
    private var identity: WorkoutIdentity?
    private var timing = SessionTiming.running

    func authorization() -> WorkoutAuthorization { .available }
    func requestAuthorization() async throws -> WorkoutAuthorization { .available }
    func perform(_ effect: WorkoutEffect, at date: Date) async throws -> Date {
        switch effect {
        case .begin(let identity, _): self.identity = identity; timing = .running
        case .pause: timing = .paused
        case .resume: timing = .running
        case .end, .advance, .undo: break
        }
        return date
    }
    func evidence(for state: TrainingSessionState, at date: Date) -> WorkoutEvidence? {
        identity.map { WorkoutEvidence(identity: $0, timing: timing, through: date) }
    }
    func recover(matching state: TrainingSessionState, at date: Date) async throws -> WorkoutEvidence? { nil }
    func startMirroring() async throws {}
    func endConfirmedSession() { abandon() }
    func abandon() { identity = nil }
}

@MainActor
public final class PhoneSoloWorkoutController: ObservableObject {
    public let strap: any BLEHeartRateManaging
    @Published public private(set) var state: TrainingSessionState?
    @Published public private(set) var ble: BLEHeartRateState
    @Published public private(set) var notice: String?
    @Published public private(set) var busy = false
    @Published public private(set) var lastCompleted: TrainingRecord?
    public var onStarted: (@MainActor (TrainingStartSnapshot) throws -> Void)?
    public var onActivityChange: (@MainActor (PhoneWorkoutActivitySnapshot?) -> Void)?
    public var onMinuteCue: (@MainActor () -> Void)?
    public var cuesEnabled = false

    private let repository: any TrainingRepository
    private let store: WorkoutJournalStore
    private let system: (any PhoneWorkoutSystemSession)?
    private let clock: @MainActor () -> Date
    private var engine: WorkoutController?
    private var hasMonitoredHeartRate = false
    private var monitoringAnchor: Date?
    private var lastSample: HeartRateSample?
    private var gapStart: Date?
    private var energyBaseline: (total: Decimal, date: Date)?
    private var loop: Task<Void, Never>?
    private var lastCueSecond: Int?
    private var lastSystemTiming: SessionTiming?

    public init(repository: any TrainingRepository, store: WorkoutJournalStore, strap: any BLEHeartRateManaging,
                system: (any PhoneWorkoutSystemSession)? = nil, clock: (@MainActor () -> Date)? = nil) {
        self.repository = repository; self.store = store; self.strap = strap; self.system = system
        if let clock { self.clock = clock }
        else {
            let monotonic = ContinuousClock()
            let instant = monotonic.now
            let epoch = Date()
            self.clock = {
                let elapsed = instant.duration(to: monotonic.now).components
                return epoch.addingTimeInterval(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
            }
        }
        ble = strap.state
        strap.onChange = { [weak self] in self?.refreshBLE() }
        strap.onMeasurement = { [weak self] in self?.record($0) }
        system?.onEnergyTotal = { [weak self] in self?.recordEnergyTotal($0) }
        restore()
    }

    public var isActive: Bool { state?.phase == .active }
    public var heartRate: HeartRateSample? {
        guard isActive, let lastSample, ble.connected != nil, !ble.poorContact,
              state?.timing == .running, clock().timeIntervalSince(lastSample.timestamp) <= 5 else { return nil }
        return lastSample
    }

    public var activeEnergy: EstimatedActiveEnergy? {
        guard isActive, ble.connected != nil else { return nil }
        return try? engine?.recordedActiveEnergy()
    }

    public func start(plan: ConfirmedPlan, stageID: String? = nil) async {
        guard !isActive, !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        do {
            if engine == nil, try store.load() != nil {
                restore()
                guard engine != nil else { throw WorkoutDeviceError.invalidJournal }
            }
            if let engine {
                if engine.requiresRecovery { try engine.finishUnrecoverableLaunch(at: recoveryDate) }
                try engine.preserveCompletion()
            }
            try store.save(WorkoutJournal(plan: plan, phoneSolo: true))
            hasMonitoredHeartRate = ble.connected != nil
            lastCompleted = nil; lastSample = nil; monitoringAnchor = nil; gapStart = nil; lastCueSecond = nil; energyBaseline = nil
            let controller = try makeEngine(for: plan)
            if let selected = stageID ?? controller.state.availableStages.first?.id, !plan.isFreeWorkout {
                try await controller.selectStartStage(selected, at: clock())
            }
            try await controller.start(id: SessionID(UUID()), at: clock())
            if let started = state?.startedAt {
                system?.start(at: started, paused: false)
                if hasMonitoredHeartRate {
                    monitoringAnchor = started
                    if ble.poorContact { gapStart = started }
                }
            }
            lastSystemTiming = state?.timing
            if let snapshot = state?.snapshot { try onStarted?(snapshot) }
        } catch {
            notice = isActive ? "已开始训练，今日待练状态稍后重新核对。" : "未能开练，请重试。"
        }
        if isActive { startCheckpoints() }
    }

    public enum Control: Sendable { case pause, resume, countRound, undoLastRound, finishStage, startNextStage, end }

    public func perform(_ control: Control) async {
        guard !busy, let engine, isActive else { return }
        busy = true
        defer { busy = false }
        notice = nil
        let now = clock()
        do {
            switch control {
            case .pause:
                closeGap(at: now)
                try await engine.pause(at: now)
                lastSample = nil
                monitoringAnchor = nil
            case .resume:
                if !hasMonitoredHeartRate && ble.connected != nil {
                    activateHeartRateMonitoring(at: now)
                }
                try await engine.resume(at: now)
                if hasMonitoredHeartRate {
                    monitoringAnchor = now
                    if ble.connected == nil || ble.poorContact { gapStart = now }
                }
            case .countRound: try await engine.countRound(at: now)
            case .undoLastRound: try await engine.undoLastRound(at: now)
            case .finishStage:
                flushOpenGap(at: now)
                try await engine.finishCurrentStageAndEnterTransition(at: now)
            case .startNextStage: try await engine.startNextActiveSegment(at: now)
            case .end:
                closeGap(at: now)
                if !engine.state.endConfirmationPending { try await engine.requestEnd(at: now) }
                try await engine.confirmEnd(at: clock())
            }
        } catch {
            notice = (error as? SessionRejection) == .zeroLengthStage ? "训练开始后再锁表。" : "操作未完成，请核对训练状态。"
            refresh()
        }
        if !isActive {
            loop?.cancel()
            system?.stop()
            lastSystemTiming = nil
            strap.useTimerOnly()
            settleCompletion()
        }
    }

    public func sceneDidChange(active: Bool) {
        checkpoint()
        if active {
            publishActivity()
        } else {
            do { try engine?.flushPendingJournal() }
            catch { notice = "训练检查点尚未保存，请核对本机记录。" }
        }
    }

    public func retrySave() {
        if engine == nil {
            restore()
            return
        }
        if let engine, engine.requiresRecovery {
            do {
                try engine.finishUnrecoverableLaunch(at: recoveryDate)
            } catch {
                notice = "手机训练检查点尚未恢复，请重试保存。"
                return
            }
        }
        settleCompletion()
    }

    public func requestSystemAuthorization() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        if await system?.requestAuthorization() == true { notice = "Apple 健康已授权。" }
        else { notice = "Apple 健康当前不可用，仍可使用手机计时和蓝牙心率带。" }
    }

    private var recoveryDate: Date { max(clock(), engine?.journal.entries.last?.date ?? .distantPast) }

    private func restore() {
        do {
            guard let journal = try store.load() else { return }
            let controller = try WorkoutController(plan: journal.plan, device: PhoneTimerDevice(), store: store,
                repository: repository, routinePersistInterval: 2, phoneSolo: true, clock: clock)
            if controller.requiresRecovery {
                let cutoff = max(clock(), controller.journal.entries.last?.date ?? .distantPast)
                try controller.finishUnrecoverableLaunch(at: cutoff)
            }
            engine = controller
            controller.onChange = { [weak self] in self?.refresh() }
            refresh()
            if controller.state.phase == .finished { settleCompletion() }
        } catch {
            engine = nil
            state = nil
            notice = "手机训练检查点尚未恢复，请重试保存。"
        }
    }

    private func makeEngine(for plan: ConfirmedPlan) throws -> WorkoutController {
        let controller = try WorkoutController(plan: plan, device: PhoneTimerDevice(), store: store,
            repository: repository, routinePersistInterval: 2, phoneSolo: true, clock: clock)
        engine = controller
        controller.onChange = { [weak self] in self?.refresh() }
        refresh()
        return controller
    }

    private func refresh() {
        state = engine?.state
        if isActive, let timing = state?.timing, let lastSystemTiming, timing != lastSystemTiming {
            energyBaseline = nil
            system?.setPaused(timing == .paused)
            self.lastSystemTiming = timing
        }
        publishActivity()
    }

    private func startCheckpoints() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, self.isActive else { return }
                let now = self.clock()
                if now.timeIntervalSince(self.state?.reliableThrough ?? .distantPast) >= 1 { self.checkpoint() }
                self.playMinuteCue()
            }
        }
    }

    private func checkpoint() {
        guard isActive, !busy, let engine else { return }
        let now = clock()
        flushOpenGap(at: now)
        do {
            try engine.checkpoint(at: now)
            if !isActive {
                gapStart = nil
                loop?.cancel()
                system?.stop()
                lastSystemTiming = nil
                strap.useTimerOnly()
                settleCompletion()
            }
        } catch {
            notice = "训练检查点保存失败，请核对本机记录。"
            if !isActive {
                gapStart = nil
                loop?.cancel()
                system?.stop()
                lastSystemTiming = nil
                strap.useTimerOnly()
                settleCompletion()
            }
        }
    }

    private func settleCompletion() {
        do {
            guard let engine, engine.state.phase == .finished else { return }
            try engine.preserveCompletion()
            lastCompleted = try engine.completedRecord()
            notice = nil
        } catch { notice = "训练已结束，记录待保存。请重试保存。" }
    }

    private func activateHeartRateMonitoring(at now: Date) {
        guard !hasMonitoredHeartRate else { return }
        hasMonitoredHeartRate = true
        let initialGapEnd = state?.timing == .paused ? (state?.pauseStartedAt ?? now) : now
        if let started = state?.startedAt, initialGapEnd > started {
            engine?.recordPhoneHeartRateGap(from: started, to: initialGapEnd)
        }
        if state?.timing == .running {
            monitoringAnchor = now
            if ble.connected == nil || ble.poorContact { gapStart = now }
        }
    }

    private func refreshBLE() {
        let previous = ble
        ble = strap.state
        if isActive, ble.connected != nil, !hasMonitoredHeartRate {
            activateHeartRateMonitoring(at: clock())
        }
        if ble.connected?.id != previous.connected?.id || ble.poorContact
            || (ble.latestBPM == nil && previous.latestBPM != nil) {
            if isActive, state?.timing == .running, hasMonitoredHeartRate, gapStart == nil {
                gapStart = lastSample.map { after($0.timestamp) } ?? monitoringAnchor ?? clock()
            }
            lastSample = nil
            energyBaseline = nil
            publishActivity()
        }
    }

    private func record(_ measurement: BLEHeartRatePacketParser.Measurement) {
        guard isActive, state?.timing == .running, let device = ble.connected,
              measurement.contact != .poor, measurement.beatsPerMinute > 0 else { return }
        let now = clock()
        guard let sample = try? HeartRateSample(timestamp: now, beatsPerMinute: Double(measurement.beatsPerMinute)) else { return }
        if !hasMonitoredHeartRate {
            activateHeartRateMonitoring(at: now)
        }
        let reference = lastSample?.timestamp ?? monitoringAnchor
        if gapStart == nil, let reference, now.timeIntervalSince(reference) > 5 {
            gapStart = lastSample != nil ? after(reference) : reference
            energyBaseline = nil
        }
        closeGap(at: now)
        lastSample = sample
        monitoringAnchor = now
        engine?.recordPhoneHeartRate(sample, source: .bleStrap(name: device.name, batteryPercent: ble.batteryPercent))
    }

    private func recordEnergyTotal(_ total: Decimal) {
        guard heartRate != nil, !total.isNaN, total >= 0 else {
            energyBaseline = nil
            return
        }
        let now = clock()
        let previous = energyBaseline
        energyBaseline = (total, now)
        guard let previous, total > previous.total,
              let interval = try? RecordedInterval(start: previous.date, end: now),
              let sample = try? WorkoutEnergySample(id: UUID(), interval: interval, kilocalories: total - previous.total) else { return }
        engine?.recordPhoneEnergy(sample)
    }

    private func after(_ date: Date) -> Date {
        // Gaps are half-open. Keep the final measured point adjacent to the gap.
        Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.nextUp)
    }

    private func flushOpenGap(at now: Date) {
        guard state?.timing == .running, hasMonitoredHeartRate else { return }
        let reference = lastSample?.timestamp ?? monitoringAnchor
        if gapStart == nil, let reference, now.timeIntervalSince(reference) > 5 {
            gapStart = lastSample != nil ? after(reference) : reference
            energyBaseline = nil
            publishActivity()
        }
        if let activeGap = gapStart, now > activeGap {
            engine?.recordPhoneHeartRateGap(from: activeGap, to: now)
            gapStart = now
        }
    }

    private func closeGap(at now: Date) {
        if hasMonitoredHeartRate, gapStart == nil, let reference = lastSample?.timestamp ?? monitoringAnchor,
           now.timeIntervalSince(reference) > 5 {
            gapStart = lastSample != nil ? after(reference) : reference
        }
        if let gapStart { engine?.recordPhoneHeartRateGap(from: gapStart, to: now) }
        gapStart = nil
    }

    private func publishActivity() {
        guard let state, isActive else { onActivityChange?(nil); return }
        onActivityChange?(PhoneWorkoutActivitySnapshot(state: state, bpm: heartRate?.beatsPerMinute))
    }

    private func playMinuteCue() {
        guard cuesEnabled, state?.timing == .running, let state,
              let duration = try? state.recordedDuration(),
              let second = Int(exactly: duration.rounded(.down)), second != lastCueSecond else { return }
        lastCueSecond = second
        if second % 60 >= 57 { onMinuteCue?() }
    }
}
