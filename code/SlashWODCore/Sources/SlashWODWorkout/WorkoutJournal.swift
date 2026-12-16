import Foundation
import SlashWODCore

/// 已接纳 T03 输入的存储／传输表示，不另建一套状态表示。
/// 解码始终重放原状态转换器；不修改 Domain 或 Session 的 Codable 契约。
public enum WorkoutInput: Codable, Equatable, Sendable {
    case select(TrainingPart), start(SessionID, checkIn: PreWorkoutCheckIn? = nil), advance(TrainingPart), undo, pause, resume
    case selectStage(String), advanceStage(String)
    case finishCurrentStageAndEnterTransition(heartRate: HeartRateSample? = nil)
    case resumeFromTransition(to: TrainingPart), startNextActiveSegment
    case plateStep(PlateCommand)
    case countRound, undoLastRound, completeStrengthSet
    case requestEnd, cancelEnd, end, checkpoint, interrupted, recoveryFailed, recovered

    var requiresDurableProgress: Bool {
        if case .plateStep = self { return true }
        return self == .completeStrengthSet
    }

    func event(in state: TrainingSessionState, source: SessionControlSource = .watch) throws -> SessionEvent {
        switch self {
        case .select(let part): .command(.selectStart(part), source: source)
        case .start(let id, let checkIn): .command(.start(id: id, authorization: .ready, checkIn: checkIn), source: source)
        case .advance(let part): .command(.advance(to: part), source: source)
        case .selectStage(let id): .command(.selectStartStage(id), source: source)
        case .advanceStage(let id): .command(.advanceStage(id), source: source)
        case .finishCurrentStageAndEnterTransition: .command(.finishCurrentStageAndEnterTransition, source: source)
        case .resumeFromTransition(let part): .command(.resumeFromTransition(to: part), source: source)
        case .startNextActiveSegment: .command(.startNextActiveSegment, source: source)
        case .undo: .command(.undoLastSwitch, source: source)
        case .plateStep(let step): .command(.plateStep(step), source: source)
        case .completeStrengthSet: .command(.completeStrengthSet, source: source)
        case .countRound: .command(.countRound, source: source)
        case .undoLastRound: .command(.undoLastRound, source: source)
        case .pause: .command(.pause, source: source)
        case .resume: .command(.resume, source: source)
        case .requestEnd: .command(.requestEnd, source: source)
        case .cancelEnd: .command(.cancelEnd, source: source)
        case .end: .command(.confirmEnd, source: source)
        case .checkpoint: .checkpoint
        case .interrupted: .interruptionDetected(evidence: .appLastKnownOnly)
        case .recoveryFailed: .recoveryFailed
        case .recovered:
            if let id = state.id, let version = state.snapshot?.planVersion {
                .recover(id: id, planVersion: version, timing: state.timing)
            } else { throw WorkoutDeviceError.invalidJournal }
        }
    }
}

public struct WorkoutJournalEntry: Codable, Equatable, Sendable {
    public let input: WorkoutInput
    public let date: Date
}

public struct WorkoutJournal: Codable, Equatable, Sendable {
    public let version: Int
    public let plan: ConfirmedPlan
    public let phoneSolo: Bool?
    public internal(set) var heartRateSource: HeartRateSourceMetadata?
    var controlSource: SessionControlSource { phoneSolo == true ? .phoneSolo : .watch }
    public internal(set) var entries: [WorkoutJournalEntry] = []
    /// 在系统操作前写入；崩溃后不得重放结果未确认的操作。
    public internal(set) var pending: WorkoutJournalEntry?
    public internal(set) var heartRate: [HeartRateSample] = []
    public internal(set) var gaps: [HeartRateGap] = []
    public internal(set) var energy: [WorkoutEnergySample] = []
    public internal(set) var energyTotal: WorkoutEnergyTotal?

    public init(plan: ConfirmedPlan, phoneSolo: Bool = false) {
        version = 1; self.plan = plan; self.phoneSolo = phoneSolo ? true : nil
    }

    /// 只换未开练日志的建议附件，保留用户已选择的起始部分。
    public func updatingPreparedPlan(_ value: ConfirmedPlan) throws -> WorkoutJournal {
        guard pending == nil, try replay().phase == .ready,
              plan.id == value.id, plan.version == value.version,
              plan.content == value.content, plan.enteredOn == value.enteredOn, plan.isFreeWorkout == value.isFreeWorkout,
              value.watchSync == .acknowledged(version: value.version) else { throw WorkoutDeviceError.identityMismatch }
        var next = WorkoutJournal(plan: value, phoneSolo: phoneSolo == true)
        next.entries = entries
        return next
    }

    public func replay() throws -> TrainingSessionState {
        guard version == 1 else { throw WorkoutDeviceError.invalidJournal }
        var state = TrainingSessionState(plan: plan)
        for entry in entries {
            state = try TrainingSessionStateMachine.reduce(state, event: entry.input.event(in: state, source: controlSource), at: entry.date).state
        }
        return state
    }

    mutating func append(_ input: WorkoutInput, at date: Date, state: TrainingSessionState) throws -> TrainingSessionState {
        let next = try TrainingSessionStateMachine.reduce(state, event: input.event(in: state, source: controlSource), at: date).state
        if input == .checkpoint, entries.last?.input == .checkpoint { entries.removeLast() }
        entries.append(WorkoutJournalEntry(input: input, date: date))
        pending = nil
        return next
    }
}

/// 使用独立文档槽，不与 T05 训练数据或 T06 收件箱共用。
@MainActor
public final class WorkoutJournalStore {
    private let store: any PersistenceDocumentStore
    private var raw: Data?
    public init(store: any PersistenceDocumentStore) throws { self.store = store; raw = try store.read() }
    public func load() throws -> WorkoutJournal? {
        guard let raw else { return nil }
        let journal = try JSONDecoder().decode(WorkoutJournal.self, from: raw)
        _ = try journal.replay()
        return journal
    }
    public func save(_ journal: WorkoutJournal) throws {
        let next = try JSONEncoder().encode(journal)
        try store.replace(with: next, expecting: raw)
        raw = next
    }
}
