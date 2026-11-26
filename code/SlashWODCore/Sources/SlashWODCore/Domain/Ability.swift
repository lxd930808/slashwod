import Foundation

/// 动作身份独立于可编辑名称。
public struct MovementID: Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public enum SkillMastery: String, Codable, CaseIterable, Sendable { case unknown, cannot, can }
public enum SkillMasteryTier: String, Codable, CaseIterable, Sendable {
    case unmastered, assisted, singleBreakthrough, fatigueUnbroken

    public var code: String {
        switch self {
        case .unmastered: "L1"
        case .assisted: "L2"
        case .singleBreakthrough: "L3"
        case .fatigueUnbroken: "L4"
        }
    }

    public var title: String {
        switch self {
        case .unmastered: "暂未掌握"
        case .assisted: "弹力带辅助或跳箱降阶可做"
        case .singleBreakthrough: "鲜体力单次突破（1–2 个）"
        case .fatigueUnbroken: "高心率疲劳下稳定连做"
        }
    }

    /// 同一套规则可在本机即时预览。连续次数是鲜体力记录，疲劳时仍需留余量。
    public func advicePreview(maxUnbroken: RepetitionCount? = nil) -> String {
        switch self {
        case .unmastered:
            return "WOD 中建议用已掌握的前置动作替代，技巧段先练基础。"
        case .assisted:
            return "技巧段用弹力带或跳箱练习，WOD 选已熟练的辅助变式，以稳定动作和节奏。"
        case .singleBreakthrough:
            return "避免会做就推大组。WOD 遇到大次数，建议减少总次数、分成少量单下完成。疲劳后动作变形时改用熟练的降阶动作。"
        case .fatigueUnbroken:
            if let maxUnbroken {
                let firstSet = max(1, Int(Double(maxUnbroken.value) * 0.45))
                return "可考虑保留原版动作。按最大连做 \(maxUnbroken.value) 次的约 45% 规划首组，可先试 \(firstSet) 个，疲劳后再缩小组次。"
            }
            return "可考虑保留原版动作。按最大连续次数安排保守拆组，疲劳后缩小组次。"
        }
    }

    public var legacyMastery: SkillMastery {
        switch self {
        case .unmastered, .assisted: .cannot
        case .singleBreakthrough, .fatigueUnbroken: .can
        }
    }
}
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
public enum AerobicMachine: String, Codable, Sendable { case rower, airBike, skiErg, other }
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

public struct CustomMovementDefinition: Codable, Equatable, Identifiable, Sendable {
    public let id: MovementID
    public let chineseName: String
    public let englishName: String
    public let aliases: [String]
    public let category: String
    public let capability: MovementCapability

    public init(id: MovementID, chineseName: String, englishName: String, aliases: [String] = [],
                category: String, capability: MovementCapability) {
        self.id = id
        self.chineseName = chineseName
        self.englishName = englishName
        self.aliases = aliases
        self.category = category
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
    public let tier: SkillMasteryTier?

    public init(mastery: SkillMastery, level: SkillLevel?, tier: SkillMasteryTier? = nil) {
        self.mastery = mastery
        self.level = level
        self.tier = tier
    }

    public init(tier: SkillMasteryTier, level: SkillLevel? = nil) {
        self.init(mastery: tier.legacyMastery, level: level, tier: tier)
    }

    public var effectiveTier: SkillMasteryTier {
        if let tier { return tier }
        guard mastery == .can else { return .unmastered }
        if case .continuousRepetitions(let repetitions) = level, repetitions.value <= 2 {
            return .singleBreakthrough
        }
        return .fatigueUnbroken
    }

    public var maxUnbroken: RepetitionCount? {
        guard case .continuousRepetitions(let count) = level else { return nil }
        return count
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
    public let customMovements: [CustomMovementDefinition]

    public init(records: [AbilityRecord], selections: [AbilitySelection], deletedRecordIDs: Set<AbilityRecordID>,
                customMovements: [CustomMovementDefinition] = []) throws {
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
        guard Set(customMovements.map(\.id)).count == customMovements.count else {
            throw ContractError.invalidValue("duplicate custom movement")
        }
        self.records = records
        self.selections = selections
        self.deletedRecordIDs = deletedRecordIDs
        self.customMovements = customMovements
    }

    private enum CodingKeys: String, CodingKey { case records, selections, deletedRecordIDs, customMovements }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            records: c.decode([AbilityRecord].self, forKey: .records),
            selections: c.decode([AbilitySelection].self, forKey: .selections),
            deletedRecordIDs: c.decode(Set<AbilityRecordID>.self, forKey: .deletedRecordIDs),
            customMovements: c.decodeIfPresent([CustomMovementDefinition].self, forKey: .customMovements) ?? []
        )
    }
}

