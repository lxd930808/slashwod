import Foundation
import SlashWODCore

/// 训练状态仅使用 T03 的值；忙碌／恢复标记只保护输入输出，不定义训练规则。
@MainActor
public final class WorkoutController {
    public private(set) var state: TrainingSessionState
    public private(set) var journal: WorkoutJournal
    public private(set) var lastIssue: String?
    public private(set) var requiresRecovery: Bool
    public private(set) var latestHeartRate: HeartRateSample?
    public var onLocalCompletion: (@MainActor (SessionID) async -> Void)?
    public var onFinalSnapshot: (@MainActor () async -> Void)?
    private var defersEndCleanup = false
    public var onChange: (@MainActor () -> Void)?
    private let device: any WorkoutSessionDevice
    private let store: WorkoutJournalStore
    private let repository: (any TrainingRepository)?
    private let routinePersistInterval: TimeInterval
    private let clock: @MainActor () -> Date
    private var hasUnpersistedJournal = false
    private var lastPersistedAt: Date?
    private struct HeartRateKey: Hashable {
        let timestamp: Date
        let beatsPerMinute: Double

        init(_ sample: HeartRateSample) {
            timestamp = sample.timestamp
            beatsPerMinute = sample.beatsPerMinute
        }
    }
    private var heartRateKeys: Set<HeartRateKey>
    private var energyIDs: Set<UUID>
    private typealias EnergyCacheKey = (start: Date?, cutoff: Date?, pauseCount: Int, pauseStart: Date?, sampleCount: Int)
    private var activeEnergyCache: (key: EnergyCacheKey, value: EstimatedActiveEnergy)?
    private var busy = false {
        didSet { if oldValue != busy { onChange?() } }
    }
    /// 设备效果尚未确认时立即通知界面；不提前更改训练状态。
    public var isPerformingOperation: Bool { busy }

    public init(plan: ConfirmedPlan, device: any WorkoutSessionDevice, store: WorkoutJournalStore,
                repository: (any TrainingRepository)? = nil, routinePersistInterval: TimeInterval = 0,
                clock: @escaping @MainActor () -> Date = Date.init) throws {
        self.device = device; self.store = store; self.repository = repository; self.clock = clock
        self.routinePersistInterval = routinePersistInterval
        journal = try store.load() ?? WorkoutJournal(plan: plan)
        guard journal.plan == plan else { throw WorkoutDeviceError.identityMismatch }
        state = try journal.replay()
        requiresRecovery = state.phase == .active || state.phase == .awaitingRecovery || journal.pending != nil
        latestHeartRate = journal.heartRate.max { $0.timestamp < $1.timestamp }
        heartRateKeys = Set(journal.heartRate.map(HeartRateKey.init))
        energyIDs = Set(journal.energy.map(\.id))
        try persist(journal, at: clock())
        device.eventHandler = { [weak self] event in self?.receive(event) }
    }

    public var canUpdatePreparedPlan: Bool { !busy && !requiresRecovery && state.phase == .ready }
    public func updatePreparedPlan(_ plan: ConfirmedPlan) throws {
        guard canUpdatePreparedPlan else { throw WorkoutDeviceError.busy }
        let next = try journal.updatingPreparedPlan(plan)
        try persist(next, at: clock())
        journal = next; state = try next.replay()
        latestHeartRate = nil
        heartRateKeys.removeAll()
        energyIDs.removeAll()
        activeEnergyCache = nil
        onChange?()
    }

    public func requestAuthorization() async throws -> WorkoutAuthorization {
        let current = device.authorization()
        guard current == .workoutWriteNotDetermined else { return current }
        return try await device.requestAuthorization()
    }
    public var authorization: WorkoutAuthorization { device.authorization() }

    /// 不开放 dispatch(SessionEvent) 或由调用方提供授权结果的入口。
    public func start(id: SessionID, at date: Date) async throws {
        let authorization = device.authorization()
        guard authorization == .available else { throw WorkoutDeviceError.authorization(authorization) }
        try await execute(.start(id), at: date)
        do { try await device.startMirroring() }
        catch { lastIssue = "手机镜像尚未连接；请在手表上操作。"; onChange?() }
    }

