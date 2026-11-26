import Foundation

/// 按白板和群课表中明确的段落标记切分，未标注的文字沿用当前分段。
public enum CourseStageParser {
    public static func stages(in text: String, defaultPart: TrainingPart = .wod) -> [WorkoutStage] {
        sections(in: [text], defaultPart: defaultPart).map(\.stage)
    }

    struct Section {
        let stage: WorkoutStage
        let sourceIndices: [Int]
    }

    static func sections(in sources: [String], defaultPart: TrainingPart = .wod) -> [Section] {
        let heading = #"(?i)^\s*(?:[^:：]{1,25}(?:课表|馆课)\s*[:：]\s*)?(?:(热身(?:参考)?|warm[ -]?up|力量(?:[/／与和]技巧)?|技巧|体操|strength(?:\s*(?:&|and)\s*skill)?|skill|素质|conditioning|wod)(?=\s|[0-9:：]|$)|(?:part\s+|第\s*)?([a-z]|[0-9]{1,2})(?:\s*[段节])?(?=\s*[:：.、)）·—–-]|$))\s*[:：.、)）·—–-]?\s*"#
        let regex = try? NSRegularExpression(pattern: heading)
        var stages: [Section] = []
        var title = defaultPart.captureTitle
        var part = defaultPart
        var warmup = false
        var lines: [String] = []
        var sourceIndices: [Int] = []
        var namedPart = false
        var hasBody = false
        func finish() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard hasBody else { return }
            let role = namedPart ? inferredPart(body, defaultPart: part) : part
            let stage = WorkoutStage(id: UUID().uuidString, title: title, partRole: role, text: body,
                timer: warmup ? nil : StageTimerSpec.infer(from: body), isWarmup: warmup)
            stages.append(Section(stage: stage, sourceIndices: sourceIndices))
        }
        let separators = CharacterSet.newlines.union(CharacterSet(charactersIn: "；;"))
        let linesWithSources = sources.enumerated().flatMap { index, source in
            source.components(separatedBy: separators).map { (index, $0) }
        }
        for (sourceIndex, rawLine) in linesWithSources {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let normalized = line.folding(options: [.widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            if let match = regex?.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
               let prefix = Range(match.range, in: normalized) {
                // 数字加点后接动作常见于动作列表，只有显式「第 N 段」才当作数字阶段。
                let prefixText = normalized[prefix]
                let partMarker = Range(match.range(at: 2), in: normalized).map { String(normalized[$0]) }
                if partMarker?.first?.isNumber != true || prefixText.hasPrefix("第") {
                    finish()
                    lines.removeAll(keepingCapacity: true)
                    sourceIndices.removeAll(keepingCapacity: true)
                    hasBody = false
                    namedPart = partMarker != nil
                    let category = Range(match.range(at: 1), in: normalized)
                        .map { String(normalized[$0]).lowercased() } ?? ""
                    warmup = category.hasPrefix("热身") || category.hasPrefix("warm")
                    let body = String(line.dropFirst(prefixText.count))
                    if let partMarker {
                        title = "Part " + partMarker.uppercased()
                        part = inferredPart(body, defaultPart: defaultPart)
                    } else if warmup {
                        title = "热身参考"
                        part = defaultPart
                    } else {
                        part = inferredPart(category, defaultPart: defaultPart)
                        title = part.captureTitle
                    }
                    lines.append(line)
                    sourceIndices.append(sourceIndex)
                    hasBody = !body.isEmpty
                    continue
                }
            }
            lines.append(line)
            sourceIndices.append(sourceIndex)
            hasBody = true
        }
        finish()
        return stages
    }

    public static func source(for text: String) -> WorkoutSource {
        let id = UUID().uuidString
        return WorkoutSource(id: id, occurrence: id, text: text, unitStatus: TrainingSection.textUnitStatus(text))
    }

    private static func inferredPart(_ text: String, defaultPart: TrainingPart) -> TrainingPart {
        if text.range(of: #"(?i)\b(?:wod|amrap|for\s+time|tabata)\b"#, options: .regularExpression) != nil { return .wod }
        if text.range(of: #"(?i)素质|\bconditioning\b"#, options: .regularExpression) != nil { return .conditioning }
        if case .emom? = StageTimerSpec.infer(from: text) { return .strengthAndSkill }
        if text.range(of: #"(?i)力量|技巧|体操|举重|技术|\b(?:strength|skill)\b"#, options: .regularExpression) != nil { return .strengthAndSkill }
        return defaultPart
    }
}
