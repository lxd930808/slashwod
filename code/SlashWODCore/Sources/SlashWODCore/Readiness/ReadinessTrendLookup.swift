import Foundation

public struct ReadinessTrendLookup: Sendable {
    public enum Status: Equatable, Sendable {
        case rest, unrecorded, trained, missingLoad
    }

    public struct Session: Identifiable, Sendable {
        public let id: SessionID
        public let startedAt: Date
        public let title: String
        public let score: String?
        public let activeSeconds: TimeInterval?
        public let rpe: Int?
        public let missingLoad: Bool

        public init(_ record: TrainingRecord) {
            id = record.id
            startedAt = record.startedAt
            title = record.isFreeWorkout ? "自由训练" : TrainingHistorySearch.wodName(in: record)
                ?? record.startSnapshot.content.effectiveStages.first(where: { !$0.isWarmup })?.title ?? "训练"
            score = record.wodScore?.formattedText
            activeSeconds = record.segments.contains { $0.kind == .active } ? record.activeWorkoutDuration : nil
            rpe = record.completionRPE ?? record.wodScore?.rpe
            missingLoad = record.heartRateLoad?.result?.total == nil
        }
    }

    private let byDay: [CalendarDay: [TrainingRecord]]

    static func savedSessions(_ records: [TrainingRecord]) -> [TrainingRecord] {
        var seen = Set<SessionID>()
        return records.filter { $0.localSave == .saved && seen.insert($0.id).inserted }
    }

    public init(records: [TrainingRecord], calendar: Calendar) throws {
        guard calendar.identifier == .gregorian else { throw StatisticsError.unsupportedCalendar }
        let grouped = try Dictionary(grouping: Self.savedSessions(records)) { try $0.attributionDay(in: calendar) }
        byDay = grouped.mapValues { records in
            records.sorted {
                if $0.startedAt != $1.startedAt { return $0.startedAt < $1.startedAt }
                return $0.id.rawValue.uuidString < $1.id.rawValue.uuidString
            }
        }
    }

    public func sessions(on day: CalendarDay) -> [Session] {
        (byDay[day] ?? []).map(Session.init)
    }

    public func status(on day: CalendarDay, load: Double?) -> Status {
        guard let records = byDay[day] else { return load == 0 ? .rest : .unrecorded }
        return load == nil || records.contains { $0.heartRateLoad?.result?.total == nil } ? .missingLoad : .trained
    }

    public func selection(_ selected: CalendarDay?, in days: [CalendarDay]) -> CalendarDay? {
        if let selected, days.contains(selected) { return selected }
        return days.last(where: { byDay[$0] != nil }) ?? days.last
    }
}
