import Foundation

/// 离线兜底：只提取明确写出的值，所有结果都必须经用户核对。没有网络或档案写入。
public struct LocalAbilityTextParser: Sendable {
    private let catalog: MovementCatalog
    public init(catalog: MovementCatalog) { self.catalog = catalog }

    public func parse(_ sources: [AbilityTextSource]) -> [AbilityTextCandidate] {
        sources.flatMap { source in
            source.text.components(separatedBy: CharacterSet(charactersIn: "，,；;。\n"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                .map { quote in
                    let matches = catalog.movements.compactMap { movement -> (CatalogMovement, Int)? in
                        let length = names(for: movement)
                            .filter { alias in
                                let pattern = NSRegularExpression.escapedPattern(for: alias)
                                let bounded = alias.first?.isASCII == true ? "(?<![a-z])" + pattern + "(?![a-z])" : pattern
                                return quote.range(of: bounded, options: [.regularExpression, .caseInsensitive]) != nil
                            }.map(\.count).max()
                        return length.map { (movement, $0) }
                    }
                    let longest = matches.map { $0.1 }.max()
                    let movements = matches.filter { $0.1 == longest }.map { $0.0 }
                    // 多个动作或泛称歧义交由用户选择，绝不默认指定变式。
                    let fields = movements.count == 1 ? fields(in: quote, movement: movements[0]) : AbilityFormPrefill()
                    return AbilityTextCandidate(sourceID: source.id, quote: quote, movementIDs: movements.map(\.id), fields: fields)
                }
        }
    }

    private func names(for movement: CatalogMovement) -> [String] {
        (movement.aliases + [movement.chineseName, movement.englishName])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func captures(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private func fields(in quote: String, movement: CatalogMovement) -> AbilityFormPrefill {
        var result = AbilityFormPrefill()
        var text = quote
        if let date = captures(#"(\d{4})[-/年](\d{1,2})[-/月](\d{1,2})日?"#, text) {
            result.performedOn = try? CalendarDay(year: Int(date[1]) ?? 0, month: Int(date[2]) ?? 0, day: Int(date[3]) ?? 0)
            text = text.replacingOccurrences(of: date[0], with: "")
        }
        // 未指定年份、去年/以前等日期仍需手工核对，不把它们变成今日。
        let number = #"(\d+(?:\.\d+)?)"#
        if let reps = captures(#"(?:×|x)\s*(\d+)(?![\d.])\s*(?!组)"#, text)
            ?? captures(#"(\d+)\s*(?:次|个)"#, text) { result.repetitions = Int(reps[1]) }
        if let seconds = captures(number + #"\s*(?:秒|s\b)"#, text) { result.seconds = Double(seconds[1]) }
        if let minutes = captures(number + #"\s*(?:分钟|分|min\b)"#, text), let value = Double(minutes[1]) {
            result.seconds = value * 60 + (result.seconds ?? 0)
        }
        switch movement.capability {
        case .strength:
            if let weight = captures(number + #"\s*(kg|lb|公斤|千克|磅)"#, text) {
                result.amount = Decimal(string: weight[1])
                result.weightUnit = ["lb", "磅"].contains(weight[2].lowercased()) ? .lb : .kg
            } else {
                // 仅接收动作名后的重量，不把「做 5 次」的 5 当成重量。
                for name in names(for: movement).sorted(by: { $0.count > $1.count }) {
                    if let weight = captures(NSRegularExpression.escapedPattern(for: name) + #"\s*"# + number + #"(?![\d.]|\s*(?:次|个|组))"#, text) {
                        result.amount = Decimal(string: weight[1]); break
                    }
                }
            }
            if captures(#"(?:1\s*rm|单次最大)"#, text) != nil { result.oneRepMax = true }
        case .skill:
            if captures(#"(?:不会|不能|做不了|还没学会)"#, text) != nil { result.mastery = .cannot }
            else if captures(#"(?:能做|会做|已经学会|已掌握)"#, text) != nil { result.mastery = .can }
            fallthrough
        case .aerobic:
            if let distance = captures(number + #"\s*(km\b|公里|千米|m\b|米)"#, text) {
                result.amount = Decimal(string: distance[1])
                result.distanceUnit = ["km", "公里", "千米"].contains(distance[2].lowercased()) ? .km : .m
            }
            if let cal = captures(number + #"\s*cal\b"#, text) {
                result.amount = Decimal(string: cal[1]); result.machineCalories = true
            }
        }
        return result
    }
}
