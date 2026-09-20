import Foundation
import SlashWODCore
import SlashWODWorkout

/// A deterministic test double. Native observations are explicitly injected, never device validation.
@MainActor
public final class FakeWorkoutDevice: WorkoutSessionDevice {
    public var eventHandler: (@MainActor (WorkoutDeviceEvent) -> Void)?
    public var permission: WorkoutAuthorization = .available
    public var authorizationResult: WorkoutAuthorization = .available
    public var nextFailure: WorkoutDeviceError?
    public var proof: WorkoutEvidence?
    public var recoveredProof: WorkoutEvidence?
    public var recoveryError: WorkoutDeviceError?
    public var locked = false
    public var holdNextEffect = false
    private var held: (Date, CheckedContinuation<Date, any Error>)?
    private var holdObserver: CheckedContinuation<Void, Never>?
    public func waitForHeldEffect() async {
        if held != nil { return }
        await withCheckedContinuation { holdObserver = $0 }
    }
    public func completeHeldEffect() {
        guard let held else { return }
        self.held = nil; held.1.resume(returning: held.0)
    }
    public private(set) var effects: [WorkoutEffect] = []
    public private(set) var authorizationRequests = 0
    public private(set) var recoveryCalls = 0
    public private(set) var mirroringCalls = 0
    public private(set) var abandonCalls = 0
    public private(set) var endCleanupCalls = 0
    public init() {}
    public func authorization() -> WorkoutAuthorization { permission }
    public func requestAuthorization() async throws -> WorkoutAuthorization {
        if permission == .workoutWriteNotDetermined { authorizationRequests += 1; permission = authorizationResult }
        return permission
    }
    public func perform(_ effect: WorkoutEffect, at date: Date) async throws -> Date {
        if case .begin = effect, permission != .available { throw WorkoutDeviceError.authorization(permission) }
        effects.append(effect)
        if let error = nextFailure { nextFailure = nil; throw error }
        if holdNextEffect {
            holdNextEffect = false
            return try await withCheckedThrowingContinuation { continuation in
                held = (date, continuation)
                holdObserver?.resume(); holdObserver = nil
            }
        }
        return date
    }
    public func evidence(for state: TrainingSessionState, at date: Date) -> WorkoutEvidence? { proof }
    public func recover(matching state: TrainingSessionState, at date: Date) async throws -> WorkoutEvidence? {
        recoveryCalls += 1
        if let recoveryError { throw recoveryError }
        return recoveredProof
    }
    public func startMirroring() async throws { mirroringCalls += 1 }
    public func endConfirmedSession() { endCleanupCalls += 1 }
    public func abandon() { abandonCalls += 1 }
    public func emit(_ event: WorkoutDeviceEvent) { eventHandler?(event) }
    public func query() { if locked { emit(.queryFailed(.databaseLocked)) } }
}

@MainActor
public final class FakeWorkoutMirrorChannel: WorkoutMirrorChannel {
    public var isReachable = true
    public var onData: (@MainActor (Data) -> Void)?
    public var onDisconnect: (@MainActor () -> Void)?
    public private(set) var submitted: [Data] = []
    public var sendSuccess = true
    public init() {}
    public func send(_ data: Data, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        submitted.append(data); completion(sendSuccess)
    }
    public func deliver(_ data: Data) { onData?(data) }
    public func disconnect() { isReachable = false; onDisconnect?() }
}
