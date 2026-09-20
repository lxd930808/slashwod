import Foundation

/// 由内置动作库分配标识，不使用用户自建名称；动作库内容由 T13 落实。
public struct MovementID: Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public enum SkillMastery: String, Codable, CaseIterable, Sendable { case unknown, cannot, can }
public enum SkillMetric: Codable, Equatable, Sendable {
    case continuousRepetitions
    case continuousDistance
    case duration
    case repetitionsInTime(seconds: PositiveDuration)
}
public enum SkillLevel: Codable, Equatable, Sendable {
    case continuousRepetitions(RepetitionCount)
    case continuousDistance(Distance)
    case duration(seconds: PositiveDuration)
    case repetitionsInTime(count: RepetitionCount, seconds: PositiveDuration)

    public var metric: SkillMetric {
        switch self {
        case .continuousRepetitions: .continuousRepetitions
        case .continuousDistance: .continuousDistance
        case .duration: .duration
        case .repetitionsInTime(_, let seconds): .repetitionsInTime(seconds: seconds)
        }
    }
}
public enum AerobicMachine: String, Codable, Sendable { case rower, airBike, skiErg }
public enum MovementCapability: Codable, Equatable, Sendable {
    case strength
    /// nil 表示动作库指标映射尚未确认，此时不接受数值水平。
    case skill(preset: SkillMetric?)
    case aerobic(machine: AerobicMachine?)
}
public struct MovementDefinition: Codable, Equatable, Sendable {
    public let id: MovementID
    public let capability: MovementCapability

    public init(id: MovementID, capability: MovementCapability) {
        self.id = id
        self.capability = capability
    }
}

public enum StrengthPerformance: Codable, Equatable, Sendable {
    case repetitions(weight: Weight, count: RepetitionCount)
    case oneRepMax(weight: Weight)
}
public struct SkillPerformance: Codable, Equatable, Sendable {
    public let mastery: SkillMastery
    public let level: SkillLevel?

    public init(mastery: SkillMastery, level: SkillLevel?) {
        self.mastery = mastery
        self.level = level
    }
}

public enum AerobicPerformance: Codable, Equatable, Sendable {
    case distance(Distance, elapsed: PositiveDuration, machineModel: String?)
    case machineCalories(MachineCalories, elapsed: PositiveDuration, machineModel: String?)
}
public enum AbilityPerformance: Codable, Equatable, Sendable {
    case strength(StrengthPerformance)
    case skill(SkillPerformance)
    case aerobic(AerobicPerformance)

    public var target: AbilityTarget {
        switch self {
        case .strength(.repetitions(_, let count)): .strengthRepetitions(count)
        case .strength(.oneRepMax): .oneRepMax
        case .skill: .skill
        case .aerobic(.distance(let distance, _, _)): .distanceMetres(distance.metresQuantity)
        case .aerobic(.machineCalories(let calories, _, _)): .machineCalories(calories)
        }
    }
}
public enum AbilityTarget: Codable, Hashable, Sendable {
    case strengthRepetitions(RepetitionCount)
    case oneRepMax
    case skill
    case distanceMetres(PositiveDecimal)
    case machineCalories(MachineCalories)
}
public struct AbilityKey: Codable, Hashable, Sendable {
    public let movement: MovementID
    public let target: AbilityTarget

    public init(movement: MovementID, target: AbilityTarget) {
        self.movement = movement
        self.target = target
    }
}

public struct AbilityRecord: Codable, Equatable, Sendable {
    public let id: AbilityRecordID
    public let movement: MovementDefinition
    public let performance: AbilityPerformance
    public let performedOn: CalendarDay?
    public let enteredOn: CalendarDay

    public init(id: AbilityRecordID, movement: MovementDefinition, performance: AbilityPerformance, performedOn: CalendarDay?, enteredOn: CalendarDay) throws {
        switch (movement.capability, performance) {
        case (.strength, .strength): break
        case (.skill(let preset), .skill(let value)):
            if let level = value.level, preset != level.metric {
                throw ContractError.invalidValue("skill level does not match catalog preset")
            }
        case (.aerobic(let machine), .aerobic(let value)):
            if case .machineCalories = value, machine == nil {
                throw ContractError.invalidValue("cal requires rower, air bike or ski erg")
            }
        default: throw ContractError.invalidValue("movement/performance mismatch")
        }
        self.id = id
        self.movement = movement
        self.performance = performance
        self.performedOn = performedOn
        self.enteredOn = enteredOn
    }

    private enum CodingKeys: String, CodingKey { case id, movement, performance, performedOn, enteredOn }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: c.decode(AbilityRecordID.self, forKey: .id),
            movement: c.decode(MovementDefinition.self, forKey: .movement),
            performance: c.decode(AbilityPerformance.self, forKey: .performance),
            performedOn: c.decodeIfPresent(CalendarDay.self, forKey: .performedOn),
            enteredOn: c.decode(CalendarDay.self, forKey: .enteredOn)
        )
    }
    public var key: AbilityKey { AbilityKey(movement: movement.id, target: performance.target) }
}

public enum CurrentAbility: Codable, Equatable, Sendable {
    case neverSet
    case cleared
    case selected(AbilityRecordID)
}
public struct AbilitySelection: Codable, Equatable, Sendable {
    public let key: AbilityKey
    public let current: CurrentAbility

    public init(key: AbilityKey, current: CurrentAbility) {
        self.key = key
        self.current = current
    }
}

public struct AbilityProfile: Codable, Equatable, Sendable {
    public let records: [AbilityRecord]
    public let selections: [AbilitySelection]
    public let deletedRecordIDs: Set<AbilityRecordID>

    public init(records: [AbilityRecord], selections: [AbilitySelection], deletedRecordIDs: Set<AbilityRecordID>) throws {
        guard Set(records.map(\.id)).count == records.count,
              Set(selections.map(\.key)).count == selections.count,
              deletedRecordIDs.isDisjoint(with: records.map(\.id)) else {
            throw ContractError.invalidValue("duplicate or deleted ability record")
        }
        for selection in selections {
            if case .selected(let id) = selection.current {
                guard records.contains(where: { $0.id == id && $0.key == selection.key }) else {
                    throw ContractError.invalidValue("current ability must reference a matching live record")
                }
            }
        }
        self.records = records
        self.selections = selections
        self.deletedRecordIDs = deletedRecordIDs
    }

    private enum CodingKeys: String, CodingKey { case records, selections, deletedRecordIDs }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            records: c.decode([AbilityRecord].self, forKey: .records),
            selections: c.decode([AbilitySelection].self, forKey: .selections),
            deletedRecordIDs: c.decode(Set<AbilityRecordID>.self, forKey: .deletedRecordIDs)
        )
    }
}

