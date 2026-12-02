import Foundation

/// 输入的来源文字，来自用户文本或 T09 的独立识别/核对步骤，不能由待验证的输出反向建立。
/// occurrence 是同一处课表内容的来源身份；不确定时每条使用不同身份，禁止凭文字相同删掉正常重复组。
public struct WorkoutSource: Codable, Equatable, Sendable {
    public let id: String
    public let occurrence: String
    public let text: String
    public let unitStatus: CourseUnitStatus
    public init(id: String, occurrence: String, text: String, unitStatus: CourseUnitStatus) {
        self.id = id; self.occurrence = occurrence; self.text = text; self.unitStatus = unitStatus
    }
}
public struct WorkoutParseRequest: Encodable, Sendable {
    public let sources: [WorkoutSource]
    public let movements: [MovementOption]
    public let targetDay: CalendarDay?
    /// 图像由DeepSeek 视觉请求专门编码，文字模板和其他服务只看到 sources、movements（及可选 targetDate）。
    let images: [Data]
    private enum CodingKeys: String, CodingKey { case sources, movements, targetDate }
    public struct MovementOption: Encodable, Sendable {
        public let id: String
        public let chineseName: String
        public let englishName: String
        public let aliases: [String]
    }
    public init(sources: [WorkoutSource], targetDay: CalendarDay? = nil, aiEnabled: Bool, consent: AIConsent) throws {
        try self.init(sources: sources, images: [], targetDay: targetDay, aiEnabled: aiEnabled, consent: consent)
    }

    init(sources: [WorkoutSource], images: [Data], targetDay: CalendarDay? = nil, aiEnabled: Bool, consent: AIConsent) throws {
        guard aiEnabled, consent.courseParsing, images.isEmpty || consent.whiteboardImageUpload else {
            throw AIOutputError.notAuthorized
        }
        guard (!sources.isEmpty || !images.isEmpty), images.count <= SelectedImages.maxCount,
              images.allSatisfy({ $0.starts(with: [0xFF, 0xD8, 0xFF]) && $0.count <= 4_194_304 }), Set(sources.map(\.id)).count == sources.count,
              sources.allSatisfy({ !$0.id.isEmpty && !$0.occurrence.isEmpty && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw AIOutputError.invalid("invalid sources")
        }
        self.sources = sources
        self.images = images
        self.targetDay = targetDay
        movements = try MovementCatalog().movements.filter { $0.recordingRestriction == nil }.map {
            MovementOption(id: $0.id.rawValue, chineseName: $0.chineseName, englishName: $0.englishName, aliases: $0.aliases)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sources, forKey: .sources)
        try container.encode(movements, forKey: .movements)
        if let targetDay {
            try container.encode(targetDay.isoDateString, forKey: .targetDate)
        }
    }
}

private struct ParseOutput: Decodable {
    let version: Int
    let groups: [ParseGroup]
    let movements: [ParseMovement]
    enum CodingKeys: String, CodingKey { case version, groups, movements }
    init(from decoder: any Decoder) throws {
        // 解析草稿允许多余元数据；只解码固定字段，不展示模型自由文字。
        try requireKeys(decoder, ["version", "groups"], allowingExtras: true)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        groups = try c.decode([ParseGroup].self, forKey: .groups)
        movements = (try? c.decode([ParseMovement].self, forKey: .movements)) ?? []
    }
}
private struct ParseMovement: Decodable {
    let sourceID: String
    let movementIDs: [String]
}

public struct MovementSuggestion: Codable, Equatable, Sendable {
    public let part: TrainingPart
    public let original: String
    public let movementIDs: [MovementID]

