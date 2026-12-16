import Foundation
import SlashWODCore
import Testing

// 全部为虚构课表；固定 UTC 2026-09-20 18:00，不读取系统时间或生成随机身份。
enum SessionFixture {
    static let base = Date(timeIntervalSince1970: 1_789_927_200)
    static func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
    static let secondID = SessionID(UUID(uuidString: "00000000-0000-0000-0000-000000000099")!)
    static func plan(parts: [TrainingPart] = TrainingPart.allCases,
                     sync: PlanSyncStatus = .acknowledged(version: Fixture.version)) throws -> ConfirmedPlan {
        func section(_ part: TrainingPart) -> TrainingSection {
            TrainingSection(text: parts.contains(part) ? "虚构训练内容" : " \n\t", unitStatus: .unspecified)
        }
        return try ConfirmedPlan(id: Fixture.planID, version: Fixture.version, enteredOn: Fixture.day,
            content: TrainingContent(strengthAndSkill: section(.strengthAndSkill), wod: section(.wod),
                                     conditioning: section(.conditioning)),
            watchSync: sync, recommendations: Fixture.recommendations)
    }
}

struct SessionDriver {
    var state: TrainingSessionState
    init(plan: ConfirmedPlan? = try! SessionFixture.plan()) { state = TrainingSessionState(plan: plan) }

    @discardableResult
    mutating func event(_ event: SessionEvent, _ seconds: Double) throws -> SessionTransition {
        let old = state
        let result = try TrainingSessionStateMachine.reduce(state, event: event, at: SessionFixture.at(seconds))
        // 每次转换都核对显式变更可重建新分段列表。
        let kept = old.closedSegments.count - result.segments.removed.count
        #expect(Array(old.closedSegments.dropFirst(kept)) == result.segments.removed)
        #expect(Array(old.closedSegments.prefix(kept)) + result.segments.appended == result.state.closedSegments)
        #expect(result.segments.previousOpen == old.openSegment)
        #expect(result.segments.currentOpen == result.state.openSegment)
        state = result.state
        try assertTimeline()
        return result
    }

    @discardableResult
    mutating func command(_ command: SessionAction, _ seconds: Double,
                          source: SessionControlSource = .watch) throws -> SessionTransition {
        try event(.command(command, source: source), seconds)
    }

    mutating func start(_ seconds: Double = 0, id: SessionID = Fixture.session) throws {
        try command(.start(id: id, authorization: .ready), seconds)
    }

    mutating func end(_ request: Double, _ confirm: Double) throws -> SessionCompletion {
        try command(.requestEnd, request)
        try command(.confirmEnd, confirm)
        return try #require(state.completion)
    }

    func rejects(_ event: SessionEvent, _ seconds: Double, _ reason: SessionRejection) {
        #expect(throws: reason) {
            try TrainingSessionStateMachine.reduce(state, event: event, at: SessionFixture.at(seconds))
        }
    }

    func rejects(_ command: SessionAction, _ seconds: Double, _ reason: SessionRejection,
                 source: SessionControlSource = .watch) {
        rejects(.command(command, source: source), seconds, reason)
    }

    func assertTimeline() throws {
        guard let start = state.startedAt, let end = state.reliableThrough else { return }
        let segments = try state.recordedSegments()
        let pauses = try state.recordedPauses()
        if end > start {
            #expect(segments.first?.interval.start == start)
            #expect(segments.last?.interval.end == end)
        }
        for (a, b) in zip(segments, segments.dropFirst()) {
            #expect(a.interval.end == b.interval.start)
            if b.kind == .transition {
                #expect(a.kind == .active && a.part == b.part && a.stageID == b.stageID)
            } else {
                #expect(TrainingPart.allCases.firstIndex(of: a.part)! < TrainingPart.allCases.firstIndex(of: b.part)!)
            }
        }
        #expect(pauses.allSatisfy { $0.interval.start >= start && $0.interval.end <= end })
        if let completion = state.completion {
            // 真正调用冻结契约，不能用状态机自己的检查代替领域校验。
            let record = try completion.makeRecord(heartRate: HeartRateSeries(samples: [], gaps: []),
                activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
                notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil),
                localSave: .notSaved, phoneSync: .notRequested)
            #expect(record.segments == segments)
            #expect(record.pauses == pauses)
            #expect(record.startSnapshot == state.snapshot)
        }
    }
}
