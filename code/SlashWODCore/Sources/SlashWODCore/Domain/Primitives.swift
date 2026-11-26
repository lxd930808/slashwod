import Foundation

public enum ContractError: Error, Equatable, Sendable {
    case invalidValue(String)
    case unsupportedVersion(kind: String, found: Int)
}

/// UUID 身份；不同记录种类在编译期使用不同类型。
public struct EntityID<Tag: Sendable>: Codable, Hashable, Sendable {
    public let rawValue: UUID
    public init(_ rawValue: UUID) { self.rawValue = rawValue }
    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UUID.self)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}
public enum PlanTag: Sendable {}
public typealias PlanID = EntityID<PlanTag>
public enum PlanVersionTag: Sendable {}
public typealias PlanVersionID = EntityID<PlanVersionTag>
public enum SessionTag: Sendable {}
public typealias SessionID = EntityID<SessionTag>
public enum AbilityRecordTag: Sendable {}
public typealias AbilityRecordID = EntityID<AbilityRecordTag>
public enum MessageTag: Sendable {}
public typealias MessageID = EntityID<MessageTag>
public enum ImageTag: Sendable {}
public typealias ImageID = EntityID<ImageTag>
public enum HealthWorkoutTag: Sendable {}
public typealias HealthWorkoutID = EntityID<HealthWorkoutTag>

public struct YearMonth: Codable, Hashable, Sendable {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) throws {
        guard (1...9999).contains(year), (1...12).contains(month) else {
            throw ContractError.invalidValue("year/month")
        }
        self.year = year
        self.month = month
    }

    private enum CodingKeys: String, CodingKey { case year, month }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            year: c.decode(Int.self, forKey: .year),
            month: c.decode(Int.self, forKey: .month)
        )
    }
}

public struct CalendarDay: Codable, Hashable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(date: Date, calendar: Calendar) throws {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            throw ContractError.invalidValue("calendar day")
        }
        try self.init(year: year, month: month, day: day)
    }

    public init(year: Int, month: Int, day: Int) throws {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = c.date(from: components),
              c.dateComponents([.year, .month, .day], from: date) == components,
              (1...9999).contains(year) else { throw ContractError.invalidValue("calendar day") }
        self.year = year
        self.month = month
        self.day = day
    }

    private enum CodingKeys: String, CodingKey { case year, month, day }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            year: c.decode(Int.self, forKey: .year),
            month: c.decode(Int.self, forKey: .month),
            day: c.decode(Int.self, forKey: .day)
        )
    }

    public var isoDateString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }
}

public enum WeightUnit: String, Codable, CaseIterable, Sendable { case kg, lb }
public enum DistanceUnit: String, Codable, CaseIterable, Sendable { case m, km }
public struct Weight: Codable, Hashable, Sendable {
    public let value: Decimal
    public let unit: WeightUnit

    public init(value: Decimal, unit: WeightUnit) throws {
        _ = try PositiveDecimal(value)
        self.value = value
        self.unit = unit
    }

    private enum CodingKeys: String, CodingKey { case value, unit }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(value: c.decode(Decimal.self, forKey: .value), unit: c.decode(WeightUnit.self, forKey: .unit))
    }
}

public struct Distance: Codable, Hashable, Sendable {
    public let value: Decimal
    public let unit: DistanceUnit
    let metresQuantity: PositiveDecimal

    public init(value: Decimal, unit: DistanceUnit) throws {
        _ = try PositiveDecimal(value)
        metresQuantity = try PositiveDecimal(unit == .km ? value * 1000 : value)
        self.value = value
        self.unit = unit
    }
    public var metres: Decimal { metresQuantity.value }

    private enum CodingKeys: String, CodingKey { case value, unit }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(value: c.decode(Decimal.self, forKey: .value), unit: c.decode(DistanceUnit.self, forKey: .unit))
    }
}

public struct MachineCalories: Codable, Hashable, Sendable {
    public let value: Decimal

    public init(value: Decimal) throws {
        _ = try PositiveDecimal(value)
        self.value = value
    }

    private enum CodingKeys: String, CodingKey { case value }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(value: c.decode(Decimal.self, forKey: .value))
    }
}

public struct Height: Codable, Hashable, Sendable {
    public let centimetres: Decimal

    public init(centimetres: Decimal) throws {
        _ = try PositiveDecimal(centimetres)
        self.centimetres = centimetres
    }

    private enum CodingKeys: String, CodingKey { case centimetres }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(centimetres: c.decode(Decimal.self, forKey: .centimetres))
    }
}

