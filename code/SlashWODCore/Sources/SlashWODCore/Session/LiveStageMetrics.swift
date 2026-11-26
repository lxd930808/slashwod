import Foundation

/// 时间均为当前阶段扣除主动暂停后的秒数。
public struct LiveStageTimer: Equatable, Sendable {
    public enum Interval: Equatable, Sendable {
        case work, rest
    }

    public enum Cue: Equatable, Sendable {
        case finalCountdown(Int), capWarning, intervalStart(Int), tabataRest(Int), finished
    }

    public struct Feedback: Equatable, Sendable {
        public let elapsed: TimeInterval
        public let cue: Cue
    }

    public let elapsed: TimeInterval
    public let remainingSeconds: TimeInterval?
    public let progress: Double?
    public let round: Int?
    public let rounds: Int?
    public let interval: Interval?
    public let isFinished: Bool
    /// 截至当前时刻最后一个提醒点。调用端跨过该点时只播放一次。
    public let latestFeedback: Feedback?

    public init(spec: StageTimerSpec, elapsed: TimeInterval) {
        let time = elapsed.isFinite ? max(0, elapsed) : 0
        self.elapsed = time
        var duration: TimeInterval?
        var remaining: TimeInterval?
        var round: Int?
        var rounds: Int?
        var interval: Interval?
        var feedback: Feedback?

        switch spec {
        case .amrap(let minutes) where minutes > 0:
            let limit = Double(minutes) * 60
            duration = limit
            remaining = limit - time
            if time >= limit - 10 && time < limit {
                let seconds = Int(ceil(limit - time))
                feedback = Feedback(elapsed: limit - Double(seconds), cue: .finalCountdown(seconds))
            }
        case .forTime(let minutes?) where minutes > 0:
            let limit = Double(minutes) * 60
            duration = limit
            remaining = limit - time
            if time >= limit - 10 && time < limit {
                feedback = Feedback(elapsed: limit - 10, cue: .capWarning)
            }
        case .emom(let seconds, let count) where seconds > 0 && count > 0:
            let length = Double(seconds)
            let limit = length * Double(count)
            duration = limit
            rounds = count
            let index = Self.roundIndex(time, length: length, count: count)
            round = index + 1
            let start = Double(index) * length
            remaining = time < limit ? start + length - time : 0
            feedback = Feedback(elapsed: start, cue: .intervalStart(index + 1))
        case .tabata(let work, let rest, let count) where work > 0 && rest >= 0 && count > 0:
            let length = Double(work) + Double(rest)
            let limit = length * Double(count)
            duration = limit
            rounds = count
            let index = Self.roundIndex(time, length: length, count: count)
            round = index + 1
            let start = Double(index) * length
            let isWork = time < start + Double(work)
            if time < limit {
                interval = isWork ? .work : .rest
                remaining = (isWork ? start + Double(work) : start + length) - time
                feedback = isWork
                    ? Feedback(elapsed: start, cue: .intervalStart(index + 1))
                    : Feedback(elapsed: start + Double(work), cue: .tabataRest(index + 1))
            } else { remaining = 0 }
        case .restCountdown(let seconds) where seconds > 0:
            duration = Double(seconds)
            remaining = Double(seconds) - time
        default:
            break
        }

        isFinished = duration.map { time >= $0 } ?? false
        self.remainingSeconds = remaining.map { ceil(max(0, $0)) }
        self.progress = duration.map { min(1, time / $0) }
        self.round = round
        self.rounds = rounds
        self.interval = interval
        latestFeedback = isFinished ? duration.map { Feedback(elapsed: $0, cue: .finished) } : feedback
    }

    /// 延迟唤醒不回放旧提醒，也不在重复检查相同时间时重复震动。
    public func feedback(after previous: TimeInterval?, tolerance: TimeInterval = 1.5) -> Cue? {
        guard let latestFeedback, elapsed - latestFeedback.elapsed <= tolerance,
              latestFeedback.elapsed > (previous ?? -.infinity) else { return nil }
        return latestFeedback.cue
    }

    private static func roundIndex(_ time: TimeInterval, length: TimeInterval, count: Int) -> Int {
        min(count - 1, Int(exactly: (time / length).rounded(.down)) ?? (count - 1))
    }
}

public struct LiveLapSplit: Equatable, Sendable {
    public let seconds: TimeInterval
    public let delta: TimeInterval?

    public init?(rounds: [TrainingRound], segment: OpenSessionSegment, through end: Date, pauses: [ActivePause]) {
        let last = rounds.reversed().lazy.filter {
            $0.part == segment.part && $0.stageID == segment.stageID
                && $0.timestamp >= segment.startedAt && $0.timestamp <= end
        }.prefix(3).map(\.timestamp)
        guard let finish = last.first else { return nil }
        let start = last.dropFirst().first ?? segment.startedAt
        seconds = Self.activeSeconds(from: start, through: finish, pauses: pauses)
        delta = last.count >= 2
            ? seconds - Self.activeSeconds(from: last.dropFirst(2).first ?? segment.startedAt, through: start, pauses: pauses)
            : nil
    }

