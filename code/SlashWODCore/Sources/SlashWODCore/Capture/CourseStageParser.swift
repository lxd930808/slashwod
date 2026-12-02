import Foundation

/// 按白板和群课表中明确的段落标记切分，未标注的文字沿用当前分段；在多日列表或同段中英双语场景下自动收敛到目标单日中文课表。
public enum CourseStageParser {
    public static func stages(in text: String, defaultPart: TrainingPart = .wod, targetDay: CalendarDay? = nil) -> [WorkoutStage] {
        sections(in: [text], defaultPart: defaultPart, targetDay: targetDay).map(\.stage)
    }

    struct Section {
        let stage: WorkoutStage
        let sourceIndices: [Int]
    }

    private static let headingPattern = #"(?i)^\s*(?:[^:：]{1,25}(?:课表|馆课)\s*[:：]\s*)?(?:(热身(?:参考)?|warm[ -]?up|放松|cool[ -]?down|拉伸收尾|力量(?:[/／与和]技巧)?|技巧|体操|strength(?:\s*(?:&|and)\s*skill)?|skill|素质|conditioning|wod(?:\s*[0-9]{1,2})?)(?=\s|[0-9:：]|$)|(?:part\s+|第\s*)?([a-z]|[0-9]{1,2})(?:\s*[段节])?(?:\s+(?:力量(?:[/／]技巧)?|技巧|WOD|素质|放松|热身|strength|skill|conditioning|warm[ -]?up|cool[ -]?down))?(?=\s*[:：.、)）·—–-]|$))\s*[:：.、)）·—–-]?\s*"#
    private static let headingRegex = try? NSRegularExpression(pattern: headingPattern)

