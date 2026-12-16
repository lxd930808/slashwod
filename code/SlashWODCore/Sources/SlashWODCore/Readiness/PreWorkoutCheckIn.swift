import Foundation

public enum PreWorkoutFeeling: String, Codable, CaseIterable, Identifiable, Sendable {
    case tired, okay, great
    public var id: Self { self }
    public var label: String {
        switch self {
        case .tired: "有点累"
        case .okay: "还不错"
        case .great: "状态很好"
        }
    }
    public var description: String {
        switch self {
        case .tired: "身体有些沉，今天想放慢节奏"
        case .okay: "感觉平稳，准备按计划热身"
        case .great: "精力充足，动作感觉轻松"
        }
    }
}

public struct PreWorkoutCheckIn: Codable, Equatable, Sendable {
    public let day: CalendarDay
    public let feeling: PreWorkoutFeeling
    public let recordedAt: Date

    public init(day: CalendarDay, feeling: PreWorkoutFeeling, recordedAt: Date) {
        self.day = day
        self.feeling = feeling
        self.recordedAt = recordedAt
    }

    // 与 RootView 的本地公历日期一致，系统日历可能使用其他纪年。
    public static func localDay(at date: Date, calendar: Calendar) throws -> CalendarDay {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        return try CalendarDay(date: date, calendar: local)
    }

    // 保留同日历次确认，离线 Watch 回传时才能还原开练前的选择。
    public static func latest(in history: [Self], on day: CalendarDay, through cutoff: Date = .distantFuture) -> Self? {
        history.reversed().lazy.filter { $0.day == day && $0.recordedAt <= cutoff }
            .max { $0.recordedAt < $1.recordedAt }
    }

    public static func frozen(in history: [Self], at start: Date, calendar: Calendar) -> Self? {
        guard let day = try? localDay(at: start, calendar: calendar) else { return nil }
        return latest(in: history, on: day, through: start)
    }
}

public struct PreWorkoutDraft: Sendable {
    public var feeling: PreWorkoutFeeling?
    public init(current: PreWorkoutCheckIn?) { feeling = current?.feeling }
    public func confirm(_ save: (PreWorkoutFeeling) throws -> Void) rethrows {
        if let feeling { try save(feeling) }
    }
}

public struct ReadinessCheckInSummary: Sendable {
    public let result: ReadinessResult?
    public let checkIn: PreWorkoutCheckIn?
    public init(result: ReadinessResult?, checkIn: PreWorkoutCheckIn?) {
        self.result = result
        self.checkIn = checkIn
    }
    public var systemEstimate: String {
        guard let result else { return "系统估计暂无数据" }
        let basis = switch result.availability {
        case .complete: "恢复信号完整"
        case .partial: "部分信号"
        case .loadOnly: "仅训练记录"
        case .buildingBaseline: "建立基线中"
        }
        return "系统估计 · \(result.level.title)（\(basis)）"
    }
    public var advice: String {
        if checkIn?.feeling == .tired { return "今天感觉疲劳，可以减轻负重或放慢配速，热身后再决定。" }
        if ScalingAssistant.offersAdjustment(for: result) { return "即使感觉不错，今天也建议放轻重量、控制节奏。" }
        return result?.level.message ?? "先轻松热身，根据身体感受决定今天的节奏。"
    }
}
