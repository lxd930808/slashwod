#if os(iOS) || os(watchOS)
import Foundation
import HealthKit
import SlashWODWorkout
import SlashWODCore

@MainActor
public final class HealthKitMirrorChannel: NSObject, WorkoutMirrorChannel {
    public private(set) var isReachable = true
    public var onData: (@MainActor (Data) -> Void)?
    public var onDisconnect: (@MainActor () -> Void)?
    public let session: HKWorkoutSession
    public init(session: HKWorkoutSession, ownsDelegate: Bool) {
        self.session = session
        super.init()
        if ownsDelegate { session.delegate = self }
    }
    public func send(_ data: Data, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard isReachable else { completion(false); return }
        session.sendToRemoteWorkoutSession(data: data) { success, _ in
            Task { @MainActor in completion(success) }
        }
    }
    public func receive(_ data: [Data]) { for item in data { onData?(item) } }
    public func disconnect() { isReachable = false; onDisconnect?() }
}

extension HealthKitMirrorChannel: HKWorkoutSessionDelegate {
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                           from fromState: HKWorkoutSessionState, date: Date) {}
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        Task { @MainActor in self.disconnect() }
    }
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) {
        Task { @MainActor in self.receive(data) }
    }
    nonisolated public func workoutSession(_ workoutSession: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: (any Error)?) {
        Task { @MainActor in self.disconnect() }
    }
}

#if os(iOS)
/// Retained by App.init, before any scene appears, including background launch.
@MainActor
public final class PhoneWorkoutMirrorService {
    private let healthStore = HKHealthStore()
    public private(set) var channel: HealthKitMirrorChannel?
    public var onSession: (@MainActor (HealthKitMirrorChannel) -> Void)?
    public private(set) var binding: WorkoutMirrorBinding?
    private var coordinator: SyncCoordinator?
    private var receiver: SyncReceiver?
    /// T11 supplies its current session/version association; never infer it from an incoming packet.
    public func configure(coordinator: SyncCoordinator, receiver: SyncReceiver) {
        self.coordinator = coordinator; self.receiver = receiver
        if let channel { attach(channel) }
    }
    private func attach(_ channel: HealthKitMirrorChannel) {
        binding?.disconnect()
        guard let coordinator, let receiver else { return }
        let next = WorkoutMirrorBinding(wire: channel, coordinator: coordinator, receiver: receiver)
        binding = next
        next.beginPhoneHandshake()
    }
    public init() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        healthStore.workoutSessionMirroringStartHandler = { [weak self] session in
            Task { @MainActor in
                guard let self else { return }
                self.channel?.disconnect()
                let channel = HealthKitMirrorChannel(session: session, ownsDelegate: true)
                self.channel = channel
                self.attach(channel)
                self.onSession?(channel) // Every call gets a new transport/handshake; no instance reuse.
            }
        }
    }
}
#endif
#endif
