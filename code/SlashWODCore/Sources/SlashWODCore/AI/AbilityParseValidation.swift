import Foundation

/// 只编码本次主动提交的文字和公开目录；没有个人档案或训练历史字段。
public struct AbilityParseRequest: Encodable, Sendable {
    public static var disclosure: String { "将本次输入的能力描述，或你主动选择用于提取的补记文字，发送给阿里云百炼 \(BailianLocalConfiguration.modelName())。另附公开动作目录，不附带已有能力档案、身体资料、心率、活动热量或其他训练历史。结果需你核对确认后才写入档案；不同意仍可本地提取或手动填写。" }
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

private struct AbilityParseOutput: Decodable {
    let version: Int
    let candidates: [Candidate]
    struct Candidate: Decodable {
        let sourceID: String
        let quote: String
        let movementIDs: [String]
        let fields: AbilityFormPrefill
    }
}

public enum AbilityParseValidator {
    public static func validate(_ data: Data, request: AbilityParseRequest) throws -> [AbilityTextCandidate] {
        // 先拒绝未知字段；允许 fields 缺项或 null，但绝不容纳模型自由建议或自动保存指令。
        guard data.count <= 1_048_576,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == ["version", "candidates"],
              let rows = root["candidates"] as? [[String: Any]], rows.count <= 60 else {
            throw AIOutputError.invalid("ability output shape")
        }
        let fieldNames: Set<String> = ["amount", "weightUnit", "distanceUnit", "repetitions", "seconds", "mastery", "oneRepMax", "machineCalories", "machineModel", "performedOn"]
        for row in rows {
            guard Set(row.keys) == ["sourceID", "quote", "movementIDs", "fields"],
                  let fields = row["fields"] as? [String: Any], Set(fields.keys).isSubset(of: fieldNames) else {
                throw AIOutputError.invalid("ability candidate fields")
            }
            if let day = fields["performedOn"], !(day is NSNull) {
                guard let day = day as? [String: Any], Set(day.keys) == ["year", "month", "day"] else {
                    throw AIOutputError.invalid("ability date fields")
                }
            }
        }
        let output = try decodeAI(AbilityParseOutput.self, data: data)
        guard output.version == 1 else { throw AIOutputError.invalid("ability output version") }
        let sources = Dictionary(uniqueKeysWithValues: request.sources.map { ($0.id, $0.text) })
        let allowed = Set(request.movements.map(\.id))
        var seen = Set<String>()
        return try output.candidates.map { candidate in
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let fingerprint = candidate.sourceID + "\u{0}" + candidate.quote + "\u{0}" + candidate.movementIDs.sorted().joined(separator: ",") + String(decoding: try encoder.encode(candidate.fields), as: UTF8.self)
            guard let text = sources[candidate.sourceID], !candidate.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.contains(candidate.quote), candidate.movementIDs.count <= 8,
                  Set(candidate.movementIDs).count == candidate.movementIDs.count,
                  Set(candidate.movementIDs).isSubset(of: allowed),
                  seen.insert(fingerprint).inserted else {
                throw AIOutputError.invalid("ability source or movement")
            }
            try validate(candidate.fields, quote: candidate.quote,
                         movements: request.movements.filter { candidate.movementIDs.contains($0.id) })
            return AbilityTextCandidate(sourceID: candidate.sourceID, quote: candidate.quote,
                movementIDs: candidate.movementIDs.map { MovementID(rawValue: $0) }, fields: candidate.fields)
        }
    }

    private static func validate(_ f: AbilityFormPrefill, quote: String, movements: [AbilityParseRequest.MovementOption]) throws {
        func require(_ condition: Bool) throws {
            guard condition else { throw AIOutputError.invalid("invalid ability metric") }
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
