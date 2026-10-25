import Foundation

public struct StrengthLogEntry: Codable, Equatable, Sendable {
    public let movement: MovementID
    public let weight: Weight
    public let repetitions: RepetitionCount
    public let sets: Int

    public init(movement: MovementID, weight: Weight, repetitions: RepetitionCount, sets: Int) throws {
        guard sets > 0, try MovementCatalog().movement(id: movement)?.capability == .strength else {
            throw ContractError.invalidValue("strength entry requires a strength movement and positive sets")
        }
        self.movement = movement; self.weight = weight; self.repetitions = repetitions; self.sets = sets
    }
    private enum CodingKeys: String, CodingKey { case movement, weight, repetitions, sets }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(movement: c.decode(MovementID.self, forKey: .movement), weight: c.decode(Weight.self, forKey: .weight),
                      repetitions: c.decode(RepetitionCount.self, forKey: .repetitions), sets: c.decode(Int.self, forKey: .sets))
    }
}

public struct OneRepMaxReference: Codable, Equatable, Sendable {
    public enum Source: Codable, Equatable, Sendable {
        case recorded(AbilityRecordID)
        case estimated(fromRecord: AbilityRecordID, weight: Weight, repetitions: RepetitionCount)
    }
    public let movement: MovementID
    public let weight: Weight
    public let source: Source
    public var isEstimated: Bool { if case .estimated = source { true } else { false } }

    public init(movement: MovementID, weight: Weight, source: Source) throws {
        guard try MovementCatalog().movement(id: movement)?.capability == .strength else {
            throw ContractError.invalidValue("1RM requires a strength movement")
        }
        if case .estimated(_, let original, let repetitions) = source {
            guard repetitions.value <= 10, weight == (try OneRepMaxResolver.estimate(original, repetitions: repetitions)) else {
                throw ContractError.invalidValue("inconsistent estimated 1RM")
            }
        }
        self.movement = movement; self.weight = weight; self.source = source
    }
    private enum CodingKeys: String, CodingKey { case movement, weight, source }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(movement: c.decode(MovementID.self, forKey: .movement), weight: c.decode(Weight.self, forKey: .weight),
                      source: c.decode(Source.self, forKey: .source))
    }
}

public struct StrengthLog: Codable, Equatable, Sendable {
    public let entries: [StrengthLogEntry]
    public let references: [OneRepMaxReference]
    public let confirmedAt: Date

    public init(entries: [StrengthLogEntry], references: [OneRepMaxReference], confirmedAt: Date) throws {
        guard !entries.isEmpty, confirmedAt.timeIntervalSinceReferenceDate.isFinite,
              Set(references.map(\.movement)).count == references.count,
              Set(references.map(\.movement)).isSubset(of: Set(entries.map(\.movement))) else {
            throw ContractError.invalidValue("empty strength log or inconsistent references")
        }
        self.entries = entries; self.references = references; self.confirmedAt = confirmedAt
    }
    private enum CodingKeys: String, CodingKey { case entries, references, confirmedAt }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(entries: c.decode([StrengthLogEntry].self, forKey: .entries),
                      references: c.decode([OneRepMaxReference].self, forKey: .references), confirmedAt: c.decode(Date.self, forKey: .confirmedAt))
    }

    /// 已有动作连同“缺少参考”的状态一起冻结；只有新动作读取当前档案。
    public static func confirm(entries: [StrengthLogEntry], profile: AbilityProfile, previous: StrengthLog?, at date: Date) throws -> StrengthLog {
        let existing = Set(previous?.entries.map(\.movement) ?? [])
        let references = try Set(entries.map(\.movement)).sorted { $0.rawValue < $1.rawValue }.compactMap { movement in
            if existing.contains(movement) { return previous?.references.first { $0.movement == movement } }
            return try OneRepMaxResolver.resolve(movement, profile: profile)
        }
        return try StrengthLog(entries: entries, references: references, confirmedAt: date)
    }
}

public enum OneRepMaxResolver {
    public static func estimate(_ weight: Weight, repetitions: RepetitionCount) throws -> Weight {
        guard repetitions.value <= 10 else { throw ContractError.invalidValue("Epley requires at most 10 repetitions") }
        var value = repetitions.value == 1 ? weight.value : weight.value * (1 + Decimal(repetitions.value) / 30)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return try Weight(value: rounded, unit: weight.unit)
    }

    public static func resolve(_ movement: MovementID, profile: AbilityProfile) throws -> OneRepMaxReference? {
        let current = profile.selections.compactMap { selection -> AbilityRecord? in
            guard selection.key.movement == movement, case .selected(let id) = selection.current else { return nil }
            return profile.records.first { $0.id == id }
        }
        if let record = current.first(where: { if case .strength(.oneRepMax) = $0.performance { true } else { false } }),
           case .strength(.oneRepMax(let weight)) = record.performance {
            return try OneRepMaxReference(movement: movement, weight: weight, source: .recorded(record.id))
        }
        var candidates: [(reference: OneRepMaxReference, count: Int)] = []
        for record in current {
            if case .strength(.repetitions(let weight, let count)) = record.performance, count.value <= 10 {
                candidates.append((try OneRepMaxReference(movement: movement, weight: estimate(weight, repetitions: count),
                    source: .estimated(fromRecord: record.id, weight: weight, repetitions: count)), count.value))
            }
        }
        return try candidates.sorted {
            if $0.count != $1.count { return $0.count < $1.count }
            return try WeightDisplay.compare($0.reference.weight, $1.reference.weight) == .orderedDescending
        }.first?.reference
    }
}
