import Foundation

/// v2 确定性切段：词表可维护，结构规则固定。只匹配归一化副本，不改写课表原文。
struct JevSegmenter {
    struct Rules: Codable {
        var version: String
        var titles: [String]
        var formats: [String]
        var endings: [String]
        var modifiers: [String]
        enum CodingKeys: String, CodingKey {
            case version, titles = "段标题", formats = "训练格式", endings = "段结尾", modifiers = "修饰词"
        }
        init(prompts: PromptTemplate) throws {
            do {
                self = try JSONDecoder().decode(Self.self, from: Data(contentsOf:
                    prompts.directory.appendingPathComponent("segment-rules.zh.json")))
                guard version.split(separator: ".").first == "2",
                      [titles, formats, endings, modifiers].allSatisfy({ !$0.isEmpty && $0.allSatisfy({
                          !JevSegmenter.normalize($0).isEmpty
                      }) }) else { throw AIGatewayFailure.missingConfiguration }
            } catch { throw AIGatewayFailure.missingConfiguration }
        }
    }
    let rules: Rules

    static func normalize(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    private func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
    private func pattern(_ word: String) -> String {
        Self.normalize(word).split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: #"\s*"#)
    }
    func isTitle(_ text: String) -> Bool {
        let text = Self.normalize(text)
        return rules.titles.contains { word in
            let title = Self.normalize(word).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            // WOD 标题允许带编号，例如 WOD1；其余标题只能整行出现，可带冒号。
            let suffix = title == "wod" ? #"\s*\d*"# : ""
            return matches("^" + pattern(title) + suffix + #"\s*:?$"#, text)
        }
    }
    func isStart(_ text: String) -> Bool {
        let text = Self.normalize(text)
        if isTitle(text) || rules.formats.contains(where: { matches(pattern($0), text) }) { return true }
        // 数字 + 轮 / round(s) / rouna(s)；中文后不加词边界，英文防止误匹配词的一部分。
        let rounds = #"\d+\s*(轮|rounds?\b|rounas?\b)"#
        // N 分钟循环，以及整行至少三个数字的次数序列，例如 21-15-9。
        let timedOrReps = #"\d+\s*分钟循环|^\d+(\s*-\s*\d+){2,}$"#
        // N 组须单独成行，或紧跟冒号、逗号（允许空白）；“5组每组3次”不触发。
        let sets = #"^\d+\s*[组組]\s*([:,].*)?$"#
        // For time 的既有 OCR 容错：f/t、o/0、i/1/l；rounas 在轮次结构中处理。
        let forTime = #"[ft][o0]r\s*t[i1l]me"#
        // 修饰词只描述本段，不单独触发开段；同一行另有 AMRAP 等明确格式时仍按格式判断。
        return matches([rounds, timedOrReps, sets, forTime].joined(separator: "|"), text)
    }
    func isEnd(_ text: String) -> Bool {
        let text = Self.normalize(text)
        return rules.endings.contains { word in
            let word = Self.normalize(word)
            // 带冒号的结尾词（如 TC:）匹配行首标签；其他结尾词允许行内出现。
            if word.hasSuffix(":") {
                return matches("^" + pattern(String(word.dropLast()).trimmingCharacters(in: .whitespaces)) + #"\s*:"#, text)
            }
            return matches(pattern(word), text)
        }
    }
    func segments(_ texts: [String]) -> [[Int]] {
        var result: [[Int]] = []
        var previousStart = false, previousEnd = false
        for (index, text) in texts.enumerated() {
            let start = isStart(text) || previousEnd
            // 与参考 segments_rule2 一致：结尾的下一行开段；连续开头行合并为同一段。
            if result.isEmpty || (start && !previousStart) { result.append([]) }
            result[result.count - 1].append(index)
            previousStart = start
            previousEnd = isEnd(text)
        }
        return result
    }
}
