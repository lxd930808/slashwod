import Foundation

/// 尚未确认的文字提取值；允许缺字段，不是正式 AbilityRecord，也不能作为建议依据。
public struct AbilityFormPrefill: Codable, Equatable, Sendable {
    public var amount: Decimal?
    public var weightUnit: WeightUnit?
    public var distanceUnit: DistanceUnit?
    public var repetitions: Int?
    public var seconds: Double?
    public var mastery: SkillMastery?
    public var oneRepMax: Bool?
    public var machineCalories: Bool?
    public var machineModel: String?
    public var performedOn: CalendarDay?

    public init(amount: Decimal? = nil, weightUnit: WeightUnit? = nil, distanceUnit: DistanceUnit? = nil,
                repetitions: Int? = nil, seconds: Double? = nil, mastery: SkillMastery? = nil,
                oneRepMax: Bool? = nil, machineCalories: Bool? = nil, machineModel: String? = nil,
                performedOn: CalendarDay? = nil) {
        self.amount = amount; self.weightUnit = weightUnit; self.distanceUnit = distanceUnit
        self.repetitions = repetitions; self.seconds = seconds; self.mastery = mastery
        self.oneRepMax = oneRepMax; self.machineCalories = machineCalories
        self.machineModel = machineModel; self.performedOn = performedOn
    }

    public init(record: AbilityRecord) {
        self.init(performedOn: record.performedOn)
        switch record.performance {
        case .strength(.oneRepMax(let weight)):
            amount = weight.value; weightUnit = weight.unit; repetitions = 1; oneRepMax = true
        case .strength(.repetitions(let weight, let count)):
            amount = weight.value; weightUnit = weight.unit; repetitions = count.value
        case .skill(let skill):
            mastery = skill.mastery
            switch skill.level {
            case .continuousRepetitions(let count): repetitions = count.value
            case .continuousDistance(let distance): amount = distance.value; distanceUnit = distance.unit
            case .duration(let duration): seconds = duration.value
            case .repetitionsInTime(let count, let duration): repetitions = count.value; seconds = duration.value
            case nil: break
            }
        case .aerobic(.distance(let distance, let duration, let model)):
            amount = distance.value; distanceUnit = distance.unit; seconds = duration.value; machineModel = model
        case .aerobic(.machineCalories(let calories, let duration, let model)):
            amount = calories.value; machineCalories = true; seconds = duration.value; machineModel = model
        }
    }

    public func review(movement: CatalogMovement, enteredOn: CalendarDay, catalog: MovementCatalog) throws -> AbilityReview {
        func required<T>(_ value: T?) throws -> T {
            guard let value else { throw ContractError.invalidValue("incomplete ability candidate") }
            return value
        }
        func count() throws -> RepetitionCount { try RepetitionCount(required(repetitions)) }
        func time() throws -> PositiveDuration { try PositiveDuration(required(seconds)) }
        func distance() throws -> Distance { try Distance(value: required(amount), unit: required(distanceUnit)) }
        let performance: AbilityPerformance
        switch movement.capability {
        case .strength:
            let weight = try Weight(value: required(amount), unit: required(weightUnit))
            if oneRepMax == true {
                guard repetitions == nil || repetitions == 1 else { throw ContractError.invalidValue("one rep max repetitions") }
                performance = .strength(.oneRepMax(weight: weight))
            } else { performance = .strength(.repetitions(weight: weight, count: try count())) }
        case .skill(let preset):
            let level: SkillLevel?
            let hasValue = amount != nil || repetitions != nil || seconds != nil
            if hasValue {
                guard let preset else { throw ContractError.invalidValue("skill metric requires review") }
                switch preset {
                case .continuousRepetitions: level = .continuousRepetitions(try count())
                case .continuousDistance: level = .continuousDistance(try distance())
                case .duration: level = .duration(seconds: try time())
                case .repetitionsInTime(let expected):
                    guard seconds == expected.value else { throw ContractError.invalidValue("skill time window requires review") }
                    level = .repetitionsInTime(count: try count(), seconds: expected)
                }
            } else { level = nil }
            guard mastery != nil || level != nil else { throw ContractError.invalidValue("unknown skill ability") }
            performance = .skill(SkillPerformance(mastery: mastery ?? .unknown, level: level))
        case .aerobic(let machine):
            if machineCalories == true {
                guard machine != nil else { throw ContractError.invalidValue("cal requires a machine") }
                performance = .aerobic(.machineCalories(try MachineCalories(value: required(amount)), elapsed: try time(), machineModel: machineModel))
            } else { performance = .aerobic(.distance(try distance(), elapsed: try time(), machineModel: machineModel)) }
        }
        return try AbilityProfileEditor(catalog: catalog).review(movementID: movement.id, performance: performance,
            performedOn: performedOn, enteredOn: enteredOn)
    }
}

public struct AbilityTextSource: Codable, Equatable, Sendable {
    public let id: String
    public let text: String
    public init(id: String, text: String) { self.id = id; self.text = text }
}

public struct AbilityTextCandidate: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sourceID: String
    public let quote: String
    public let movementIDs: [MovementID]
    public let fields: AbilityFormPrefill
    public init(id: UUID = UUID(), sourceID: String, quote: String, movementIDs: [MovementID], fields: AbilityFormPrefill) {
        self.id = id; self.sourceID = sourceID; self.quote = quote; self.movementIDs = movementIDs; self.fields = fields
    }
}
