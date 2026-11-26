import Foundation

public struct WidgetDashboardSnapshot: Codable, Equatable, Sendable {
    public struct Readiness: Codable, Equatable, Sendable {
        public let level: ReadinessLevel
        /// The current readiness calculator supplies a level. A score is optional.
        public let score: Int?

        public init(level: ReadinessLevel, score: Int? = nil) {
            self.level = level
            self.score = score.flatMap { (0...100).contains($0) ? $0 : nil }
        }
    }

    public struct Stage: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let summary: String
    }

    public struct HeatCell: Codable, Equatable, Identifiable, Sendable {
        public var id: CalendarDay { day }
        public let day: CalendarDay
        public let count: Int
    }

    public static let todayURL = URL(string: "slashwod://today")!
    public static let watchStartURL = URL(string: "slashwod://start")!

    public let day: CalendarDay
    public let readiness: Readiness?
    public let stages: [Stage]
    public let monthlyTrainingCount: Int
    public let monthlyTrainingDays: Int
    public let heatCells: [HeatCell]

    public init(records: [TrainingRecord], pendingPlan: ConfirmedPlan?, readiness: ReadinessResult?,
                readinessScore: Int? = nil, at date: Date, calendar inputCalendar: Calendar) throws {
        let calendar = Self.gregorian(using: inputCalendar)
        let today = try Self.calendarDay(date, in: calendar)
        day = today
        self.readiness = readiness.flatMap { result in
            guard calendar.isDate(result.calculatedAt, inSameDayAs: date),
                  result.availability != .buildingBaseline else { return nil }
            return Readiness(level: result.level, score: readinessScore)
        }
        if let pendingPlan, !pendingPlan.isFreeWorkout, Self.isOnOrBefore(pendingPlan.effectiveScheduledDay, today) {
            stages = pendingPlan.content.effectiveStages.filter { !$0.isWarmup }.map { stage in
                let title = stage.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let firstLine = stage.text.split(whereSeparator: \.isNewline)
                    .lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first(where: { !$0.isEmpty }) ?? ""
                return Stage(id: stage.id, title: title, summary: String(firstLine.prefix(72)))
            }
        } else { stages = [] }

        var totalsByDay: [CalendarDay: Int] = [:]
        var identities: Set<SessionID> = []
        for record in records where record.localSave == .saved && !record.segments.isEmpty && record.startedAt <= date {
            guard identities.insert(record.id).inserted else { continue }
            totalsByDay[try record.attributionDay(in: calendar), default: 0] += 1
        }
        let month = totalsByDay.filter { $0.key.year == today.year && $0.key.month == today.month }
        monthlyTrainingCount = month.values.reduce(0, +)
        monthlyTrainingDays = month.count
        heatCells = try Self.cells(through: date, calendar: calendar, counts: totalsByDay)
    }

    /// Rebase dated content at midnight even if the host app hasn't opened yet.
    public func displayed(at date: Date, calendar inputCalendar: Calendar) -> Self {
        let calendar = Self.gregorian(using: inputCalendar)
        guard let today = try? Self.calendarDay(date, in: calendar), today != day else { return self }
        let counts = Dictionary(heatCells.map { ($0.day, $0.count) }, uniquingKeysWith: max)
        let sameMonth = day.year == today.year && day.month == today.month
        return Self(day: today, stages: stages, monthlyTrainingCount: sameMonth ? monthlyTrainingCount : 0,
            monthlyTrainingDays: sameMonth ? monthlyTrainingDays : 0,
            heatCells: (try? Self.cells(through: date, calendar: calendar, counts: counts)) ?? [])
    }

    private init(day: CalendarDay, stages: [Stage], monthlyTrainingCount: Int,
                 monthlyTrainingDays: Int, heatCells: [HeatCell]) {
        self.day = day
        readiness = nil
        self.stages = stages
        self.monthlyTrainingCount = monthlyTrainingCount
        self.monthlyTrainingDays = monthlyTrainingDays
        self.heatCells = heatCells
    }

    private static func cells(through date: Date, calendar: Calendar,
                              counts: [CalendarDay: Int]) throws -> [HeatCell] {
        let start = calendar.startOfDay(for: date)
        return try (-27...0).compactMap { offset in
            guard let cellDate = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            let day = try calendarDay(cellDate, in: calendar)
            return HeatCell(day: day, count: counts[day, default: 0])
        }
    }

    private static func gregorian(using calendar: Calendar) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = calendar.timeZone
        return result
    }

    private static func calendarDay(_ date: Date, in calendar: Calendar) throws -> CalendarDay {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return try CalendarDay(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    private static func isOnOrBefore(_ lhs: CalendarDay, _ rhs: CalendarDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) <= (rhs.year, rhs.month, rhs.day)
    }
}

/// An atomic App Group handoff. Unavailable App Groups never fall back to a widget-private copy.
public struct WidgetSnapshotStore: Sendable {
    public static let appGroup = "group.com.slashwod.SlashWOD"
    public let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func shared() -> Self? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup).map {
            Self(fileURL: $0.appending(path: "widget-dashboard-v1.json"))
        }
    }

    public func load() -> WidgetDashboardSnapshot? {
        guard let bytes = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(WidgetDashboardSnapshot.self, from: bytes)
    }

    @discardableResult
    public func save(_ snapshot: WidgetDashboardSnapshot) throws -> Bool {
        guard load() != snapshot else { return false }
        try JSONEncoder().encode(snapshot).write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
    }
}
