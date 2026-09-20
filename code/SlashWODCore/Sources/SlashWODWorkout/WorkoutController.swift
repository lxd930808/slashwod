import Foundation
import SlashWODCore

/// The only training state here is T03's value. Busy/recovery flags guard I/O, not training rules.
@MainActor
public final class WorkoutController {
    public private(set) var state: TrainingSessionState
    public private(set) var journal: WorkoutJournal
    public private(set) var lastIssue: String?
    public private(set) var requiresRecovery: Bool
    public var onFinalSnapshot: (@MainActor () async -> Void)?
    private var defersEndCleanup = false
    public var onChange: (@MainActor () -> Void)?
    private let device: any WorkoutSessionDevice
    private let store: WorkoutJournalStore
    private let repository: (any TrainingRepository)?
    private let clock: @MainActor () -> Date
    private var busy = false

    public init(plan: ConfirmedPlan, device: any WorkoutSessionDevice, store: WorkoutJournalStore,
                repository: (any TrainingRepository)? = nil, clock: @escaping @MainActor () -> Date = Date.init) throws {
        self.device = device; self.store = store; self.repository = repository; self.clock = clock
        journal = try store.load() ?? WorkoutJournal(plan: plan)
        guard journal.plan == plan else { throw WorkoutDeviceError.identityMismatch }
        state = try journal.replay()
        requiresRecovery = state.phase == .active || state.phase == .awaitingRecovery || journal.pending != nil
        try store.save(journal)
        device.eventHandler = { [weak self] event in self?.receive(event) }
    }

    public func requestAuthorization() async throws -> WorkoutAuthorization { try await device.requestAuthorization() }
    public var authorization: WorkoutAuthorization { device.authorization() }

    /// There is intentionally no public dispatch(SessionEvent) / caller-supplied authorization entry.
    public func start(id: SessionID, at date: Date) async throws {
        let authorization = device.authorization()
        guard authorization == .available else { throw WorkoutDeviceError.authorization(authorization) }
        try await execute(.start(id), at: date)
        do { try await device.startMirroring() }
        catch { lastIssue = "手机镜像尚未连接；请在手表上操作。"; onChange?() }
    }

    public func selectStart(_ part: TrainingPart, at date: Date) async throws { try await execute(.select(part), at: date) }
    public func advance(to part: TrainingPart, at date: Date) async throws { try await execute(.advance(part), at: date) }
    /// Both the screen and Action button call exactly this entry.
    public func switchToNextPart(at date: Date) async throws {
        guard let part = state.currentPart, let index = state.availableParts.firstIndex(of: part),
              index + 1 < state.availableParts.count else { throw WorkoutDeviceError.noNextPart }
        try await advance(to: state.availableParts[index + 1], at: date)
    }
    public func undo(at date: Date) async throws { try await execute(.undo, at: date) }
    public func pause(at date: Date) async throws { try await execute(.pause, at: date) }
    public func resume(at date: Date) async throws { try await execute(.resume, at: date) }
    public func requestEnd(at date: Date) async throws { try await execute(.requestEnd, at: date) }
    public func cancelEnd(at date: Date) async throws { try await execute(.cancelEnd, at: date) }
    public func confirmEnd(at date: Date) async throws { try await execute(.end, at: date) }

    /// No receipt until the native effect AND the durable accepted T03 input have completed.
    public func applyRemote(_ command: SessionCommand) async -> CommandReceipt? {
        guard !busy else { return .rejected(.explained("前一操作尚未完成，请核对手表状态")) }
        let date = clock()
        defersEndCleanup = true
        defer { defersEndCleanup = false }
        do {
            switch command {
            case .start: return .rejected(.explained("M1 请在手表上开始训练"))
            case .advance(let part): try await advance(to: part, at: date)
            case .undoLastAdvance: try await undo(at: date)
            case .pause: try await pause(at: date)
            case .resume: try await resume(at: date)
            case .confirmEnd:
                if !state.endConfirmationPending { try await requestEnd(at: date) }
                try await confirmEnd(at: date)
            }
            return .applied
        } catch let error as SessionRejection { return .rejected(.explained(String(describing: error))) }
        catch WorkoutDeviceError.busy { return .rejected(.explained("前一操作尚未完成，请核对手表状态")) }
        catch { return nil } // native effect or disk result unknown; T06 retains its reservation
    }

