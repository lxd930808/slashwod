import Foundation
import SlashWODCore

public struct PhoneWorkoutActivitySnapshot: Codable, Hashable, Sendable {
    public enum Clock: Codable, Hashable, Sendable {
        case countUp(from: Date)
        case countDown(from: Date, until: Date)
        case frozen(seconds: Int)
    }

    public let sessionID: SessionID
    public let stageTitle: String
    public let format: String
    public let clock: Clock
    public let rounds: Int
    public let bpm: Int?
    public let paused: Bool
    public let synchronized: Bool

    public init?(state: TrainingSessionState, bpm: Double?, synchronized: Bool = true) {
        guard state.phase == .active, let id = state.id, let open = state.openSegment,
              let through = state.reliableThrough else { return nil }
        sessionID = id
        stageTitle = open.kind == .transition ? "阶段过渡"
            : state.currentStage?.title ?? (state.isFreeWorkout ? "Segment \(open.stageID ?? "1")" : "训练中")
        let spec = open.kind == .active ? state.liveTimerSpec : .free
        format = spec.workoutLabel
        rounds = state.currentRoundCount
        self.bpm = bpm.flatMap { Int(exactly: $0.rounded()) }
        paused = state.timing == .paused
        self.synchronized = synchronized

        let end = min(through, state.pauseStartedAt ?? through)
        let elapsed = max(0, end.timeIntervalSince(open.startedAt))
            - state.pauses.reduce(0) { total, pause in
                total + max(0, min(end, pause.interval.end).timeIntervalSince(max(open.startedAt, pause.interval.start)))
            }
        let timer = LiveStageTimer(spec: spec, elapsed: elapsed)
        let base = end.addingTimeInterval(-timer.elapsed)
        if paused || !synchronized || timer.isFinished {
            clock = .frozen(seconds: Int(exactly: (timer.remainingSeconds ?? timer.elapsed).rounded(.down)) ?? 0)
        } else if let remaining = timer.remainingSeconds {
            // The exact boundary stays stable between snapshots, including subsecond checkpoints.
            let limit = spec.currentTimerBoundary(at: timer.elapsed)
            clock = .countDown(from: base, until: limit.map { base.addingTimeInterval($0) } ?? end.addingTimeInterval(remaining))
        } else {
            clock = .countUp(from: base)
        }
    }
}

public extension StageTimerSpec {
    var workoutLabel: String {
        switch self {
        case .amrap(let minutes): "\(minutes) min AMRAP"
        case .forTime(let cap): cap.map { "For Time · \($0) min Cap" } ?? "For Time"
        case .emom(let seconds, let rounds): "\(seconds == 60 ? "EMOM" : seconds == 120 ? "E2MOM" : "EMOM \(seconds)s") × \(rounds)"
        case .tabata: "Tabata"
        case .restCountdown: "休息倒计时"
        case .free: "正计时"
        }
    }

    fileprivate func currentTimerBoundary(at elapsed: TimeInterval) -> TimeInterval? {
        switch self {
        case .amrap(let minutes), .forTime(.some(let minutes)): Double(minutes) * 60
        case .emom(let seconds, _) where seconds > 0:
            (floor(elapsed / Double(seconds)) + 1) * Double(seconds)
        case .tabata(let work, let rest, _) where work > 0 && rest >= 0:
            tabataBoundary(elapsed: elapsed, work: Double(work), rest: Double(rest))
        case .restCountdown(let seconds): Double(seconds)
        default: nil
        }
    }

    private func tabataBoundary(elapsed: TimeInterval, work: Double, rest: Double) -> TimeInterval {
        let start = floor(elapsed / (work + rest)) * (work + rest)
        return start + (elapsed - start < work ? work : work + rest)
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

public struct SlashWODWorkoutAttributes: ActivityAttributes {
    public typealias ContentState = PhoneWorkoutActivitySnapshot
    public let sessionID: SessionID

    public init(sessionID: SessionID) { self.sessionID = sessionID }
}
#endif