    public init(part: TrainingPart, original: String, movementIDs: [MovementID]) {
        self.part = part
        self.original = original
        self.movementIDs = movementIDs
    }
}

private struct ParseGroup: Decodable {
    enum Decision: String, Decodable { case keep, duplicate, candidates }
    let part: TrainingPart
    let sourceIDs: [String]
    let decision: Decision
    enum CodingKeys: String, CodingKey { case part, sourceIDs, decision }
    init(from decoder: any Decoder) throws {
        // 忽略额外字段，训练原文与单位只从输入来源重建。
        try requireKeys(decoder, ["part", "sourceIDs", "decision"], allowingExtras: true)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        part = try c.decode(TrainingPart.self, forKey: .part)
        sourceIDs = try c.decode([String].self, forKey: .sourceIDs)
        decision = try c.decode(Decision.self, forKey: .decision)
    }
}

public struct WorkoutParseReview: Sendable {
    /// 仅可用于核对草稿，不构造 ConfirmedPlan，不自动保存。
    public let content: TrainingContent
    public let candidates: [CandidateGroup]
    public var subjects: [AdviceSubject] = []
    public var movementSuggestions: [MovementSuggestion] = []
    public struct CandidateGroup: Sendable {
        public let part: TrainingPart
        public let sources: [WorkoutSource]
    }
}
public enum WorkoutParseValidator {
    public static func validate(_ data: Data, request: WorkoutParseRequest) throws -> WorkoutParseReview {
        let output = try decodeAI(ParseOutput.self, data: data)
        guard output.version == 1 else { throw AIOutputError.invalid("parse version", code: .parseSchema) }
        let ids = output.groups.flatMap(\.sourceIDs)
        // 解析只生成待核对草稿：允许省略噪声、标题及双语重复来源。
        // 仍不允许编造引用或把同一来源当作两次训练。
        guard !output.groups.isEmpty else { throw AIOutputError.invalid("empty parse result", code: .parseSchema) }
        guard Set(ids).isSubset(of: Set(request.sources.map(\.id))), Set(ids).count == ids.count else {
            throw AIOutputError.invalid("sources invented or repeated", code: .parseSchema)
        }
        var lines: [TrainingPart: [WorkoutSource]] = [:]
        var candidates: [WorkoutParseReview.CandidateGroup] = []
        let byID = Dictionary(uniqueKeysWithValues: request.sources.map { ($0.id, $0) })
        for group in output.groups {
            let sources = group.sourceIDs.compactMap { byID[$0] }
            guard let first = sources.first else { throw AIOutputError.invalid("empty group", code: .parseSchema) }
            // 同一处内容的所有拍摄必须一起核对，不能丢掉冲突候选或拆成两个已定值。
            let occurrences = Set(sources.map(\.occurrence))
            let required = request.sources.filter { occurrences.contains($0.occurrence) }
            guard Set(required.map(\.id)) == Set(group.sourceIDs) else { throw AIOutputError.invalid("split occurrence", code: .parseSchema) }
            switch group.decision {
            case .keep:
                // 多行段落可一起保留，但同一 OCR 位置的不同候选不能混作正文。
                guard occurrences.count == sources.count else { throw AIOutputError.invalid("unresolved occurrence", code: .parseSchema) }
                lines[group.part, default: []].append(contentsOf: sources)
            case .duplicate:
                guard sources.count > 1, occurrences.count == 1,
                      sources.allSatisfy({ $0.text == first.text && $0.unitStatus == first.unitStatus }) else {
                    throw AIOutputError.invalid("unproven duplicate", code: .parseSchema)
                }
                lines[group.part, default: []].append(first)
            case .candidates:
                guard sources.count > 1 else { throw AIOutputError.invalid("candidates need alternatives", code: .parseSchema) }
                candidates.append(.init(part: group.part, sources: sources))
                // 冲突不得进入可确认的普通文字；调用方必须展示 candidates 并让用户解决。
            }
        }
        func section(_ part: TrainingPart) -> TrainingSection {
            let sources = lines[part, default: []]
            let status: CourseUnitStatus = sources.contains { $0.unitStatus == .unspecified } ? .unspecified
                : sources.contains { $0.unitStatus == .explicitInText } ? .explicitInText : .notApplicable
            return TrainingSection(text: sources.map(\.text).joined(separator: "\n"), unitStatus: status)
        }
        let allowed = Set(request.movements.map(\.id))
        var subjects: [AdviceSubject] = []
        var suggestions: [MovementSuggestion] = []
        // 关联失败不能毁掉可用课表；未知 ID、噪声、未解决 OCR 候选均不进入建议依据。
        for part in TrainingPart.allCases {
            for source in lines[part, default: []] {
                let ids = Array(Set(output.movements.filter { $0.sourceID == source.id }
                    .flatMap(\.movementIDs)))
                guard !ids.isEmpty, ids.allSatisfy({ allowed.contains($0) }) else { continue }
                let movementIDs = ids.sorted().map { MovementID(rawValue: $0) }
                if movementIDs.count == 1 {
                    subjects.append(AdviceSubject(id: UUID().uuidString, part: part, movement: movementIDs[0], original: source.text))
                } else {
                    suggestions.append(MovementSuggestion(part: part, original: source.text, movementIDs: movementIDs))
                }
            }
        }
        return WorkoutParseReview(content: TrainingContent(strengthAndSkill: section(.strengthAndSkill), wod: section(.wod), conditioning: section(.conditioning)), candidates: candidates, subjects: subjects, movementSuggestions: suggestions)
    }
}

/// 视觉结果是待核对转录。只接受有限的阶段结构，计时和重量单位从转录原文推断。
enum VisualWorkoutParseValidator {
    private struct Output: Decodable {
        let version: Int
        let stages: [Stage]
        private enum CodingKeys: String, CodingKey { case version, stages }

        init(from decoder: any Decoder) throws {
            try requireKeys(decoder, ["version", "stages"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            stages = try container.decode([Stage].self, forKey: .stages)
        }
    }

    private struct Stage: Decodable {
        let title: String
        let part: TrainingPart
        let text: String
        let isWarmup: Bool
        private enum CodingKeys: String, CodingKey { case title, part, text, isWarmup }

        init(from decoder: any Decoder) throws {
            try requireKeys(decoder, ["title", "part", "text", "isWarmup"])
            let container = try decoder.container(keyedBy: CodingKeys.self)
            title = try container.decode(String.self, forKey: .title)
            part = try container.decode(TrainingPart.self, forKey: .part)
            text = try container.decode(String.self, forKey: .text)
            isWarmup = try container.decode(Bool.self, forKey: .isWarmup)
        }
    }

    static func validate(_ data: Data) throws -> WorkoutParseReview {
        let output = try decodeAI(Output.self, data: data)
        guard output.version == 1, (1...30).contains(output.stages.count) else {
            throw AIOutputError.invalid("visual parse version or stage count", code: .parseSchema)
        }
        let stages = try output.stages.map { stage in
            let title = stage.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = stage.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 100, !text.isEmpty, text.count <= 6_000 else {
                throw AIOutputError.invalid("visual stage bounds", code: .parseSchema)
            }
            let kind = WorkoutStageKind.referenceKind(in: title)
            let reference = stage.isWarmup || kind != nil
            return WorkoutStage(id: UUID().uuidString, title: title, partRole: reference ? .conditioning : stage.part, text: text,
                timer: reference ? nil : StageTimerSpec.infer(from: text), isWarmup: reference,
                stageKind: kind ?? (reference ? .warmup : WorkoutStage.kind(for: stage.part)))
        }
        return WorkoutParseReview(content: .fromStages(stages), candidates: [])
    }
}
