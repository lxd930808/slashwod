import Foundation

/// 空输入始终映射 nil；未编辑的体重保留原值，不能将换算舍入值回写。
public struct PersonalProfileDraft {
    public var nickname: String
    public var birthMonth: String
    public var sex: KnownSex?
    public var height: String
    public var manualMaximumHeartRate: String
    public var bodyWeight: String
    public let original: PersonalProfile
    public let weightUnit: WeightUnit
    private let initialWeightText: String

    public init(profile: PersonalProfile, preferences: DisplayPreferences) throws {
        original = profile; weightUnit = preferences.weightUnit
        nickname = profile.nickname ?? ""
        birthMonth = profile.birthMonth.map { String(format: "%04d-%02d", $0.year, $0.month) } ?? ""
        manualMaximumHeartRate = profile.manualMaximumHeartRate.map { NSDecimalNumber(value: $0.value).stringValue } ?? ""
        sex = profile.sex
        height = profile.height.map { NSDecimalNumber(decimal: $0.centimetres).stringValue } ?? ""
        bodyWeight = try profile.bodyWeight.map {
            NSDecimalNumber(decimal: try WeightDisplay.display($0, preferences: preferences).value).stringValue
        } ?? ""
        initialWeightText = bodyWeight
    }
    public func confirmed() throws -> PersonalProfile {
        let monthText = birthMonth.trimmingCharacters(in: .whitespacesAndNewlines)
        let month: YearMonth?
        if monthText.isEmpty { month = nil }
        else {
            let parts = monthText.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 2, let year = Int(parts[0]), let number = Int(parts[1]) else {
                throw ProfileInputError.invalidBirthMonth
            }
            do { month = try YearMonth(year: year, month: number) }
            catch { throw ProfileInputError.invalidBirthMonth }
        }
        let heightValue = try decimal(height, field: "身高")
        let weight: Weight?
        if bodyWeight == initialWeightText { weight = original.bodyWeight }
        else { weight = try decimal(bodyWeight, field: "体重").map { try Weight(value: $0, unit: weightUnit) } }
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        return try PersonalProfile(nickname: name.isEmpty ? nil : name, birthMonth: month, sex: sex,
            height: heightValue.map { try Height(centimetres: $0) }, bodyWeight: weight,
            manualMaximumHeartRate: decimal(manualMaximumHeartRate, field: "最大心率").map { try HeartRateValue(NSDecimalNumber(decimal: $0).doubleValue) })
    }
    private func decimal(_ input: String, field: String) throws -> Decimal? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard text.range(of: "^[0-9]+([.][0-9]+)?$", options: .regularExpression) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN, value > 0 else { throw ProfileInputError.invalidNumber(field) }
        return value
    }
}
public enum ProfileInputError: Error, LocalizedError {
    case invalidBirthMonth, invalidNumber(String)
    public var errorDescription: String? {
        switch self {
        case .invalidBirthMonth: "出生年月请填写有效的年-月，例如 1990-04；也可留空。"
        case .invalidNumber(let field): "\(field)请填写大于 0 的数字，也可留空。"
        }
    }
}