    static func sections(in sources: [String], defaultPart: TrainingPart = .wod, targetDay: CalendarDay? = nil) -> [Section] {
        var stages: [Section] = []
        var title = defaultPart.captureTitle
        var part = defaultPart
        var referenceKind: WorkoutStageKind?
        var entries: [(sourceIndex: Int, line: String)] = []
        var namedPart = false
        var hasBody = false
        func finish() {
            guard hasBody else { return }
            let collapsed = collapseBilingualEntries(entries)
            let body = collapsed.map(\.line).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return }
            let role = referenceKind?.defaultRole ?? (namedPart ? inferredPart(body, defaultPart: part) : part)
            let stage = WorkoutStage(id: UUID().uuidString, title: title, partRole: role, text: body,
                timer: referenceKind == nil ? StageTimerSpec.infer(from: body) : nil,
                isWarmup: referenceKind != nil, stageKind: referenceKind ?? WorkoutStage.kind(for: role))
            stages.append(Section(stage: stage, sourceIndices: collapsed.map(\.sourceIndex)))
        }
        let separators = CharacterSet.newlines.union(CharacterSet(charactersIn: "；;"))
        let rawEntries = sources.enumerated().flatMap { index, source in
            source.components(separatedBy: separators).compactMap { raw -> (sourceIndex: Int, line: String)? in
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                return trimmed.isEmpty ? nil : (index, trimmed)
            }
        }
        let filteredEntries = filterDatedEntries(rawEntries, targetDay: targetDay)
        for (sourceIndex, line) in filteredEntries {
            let normalized = line.folding(options: [.widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            if let match = headingRegex?.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
               let prefix = Range(match.range, in: normalized) {
                // 数字加点后接动作常见于动作列表，只有显式「第 N 段」才当作数字阶段。
                let prefixText = normalized[prefix]
                let partMarker = Range(match.range(at: 2), in: normalized).map { String(normalized[$0]) }
                if partMarker?.first?.isNumber != true || prefixText.hasPrefix("第") {
                    finish()
                    entries.removeAll(keepingCapacity: true)
                    hasBody = false
                    namedPart = partMarker != nil
                    let category = Range(match.range(at: 1), in: normalized)
                        .map { String(normalized[$0]).lowercased() } ?? ""
                    referenceKind = WorkoutStageKind.referenceKind(in: category.isEmpty ? String(prefixText) : category)
                    let body = String(line.dropFirst(prefixText.count))
                    if let partMarker {
                        title = "Part " + partMarker.uppercased()
                        part = inferredPart(line, defaultPart: defaultPart)
                    } else if let referenceKind {
                        title = referenceKind == .warmup ? "热身参考" : referenceKind.title
                        part = defaultPart
                    } else {
                        part = inferredPart(category, defaultPart: defaultPart)
                        title = part.captureTitle
                    }
                    entries.append((sourceIndex, line))
                    hasBody = !body.isEmpty
                    continue
                }
            }
            entries.append((sourceIndex, line))
            hasBody = true
        }
        finish()
        return stages
    }

    public static func source(for text: String) -> WorkoutSource {
        let id = UUID().uuidString
        return WorkoutSource(id: id, occurrence: id, text: text, unitStatus: TrainingSection.textUnitStatus(text))
    }

    static func inferredPart(_ text: String, defaultPart: TrainingPart) -> TrainingPart {
        if text.range(of: #"(?i)\b(?:wod(?:\s*[0-9]{1,2})?|amrap|for\s+time|tabata)\b|分钟循环|最多轮数|尽可能多轮|计时(?:完成|赛)"#, options: .regularExpression) != nil { return .wod }
        if text.range(of: #"(?i)素质|\bconditioning\b"#, options: .regularExpression) != nil { return .conditioning }
        if case .emom? = StageTimerSpec.infer(from: text) { return .strengthAndSkill }
        if text.range(of: #"(?i)力量|技巧|体操|举重|技术|\b(?:strength|skill)\b"#, options: .regularExpression) != nil { return .strengthAndSkill }
        return defaultPart
    }

    // MARK: - 多日课表列表按目标日期筛选

    private struct PartialDate: Hashable {
        let year: Int?
        let month: Int
        let day: Int
    }

    private static let dottedOrISODateRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:[^\d]{0,16}?\s+)?(20[0-9]{2})[./-](1[0-2]|0?[1-9])[./-](3[01]|[12][0-9]|0?[1-9])(?:\s+(?:[0-2]?[0-9]:[0-5][0-9](?::[0-5][0-9])?|周[一二三四五六日天]|星期[一二三四五六日天]))*\s*$"#
    )
    private static let chineseDateRegex = try? NSRegularExpression(
        pattern: #"^\s*(?:[^\d]{0,16}?\s+)?(?:(20[0-9]{2})\s*年\s*)?(1[0-2]|0?[1-9])\s*月\s*(3[01]|[12][0-9]|0?[1-9])\s*[日号](?:\s+(?:[0-2]?[0-9]:[0-5][0-9](?::[0-5][0-9])?|周[一二三四五六日天]|星期[一二三四五六日天]))*\s*$"#
    )

    private static let shortDateRegex = try? NSRegularExpression(
        pattern: #"^\s*(1[0-2]|0?[1-9])[/.-](3[01]|[12][0-9]|0?[1-9])(?:\s*(?:周[一二三四五六日天]|星期[一二三四五六日天]|课表|馆课))*\s*$"#
    )

    private static func parsedDateHeader(_ line: String) -> PartialDate? {
        let norm = line.folding(options: [.widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: CharacterSet(charactersIn: "【】[]：:").union(.whitespaces))
        let nsRange = NSRange(norm.startIndex..., in: norm)
        if let match = dottedOrISODateRegex?.firstMatch(in: norm, range: nsRange),
           let yRange = Range(match.range(at: 1), in: norm),
           let mRange = Range(match.range(at: 2), in: norm),
           let dRange = Range(match.range(at: 3), in: norm),
           let year = Int(norm[yRange]), let month = Int(norm[mRange]), let day = Int(norm[dRange]),
           (try? CalendarDay(year: year, month: month, day: day)) != nil {
            return PartialDate(year: year, month: month, day: day)
        }
        if let match = chineseDateRegex?.firstMatch(in: norm, range: nsRange),
           let mRange = Range(match.range(at: 2), in: norm),
           let dRange = Range(match.range(at: 3), in: norm),
           let month = Int(norm[mRange]), let day = Int(norm[dRange]) {
            let year = Range(match.range(at: 1), in: norm).flatMap { Int(norm[$0]) }
            guard (try? CalendarDay(year: year ?? 2024, month: month, day: day)) != nil else { return nil }
            return PartialDate(year: year, month: month, day: day)
        }
        if let match = shortDateRegex?.firstMatch(in: norm, range: nsRange),
           let mRange = Range(match.range(at: 1), in: norm),
           let dRange = Range(match.range(at: 2), in: norm),
           let month = Int(norm[mRange]), let day = Int(norm[dRange]),
           (try? CalendarDay(year: 2024, month: month, day: day)) != nil {
            return PartialDate(year: nil, month: month, day: day)
        }
        return nil
    }

    private static func isListChrome(_ line: String) -> Bool {
        let norm = line.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if norm.range(of: #"^(?:[<>‹›]\s*)?(?:wod\s*列表|选择日期|填写成绩|查看成绩|立即预约|预约课程)$"#, options: .regularExpression) != nil {
            return true
        }
        if norm.range(of: #"^[0-2]?[0-9]:[0-5][0-9](?:\s*(?:5g|4g|lte|wi-?fi|[0-9]{1,3}%?))*$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func isCardBannerAboveDate(_ line: String) -> Bool {
        let norm = line.folding(options: [.widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !norm.contains(where: \.isNumber) else { return false }
        if let match = headingRegex?.firstMatch(in: norm, range: NSRange(norm.startIndex..., in: norm)),
           match.range.location == 0 {
            return false
        }
        return norm.range(of: #"(?:常规课|团课|公开课|训练营|综合体能)$"#, options: .regularExpression) != nil
    }

    private static func filterDatedEntries(
        _ entries: [(sourceIndex: Int, line: String)],
        targetDay: CalendarDay?
    ) -> [(sourceIndex: Int, line: String)] {
        let detectedDates = entries.compactMap { parsedDateHeader($0.line) }
        guard Set(detectedDates).count >= 2 else { return entries }

        struct DatedBlock {
            let date: PartialDate
            var entries: [(sourceIndex: Int, line: String)]
        }
        var blocks: [DatedBlock] = []
        for entry in entries {
            if isListChrome(entry.line) { continue }
            if let date = parsedDateHeader(entry.line) {
                if !blocks.isEmpty {
                    while let last = blocks[blocks.count - 1].entries.last, isCardBannerAboveDate(last.line) {
                        blocks[blocks.count - 1].entries.removeLast()
                    }
                }
                blocks.append(DatedBlock(date: date, entries: []))
                continue
            }
            guard !blocks.isEmpty else { continue }
            if blocks[blocks.count - 1].entries.isEmpty, isCardBannerAboveDate(entry.line) {
                continue
            }
            blocks[blocks.count - 1].entries.append(entry)
        }
        let nonEmpty = blocks.filter { !$0.entries.isEmpty }
        guard !nonEmpty.isEmpty else { return [] }
        guard let targetDay else { return nonEmpty[0].entries }

        let exactMatches = nonEmpty.filter { block in
            (block.date.year == nil || block.date.year == targetDay.year)
                && block.date.month == targetDay.month && block.date.day == targetDay.day
        }
        return exactMatches.flatMap(\.entries)
    }

    // MARK: - 同段中英文重复收敛为中文

    private static func collapseBilingualEntries(
        _ entries: [(sourceIndex: Int, line: String)]
    ) -> [(sourceIndex: Int, line: String)] {
        guard entries.count >= 2 else { return entries }
        var contentStart = 0
        let firstNorm = entries[0].line.folding(options: [.widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        if let match = headingRegex?.firstMatch(in: firstNorm, range: NSRange(firstNorm.startIndex..., in: firstNorm)),
           let prefix = Range(match.range, in: firstNorm),
           firstNorm[prefix.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty {
            contentStart = 1
        }
        let body = Array(entries[contentStart...])
        guard body.count >= 2 else { return entries }

        for split in 1..<body.count {
            let first = Array(body[..<split])
            let second = Array(body[split...])
            if isEnglishBlock(first), isChineseTranslationBlock(second, of: first) {
                var result = Array(entries[..<contentStart]) + second
                if second.count < first.count {
                    result.append(contentsOf: first[second.count...])
                }
                return result
            }
            if isEnglishBlock(second), isChineseTranslationBlock(first, of: second) {
                var result = Array(entries[..<contentStart]) + first
                if first.count < second.count {
                    result.append(contentsOf: second[first.count...])
                }
                return result
            }
        }
        return entries
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    private static func containsLatin(_ text: String) -> Bool {
        text.unicodeScalars.contains { ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x61 && $0.value <= 0x7A) }
    }

    private static func isEnglishBlock(_ block: [(sourceIndex: Int, line: String)]) -> Bool {
        !block.isEmpty && block.allSatisfy { !containsCJK($0.line) } && block.contains { containsLatin($0.line) }
    }

    private static func isChineseTranslationBlock(
        _ chinese: [(sourceIndex: Int, line: String)],
        of english: [(sourceIndex: Int, line: String)]
    ) -> Bool {
        guard chinese.contains(where: { containsCJK($0.line) }) else { return false }
        let letterLines = chinese.filter { containsCJK($0.line) || containsLatin($0.line) }
        let cjkLines = letterLines.filter { containsCJK($0.line) }
        guard !letterLines.isEmpty, cjkLines.count * 2 >= letterLines.count else { return false }

        let enFirstTimer = StageTimerSpec.infer(from: english[0].line)
        let zhFirstTimer = StageTimerSpec.infer(from: chinese[0].line)
        if enFirstTimer != nil || zhFirstTimer != nil {
            guard enFirstTimer == zhFirstTimer else { return false }
        }

        let overlap = min(english.count, chinese.count)
        // 若两段行数不同（如截图底部截断），至少需要 2 行重叠才能判定为同一训练的残缺译文。
        if english.count != chinese.count, overlap < 2 {
            return false
        }

        var matchedMovementLines = 0
        for index in 0..<overlap {
            switch compareBilingualLine(english: english[index].line, chinese: chinese[index].line) {
            case .mismatch:
                return false
            case .structuralMatch:
                break
            case .movementMatch:
                matchedMovementLines += 1
            }
        }
        return matchedMovementLines >= 1
    }

    private enum LineEquivalence {
        case mismatch
        case structuralMatch
        case movementMatch
    }

    private static func compareBilingualLine(english: String, chinese: String) -> LineEquivalence {
        if let enTimer = StageTimerSpec.infer(from: english),
           let zhTimer = StageTimerSpec.infer(from: chinese),
           enTimer == zhTimer {
            let enConcepts = bilingualConcepts(in: english)
            let zhConcepts = bilingualConcepts(in: chinese)
            if !enConcepts.isEmpty || !zhConcepts.isEmpty {
                return enConcepts.isDisjoint(with: zhConcepts) ? .mismatch : .movementMatch
            }
            return .structuralMatch
        }

        let enHasLetters = containsLatin(english) || containsCJK(english)
        let zhHasLetters = containsLatin(chinese) || containsCJK(chinese)
        let enNumbers = numericTokens(in: english)
        let zhNumbers = numericTokens(in: chinese)
        if !enHasLetters && !zhHasLetters {
            return (!enNumbers.isEmpty && enNumbers == zhNumbers) ? .structuralMatch : .mismatch
        }

        guard enNumbers == zhNumbers else { return .mismatch }
        let enConcepts = bilingualConcepts(in: english)
        let zhConcepts = bilingualConcepts(in: chinese)
        guard !enConcepts.isEmpty, !enConcepts.isDisjoint(with: zhConcepts) else { return .mismatch }
        let enShort = enConcepts.filter { $0.hasPrefix("short:") }
        let zhShort = zhConcepts.filter { $0.hasPrefix("short:") }
        if !enShort.isEmpty, !zhShort.isEmpty, enShort != zhShort {
            return .mismatch
        }
        return .movementMatch
    }

    private struct BilingualConceptRule: Sendable {
        let id: String
        let englishPatterns: [NSRegularExpression]
        let chineseSubstrings: [String]
    }

    private static let conceptRules: [BilingualConceptRule] = {
        let shorthand: [(id: String, en: [String], zh: [String])] = [
            ("hspu", ["hspu", "handstand push up", "handstand walk"], ["倒立撑", "倒立走", "倒立行走"]),
            ("ohs", ["overhead squat", "ohs"], ["过头蹲"]),
            ("front_squat", ["front squat", "fs"], ["前蹲"]),
            ("back_squat", ["back squat", "bs"], ["后蹲"]),
            ("goblet_squat", ["goblet squat"], ["高脚杯蹲", "高脚杯深蹲"]),
            ("air_squat", ["air squat", "(?<!overhead )(?<!front )(?<!back )(?<!goblet )(?<!split )squat"], ["徒手深蹲", "徒手蹲", "空蹲", "深蹲"]),
            ("bench_press", ["bench press", "bp"], ["卧推"]),
            ("strict_press", ["shoulder press", "strict press", "military press"], ["实力推", "严格推"]),
            ("push_press", ["push press"], ["借力推"]),
            ("devil_press", ["devil press"], ["魔鬼推"]),
            ("jerk", ["push jerk", "split jerk", "power jerk", "jerk"], ["半挺", "分腿挺", "上挺", "挺举"]),
            ("clean", ["power clean", "squat clean", "hang clean", "muscle clean", "clean"], ["高翻", "下蹲翻", "悬垂翻", "肌肉翻", "翻站"]),
            ("snatch", ["power snatch", "squat snatch", "hang snatch", "db snatch", "dumbbell snatch", "snatch"], ["高抓", "下蹲抓", "悬垂抓", "哑铃抓举", "抓举"]),
            ("deadlift", ["sumo deadlift", "deadlift", "rdl", "dl"], ["相扑硬拉", "罗马尼亚硬拉", "硬拉"]),
            ("thruster", ["thruster"], ["火箭推"]),
            ("c2b", ["chest to bar", "c2b", "ctb"], ["胸触杠"]),
            ("pull_up", ["pull up", "pullup", "chin up"], ["引体向上", "引体"]),
            ("push_up", ["(?<!handstand )push up", "pushup", "hrpu"], ["俯卧撑", "释手俯卧撑"]),
            ("muscle_up", ["bar muscle up", "ring muscle up", "bmu", "rmu", "muscle up", "mu"], ["杠上双力臂", "吊环双力臂", "双力臂"]),
            ("t2b", ["toes to bar", "t2b", "ttb", "knees to elbow", "k2e", "hanging knee raise"], ["脚触杠", "膝触肘", "悬垂举腿", "悬垂提膝"]),
            ("burpee", ["burpee"], ["波比"]),
            ("sit_up", ["ghd sit up", "sit up", "situp", "v up"], ["仰卧起坐", "两头起"]),
            ("wall_ball", ["wall ball", "wb", "wbs"], ["墙球"]),
            ("box_jump", ["box jump over", "burpee box jump", "box jump", "box step", "bjo", "bbjo"], ["跳箱", "波比跳箱", "登箱"]),
            ("jump_rope", ["double under", "single under", "crossover", "du", "su"], ["双摇", "单摇", "交叉跳绳"]),
            ("row", ["row", "rowing"], ["划船"]),
            ("ski", ["ski", "skierg"], ["滑雪"]),
            ("bike", ["echo bike", "assault bike", "air bike", "bike", "erg bike"], ["风阻单车", "单车", "自行车"]),
            ("run", ["shuttle run", "run"], ["折返跑", "跑步", "跑"]),
            ("lunge", ["walking lunge", "overhead lunge", "front rack lunge", "lunge"], ["箭步蹲", "弓步", "箭步走"]),
            ("kb_swing", ["kettlebell swing", "kb swing", "russian swing", "american swing", "kbs"], ["壶铃摆荡", "壶铃摇摆"]),
            ("rope_climb", ["rope climb"], ["爬绳"]),
            ("dip", ["ring dip", "bar dip", "dip"], ["吊环臂屈伸", "双杠臂屈伸", "臂屈伸"]),
            ("carry", ["farmer carry", "farmers walk", "sled push", "sled pull", "yoke"], ["农夫走", "推雪橇", "拉雪橇", "负重走"])
        ]

        func compileEnglish(_ phrase: String) -> NSRegularExpression? {
            let pattern = #"(?<![a-z0-9])(?:"# + phrase + #")(?:s|es)?(?![a-z0-9])"#
            return try? NSRegularExpression(pattern: pattern)
        }

        var rules: [BilingualConceptRule] = shorthand.map { item in
            BilingualConceptRule(
                id: "short:\(item.id)",
                englishPatterns: item.en.compactMap(compileEnglish),
                chineseSubstrings: item.zh
            )
        }

        if let catalog = try? MovementCatalog().movements {
            for movement in catalog {
                let rawTerms = [movement.englishName, movement.chineseName] + movement.aliases
                let enTerms = rawTerms.compactMap { term -> NSRegularExpression? in
                    guard !containsCJK(term), containsLatin(term) else { return nil }
                    let cleaned = normalizeLatinPhrase(term)
                    guard !cleaned.isEmpty else { return nil }
                    return compileEnglish(NSRegularExpression.escapedPattern(for: cleaned))
                }
                let zhTerms = rawTerms.compactMap { term -> String? in
                    guard containsCJK(term) else { return nil }
                    // 去除括号附注（如「翻站（Clean）」→「翻站」）以便命中白板简写。
                    let stripped = term.replacingOccurrences(of: #"[（(][^）)]*[）)]"#, with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return stripped.isEmpty ? nil : stripped
                }
                if !enTerms.isEmpty, !zhTerms.isEmpty {
                    rules.append(BilingualConceptRule(id: "cat:\(movement.id.rawValue)", englishPatterns: enTerms, chineseSubstrings: zhTerms))
                }
            }
        }
        return rules
    }()

    private static func normalizeLatinPhrase(_ text: String) -> String {
        text.folding(options: [.widthInsensitive, .caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: #"[-_/]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func bilingualConcepts(in line: String) -> Set<String> {
        let latinNorm = normalizeLatinPhrase(line)
        let latinRange = NSRange(latinNorm.startIndex..., in: latinNorm)
        let cjkNorm = line.folding(options: [.widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let hasCJK = containsCJK(cjkNorm)
        let hasLatin = containsLatin(latinNorm)
        var matched: Set<String> = []
        for rule in conceptRules {
            if hasLatin, rule.englishPatterns.contains(where: { $0.firstMatch(in: latinNorm, range: latinRange) != nil }) {
                matched.insert(rule.id)
                continue
            }
            if hasCJK, rule.chineseSubstrings.contains(where: { cjkNorm.contains($0) }) {
                matched.insert(rule.id)
            }
        }
        return matched
    }

    private static func numericTokens(in line: String) -> [String] {
        let norm = line.folding(options: [.widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        guard let regex = try? NSRegularExpression(pattern: #"[0-9]+(?:\.[0-9]+)?"#) else { return [] }
        let matches = regex.matches(in: norm, range: NSRange(norm.startIndex..., in: norm))
        return matches.compactMap { Range($0.range, in: norm).map { String(norm[$0]) } }
    }
}
