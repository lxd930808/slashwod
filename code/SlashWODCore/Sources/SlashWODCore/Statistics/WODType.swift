import Foundation

/// 只读取开练快照的文字，不推断动作组合，也不改写历史记录。
public enum WODType: String, CaseIterable, Sendable {
    case forTime = "For Time"
    case amrap = "AMRAP"
    case emom = "EMOM"
    case tabata = "Tabata"
    case interval = "Interval"
    case chipper = "Chipper"
    case other = "其他"

    public static func identify(in text: String) -> WODType? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let normalized = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return patterns.compactMap { type, expression -> (WODType, String.Index)? in
            guard let range = normalized.range(of: expression, options: .regularExpression) else { return nil }
            return (type, range.lowerBound)
        }.min { $0.1 < $1.1 }?.0 ?? .other
    }

    // 英文关键词允许紧接数字（AMRAP12），避免匹配普通单词中的子串。
    private static let patterns: [(WODType, String)] = [
        (.forTime, #"(?<![a-z])for[\s-]*time(?![a-z])|计时完成|计时赛"#),
        (.amrap, #"(?<![a-z])amrap(?![a-z])|尽可能多[的地]?[轮次]|尽量多[轮次]"#),
        (.emom, #"(?<![a-z])emom(?![a-z])|every\s+minute\s+on\s+the\s+minute|每(?:一|1)?\s*分钟"#),
        (.tabata, #"(?<![a-z])tabata(?![a-z])|塔巴塔"#),
        (.interval, #"(?<![a-z])intervals?(?![a-z])|every\s+\d+(?:\.\d+)?\s*(?:min(?:ute)?s?)(?![a-z])|rounds?\s+with\s+rest|间歇|每\s*[\d一二两三四五六七八九十]+(?:\.\d+)?\s*分钟"#),
        (.chipper, #"(?<![a-z])chipper(?![a-z])"#)
    ]
}
