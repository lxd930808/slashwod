#if os(watchOS)
import Foundation
import HealthKit
import SlashWODCore
import SlashWODWorkout

@MainActor
public final class HealthKitWorkoutDevice: NSObject, WorkoutSessionDevice {
    public var eventHandler: (@MainActor (WorkoutDeviceEvent) -> Void)?
    public var onMirrorChannel: (@MainActor (HealthKitMirrorChannel) -> Void)?
    public private(set) var mirrorChannel: HealthKitMirrorChannel?
    /// T16 可接收已结束的 builder；T07 不调用 finishWorkout，也不删除样本。
    public private(set) var builder: HKLiveWorkoutBuilder?
    public private(set) var collectionIssue: WorkoutDeviceError?
    public private(set) var timingEvidenceIssue: String?
    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private enum WaitFor { case state(HKWorkoutSessionState), activityBegin(Date), activityEnd(Date) }
    private var waiting: (WaitFor, CheckedContinuation<Date, any Error>)?
    private static let identityKey = "com.slashwod.sessionIdentity"
    private static let partKey = "com.slashwod.part"

    public override init() { super.init() }
    public func authorization() -> WorkoutAuthorization {
        guard HKHealthStore.isHealthDataAvailable() else { return .healthDataUnavailable }
        switch healthStore.authorizationStatus(for: .workoutType()) {
        case .sharingAuthorized: return .available
        case .sharingDenied: return .workoutWriteDenied
        case .notDetermined: return .workoutWriteNotDetermined
        @unknown default: return .healthDataUnavailable
        }
    }
    public func requestAuthorization() async throws -> WorkoutAuthorization {
        let status = authorization()
        guard status == .workoutWriteNotDetermined else { return status }
        try await healthStore.requestAuthorization(toShare: [.workoutType()],
            read: [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned)])
        return authorization() // 完成仅表示授权流程结束，不表示已获授权。
    }
    private func configuration() -> HKWorkoutConfiguration {
        let config = HKWorkoutConfiguration()
        // 分段活动必须使用所属训练的活动类型，不从自由文本推断。
        config.activityType = .crossTraining
        config.locationType = .unknown
        return config
    }
    private func bind(_ session: HKWorkoutSession) {
        self.session = session
        let builder = session.associatedWorkoutBuilder() // 恢复后也需要重新取得。
        self.builder = builder
        let source = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: session.workoutConfiguration)
        // 显式控制采集；每次活动切换均维持同一策略。
        source.enableCollection(for: HKQuantityType(.heartRate), predicate: nil)
        source.enableCollection(for: HKQuantityType(.activeEnergyBurned), predicate: nil)
        builder.dataSource = source; builder.delegate = self; session.delegate = self
        mirrorChannel?.disconnect()
        mirrorChannel = HealthKitMirrorChannel(session: session, ownsDelegate: false)
        if let mirrorChannel { onMirrorChannel?(mirrorChannel) }
    }
    private func maintainCollectionPolicy() {
        builder?.dataSource?.enableCollection(for: HKQuantityType(.heartRate), predicate: nil)
        builder?.dataSource?.enableCollection(for: HKQuantityType(.activeEnergyBurned), predicate: nil)
    }
    private func wait(_ expected: WaitFor, call: () -> Void) async throws -> Date {
        guard waiting == nil else { throw WorkoutDeviceError.busy }
        return try await withCheckedThrowingContinuation { continuation in
            waiting = (expected, continuation)
            call()
        }
    }
    public func perform(_ effect: WorkoutEffect, at date: Date) async throws -> Date {
        switch effect {
        case .begin(let identity, let part):
            // 双重保护：直接调用真实适配器也不能绕过授权门禁。
            let permission = authorization()
            guard permission == .available else { throw WorkoutDeviceError.authorization(permission) }
            guard session == nil else { throw WorkoutDeviceError.busy }
            let native = try HKWorkoutSession(healthStore: healthStore, configuration: configuration())
            bind(native)
            guard let builder else { throw WorkoutDeviceError.startFailed }
            do {
                _ = try await wait(.state(.running)) { native.startActivity(with: date) }
                // 状态变化回调时间不等于会话开始时间。身份、采集和本地时间线
                // 必须使用同一份系统 startDate，后续 evidence 才能准确核对。
                guard let started = native.startDate else { throw WorkoutDeviceError.startFailed }
                try await builder.beginCollection(at: started)
                let identityData = try JSONEncoder().encode(WorkoutIdentity(id: identity.id, version: identity.version, startedAt: started))
                try await builder.addMetadata([Self.identityKey: identityData.base64EncodedString()])
                maintainCollectionPolicy()
                _ = try await wait(.activityBegin(started)) {
                    native.beginNewActivity(configuration: configuration(), date: started, metadata: [Self.partKey: part.rawValue])
                }
                return started
            } catch { abandon(); throw error }
        case .advance(let part):
            guard let session else { throw WorkoutDeviceError.unavailable }
            _ = try await wait(.activityEnd(date)) { session.endCurrentActivity(on: date) }
            maintainCollectionPolicy()
            return try await wait(.activityBegin(date)) {
                session.beginNewActivity(configuration: configuration(), date: date, metadata: [Self.partKey: part.rawValue])
            }
        case .undo(let part):
            guard let session, let builder else { throw WorkoutDeviceError.unavailable }
            // HealthKit 没有删除活动的接口；保留系统历史，并明确标记
            // 修正后的归属；应用的时长／阶段统计只能使用 T03 时间线。
            try await builder.updateActivity(uuid: session.currentActivity.uuid,
                adding: [Self.partKey: part.rawValue, "com.slashwod.correctedByUndo": true])
            return date
        case .pause:
            guard let session else { throw WorkoutDeviceError.unavailable }
            return try await wait(.state(.paused)) { session.pause() }
        case .resume:
            guard let session else { throw WorkoutDeviceError.unavailable }
            return try await wait(.state(.running)) { session.resume() }
        case .end:
            guard let session, let builder else { throw WorkoutDeviceError.unavailable }
            _ = try await wait(.activityEnd(date)) { session.endCurrentActivity(on: date) }
            _ = try await wait(.state(.stopped)) { session.stopActivity(with: date) }
            // 无论回调延迟多久，T03 结束时间始终为确认时刻。
            do {
                try await builder.endCollection(at: date)
                collectEnergy(from: builder)
            }
            catch {
                // 记录已在确认时刻停止；采集／写入失败不得
                // 将正常结束改为中断，也不得重新计时。
                let issue = Self.mapError(error)
                collectionIssue = issue
                eventHandler?(.queryFailed(issue))
            }
            // 已停止会话的镜像保留至 T06 提交结束回执。
            // completeEnd() 在最终快照之后关闭会话模式。
            return date
        }
    }

    public func evidence(for state: TrainingSessionState, at date: Date) -> WorkoutEvidence? {
        timingEvidenceIssue = nil
        func reject(_ reason: String) -> WorkoutEvidence? {
            timingEvidenceIssue = reason
            return nil
        }
        guard let session, let builder else { return reject("系统训练会话未就绪") }
        guard let id = state.id, let version = state.snapshot?.planVersion,
              let start = state.startedAt, let cutoff = state.reliableThrough else { return reject("本地训练状态不完整") }
        guard let encoded = builder.metadata[Self.identityKey] as? String,
              let data = Data(base64Encoded: encoded),
              let identity = try? JSONDecoder().decode(WorkoutIdentity.self, from: data) else { return reject("系统训练身份尚未写入") }
        guard identity == WorkoutIdentity(id: id, version: version, startedAt: start) else { return reject("系统与本地训练身份不匹配") }
        guard session.startDate == start else { return reject("系统与本地开始时间不一致") }
        guard date >= cutoff, date <= Date() else { return reject("计时检查点时间不一致") }
        guard state.timing == .running ? session.state == .running : session.state == .paused else {
            return reject("系统与本地暂停状态不一致")
        }
        guard (builder.workoutActivities.first(where: { $0.uuid == session.currentActivity.uuid })?.metadata?[Self.partKey]
            ?? session.currentActivity.metadata?[Self.partKey]) as? String == state.currentPart?.rawValue else {
            return reject("系统当前训练阶段未匹配")
        }
        let unaccounted = builder.workoutEvents.contains { event in
            [.pause, .resume, .motionPaused, .motionResumed].contains(event.type)
                && event.dateInterval.start > cutoff && event.dateInterval.start <= date
        }
        guard !unaccounted else { return reject("系统暂停或继续事件尚未对齐") }
        return WorkoutEvidence(identity: identity, timing: state.timing, through: date)
    }
    public func recover(matching state: TrainingSessionState, at date: Date) async throws -> WorkoutEvidence? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let recovered: HKWorkoutSession? = try await withCheckedThrowingContinuation { continuation in
            healthStore.recoverActiveWorkoutSession { session, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: session) }
            }
        }
        guard let recovered else { return nil }
        bind(recovered) // 校验前重新取得 builder，并替换数据源及两个代理。
        guard let proof = evidence(for: state, at: date) else { return nil }
        return proof
    }
    public func startMirroring() async throws {
        guard let session else { throw WorkoutDeviceError.unavailable }
        try await session.startMirroringToCompanionDevice()
    }
    public func endConfirmedSession() {
        guard let session, session.state == .stopped else { return }
        session.delegate = nil
        session.end()
        self.session = nil
        mirrorChannel?.disconnect()
    }
    public func abandon() {
        if let waiting { self.waiting = nil; waiting.1.resume(throwing: WorkoutDeviceError.operationUnconfirmed) }
        session?.delegate = nil
        session?.end()
        mirrorChannel?.disconnect(); mirrorChannel = nil
        session = nil; builder = nil
    }

    private func collectEnergy(from builder: HKLiveWorkoutBuilder) {
        guard self.builder === builder, let start = session?.startDate,
              let statistics = builder.statistics(for: HKQuantityType(.activeEnergyBurned)),
              let quantity = statistics.sumQuantity()?.doubleValue(for: .kilocalorie()),
              quantity.isFinite, quantity >= 0 else { return }
        eventHandler?(.energyTotal(WorkoutEnergyTotal(startedAt: start,
            through: statistics.endDate, kilocalories: Decimal(quantity))))
    }
    nonisolated private static func mapError(_ error: any Error) -> WorkoutDeviceError {
        let ns = error as NSError
        guard ns.domain == HKErrorDomain else { return .operationUnconfirmed }
        switch HKError.Code(rawValue: ns.code) {
        case .errorAnotherWorkoutSessionStarted: return .anotherWorkoutStarted
        case .errorDatabaseInaccessible: return .databaseLocked
        case .errorAuthorizationDenied: return .authorization(.workoutWriteDenied)
        case .errorAuthorizationNotDetermined: return .authorization(.workoutWriteNotDetermined)
        default: return .operationUnconfirmed
        }
    }
}

