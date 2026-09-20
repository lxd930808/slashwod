import Foundation

/// 显示结果不是 Weight，不能直接用作原始能力成绩；原值供详情与核对使用。
public struct DisplayedWeight: Equatable, Sendable {
    public let original: Weight
    public let value: Decimal
    public let unit: WeightUnit
    public var isConverted: Bool { original.unit != unit }
}

public enum WeightDisplay {
    public static let defaultPreferences = DisplayPreferences(weightUnit: .kg)
    /// 精确单位关系：1 lb = 0.45359237 kg；全程 Decimal，不经二进制浮点数。
    private static let kilogramsPerPound = Decimal(string: "0.45359237")!

    /// 当前值与历史共用：保留两位小数，正数恰好中点时向上（.plain）。
    /// 每次从原始 Weight 计算，绝不从上一次显示值反向计算。
    public static func display(_ weight: Weight, preferences: DisplayPreferences = defaultPreferences) throws -> DisplayedWeight {
        var value = try convertedValue(weight, to: preferences.weightUnit)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return DisplayedWeight(original: weight, value: rounded, unit: preferences.weightUnit)
    }

    /// 比较用未显示舍入的标准重量；不以 kg／lb 的原始数字大小比较。
    public static func compare(_ lhs: Weight, _ rhs: Weight) throws -> ComparisonResult {
        var left = try convertedValue(lhs, to: .kg)
        var right = try convertedValue(rhs, to: .kg)
        return NSDecimalCompare(&left, &right)
    }

    private static func convertedValue(_ weight: Weight, to unit: WeightUnit) throws -> Decimal {
        guard weight.unit != unit else { return weight.value }
        var input = weight.value
        var factor = kilogramsPerPound
        var result = Decimal()
        let error = unit == .kg
            ? NSDecimalMultiply(&result, &input, &factor, .plain)
            : NSDecimalDivide(&result, &input, &factor, .plain)
        guard error == .noError || error == .lossOfPrecision else {
            throw ContractError.invalidValue("weight conversion overflow or underflow")
        }
        return result
    }
}
