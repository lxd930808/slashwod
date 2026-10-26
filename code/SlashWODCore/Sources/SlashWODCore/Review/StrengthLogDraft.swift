import Foundation

/// 仅用于核对，缺项可以留空，不能直接作为已完成记录保存。
public struct StrengthLogDraftRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var movement: MovementID?
    public var amount: String
    public var unit: WeightUnit?
    public var repetitions: String
    public var sets: String
    public var notice: String?
    public var source: StrengthLogSource?

    public init(movement: MovementID? = nil, amount: String = "", unit: WeightUnit? = nil,
                repetitions: String = "", sets: String = "", notice: String? = nil, source: StrengthLogSource? = nil) {
        id = UUID(); self.movement = movement; self.amount = amount; self.unit = unit
        self.repetitions = repetitions; self.sets = sets; self.notice = notice; self.source = source
    }
    public init(entry: StrengthLogEntry) {
        self.init(movement: entry.movement, amount: NSDecimalNumber(decimal: entry.weight.value).stringValue,
                  unit: entry.weight.unit, repetitions: String(entry.repetitions.value), sets: String(entry.sets))
    }
    public func entry() throws -> StrengthLogEntry {
        guard let movement, let unit, let value = Decimal(string: amount),
              let repetitions = Int(repetitions), let sets = Int(sets) else {
            throw ContractError.invalidValue("incomplete strength row")
        }
        return try StrengthLogEntry(movement: movement, weight: Weight(value: value, unit: unit),
                                    repetitions: RepetitionCount(repetitions), sets: sets)
    }
}

public struct LocalStrengthLogParser: Sendable {
    public let catalog: MovementCatalog
    public init(catalog: MovementCatalog) { self.catalog = catalog }

    private struct AliasMatcher: Sendable {
        let movement: MovementID
        let regex: NSRegularExpression
    }

    /// 内置目录不可替换；所有 parser 共用只编译一次的力量动作匹配器。
    /// Result 保留目录或正则加载失败的抛错语义，不静默漏掉动作。
    private static let aliasMatchers: Result<[AliasMatcher], any Error> = Result {
        try MovementCatalog().movements.filter { $0.capability == .strength }.flatMap { movement in
            try (movement.aliases + [movement.chineseName, movement.englishName]).map { alias in
                let escaped = NSRegularExpression.escapedPattern(for: alias)
                let bounded = alias.first?.isASCII == true ? "(?<![a-z])" + escaped + "(?![a-z])" : escaped
                return AliasMatcher(movement: movement.id,
                    regex: try NSRegularExpression(pattern: bounded, options: .caseInsensitive))
            }
        }
    }

    // 模式均为代码内常量；只在首次使用时编译，不在逐行解析时构造。
    private static let setsPattern = try! NSRegularExpression(pattern: #"(\d+)\s*(?:组\s*[x×*]?|[x×*]|sets?\s+of)\s*(\d+)\s*次?"#, options: .caseInsensitive)
    private static let ladderPattern = try! NSRegularExpression(pattern: #"\d+(?:\s*-\s*\d+)+"#, options: .caseInsensitive)
    private static let percentPattern = try! NSRegularExpression(pattern: #"(?:@\s*)?(?<![\d.])(\d+(?:\.\d+)?)\s*%"#, options: .caseInsensitive)
    private static let unitWeightPattern = try! NSRegularExpression(pattern: #"(?:@\s*)?(\d+(?:\.\d+)?)\s*(kg|lb|公斤|千克|磅)"#, options: .caseInsensitive)
    private static let markedWeightPattern = try! NSRegularExpression(pattern: #"@\s*(\d+(?:\.\d+)?)(?![\d.%])"#, options: .caseInsensitive)
    private static let bareWeightPattern = try! NSRegularExpression(pattern: #"(?<![\d.])(\d+(?:\.\d+)?)(?![\d.%])"#, options: .caseInsensitive)

    public func parse(_ section: TrainingSection, profile: AbilityProfile) throws -> [StrengthLogDraftRow] {
        let matchers = try Self.aliasMatchers.get()
        return try section.text.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ";；"))).flatMap { line -> [StrengthLogDraftRow] in
            let range = NSRange(line.startIndex..., in: line)
            let matches = matchers.compactMap { matcher -> (MovementID, NSRange)? in
                guard let match = matcher.regex.firstMatch(in: line, range: range) else { return nil }
                return (matcher.movement, match.range)
            }
            // “高翻”内的“翻”不另算动作；不同位置的多个动作或同名歧义必须让用户选择。
            let candidates = Set(matches.filter { match in
                !matches.contains { other in
                    other.1.length > match.1.length && NSIntersectionRange(other.1, match.1) == match.1
                }
            }.map { $0.0 })
            guard !candidates.isEmpty else { return [] }
            let movement = candidates.count == 1 ? candidates.first : nil
            var remaining = line
            var counts: [(Int, Int)] = []
            if let match = capture(Self.setsPattern, in: line),
               let sets = Int(match[1]), let reps = Int(match[2]), sets > 0, reps > 0 {
                counts = [(reps, sets)]; remaining = remaining.replacingOccurrences(of: match[0], with: "")
            } else if let match = capture(Self.ladderPattern, in: line) {
                let reps = match[0].split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard reps.allSatisfy({ $0 > 0 }) else { return [] }
                // 相同次数合并，按首次出现顺序排列。
                for rep in reps {
                    if let index = counts.firstIndex(where: { $0.0 == rep }) { counts[index].1 += 1 }
                    else { counts.append((rep, 1)) }
                }
                remaining = remaining.replacingOccurrences(of: match[0], with: "")
            }
            guard !counts.isEmpty else { return [] }
            var amount = ""
            var unit: WeightUnit?
            var notice: String?
            if let percent = capture(Self.percentPattern, in: remaining),
               let value = Decimal(string: percent[1]), value > 0 {
                if let movement, let reference = try OneRepMaxResolver.resolve(movement, profile: profile) {
                    var weight = reference.weight.value * value / 100
                    var rounded = Decimal()
                    NSDecimalRound(&rounded, &weight, 2, .plain)
                    amount = NSDecimalNumber(decimal: rounded).stringValue; unit = reference.weight.unit
                    notice = "按百分比换算，请核对"
                }
            } else if let weight = capture(Self.unitWeightPattern, in: remaining)
                        ?? capture(Self.markedWeightPattern, in: remaining)
                        ?? capture(Self.bareWeightPattern, in: remaining) {
                amount = weight[1]
                // 只把这一处数字及其单位交给 051 规则，不传播同段其他单位。
                unit = section.weightUnit(forWeightText: weight[0])
            }
            return counts.map { StrengthLogDraftRow(movement: movement, amount: amount, unit: unit,
                                                    repetitions: String($0.0), sets: String($0.1), notice: notice, source: .course) }
        }
    }

    private func capture(_ regex: NSRegularExpression, in text: String) -> [String]? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
}