extension HealthKitWorkoutDevice: HKWorkoutSessionDelegate {
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                           from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            if let waiting = self.waiting, case .state(let expected) = waiting.0, expected == toState {
                self.waiting = nil; waiting.1.resume(returning: date)
            } else if toState == .paused || toState == .running {
                self.eventHandler?(.timingChanged(toState == .paused ? .paused : .running, date))
            } else if toState == .ended || toState == .stopped {
                self.fail(.operationUnconfirmed)
            }
        }
    }
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        let issue = Self.mapError(error)
        Task { @MainActor in guard self.session === workoutSession else { return }; self.fail(issue) }
    }
    private func fail(_ issue: WorkoutDeviceError) {
        if let waiting { self.waiting = nil; waiting.1.resume(throwing: issue) }
        session?.delegate = nil
        session = nil
        mirrorChannel?.disconnect()
        eventHandler?(.failed(issue))
    }
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didBeginActivityWith configuration: HKWorkoutConfiguration, date: Date) {
        Task { @MainActor in
            guard self.session === workoutSession, let waiting = self.waiting,
                  case .activityBegin(let expected) = waiting.0, expected == date else { return }
            self.waiting = nil; waiting.1.resume(returning: date)
        }
    }
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didEndActivityWith configuration: HKWorkoutConfiguration, date: Date) {
        Task { @MainActor in
            guard self.session === workoutSession, let waiting = self.waiting,
                  case .activityEnd(let expected) = waiting.0, expected == date else { return }
            self.waiting = nil; waiting.1.resume(returning: date)
        }
    }
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            if self.mirrorChannel?.isReachable != true {
                let next = HealthKitMirrorChannel(session: workoutSession, ownsDelegate: false)
                self.mirrorChannel = next
                self.onMirrorChannel?(next)
            }
            self.mirrorChannel?.receive(data)
        }
    }
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: (any Error)?) {
        Task { @MainActor in guard self.session === workoutSession else { return }; self.mirrorChannel?.disconnect() }
    }
}

extension HealthKitWorkoutDevice: HKLiveWorkoutBuilderDelegate {
    nonisolated public func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
    nonisolated public func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        Task { @MainActor in
            guard self.builder === workoutBuilder else { return }
            if collectedTypes.contains(HKQuantityType(.activeEnergyBurned)) {
                self.collectEnergy(from: workoutBuilder)
            }
            guard collectedTypes.contains(HKQuantityType(.heartRate)),
                  let stats = workoutBuilder.statistics(for: HKQuantityType(.heartRate)),
                  let value = stats.mostRecentQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())),
                  let interval = stats.mostRecentQuantityDateInterval(),
                  let sample = try? HeartRateSample(timestamp: interval.end, beatsPerMinute: value) else { return }
            self.eventHandler?(.heartRate(sample))
        }
    }
}
#endif