    static func activeSeconds(from start: Date, through end: Date, pauses: [ActivePause]) -> TimeInterval {
        guard let interval = try? RecordedInterval(start: start, end: end) else { return 0 }
        return TimedSegment(part: .wod, interval: interval).totalDuration(excluding: pauses)
    }
}

public enum LiveHeartRateZone: Int, CaseIterable, Sendable {
    case one = 1, two, three, four, five

    public static let fallbackMaximum = 190.0

    public init?(bpm: Double?, maximum: HeartRateValue?) {
        guard let bpm, bpm.isFinite, bpm > 0 else { return nil }
        let ratio = bpm / (maximum?.value ?? Self.fallbackMaximum)
        switch ratio {
        case 0.9...: self = .five
        case 0.8...: self = .four
        case 0.7...: self = .three
        case 0.6...: self = .two
        default: self = .one
        }
    }

    public var label: String {
        switch self {
        case .one: "Z1 热身"
        case .two: "Z2 燃脂"
        case .three: "Z3 有氧"
        case .four: "Z4 无氧"
        case .five: "Z5 极限"
        }
    }

    public var color: SlashWODColor {
        switch self {
        case .one: .watchText
        case .two: .confirmed
        case .three: .attention
        case .four: .accent
        case .five: .heartRatePeak
        }
    }

    public static func reference(profile: PersonalProfile, records: [TrainingRecord], at date: Date, calendar: Calendar) -> HeartRateValue? {
        HeartRateLoad.maximum(profile: profile, records: records, at: date, calendar: calendar)?.value
            ?? HeartRateLoad.reliablePeak(records).flatMap {
                $0 > fallbackMaximum ? try? HeartRateValue($0) : nil
            }
    }
}

public enum LiveFocusMode: Equatable, Sendable {
    case wod, strength, free

    public init(isFreeWorkout: Bool, part: TrainingPart?, timer: StageTimerSpec) {
        if isFreeWorkout { self = .free }
        else if part == .strengthAndSkill && timer.kind != .amrap && timer.kind != .forTime { self = .strength }
        else { self = .wod }
    }
}

/// 组完成走独立的日志命令。定时赛制的组号由开表时刻决定。
public struct LiveStrengthSets: Equatable, Sendable {
    public let number: Int
    public let total: Int?
    public let rest: LiveStageTimer?
    public let canComplete: Bool
    public let resting: Bool

    init(spec: StageTimerSpec, timer: LiveStageTimer, lastCompletion: TimeInterval?, completedCount: Int,
         plannedCount: Int?) {
        if spec.kind == .emom, let round = timer.round {
            number = round
            total = timer.rounds
            let completedThisInterval = lastCompletion.map {
                LiveStageTimer(spec: spec, elapsed: $0).round == round
            } ?? false
            rest = nil
            canComplete = !timer.isFinished && !completedThisInterval
            resting = !timer.isFinished && completedThisInterval
        } else {
            total = plannedCount
            let preset: StageTimerSpec
            if case .restCountdown(let seconds) = spec, seconds > 0 { preset = spec }
            else { preset = .restCountdown(seconds: 90) }
            rest = lastCompletion.map { LiveStageTimer(spec: preset, elapsed: timer.elapsed - $0) }
            resting = rest?.isFinished == false
            number = min(resting ? completedCount : completedCount + 1, plannedCount ?? .max)
            canComplete = !resting && completedCount < (plannedCount ?? .max)
        }
    }

    /// 只识别阶段行首的明确组数。存在多个处方时保留开放组数。
    static func plannedCount(in text: String?) -> Int? {
        guard let text else { return nil }
        let matches = text.matches(of: /(?im)^\h*([1-9][0-9]*)\h*(?:组|sets?\b|[x×*]\h*[1-9][0-9]*\b)/)
        guard matches.count == 1, let match = matches.first else { return nil }
        return Int(match.output.1)
    }
}

/// 跟随可靠检查点。暂停冻结游标，恢复旧会话和撤销切段时跳过旧触感。
public struct LiveStageFeedbackCursor: Sendable {
    private var stageStart: Date?
    private var elapsed: TimeInterval?
    private var restElapsed: TimeInterval?

    public init() {}

    public mutating func update(using state: TrainingSessionState, canPlay: Bool) -> LiveStageTimer.Cue? {
        guard state.phase == .active, let open = state.openSegment, let timer = state.liveStageTimer else {
            self = Self()
            return nil
        }
        guard canPlay else {
            self = Self()
            return nil
        }
        guard state.timing == .running else { return nil }
        let rest = state.liveStrengthSets?.rest
        let sameStage = stageStart == open.startedAt
        defer {
            stageStart = open.startedAt
            elapsed = timer.elapsed
            restElapsed = rest?.elapsed
        }
        if sameStage {
            if let restCue = rest?.feedback(after: restElapsed) { return restCue }
            if state.liveFocusMode == .strength && state.liveTimerSpec.kind == .restCountdown { return nil }
            return timer.feedback(after: elapsed)
        }
        return timer.elapsed == 0 ? timer.feedback(after: nil) : nil
    }
}
