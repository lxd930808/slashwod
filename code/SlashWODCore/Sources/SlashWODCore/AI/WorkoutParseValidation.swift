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
    public init(sources: [WorkoutSource], aiEnabled: Bool, consent: AIConsent) throws {
        guard aiEnabled, consent.courseParsing else { throw AIOutputError.notAuthorized }
        guard !sources.isEmpty, Set(sources.map(\.id)).count == sources.count,
              sources.allSatisfy({ !$0.id.isEmpty && !$0.occurrence.isEmpty && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw AIOutputError.invalid("invalid sources")
        }
        self.sources = sources
    }
}

private struct ParseOutput: Decodable {
    let version: Int
    let groups: [ParseGroup]
    enum CodingKeys: String, CodingKey { case version, groups }
    init(from decoder: any Decoder) throws {
        try requireKeys(decoder, ["version", "groups"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        groups = try c.decode([ParseGroup].self, forKey: .groups)
    }
}
private struct ParseGroup: Decodable {
    enum Decision: String, Decodable { case keep, duplicate, candidates }
    let part: TrainingPart
    let sourceIDs: [String]
    let decision: Decision
    enum CodingKeys: String, CodingKey { case part, sourceIDs, decision }
    init(from decoder: any Decoder) throws {
        try requireKeys(decoder, ["part", "sourceIDs", "decision"])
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
    public struct CandidateGroup: Sendable {
        public let part: TrainingPart
        public let sources: [WorkoutSource]
    }
}
public enum WorkoutParseValidator {
    public static func validate(_ data: Data, request: WorkoutParseRequest) throws -> WorkoutParseReview {
        let output = try decodeAI(ParseOutput.self, data: data)
        guard output.version == 1 else { throw AIOutputError.invalid("parse version") }
        let ids = output.groups.flatMap(\.sourceIDs)
        guard ids.count == request.sources.count, Set(ids) == Set(request.sources.map(\.id)), Set(ids).count == ids.count else {
            throw AIOutputError.invalid("sources omitted, invented or repeated")
        }
        var lines: [TrainingPart: [WorkoutSource]] = [:]
        var candidates: [WorkoutParseReview.CandidateGroup] = []
        let byID = Dictionary(uniqueKeysWithValues: request.sources.map { ($0.id, $0) })
        for group in output.groups {
            let sources = group.sourceIDs.compactMap { byID[$0] }
            guard let first = sources.first else { throw AIOutputError.invalid("empty group") }
            // 同一处内容的所有拍摄必须一起核对，不能丢掉冲突候选或拆成两个已定值。
            let occurrences = Set(sources.map(\.occurrence))
            let required = request.sources.filter { occurrences.contains($0.occurrence) }
            guard Set(required.map(\.id)) == Set(group.sourceIDs) else { throw AIOutputError.invalid("split occurrence") }
            switch group.decision {
            case .keep:
                guard sources.count == 1 else { throw AIOutputError.invalid("keep must have one source") }
                lines[group.part, default: []].append(first)
            case .duplicate:
                guard sources.count > 1, occurrences.count == 1,
                      sources.allSatisfy({ $0.text == first.text && $0.unitStatus == first.unitStatus }) else {
                    throw AIOutputError.invalid("unproven duplicate")
                }
                lines[group.part, default: []].append(first)
            case .candidates:
                guard sources.count > 1 else { throw AIOutputError.invalid("candidates need alternatives") }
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
        return WorkoutParseReview(content: TrainingContent(strengthAndSkill: section(.strengthAndSkill), wod: section(.wod), conditioning: section(.conditioning)), candidates: candidates)
    }
}
