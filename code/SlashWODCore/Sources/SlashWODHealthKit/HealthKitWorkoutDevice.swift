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
    /// T16 can consume the ended builder; T07 never calls finishWorkout or deletes samples.
    public private(set) var builder: HKLiveWorkoutBuilder?
    public private(set) var collectionIssue: WorkoutDeviceError?
    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private enum WaitFor { case state(HKWorkoutSessionState), activityBegin(Date), activityEnd(Date) }
    private var waiting: (WaitFor, CheckedContinuation<Date, any Error>)?
    private var energyQuery: HKAnchoredObjectQuery?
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
        return authorization() // completion means prompt completed, never permission granted.
    }
    private func configuration() -> HKWorkoutConfiguration {
        let config = HKWorkoutConfiguration()
        // Interval activities must use the containing workout's activity type, not inferred from free text.
        config.activityType = .crossTraining
        config.locationType = .unknown
        return config
    }
    private func bind(_ session: HKWorkoutSession) {
        self.session = session
        let builder = session.associatedWorkoutBuilder() // Also required after recovery.
        self.builder = builder
        let source = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: session.workoutConfiguration)
        // Explicit collection => maintain the same policy on every activity change.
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
            // Defense in depth: direct use of the real adapter cannot bypass the permission gate.
            let permission = authorization()
            guard permission == .available else { throw WorkoutDeviceError.authorization(permission) }
            guard session == nil else { throw WorkoutDeviceError.busy }
            let native = try HKWorkoutSession(healthStore: healthStore, configuration: configuration())
            bind(native)
            guard let builder else { throw WorkoutDeviceError.startFailed }
            do {
                let started = try await wait(.state(.running)) { native.startActivity(with: date) }
                try await builder.beginCollection(at: started)
                let identityData = try JSONEncoder().encode(WorkoutIdentity(id: identity.id, version: identity.version, startedAt: started))
                try await builder.addMetadata([Self.identityKey: identityData.base64EncodedString()])
                maintainCollectionPolicy()
                _ = try await wait(.activityBegin(started)) {
                    native.beginNewActivity(configuration: configuration(), date: started, metadata: [Self.partKey: part.rawValue])
                }
                beginEnergyQuery(from: started)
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
            // HealthKit has no remove-activity API. Preserve native history, explicitly mark the
            // corrected ownership. Only T03's timeline may be used for app duration/phase statistics.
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
            // The T03 end time remains the confirmation time, regardless of callback latency.
            do { try await builder.endCollection(at: date) }
            catch {
                // Recording already stopped at the confirmed date. A collection/write failure must
                // not turn a normally ended workout into an interrupted one or restart the timer.
                let issue = Self.mapError(error)
                collectionIssue = issue
                eventHandler?(.queryFailed(issue))
            }
            // Keep stopped session mirroring alive until T06 has submitted the end receipt.
            // completeEnd() closes session mode after the final snapshot.
            if let energyQuery { healthStore.stop(energyQuery); self.energyQuery = nil }
            return date
        }
    }

    public func evidence(for state: TrainingSessionState, at date: Date) -> WorkoutEvidence? {
        guard let session, let builder, let id = state.id, let version = state.snapshot?.planVersion,
              let start = state.startedAt, let cutoff = state.reliableThrough,
              let encoded = builder.metadata[Self.identityKey] as? String,
              let data = Data(base64Encoded: encoded),
              let identity = try? JSONDecoder().decode(WorkoutIdentity.self, from: data),
              identity == WorkoutIdentity(id: id, version: version, startedAt: start), session.startDate == start,
              date >= cutoff, date <= Date(),
              (state.timing == .running ? session.state == .running : session.state == .paused),
              (builder.workoutActivities.first(where: { $0.uuid == session.currentActivity.uuid })?.metadata?[Self.partKey]
                ?? session.currentActivity.metadata?[Self.partKey]) as? String == state.currentPart?.rawValue else { return nil }
        // Session identity + active native state + the session's own transition history, not callback
        // time, app launch time, a cached UI state or the latest heart-rate timestamp.
        let unaccounted = builder.workoutEvents.contains { event in
            [.pause, .resume, .motionPaused, .motionResumed].contains(event.type)
                && event.dateInterval.start > cutoff && event.dateInterval.start <= date
        }
        guard !unaccounted else { return nil }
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
        bind(recovered) // Reacquire builder, replace data source AND both delegates before validation.
        guard let proof = evidence(for: state, at: date) else { return nil }
        if let start = state.startedAt { beginEnergyQuery(from: start) }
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
        if let energyQuery { healthStore.stop(energyQuery) }
        energyQuery = nil
        mirrorChannel?.disconnect(); mirrorChannel = nil
        session = nil; builder = nil
    }

    private func beginEnergyQuery(from start: Date) {
        if let energyQuery { healthStore.stop(energyQuery) }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: nil, options: .strictStartDate),
            HKQuery.predicateForObjects(from: HKSource.default())
        ])
        let query = HKAnchoredObjectQuery(type: HKQuantityType(.activeEnergyBurned), predicate: predicate,
            anchor: nil, limit: HKObjectQueryNoLimit) { [weak self] _, samples, _, _, error in
                self?.receiveEnergy(samples, error: error)
            }
        query.updateHandler = { [weak self] _, samples, _, _, error in self?.receiveEnergy(samples, error: error) }
        energyQuery = query
        healthStore.execute(query)
    }
    nonisolated private func receiveEnergy(_ samples: [HKSample]?, error: (any Error)?) {
        let values = (samples ?? []).compactMap { sample -> WorkoutEnergySample? in
            guard let sample = sample as? HKQuantitySample else { return nil }
            let quantity = sample.quantity.doubleValue(for: .kilocalorie())
            guard quantity.isFinite, quantity > 0 else { return nil }
            return try? WorkoutEnergySample(id: sample.uuid, interval: RecordedInterval(start: sample.startDate, end: sample.endDate),
                                           kilocalories: Decimal(quantity))
        }
        let issue = error.map(Self.mapError)
        Task { @MainActor in
            if let issue { self.eventHandler?(.queryFailed(issue)) }
            for value in values { self.eventHandler?(.energy(value)) }
        }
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
        if let energyQuery { healthStore.stop(energyQuery); self.energyQuery = nil }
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
            guard self.builder === workoutBuilder, collectedTypes.contains(HKQuantityType(.heartRate)),
                  let stats = workoutBuilder.statistics(for: HKQuantityType(.heartRate)),
                  let value = stats.mostRecentQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())),
                  let interval = stats.mostRecentQuantityDateInterval(),
                  let sample = try? HeartRateSample(timestamp: interval.end, beatsPerMinute: value) else { return }
            self.eventHandler?(.heartRate(sample))
        }
    }
}
#endif
