import Foundation
import SlashWODCore
import SlashWODSyncTestSupport
import SlashWODPersistenceTestSupport
import Testing

enum SyncFixture {
    static func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }
    static func id(_ n: Int) -> MessageID { MessageID(uuid(n)) }
    static let session = SessionID(uuid(1))
    static let version = PlanVersionID(uuid(2))
    static let instance = uuid(3)
    static let secondInstance = uuid(4)
    static func at(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_789_927_200 + n) }
    static func plan(version: PlanVersionID = version) throws -> ConfirmedPlan {
        let text = TrainingSection(text: "虚构课表", unitStatus: .unspecified)
        return try ConfirmedPlan(id: PlanID(uuid(5)), version: version,
            enteredOn: CalendarDay(year: 2026, month: 9, day: 20),
            content: TrainingContent(strengthAndSkill: text, wod: text, conditioning: text),
            watchSync: .notRequested,
            recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested))
    }
    static func acknowledgedPlan() throws -> ConfirmedPlan {
        let p = try plan()
        return try ConfirmedPlan(id: p.id, version: p.version, enteredOn: p.enteredOn, content: p.content,
                                 watchSync: .acknowledged(version: p.version), recommendations: p.recommendations)
    }
    static func activeState() throws -> TrainingSessionState {
        try TrainingSessionStateMachine.reduce(TrainingSessionState(plan: acknowledgedPlan()),
            event: .command(.start(id: session, authorization: .ready), source: .watch), at: at(0)).state
    }
    static func packet(id: Int, command: SessionCommand = .pause, sequence: UInt64 = 1,
                       instance: UUID = instance, session: SessionID = session,
                       version: PlanVersionID = version) throws -> SyncPacket {
        SyncPacket(channel: .mirror(instance: instance), sequence: sequence,
            message: try DeviceMessage(id: self.id(id), sessionID: session, planVersion: version, payload: .command(command)))
    }
    static func reply(_ packet: SyncPacket, result: CommandReceipt = .applied,
                      replyTo: MessageID? = nil, version: PlanVersionID? = nil,
                      session: SessionID? = nil, channel: SyncChannel? = nil,
                      sequence: UInt64? = nil) throws -> SyncPacket {
        SyncPacket(channel: channel ?? packet.channel, sequence: sequence ?? packet.sequence,
            message: try DeviceMessage(id: id(900), sessionID: session ?? packet.message.sessionID,
                planVersion: version ?? packet.message.planVersion,
                payload: .receipt(replyTo: replyTo ?? packet.message.id, result: result)))
    }
}

@MainActor
final class SyncRig {
    let preparation = DeterministicSyncTransport(channel: .preparation)
    let mirror = DeterministicSyncTransport(channel: .mirror(instance: SyncFixture.instance))
    let planStore = FaultInjectingDocumentStore(disk: .init())
    let commandStore = FaultInjectingDocumentStore(disk: .init())
    let sender: SyncCoordinator
    let planReceiver: SyncReceiver
    var commandReceiver: SyncReceiver
    var state: TrainingSessionState
    var applied: [SessionCommand] = []
    var time: Double = 10

    init() throws {
        state = try SyncFixture.activeState()
        sender = try SyncCoordinator(plan: SyncFixture.plan(), sessionID: SyncFixture.session, preparation: preparation)
        planReceiver = try SyncReceiver(channel: .preparation, sessionID: SyncFixture.session,
            planVersion: SyncFixture.version, store: planStore)
        commandReceiver = try SyncReceiver(channel: mirror.channel, sessionID: SyncFixture.session,
            planVersion: SyncFixture.version, store: commandStore)
        preparation.receiver = { [weak self] packet in
            guard let self else { return nil }
            return try await planReceiver.receive(packet) { _ in Issue.record("课表不得进入命令执行器"); return nil }
        }
        wire(mirror)
    }

    func wire(_ transport: DeterministicSyncTransport) {
        transport.receiver = { [weak self] packet in
            guard let self else { return nil }
            return try await commandReceiver.receive(packet) { [self] command in apply(command) }
        }
    }

    func connect() throws {
        try sender.attachMirror(mirror)
        try sender.alignMirror(instance: SyncFixture.instance, state: state)
        try commandReceiver.alignMirror(instance: SyncFixture.instance, sessionID: SyncFixture.session,
                                        planVersion: SyncFixture.version)
    }

    func apply(_ command: SessionCommand) -> CommandReceipt {
        time += 1
        var next = state
        do {
            let action: SessionAction
            switch command {
            case .pause: action = .pause
            case .resume: action = .resume
            case .advance(let part): action = .advance(to: part)
            case .undoLastAdvance: action = .undoLastSwitch
            case .countRound: action = .countRound
            case .undoLastRound: action = .undoLastRound
            case .finishStage: action = .finishCurrentStageAndEnterTransition
            case .startNextStage: action = .startNextActiveSegment
            case .start: return .rejected(.explained("手机开始由 T07 真机门禁控制"))
            case .confirmEnd:
                // 已在操作端确认的传输命令；在同一次纯转换中映射 T03 两步入口。
                if !next.endConfirmationPending {
                    next = try TrainingSessionStateMachine.reduce(next,
                        event: .command(.requestEnd, source: .phone(watchReachable: true)), at: SyncFixture.at(time)).state
                }
                action = .confirmEnd
            }
            next = try TrainingSessionStateMachine.reduce(next,
                event: .command(action, source: .phone(watchReachable: true)), at: SyncFixture.at(time)).state
            state = next
            applied.append(command)
            return .applied
        } catch { return .rejected(.explained(String(describing: error))) }
    }
}
