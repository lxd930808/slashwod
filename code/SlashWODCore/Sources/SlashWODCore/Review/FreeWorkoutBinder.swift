import Foundation

public enum FreeWorkoutBinder {
    private static let unmappedPrefix = "free-unmapped:"

    public static func formalStages(in content: TrainingContent) -> [WorkoutStage] {
        content.effectiveStages.filter {
            !$0.isWarmup && $0.partRole != nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    public static func alignSegments(record: TrainingRecord, plan: ConfirmedPlan, swapped: Bool = false) throws -> TrainingRecord {
        guard !plan.isFreeWorkout else { throw ContractError.invalidValue("cannot bind a free workout as a course") }
        let snapshot = TrainingStartSnapshot(planID: plan.id, planVersion: plan.version, enteredOn: plan.enteredOn,
            content: plan.content, recommendations: plan.recommendations, whiteboardImages: plan.whiteboardImages,
            boxReference: plan.boxReference, preWorkoutCheckIn: record.startSnapshot.preWorkoutCheckIn)
        return try alignSegments(record: record, snapshot: snapshot, swapped: swapped)
    }

    public static func isUnmapped(_ stageID: String?) -> Bool { stageID?.hasPrefix(unmappedPrefix) == true }

    static func alignSegments(record: TrainingRecord, snapshot: TrainingStartSnapshot, swapped: Bool) throws -> TrainingRecord {
        var targets = formalStages(in: snapshot.content)
        guard record.isFreeWorkout, !snapshot.isFreeWorkout, !targets.isEmpty,
              Set(targets.map(\.id)).count == targets.count,
              targets.allSatisfy({ !$0.id.isEmpty && !isUnmapped($0.id) }),
              record.segments.contains(where: { $0.kind == .active }) else {
            throw ContractError.invalidValue("free workout or formal course is unavailable")
        }
        if swapped, targets.count > 1 { targets.swapAt(0, 1) }
        var activeIndex = 0
        let segments = record.segments.map { segment -> TimedSegment in
            guard segment.kind == .active else { return segment }
            defer { activeIndex += 1 }
            let target = activeIndex < targets.count ? targets[activeIndex] : nil
            return TimedSegment(part: target?.partRole ?? segment.part, interval: segment.interval,
                stageID: target?.id ?? "\(unmappedPrefix)\(activeIndex)")
        }
        let rounds = record.rounds?.map { round -> TrainingRound in
            let matches = record.segments.indices.filter { index in
                let segment = record.segments[index]
                return segment.kind == .active && segment.part == round.part
                    && (round.stageID == nil || round.stageID == segment.stageID)
                    && round.timestamp >= segment.interval.start && round.timestamp <= segment.interval.end
            }
            // 同一边界优先使用刚结束的段，带来源 stageID 的点仍以来源为准。
            if let index = matches.first {
                return TrainingRound(part: segments[index].part, timestamp: round.timestamp, stageID: segments[index].stageID)
            }
            // 刚切段便打点并在同一时刻结束，没有正时长可映射。
            let target = activeIndex < targets.count ? targets[activeIndex] : nil
            return TrainingRound(part: target?.partRole ?? round.part, timestamp: round.timestamp,
                stageID: target?.id ?? "\(unmappedPrefix)\(activeIndex)")
        }
        let newImages = snapshot.whiteboardImages.filter { !record.whiteboardImages.contains($0) }
        return try TrainingRecord(id: record.id, startedAt: record.startedAt, conclusion: record.conclusion,
            segments: segments, pauses: record.pauses, heartRate: record.heartRate, activeEnergy: record.activeEnergy,
            startSnapshot: snapshot, notes: record.notes, localSave: record.localSave, phoneSync: record.phoneSync,
            rounds: rounds, strengthLog: record.strengthLog, heartRateLoad: record.heartRateLoad,
            wodScore: record.wodScore, prHighlights: record.prHighlights, whiteboardImages: record.whiteboardImages + newImages,
            heartRateSource: record.heartRateSource, isFreeWorkout: false, completionRPE: record.completionRPE)
    }
}
