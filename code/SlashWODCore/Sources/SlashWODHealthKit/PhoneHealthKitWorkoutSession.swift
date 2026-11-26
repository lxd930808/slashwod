#if os(iOS)
import Foundation
import HealthKit
import SlashWODWorkout

/// A native workout keeps its own lifecycle. SlashWOD records continue through permission or system failures.
@MainActor
public final class PhoneHealthKitWorkoutSession: NSObject, PhoneWorkoutSystemSession {
    public var onEnergyTotal: (@MainActor (Decimal) -> Void)?
    private static let energyType = HKQuantityType(.activeEnergyBurned)
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var starting: Task<Void, Never>?
    private var desiredPause = false

    public override init() { super.init() }

    public func start(at date: Date, paused: Bool) {
        stop()
        #if !targetEnvironment(simulator)
        guard HKHealthStore.isHealthDataAvailable() else { return }
        desiredPause = paused
        starting = Task { [weak self] in await self?.begin(at: date) }
        #endif
    }

    public func requestAuthorization() async -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        if store.authorizationStatus(for: .workoutType()) != .sharingDenied {
            try? await store.requestAuthorization(toShare: [.workoutType()], read: [Self.energyType])
        }
        return store.authorizationStatus(for: .workoutType()) == .sharingAuthorized
        #endif
    }

    private func begin(at date: Date) async {
        do {
            guard !Task.isCancelled, store.authorizationStatus(for: .workoutType()) == .sharingAuthorized else { return }
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .crossTraining
            configuration.locationType = .indoor
            let native = try HKWorkoutSession(healthStore: store, configuration: configuration)
            let builder = native.associatedWorkoutBuilder()
            let source = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
            source.disableCollection(for: HKQuantityType(.heartRate))
            source.enableCollection(for: Self.energyType, predicate: nil)
            builder.dataSource = source
            builder.delegate = self
            native.delegate = self
            session = native
            self.builder = builder
            native.startActivity(with: date)
            try await builder.beginCollection(at: date)
            guard !Task.isCancelled, session === native else { return }
            setPaused(desiredPause)
        } catch {
            if !Task.isCancelled { stop() }
        }
    }

    public func setPaused(_ paused: Bool) {
        desiredPause = paused
        if paused && session?.state == .running { session?.pause() }
        if !paused && session?.state == .paused { session?.resume() }
    }

    public func stop() {
        starting?.cancel()
        starting = nil
        let native = session
        let collector = builder
        session = nil
        builder = nil
        native?.delegate = nil
        collector?.delegate = nil
        // The phone journal persists the workout. Release the native builder without a second Health record.
        collector?.discardWorkout()
        native?.end()
    }
}

extension PhoneHealthKitWorkoutSession: HKWorkoutSessionDelegate {
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                          from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard session === workoutSession else { return }
            if toState == .ended || toState == .stopped { stop() }
            if toState == .running || toState == .paused { setPaused(desiredPause) }
        }
    }

    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        Task { @MainActor in
            if session === workoutSession { stop() }
        }
    }
}

extension PhoneHealthKitWorkoutSession: HKLiveWorkoutBuilderDelegate {
    nonisolated public func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated public func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder,
                                          didCollectDataOf collectedTypes: Set<HKSampleType>) {
        Task { @MainActor in
            guard builder === workoutBuilder, collectedTypes.contains(Self.energyType),
                  let calories = builder?.statistics(for: Self.energyType)?.sumQuantity()?.doubleValue(for: .kilocalorie()),
                  calories.isFinite, calories >= 0 else { return }
            onEnergyTotal?(Decimal(calories))
        }
    }
}
#endif
