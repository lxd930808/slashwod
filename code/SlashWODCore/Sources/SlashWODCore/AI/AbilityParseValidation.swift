import Foundation

/// 只编码本次主动提交的文字和公开目录；没有个人档案或训练历史字段。
public struct AbilityParseRequest: Encodable, Sendable {
    public static var disclosure: String { "将本次输入的能力描述，或你主动选择用于提取的补记文字，发送给DeepSeek \(DeepSeekLocalConfiguration.modelName())。另附公开动作目录，不附带已有能力档案、身体资料、心率、活动热量或其他训练历史。结果需你核对确认后才写入档案；不同意仍可本地提取或手动填写。" }
    public let sources: [AbilityTextSource]
    public let movements: [MovementOption]
    public struct MovementOption: Encodable, Sendable {
        public let id: String
        public let chineseName: String
        public let englishName: String
        public let aliases: [String]
        public let capability: MovementCapability
    }
    public init(sources: [AbilityTextSource], aiEnabled: Bool, consent: AIConsent) throws {
        guard aiEnabled, consent.abilityParsing else { throw AIOutputError.notAuthorized }
        guard !sources.isEmpty, sources.count <= 3, Set(sources.map(\.id)).count == sources.count,
              sources.allSatisfy({ !$0.id.isEmpty && $0.id.count <= 80 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.text.count <= 2000 }) else {
            throw AIOutputError.invalid("invalid ability sources")
        }
        self.sources = sources
        movements = try MovementCatalog().movements.filter { $0.recordingRestriction == nil }.map {
            MovementOption(id: $0.id.rawValue, chineseName: $0.chineseName, englishName: $0.englishName,
                           aliases: $0.aliases, capability: $0.capability)
        }
    }
}

private struct AbilityParseCandidate: Decodable {
    let sourceID: String
    let quote: String
    let movementIDs: [String]
    let fields: AbilityFormPrefill
}

/// omittedCount 只计未通过逐项校验而丢弃的项；被丢弃项的原文与数值不可信，不向界面透出。
public struct AbilityParseResult: Equatable, Sendable {
    public let candidates: [AbilityTextCandidate]
    public let omittedCount: Int
    public init(candidates: [AbilityTextCandidate], omittedCount: Int = 0) {
        self.candidates = candidates; self.omittedCount = omittedCount
    }
}