    private func execute(_ input: WorkoutInput, at date: Date) async throws {
        guard !busy else { throw WorkoutDeviceError.busy }
        guard !requiresRecovery else { throw WorkoutDeviceError.pendingSystemOperation }
        if case .start = input {
            let permission = device.authorization()
            guard permission == .available else { throw WorkoutDeviceError.authorization(permission) }
        }
        let preview = try TrainingSessionStateMachine.reduce(state, event: input.event(in: state), at: date)
        if state.phase == .active {
            guard valid(device.evidence(for: state, at: date), at: date) else {
                device.abandon()
                try finishInterruption(at: date)
                throw WorkoutDeviceError.operationUnconfirmed
            }
        }
        let effect: WorkoutEffect?
        switch input {
        case .start(let id):
            guard let part = preview.state.currentPart, let version = state.plan?.version else { throw WorkoutDeviceError.invalidJournal }
            effect = .begin(WorkoutIdentity(id: id, version: version, startedAt: date), part)
        case .advance(let part): effect = .advance(part)
        case .undo: effect = preview.state.currentPart.map(WorkoutEffect.undo)
        case .pause: effect = .pause
        case .resume: effect = .resume
        case .end: effect = .end
        default: effect = nil
        }
        guard let effect else { try accept(input, at: date); return }
        busy = true
        defer { busy = false }
        var reserved = journal
        reserved.pending = WorkoutJournalEntry(input: input, date: date)
        try store.save(reserved) // Nothing reaches HealthKit without this write.
        journal = reserved
        do {
            let effective = try await device.perform(effect, at: date)
            // A terminal delegate may have interrupted us during the await.
            guard !requiresRecovery, state.phase != .finished else { throw WorkoutDeviceError.operationUnconfirmed }
            try accept(input, at: effective)
            if input == .end, !defersEndCleanup { await completeEnd() }
        } catch {
            lastIssue = String(describing: error)
            // Keep the pending operation on disk if its completion cannot be committed.
            if state.phase == .active { device.abandon(); try finishInterruption(at: max(date, clock())) }
            else if state.phase == .ready {
                device.abandon()
                var cancelled = journal; cancelled.pending = nil
                try store.save(cancelled); journal = cancelled
            }
            if state.phase == .finished, !defersEndCleanup { await completeEnd() }
            throw error
        }
    }

    /// For remote end, T06 must commit/send its receipt before releasing the mirrored session.
    public func completeEnd() async {
        guard state.phase == .finished else { return }
        await onFinalSnapshot?()
        device.endConfirmedSession()
    }

    public func checkpoint(at date: Date) throws {
        guard !busy, !requiresRecovery, state.phase == .active else { return }
        guard valid(device.evidence(for: state, at: date), at: date) else { throw WorkoutDeviceError.operationUnconfirmed }
        do { try accept(.checkpoint, at: date) }
        catch {
            device.abandon()
            try finishInterruption(at: date)
            throw error
        }
    }

    /// Ordinary launch may classify an orphan but must never claim recovery.
    public func finishUnrecoverableLaunch(at date: Date) throws {
        guard requiresRecovery else { return }
        try finishInterruption(at: date)
    }

    /// Sole caller in the app is WKApplicationDelegate.handleActiveWorkoutRecovery().
    public func handleActiveWorkoutRecovery(at date: Date) async throws {
        guard !busy else { throw WorkoutDeviceError.busy }
        busy = true; defer { busy = false }
        let hadPending = journal.pending != nil
        if state.phase == .active { try interrupt(at: date) }
        let proof: WorkoutEvidence?
        do { proof = try await device.recover(matching: state, at: date) }
        catch { proof = nil; lastIssue = String(describing: error) }
        guard state.phase == .awaitingRecovery, !hadPending, valid(proof, at: date) else {
            device.abandon()
            try finishInterruption(at: date)
            return
        }
        try accept(.recovered, at: date)
        requiresRecovery = false
        // Crash gap is unknown sensor coverage, not zero-valued samples.
        do { try await device.startMirroring() }
        catch { lastIssue = "训练已恢复，手机镜像尚未连接。" }
        onChange?()
    }

    private func valid(_ proof: WorkoutEvidence?, at date: Date) -> Bool {
        guard let proof, let id = state.id, let version = state.snapshot?.planVersion,
              let start = state.startedAt, let known = state.reliableThrough else { return false }
        return proof.identity == WorkoutIdentity(id: id, version: version, startedAt: start)
            && proof.timing == state.timing && proof.through == date && date >= known
    }

