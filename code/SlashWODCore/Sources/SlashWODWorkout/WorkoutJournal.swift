import Foundation
import SlashWODCore

/// 已接纳 T03 输入的存储／传输表示，不另建一套状态表示。
/// 解码始终重放原状态转换器；不修改 Domain 或 Session 的 Codable 契约。
public enum WorkoutInput: Codable, Equatable, Sendable {
    case select(TrainingPart), start(SessionID), advance(TrainingPart), undo, pause, resume
    case countRound, undoLastRound
    case requestEnd, cancelEnd, end, checkpoint, interrupted, recoveryFailed, recovered

    func event(in state: TrainingSessionState) throws -> SessionEvent {
        switch self {
        case .select(let part): .command(.selectStart(part), source: .watch)
        case .start(let id): .command(.start(id: id, authorization: .ready), source: .watch)
        case .advance(let part): .command(.advance(to: part), source: .watch)
        case .undo: .command(.undoLastSwitch, source: .watch)
        case .countRound: .command(.countRound, source: .watch)
        case .undoLastRound: .command(.undoLastRound, source: .watch)
        case .pause: .command(.pause, source: .watch)
        case .resume: .command(.resume, source: .watch)
        case .requestEnd: .command(.requestEnd, source: .watch)
        case .cancelEnd: .command(.cancelEnd, source: .watch)
        case .end: .command(.confirmEnd, source: .watch)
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
    public internal(set) var entries: [WorkoutJournalEntry] = []
    /// 在系统操作前写入；崩溃后不得重放结果未确认的操作。
    public internal(set) var pending: WorkoutJournalEntry?
    public internal(set) var heartRate: [HeartRateSample] = []
    public internal(set) var gaps: [HeartRateGap] = []
    public internal(set) var energy: [WorkoutEnergySample] = []
    public internal(set) var energyTotal: WorkoutEnergyTotal?

    public init(plan: ConfirmedPlan) { version = 1; self.plan = plan }

    /// 只换未开练日志的建议附件，保留用户已选择的起始部分。
    public func updatingPreparedPlan(_ value: ConfirmedPlan) throws -> WorkoutJournal {
        guard pending == nil, try replay().phase == .ready,
              plan.id == value.id, plan.version == value.version,
              plan.content == value.content, plan.enteredOn == value.enteredOn,
              value.watchSync == .acknowledged(version: value.version) else { throw WorkoutDeviceError.identityMismatch }
        var next = WorkoutJournal(plan: value)
        next.entries = entries
        return next
    }

    public func replay() throws -> TrainingSessionState {
        guard version == 1 else { throw WorkoutDeviceError.invalidJournal }
        var state = TrainingSessionState(plan: plan)
        for entry in entries {
            state = try TrainingSessionStateMachine.reduce(state, event: entry.input.event(in: state), at: entry.date).state
        }
        return state
    }

    mutating func append(_ input: WorkoutInput, at date: Date, state: TrainingSessionState) throws -> TrainingSessionState {
        let next = try TrainingSessionStateMachine.reduce(state, event: input.event(in: state), at: date).state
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
