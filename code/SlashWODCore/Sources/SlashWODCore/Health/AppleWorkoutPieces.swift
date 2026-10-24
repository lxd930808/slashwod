import Foundation

/// Apple 健康中的体能训练类型（054 用户确认）；只影响写入健康的条目，App 内统计仍按一次训练合并。
public enum AppleWorkoutCategory: Sendable { case traditionalStrengthTraining, crossTraining }

public extension TrainingPart {
    /// 力量与技巧、素质归为传统力量训练；WOD 归为交叉训练。
    var appleWorkoutCategory: AppleWorkoutCategory { self == .wod ? .crossTraining : .traditionalStrengthTraining }
}

/// 一次训练按阶段拆出的单条健康摘要；时长扣除主动暂停，与 App 时长口径一致。
public struct AppleWorkoutPiece: Equatable, Sendable {
    /// nil 仅用于没有分段时间线的记录，整次写为交叉训练（拆分前的行为）。
    public let part: TrainingPart?
    public let category: AppleWorkoutCategory
    public let interval: RecordedInterval
    /// 扣除主动暂停后的有效区间，供按阶段查询热量。
    public let activeIntervals: [DateInterval]
    public var duration: TimeInterval { activeIntervals.reduce(0) { $0 + $1.duration } }
}

public extension TrainingRecord {
    /// 每个阶段一条；同类阶段不合并，避免条目时间覆盖中间的 WOD。
    func appleWorkoutPieces(end: Date) throws -> [AppleWorkoutPiece] {
        func active(_ interval: RecordedInterval) -> [DateInterval] {
            var result: [DateInterval] = [], cursor = interval.start
            for pause in pauses.map(\.interval).sorted(by: { $0.start < $1.start })
            where pause.end > cursor && pause.start < interval.end {
                if pause.start > cursor { result.append(DateInterval(start: cursor, end: pause.start)) }
                cursor = max(cursor, pause.end)
            }
            if interval.end > cursor { result.append(DateInterval(start: cursor, end: interval.end)) }
            return result
        }
        guard !segments.isEmpty else {
            let whole = try RecordedInterval(start: startedAt, end: end)
            return [AppleWorkoutPiece(part: nil, category: .crossTraining, interval: whole, activeIntervals: active(whole))]
        }
        return segments.map {
            AppleWorkoutPiece(part: $0.part, category: $0.part.appleWorkoutCategory,
                              interval: $0.interval, activeIntervals: active($0.interval))
        }
    }
}