public enum AbilityParseValidator {
    /// 058：整体结构异常仍整份拒绝；单项不合格只丢弃该项，全部丢弃才算失败。重复项静默去重。
    public static func validate(_ data: Data, request: AbilityParseRequest) throws -> AbilityParseResult {
        let root = try decodeAIObject(data)
        guard Set(root.keys) == ["version", "candidates"] else {
            throw AIOutputError.invalid("ability output fields", code: .jsonKeys)
        }
        struct Version: Decodable { let version: Int }
        let version = try decodeAI(Version.self, data: data).version
        guard let rows = root["candidates"] as? [[String: Any]] else {
            throw AIOutputError.invalid("expected ability candidate objects", code: .jsonDecode)
        }
        guard version == 1, rows.count <= 60 else {
            throw AIOutputError.invalid("ability output version or count", code: .abilitySchema)
        }
        let sources = Dictionary(uniqueKeysWithValues: request.sources.map { ($0.id, $0.text) })
        var seen = Set<String>()
        var accepted: [AbilityTextCandidate] = []
        var omitted = 0
        var firstFailure: (any Error)?
        for row in rows {
            let candidate: AbilityTextCandidate
            do { candidate = try self.candidate(row, sources: sources, request: request) }
            catch {
                if firstFailure == nil { firstFailure = error }
                omitted += 1
                continue
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let fields = (try? encoder.encode(candidate.fields)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let fingerprint = [candidate.sourceID, candidate.quote, candidate.movementIDs.map(\.rawValue).sorted().joined(separator: ","), fields].joined(separator: "\u{0}")
            if seen.insert(fingerprint).inserted { accepted.append(candidate) }
        }
        if accepted.isEmpty, let firstFailure { throw firstFailure }
        return AbilityParseResult(candidates: accepted, omittedCount: omitted)
    }

    // 拒绝未知字段；允许 fields 缺项或 null，但绝不容纳模型自由建议或自动保存指令。
    private static func candidate(_ row: [String: Any], sources: [String: String], request: AbilityParseRequest) throws -> AbilityTextCandidate {
        let fieldNames: Set<String> = ["amount", "weightUnit", "distanceUnit", "repetitions", "seconds", "mastery", "oneRepMax", "machineCalories", "machineModel", "performedOn"]
        guard Set(row.keys) == ["sourceID", "quote", "movementIDs", "fields"] else {
            throw AIOutputError.invalid("ability candidate keys", code: .jsonKeys)
        }
        guard let fields = row["fields"] as? [String: Any] else {
            throw AIOutputError.invalid("expected ability fields object", code: .jsonDecode)
        }
        guard Set(fields.keys).isSubset(of: fieldNames) else {
            throw AIOutputError.invalid("unknown ability field", code: .jsonKeys)
        }
        if let day = fields["performedOn"], !(day is NSNull) {
            guard let day = day as? [String: Any] else {
                throw AIOutputError.invalid("expected ability date object", code: .jsonDecode)
            }
            guard Set(day.keys) == ["year", "month", "day"] else {
                throw AIOutputError.invalid("ability date keys", code: .jsonKeys)
            }
        }
        let candidate = try decodeAI(AbilityParseCandidate.self, data: JSONSerialization.data(withJSONObject: row))
        guard let text = sources[candidate.sourceID],
              let quote = sourceQuote(candidate.quote, in: text), candidate.movementIDs.count <= 8,
              Set(candidate.movementIDs).count == candidate.movementIDs.count else {
            throw AIOutputError.invalid("ability source or movement", code: .abilitySchema)
        }
        // 模型抄错的目录外 id（实测会错一位）只剔除该 id，不就近纠正；剔空则交用户选动作，换动作时指标清空。
        // 原为多个候选、剔除后只剩一个时也清空，避免核对页把歧义项自动定成某个变式。
        let allowed = Set(request.movements.map(\.id))
        var movementIDs = candidate.movementIDs.filter(allowed.contains)
        if candidate.movementIDs.count > 1 && movementIDs.count == 1 { movementIDs = [] }
        try validate(candidate.fields, quote: quote,
                     movements: request.movements.filter { movementIDs.contains($0.id) })
        return AbilityTextCandidate(sourceID: candidate.sourceID, quote: quote,
            movementIDs: movementIDs.map { MovementID(rawValue: $0) }, fields: candidate.fields)
    }

    /// 摘录须是原文连续片段。模型用省略号缩写（如「尚未掌握...双力臂」）时，
    /// 仅当各段按顺序出现在原文中，才还原为原文对应的完整区间；否则不可信。
    static func sourceQuote(_ quote: String, in text: String) -> String? {
        guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if text.contains(quote) { return quote }
        let parts = quote.components(separatedBy: "…").flatMap { $0.components(separatedBy: "...") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))) }
        let segments = parts.filter { !$0.isEmpty }
        guard parts.count > 1, segments.count > 1 else { return nil }
        var lower: String.Index?
        var cursor = text.startIndex
        for segment in segments {
            guard let range = text.range(of: segment, range: cursor..<text.endIndex) else { return nil }
            if lower == nil { lower = range.lowerBound }
            cursor = range.upperBound
        }
        return lower.map { String(text[$0..<cursor]) }
    }

    private static func validate(_ f: AbilityFormPrefill, quote: String, movements: [AbilityParseRequest.MovementOption]) throws {
        func require(_ condition: Bool) throws {
            guard condition else { throw AIOutputError.invalid("invalid ability metric", code: .abilitySchema) }
        }
        func matches(_ pattern: String) -> Bool { quote.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if let value = f.amount { try require(!value.isNaN && value > 0) }
        if let value = f.repetitions { try require(value > 0) }
        if let value = f.seconds { try require(value.isFinite && value > 0) }
        if let value = f.machineModel { try require(!value.isEmpty && value.count <= 120 && quote.contains(value)) }
        if let unit = f.weightUnit {
            try require(matches(unit == .kg ? #"公斤|千克|(?<![a-z])kg(?![a-z])|kilograms?"# : #"磅|(?<![a-z])lbs?(?![a-z])|pounds?"#))
        }
        if f.oneRepMax == true {
            try require(f.repetitions == nil || f.repetitions == 1)
            try require(matches(#"1\s*rm|单次最大|单次极限|一次最大|一回最大"#))
        }
        if f.machineCalories == true { try require(f.distanceUnit == nil && matches(#"(?<![a-z])cal(?![a-z])|卡路里|卡"#)) }
        if let day = f.performedOn {
            let pattern = "(?<![0-9])\(day.year)(?:年|[-/.])0?\(day.month)(?:月|[-/.])0?\(day.day)(?:日|号|\\b)"
            try require(matches(pattern)) // 没有全年月日，不拿录入日期或训练日期补齐。
        }
        for movement in movements {
            switch movement.capability {
            case .strength:
                try require(f.distanceUnit == nil && f.seconds == nil && f.mastery == nil && f.machineCalories != true && f.machineModel == nil)
            case .skill(let preset):
                try require(f.weightUnit == nil && f.oneRepMax != true && f.machineCalories != true && f.machineModel == nil)
                if f.mastery == .cannot { try require(f.amount == nil && f.repetitions == nil && f.seconds == nil) }
                switch preset {
                case .continuousRepetitions: try require(f.amount == nil && f.distanceUnit == nil && f.seconds == nil)
                case .continuousDistance: try require(f.repetitions == nil && f.seconds == nil)
                case .duration: try require(f.amount == nil && f.distanceUnit == nil && f.repetitions == nil)
                case .repetitionsInTime(let expected):
                    try require(f.amount == nil && f.distanceUnit == nil && (f.seconds == nil || f.seconds == expected.value))
                case nil: try require(f.amount == nil && f.distanceUnit == nil && f.repetitions == nil && f.seconds == nil)
                }
            case .aerobic(let machine):
                try require(f.weightUnit == nil && f.repetitions == nil && f.mastery == nil && f.oneRepMax != true)
                if machine == nil { try require(f.machineCalories != true && f.machineModel == nil) }
            }
        }
    }
}
