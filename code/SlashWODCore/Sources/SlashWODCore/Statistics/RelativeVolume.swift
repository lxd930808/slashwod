import Foundation

public struct MovementRelativeVolume: Equatable, Sendable {
    public let movement: MovementID
    public let value: Decimal
}

public struct RelativeVolume: Equatable, Sendable {
    /// 全部动作缺参考时为 nil，不能把缺失显示成零。
    public let total: Decimal?
    public let movements: [MovementRelativeVolume]
    public let excludedMovements: Set<MovementID>
    public let usesEstimatedReference: Bool
    public let exceedsReference: Bool

    public static func calculate(_ log: StrengthLog) throws -> RelativeVolume {
        var values: [MovementID: Decimal] = [:]
        var excluded: Set<MovementID> = []
        var estimated = false
        var exceeds = false
        for entry in log.entries {
            guard let reference = log.references.first(where: { $0.movement == entry.movement }) else {
                excluded.insert(entry.movement); continue
            }
            let weight = try WeightDisplay.convertedValue(entry.weight, to: .kg)
            let maximum = try WeightDisplay.convertedValue(reference.weight, to: .kg)
            let amount = Decimal(entry.sets) * Decimal(entry.repetitions.value) * (weight / maximum)
            let sum = (values[entry.movement] ?? 0) + amount
            guard !sum.isNaN, sum > 0 else { throw StatisticsError.numericOverflow }
            values[entry.movement] = sum
            estimated = estimated || reference.isEstimated
            exceeds = exceeds || weight > maximum
        }
        let movements = sorted(values)
        let total = movements.isEmpty ? nil : movements.reduce(Decimal.zero) { $0 + $1.value }
        if total?.isNaN == true { throw StatisticsError.numericOverflow }
        return RelativeVolume(total: total, movements: movements, excludedMovements: excluded,
                              usesEstimatedReference: estimated, exceedsReference: exceeds)
    }

    static func sorted(_ values: [MovementID: Decimal]) -> [MovementRelativeVolume] {
        values.map { MovementRelativeVolume(movement: $0.key, value: $0.value) }.sorted {
            $0.value == $1.value ? $0.movement.rawValue < $1.movement.rawValue : $0.value > $1.value
        }
    }

    public static func formatted(_ value: Decimal) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }
}

public struct MonthlyRelativeVolume: Equatable, Sendable {
    public let month: YearMonth
    public let total: Decimal?
    public let movements: [MovementRelativeVolume]
    public let trainingCount: Int
    public let confirmedCount: Int
    public let excludedMovements: Set<MovementID>
    public let usesEstimatedReference: Bool
    public let exceedsReference: Bool
}

extension TrainingStatistics {
    public static func relativeVolume(records: [TrainingRecord], month: YearMonth, calendar: Calendar) throws -> MonthlyRelativeVolume {
        // 沿用现有去重、冲突和有效分段口径。
        let source = try monthly(records: records, month: month, calendar: calendar)
        let included = source.recordsByDay.values.joined().filter {
            !$0.segments.isEmpty && !$0.startSnapshot.content.strengthAndSkill.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var values: [MovementID: Decimal] = [:]
        var excluded: Set<MovementID> = []
        var confirmed = 0
        var estimated = false
        var exceeds = false
        for record in included {
            guard let log = record.strengthLog else { continue }
            confirmed += 1
            let result = try RelativeVolume.calculate(log)
            for movement in result.movements {
                values[movement.movement, default: 0] += movement.value
                if values[movement.movement]?.isNaN == true { throw StatisticsError.numericOverflow }
            }
            excluded.formUnion(result.excludedMovements)
            estimated = estimated || result.usesEstimatedReference
            exceeds = exceeds || result.exceedsReference
        }
        let total = values.isEmpty ? nil : values.values.reduce(Decimal.zero, +)
        if total?.isNaN == true { throw StatisticsError.numericOverflow }
        return MonthlyRelativeVolume(month: month, total: total, movements: RelativeVolume.sorted(values),
            trainingCount: included.count, confirmedCount: confirmed, excludedMovements: excluded,
            usesEstimatedReference: estimated, exceedsReference: exceeds)
    }

    /// 以当前浏览月份为终点，按时间先后返回恰好六个月；无数据月份保留 nil。
    public static func relativeVolumeTrend(records: [TrainingRecord], through month: YearMonth, calendar: Calendar) throws -> [MonthlyRelativeVolume] {
        guard calendar.identifier == .gregorian else { throw StatisticsError.unsupportedCalendar }
        guard let end = calendar.date(from: DateComponents(year: month.year, month: month.month, day: 1)) else {
            throw ContractError.invalidValue("invalid trend month")
        }
        return try (-5...0).map { offset in
            guard let date = calendar.date(byAdding: .month, value: offset, to: end) else { throw StatisticsError.numericOverflow }
            let month = try YearMonth(year: calendar.component(.year, from: date), month: calendar.component(.month, from: date))
            return try relativeVolume(records: records, month: month, calendar: calendar)
        }
    }
}