    private func interrupt(at date: Date) throws {
        // Never checkpoint here. Failure time, reopen time and heart rate are not continuity evidence.
        if state.phase == .active { try accept(.interrupted, at: date) }
        requiresRecovery = true
    }
    private func finishInterruption(at date: Date) throws {
        try interrupt(at: date)
        if state.phase == .awaitingRecovery { try accept(.recoveryFailed, at: date) }
        else if journal.pending != nil {
            var next = journal; next.pending = nil; try store.save(next); journal = next
        }
        requiresRecovery = false
        onChange?()
    }

    private func accept(_ input: WorkoutInput, at date: Date) throws {
        var next = journal
        let oldCutoff = state.reliableThrough
        let nextState = try next.append(input, at: date, state: state)
        if input == .recovered, let oldCutoff, date > oldCutoff {
            next.gaps.append(HeartRateGap(interval: try RecordedInterval(start: oldCutoff, end: date)))
        }
        // If this write fails, keep the accepted result in memory and expose recovery requirement.
        // The disk retains the reserved operation; it cannot replay an effect after a restart.
        state = nextState; journal = next
        do { try store.save(next) }
        catch { requiresRecovery = true; lastIssue = "训练检查点保存失败，需核对状态。"; onChange?(); throw error }
        if state.completion != nil { try preserveCompletion() }
        onChange?()
    }

    public func recordedActiveEnergy() throws -> EstimatedActiveEnergy {
        guard let start = state.startedAt, let cutoff = state.reliableThrough, cutoff > start else {
            return try EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples)
        }
        let raw = try journal.energy.map { try EstimatedActivitySample(interval: $0.interval, kilocalories: $0.kilocalories) }
        return try TrainingStatistics.activeEnergy(samples: raw, during: RecordedInterval(start: start, end: cutoff),
            pauses: state.recordedPauses(), coverage: .incomplete).recordValue()
    }

    public func completedRecord() throws -> TrainingRecord? {
        guard let completion = state.completion else { return nil }
        let cutoff = completion.conclusion.recordedThrough
        let samples = journal.heartRate.filter { $0.timestamp >= completion.startedAt && $0.timestamp <= cutoff }
        let gaps = try journal.gaps.compactMap { gap -> HeartRateGap? in
            let lo = max(gap.interval.start, completion.startedAt), hi = min(gap.interval.end, cutoff)
            return lo < hi ? HeartRateGap(interval: try RecordedInterval(start: lo, end: hi)) : nil
        }
        let energy: EstimatedActiveEnergy
        if cutoff > completion.startedAt {
            let raw = try journal.energy.map { try EstimatedActivitySample(interval: $0.interval, kilocalories: $0.kilocalories) }
            energy = try TrainingStatistics.activeEnergy(samples: raw,
                during: RecordedInterval(start: completion.startedAt, end: cutoff), pauses: completion.pauses,
                coverage: .incomplete).recordValue()
        } else { energy = try EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples) }
        return try completion.makeRecord(heartRate: HeartRateSeries(samples: samples, gaps: gaps), activeEnergy: energy,
            notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil), localSave: .notSaved, phoneSync: .notRequested)
    }

    public func preserveCompletion() throws {
        guard let repository, let record = try completedRecord() else { return }
        _ = try repository.stage(record)
        _ = try repository.retry(id: record.id)
    }

    private func receive(_ event: WorkoutDeviceEvent) {
        do {
            switch event {
            case .failed(let error):
                lastIssue = String(describing: error)
                try finishInterruption(at: clock())
            case .timingChanged(let timing, let date):
                guard !busy, !requiresRecovery, state.phase == .active, timing != state.timing else { return }
                // Actual native transition date, not callback receipt date.
                try accept(timing == .paused ? .pause : .resume, at: date)
            case .heartRate(let sample):
                guard state.phase == .active, !requiresRecovery, let start = state.startedAt, sample.timestamp >= start else { return }
                if !journal.heartRate.contains(sample) { journal.heartRate.append(sample) }
                try store.save(journal); onChange?()
            case .energy(let sample):
                guard state.phase == .active, !requiresRecovery else { return }
                if !journal.energy.contains(where: { $0.id == sample.id }) { journal.energy.append(sample) }
                try store.save(journal); onChange?()
            case .queryFailed(let error):
                // A locked database does not end the workout or inhibit its later save.
                lastIssue = String(describing: error); onChange?()
            }
        } catch {
            lastIssue = "训练数据保存或状态核对失败：\(error)"
            requiresRecovery = true
            if state.phase == .active {
                device.abandon()
                do { try finishInterruption(at: clock()) }
                catch { lastIssue = "训练已停止，但中断记录尚未可靠保存：\(error)" }
            }
            onChange?()
        }
    }
}