/// 不隐含成功状态或重试策略，不编造失败原因。
public enum OperationFailure: Codable, Equatable, Sendable {
    case unknown
    case explained(String)
}
public enum DataCompleteness: String, Codable, Sendable { case complete, incomplete }
public enum KnownSex: String, Codable, Sendable { case female, male }
/// PersonalProfile 的 nil 表示界面上的“不填／未填写”，不默认指定性别。
public struct PersonalProfile: Codable, Equatable, Sendable {
    public let nickname: String?
    public let birthMonth: YearMonth?
    public let sex: KnownSex?
    public let height: Height?
    public let bodyWeight: Weight?
    public let manualMaximumHeartRate: HeartRateValue?

    public init(nickname: String?, birthMonth: YearMonth?, sex: KnownSex?, height: Height?, bodyWeight: Weight?, manualMaximumHeartRate: HeartRateValue? = nil) {
        self.nickname = nickname
        self.birthMonth = birthMonth
        self.sex = sex
        self.height = height
        self.bodyWeight = bodyWeight
        self.manualMaximumHeartRate = manualMaximumHeartRate
    }
}

public struct AIConsent: Codable, Equatable, Sendable {
    public let courseParsing: Bool
    public let abilityParsing: Bool
    public let abilityRecommendations: Bool
    public let bodyInformation: Bool
    public let providerModelTraining: Bool
    public let recoveryWording: Bool
    public let whiteboardImageUpload: Bool

    public init(courseParsing: Bool, abilityRecommendations: Bool, bodyInformation: Bool, providerModelTraining: Bool, abilityParsing: Bool = false, recoveryWording: Bool = false, whiteboardImageUpload: Bool = false) {
        self.whiteboardImageUpload = whiteboardImageUpload
        self.recoveryWording = recoveryWording
        self.abilityParsing = abilityParsing
        self.courseParsing = courseParsing
        self.abilityRecommendations = abilityRecommendations
        self.bodyInformation = bodyInformation
        self.providerModelTraining = providerModelTraining
    }
    private enum CodingKeys: String, CodingKey {
        case courseParsing, abilityParsing, abilityRecommendations, bodyInformation, providerModelTraining, recoveryWording, whiteboardImageUpload
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        courseParsing = try c.decode(Bool.self, forKey: .courseParsing)
        abilityParsing = try c.decodeIfPresent(Bool.self, forKey: .abilityParsing) ?? false
        abilityRecommendations = try c.decode(Bool.self, forKey: .abilityRecommendations)
        bodyInformation = try c.decode(Bool.self, forKey: .bodyInformation)
        providerModelTraining = try c.decode(Bool.self, forKey: .providerModelTraining)
        recoveryWording = try c.decodeIfPresent(Bool.self, forKey: .recoveryWording) ?? false
        whiteboardImageUpload = try c.decodeIfPresent(Bool.self, forKey: .whiteboardImageUpload) ?? false
    }
}

public struct DisplayPreferences: Codable, Equatable, Sendable {
    public let weightUnit: WeightUnit

    public init(weightUnit: WeightUnit) {
        self.weightUnit = weightUnit
    }
}


/// 有效正数量；缺失须由调用处的可空值表达。
public struct PositiveDecimal: Codable, Hashable, Sendable {
    public let value: Decimal

    public init(_ value: Decimal) throws {
        guard !value.isNaN && value > 0 else { throw ContractError.invalidValue("PositiveDecimal must be positive and finite") }
        self.value = value
    }
    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(Decimal.self))
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// 已完成次数必须为正整数。
public struct RepetitionCount: Codable, Hashable, Sendable {
    public let value: Int

    public init(_ value: Int) throws {
        guard value > 0 else { throw ContractError.invalidValue("RepetitionCount must be positive and finite") }
        self.value = value
    }
    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(Int.self))
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// 已完成用时或指标限定秒数，必须为有限正数。
public struct PositiveDuration: Codable, Hashable, Sendable {
    public let value: TimeInterval

    public init(_ value: TimeInterval) throws {
        guard value.isFinite && value > 0 else { throw ContractError.invalidValue("PositiveDuration must be positive and finite") }
        self.value = value
    }
    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(TimeInterval.self))
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// 有效心率读数或汇总值，必须为有限正数。
public struct HeartRateValue: Codable, Hashable, Sendable {
    public let value: Double

    public init(_ value: Double) throws {
        guard value.isFinite && value > 0 else { throw ContractError.invalidValue("HeartRateValue must be positive and finite") }
        self.value = value
    }
    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(Double.self))
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