    public func selectStart(_ part: TrainingPart, at date: Date) async throws { try await execute(.select(part), at: date) }
    public func advance(to part: TrainingPart, at date: Date) async throws { try await execute(.advance(part), at: date) }
    /// 屏幕按钮与 Action 按钮调用同一入口。
    public func switchToNextPart(at date: Date) async throws {
        guard let part = state.currentPart, let index = state.availableParts.firstIndex(of: part),
              index + 1 < state.availableParts.count else { throw WorkoutDeviceError.noNextPart }
        try await advance(to: state.availableParts[index + 1], at: date)
    }
    public func undo(at date: Date) async throws { try await execute(.undo, at: date) }
    public func countRound(at date: Date) async throws { try await execute(.countRound, at: date) }
    public func undoLastRound(at date: Date) async throws { try await execute(.undoLastRound, at: date) }
    public func pause(at date: Date) async throws { try await execute(.pause, at: date) }
    public func resume(at date: Date) async throws { try await execute(.resume, at: date) }
    public func requestEnd(at date: Date) async throws { try await execute(.requestEnd, at: date) }
    public func cancelEnd(at date: Date) async throws { try await execute(.cancelEnd, at: date) }
    public func confirmEnd(at date: Date) async throws { try await execute(.end, at: date) }

    /// 系统操作完成且已接纳的 T03 输入持久化后，才允许生成回执。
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
        catch { return nil } // 系统效果或落盘结果未知；T06 保留预留状态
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
        try persist(reserved, at: date) // 此写入成功后才能调用 HealthKit。
        journal = reserved
        do {
            let effective = try await device.perform(effect, at: date)
            // 等待期间，终止状态的代理回调可能已中断本次操作。
            guard !requiresRecovery, state.phase != .finished else { throw WorkoutDeviceError.operationUnconfirmed }
            try accept(input, at: effective)
            if input == .end, !defersEndCleanup { await completeEnd() }
        } catch {
            lastIssue = String(describing: error)
            // 完成结果无法提交时，保留磁盘中的待处理操作。
            if state.phase == .active { device.abandon(); try finishInterruption(at: max(date, clock())) }
            else if state.phase == .ready {
                device.abandon()
                var cancelled = journal; cancelled.pending = nil
                try persist(cancelled, at: clock()); journal = cancelled
            }
            if state.phase == .finished, !defersEndCleanup { await completeEnd() }
            throw error
        }
    }

    /// 远端结束时，T06 必须先提交并发送回执，再释放镜像会话。
    public func completeEnd() async {
        guard state.phase == .finished else { return }
        if let id = state.id { await onLocalCompletion?(id) }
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

    public func flushPendingJournal() throws {
        guard hasUnpersistedJournal, !busy, !requiresRecovery else { return }
        try persist(journal, at: clock())
    }

    private func persist(_ next: WorkoutJournal, at date: Date) throws {
        try store.save(next)
        lastPersistedAt = date
        hasUnpersistedJournal = false
    }

    private func persistRoutine(at date: Date) throws {
        hasUnpersistedJournal = true
        if routinePersistInterval > 0, let lastPersistedAt,
           date.timeIntervalSince(lastPersistedAt) < routinePersistInterval { return }
        try persist(journal, at: date)
    }

    /// 普通启动可识别遗留会话，但不能宣称已恢复。
    public func finishUnrecoverableLaunch(at date: Date) throws {
        guard requiresRecovery else { return }
        try finishInterruption(at: date)
    }

    /// 应用内仅由 WKApplicationDelegate.handleActiveWorkoutRecovery() 调用。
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
        // 崩溃间隙表示传感数据覆盖未知，不填零值样本。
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
        // 此处不推进检查点；失败时间、重新打开时间及心率均不是连续运行的证据。
        if state.phase == .active { try accept(.interrupted, at: date) }
        requiresRecovery = true
    }
    private func finishInterruption(at date: Date) throws {
        try interrupt(at: date)
        if state.phase == .awaitingRecovery { try accept(.recoveryFailed, at: date) }
        else if journal.pending != nil {
            var next = journal; next.pending = nil; try persist(next, at: date); journal = next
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
        // 轮次没有系统效果，先落盘再公布；失败仍保留原计数，可明确重试。
        if input == .countRound || input == .undoLastRound {
            do { try persist(next, at: date) }
            catch { lastIssue = "轮次保存失败，请重试。"; onChange?(); throw WorkoutDeviceError.roundSaveFailed }
            state = nextState; journal = next
            if lastIssue == "轮次保存失败，请重试。" { lastIssue = nil }
            onChange?()
            return
        }
        // 此写入失败时，在内存保留已接纳的结果，并明确标记需要恢复。
        // 磁盘保留预留操作；重启后不得重放系统效果。
        state = nextState; journal = next
        hasUnpersistedJournal = true
        do {
            if input == .checkpoint { try persistRoutine(at: date) }
            else { try persist(next, at: date) }
        }
        catch { requiresRecovery = true; lastIssue = "训练检查点保存失败，需核对状态。"; onChange?(); throw error }
        if state.completion != nil { try preserveCompletion() }
        onChange?()
    }

    public func recordedActiveEnergy() throws -> EstimatedActiveEnergy {
        let key: EnergyCacheKey = (state.startedAt, state.reliableThrough, state.pauses.count,
                                   state.pauseStartedAt, journal.energy.count)
        if let cached = activeEnergyCache, cached.key == key { return cached.value }
        let value: EstimatedActiveEnergy
        if let start = key.start, let cutoff = key.cutoff, cutoff > start {
            let raw = try journal.energy.map { try EstimatedActivitySample(interval: $0.interval, kilocalories: $0.kilocalories) }
            value = try TrainingStatistics.activeEnergy(samples: raw, during: RecordedInterval(start: start, end: cutoff),
                pauses: state.recordedPauses(), coverage: .incomplete).recordValue()
        } else {
            value = try EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples)
        }
        activeEnergyCache = (key, value)
        return value
    }

    public func completedRecord() throws -> TrainingRecord? {
        guard let completion = state.completion else { return nil }
        if let repository, repository.snapshot().contents.deletedTrainings.contains(where: { $0.id == completion.id }) { return nil }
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
        let result = try completion.makeRecord(heartRate: HeartRateSeries(samples: samples, gaps: gaps), activeEnergy: energy,
            notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil), localSave: .notSaved, phoneSync: .notRequested)
        if let repository, let durable = try repository.durableRecord(id: completion.id), durable.localSave == .saved {
            // 健康结果与补记可独立更新；不可借同 ID 接纳另一份结束/过程数据。
            guard durable.startedAt == result.startedAt, durable.recordedThrough == result.recordedThrough,
                  durable.conclusion.isInterrupted == result.conclusion.isInterrupted,
                  durable.startSnapshot == result.startSnapshot, durable.segments == result.segments,
                  durable.pauses == result.pauses, durable.rounds == result.rounds, durable.heartRate == result.heartRate,
                  durable.activeEnergy == result.activeEnergy else { throw PersistenceError.identityConflict(result.id) }
            return durable
        }
        return result
    }

    /// 稍后处理是持久状态转换，不执行 retry，也不改变训练结束时刻。
    public var completionSaveStatus: LocalSaveStatus? {
        repository?.snapshot().contents.trainings.first { $0.id == state.id }?.localSave
    }
    public func deferCompletion() throws {
        guard let repository, let record = try completedRecord(), record.localSave != .saved else {
            throw PersistenceError.invalidSaveState
        }
        _ = try repository.stage(record)
        _ = try repository.deferSave(id: record.id)
        onChange?()
    }

    public func preserveCompletion() throws {
        guard let repository, let record = try completedRecord() else { return }
        if repository.snapshot().contents.deletedTrainings.contains(where: { $0.id == record.id }) { return }
        if record.localSave == .saved { return }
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
                // 使用系统实际转换时间，不使用收到回调的时间。
                try accept(timing == .paused ? .pause : .resume, at: date)
            case .heartRate(let sample):
                guard state.phase == .active, !requiresRecovery, let start = state.startedAt, sample.timestamp >= start else { return }
                guard heartRateKeys.insert(HeartRateKey(sample)).inserted else { return }
                journal.heartRate.append(sample)
                if latestHeartRate.map({ sample.timestamp > $0.timestamp }) ?? true { latestHeartRate = sample }
                try persistRoutine(at: clock()); onChange?()
            case .energy(let sample):
                guard state.phase == .active, !requiresRecovery else { return }
                guard energyIDs.insert(sample.id).inserted else { return }
                journal.energy.append(sample)
                try persistRoutine(at: clock()); onChange?()
            case .energyTotal(let total):
                guard state.phase == .active, !requiresRecovery,
                      let start = state.startedAt, total.startedAt == start,
                      total.through > start, !total.kilocalories.isNaN, total.kilocalories >= 0 else { return }
                let previous = journal.energyTotal
                if let previous {
                    guard total.through > previous.through, total.kilocalories >= previous.kilocalories else { return }
                }
                // 旧版本原始样本不能与整个会话累计量叠加；首个累计值只建立基线。
                if previous != nil || journal.energy.isEmpty {
                    let delta = total.kilocalories - (previous?.kilocalories ?? 0)
                    if delta > 0 {
                        let interval = try RecordedInterval(start: previous?.through ?? start, end: total.through)
                        let sample = try WorkoutEnergySample(id: UUID(), interval: interval, kilocalories: delta)
                        journal.energy.append(sample)
                        energyIDs.insert(sample.id)
                    }
                }
                journal.energyTotal = total
                try persistRoutine(at: clock()); onChange?()
            case .queryFailed(let error):
                // 数据库锁定不结束训练，也不阻止后续保存。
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
