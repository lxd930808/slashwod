import Foundation

public enum PlateCalculator {
    public enum Bar: Int, Codable, CaseIterable, Identifiable, Sendable {
        case men = 20, women = 15
        public var id: Int { rawValue }
    }

    public enum Plate: Int, Codable, CaseIterable, Sendable {
        // 以 1.25 kg 为单位，计算全程使用整数片重。
        case red = 20, blue = 16, yellow = 12, green = 8, white = 4, black = 2, fractional = 1

        public var kilograms: Decimal { Decimal(rawValue) * 1.25 }
        public var summary: String {
            switch self {
            case .red: "红25"
            case .blue: "蓝20"
            case .yellow: "黄15"
            case .green: "绿10"
            case .white: "白5"
            case .black: "黑2.5"
            case .fractional: "1.25"
            }
        }
    }

    public struct Load: Hashable, Sendable {
        public let bar: Bar
        public let platesPerSide: [Plate]
        public let totalKg: Decimal
        public var perSideKg: Decimal { (totalKg - Decimal(bar.rawValue)) / 2 }
        public var summary: String {
            let plates = platesPerSide.map(\.summary).joined(separator: " + ")
            return "单侧 \(perSideKg)kg：\(plates.isEmpty ? "空杆" : plates)"
        }
    }

    public struct PercentageLoad: Identifiable, Equatable, Sendable {
        public let percent: Int
        public let load: Load
        public var id: Int { percent }
    }

    public static func prescribedTargetKg(in text: String) -> Decimal? {
        let quantity = #"[0-9]+(?:\.[0-9]+)?"#
        let weight = quantity + #"\s*(kg|kgs|lb|lbs|磅|公斤|千克)(?![a-z])"#
        guard text.range(of: #"哑铃|壶铃|dumbbells?|kettlebells?|\b(?:db|kb)\b"#,
                         options: [.regularExpression, .caseInsensitive]) == nil,
              text.range(of: quantity + #"\s*[/／–-]\s*"# + weight, options: [.regularExpression, .caseInsensitive]) == nil,
              let regex = try? NSRegularExpression(pattern: "(" + quantity + #")\s*(kg|kgs|lb|lbs|磅|公斤|千克)(?![a-z])"#,
                                                    options: .caseInsensitive) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let match = matches.first,
              let range = Range(match.range(at: 1), in: text), let full = Range(match.range, in: text),
              let value = Decimal(string: String(text[range]), locale: Locale(identifier: "en_US_POSIX")),
              let unit = TrainingSection.explicitWeightUnit(in: String(text[full])), value > 0 else { return nil }
        return unit == .kg ? value : value * 0.45359237
    }

    public static func calculate(targetKg: Decimal, bar: Bar = .men) -> Load? {
        guard !targetKg.isNaN, targetKg >= 0, targetKg <= 1_000 else { return nil }
        let extra = max(0, targetKg - Decimal(bar.rawValue))
        var units = NSDecimalNumber(decimal: (extra + 1.25) / 2.5).intValue
        var plates: [Plate] = []
        for plate in Plate.allCases {
            plates += Array(repeating: plate, count: units / plate.rawValue)
            units %= plate.rawValue
        }
        let perSide = plates.reduce(0) { $0 + $1.rawValue }
        return Load(bar: bar, platesPerSide: plates, totalKg: Decimal(bar.rawValue) + Decimal(perSide) * 2.5)
    }

    public static func calculate(oneRepMaxKg: Decimal, percent: Int, bar: Bar = .men) -> Load? {
        guard (50...100).contains(percent), !oneRepMaxKg.isNaN, oneRepMaxKg > 0 else { return nil }
        return calculate(targetKg: oneRepMaxKg * Decimal(percent) / 100, bar: bar)
    }

    public static func referenceTable(oneRepMaxKg: Decimal, bar: Bar = .men) -> [PercentageLoad] {
        stride(from: 50, through: 100, by: 5).compactMap { percent in
            calculate(oneRepMaxKg: oneRepMaxKg, percent: percent, bar: bar).map {
                PercentageLoad(percent: percent, load: $0)
            }
        }
    }
}
