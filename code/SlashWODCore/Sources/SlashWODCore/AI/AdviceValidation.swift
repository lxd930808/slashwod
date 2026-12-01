import Foundation

/// T11 从用户已核对课表建立动作关联；不能使用模型本次返回的动作身份建立校验上下文。
public struct AdviceSubject: Codable, Equatable, Sendable {
    public let id: String
    public let part: TrainingPart
    public let movement: MovementID
    public let original: String
    public init(id: String, part: TrainingPart, movement: MovementID, original: String) {
        self.id = id; self.part = part; self.movement = movement; self.original = original
    }
}

/// 只接受当前相关能力与白名单资料。没有心率、活动热量、昵称、历史及任意 metadata 入口。
public struct AdviceRequest: Encodable, Sendable {
    public let version: PlanVersionID
    public let content: TrainingContent
    public let subjects: [AdviceSubject]
    public let abilities: [AbilityRecord]
    public let body: [String: UsedMaterial]

    public init(version: PlanVersionID, content: TrainingContent, subjects: [AdviceSubject],
                currentAbilities: [AbilityRecord], profile: PersonalProfile, aiEnabled: Bool, consent: AIConsent) throws {
        guard aiEnabled, consent.abilityRecommendations else { throw AIOutputError.notAuthorized }
        guard Set(subjects.map(\.id)).count == subjects.count,
              subjects.allSatisfy({ !$0.id.isEmpty && !$0.original.isEmpty && content[$0.part].text.contains($0.original) }) else {
            throw AIOutputError.invalid("subjects must reference confirmed course")
        }
        self.version = version; self.content = content; self.subjects = subjects
        let relevant = currentAbilities.filter { ability in subjects.contains { $0.movement == ability.movement.id } }
        guard Set(relevant.map(\.id)).count == relevant.count else { throw AIOutputError.invalid("duplicate ability IDs") }
        self.abilities = relevant
        var body: [String: UsedMaterial] = [:]
        if consent.bodyInformation {
            if let value = profile.birthMonth { body["birthMonth"] = .birthMonth(value) }
            if let value = profile.sex { body["sex"] = .sex(value) }
            if let value = profile.height { body["height"] = .height(value) }
            if let value = profile.bodyWeight { body["bodyWeight"] = .bodyWeight(value) }
        }
        self.body = body
    }

    private enum CodingKeys: String, CodingKey { case version, content, subjects, abilities, body }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // 请求继续使用授权范围内的三分类正文。本机保留完整课表以核对异步返回。
        let sharedContent = TrainingContent(strengthAndSkill: content.strengthAndSkill, wod: content.wod,
            conditioning: content.conditioning)
        try c.encode(version, forKey: .version)
        try c.encode(sharedContent, forKey: .content)
        try c.encode(subjects, forKey: .subjects)
        // 已确认的四档掌握度随相关 ability 的 skill performance 编码；旧记录省略 tier。
        try c.encode(abilities, forKey: .abilities)
        try c.encode(body, forKey: .body)
    }

    public var unavailableBodyFields: [String] { ["birthMonth", "sex", "height", "bodyWeight"].filter { body[$0] == nil } }
    func course(_ subject: AdviceSubject) -> UsedMaterial {
        .course(version: version, part: subject.part, section: content[subject.part])
    }
    func material(_ id: String) -> UsedMaterial? {
        if let value = body[id] { return value }
        if let ability = abilities.first(where: { "ability:\($0.id.rawValue.uuidString)" == id }) { return .ability(ability) }
        if let subject = subjects.first(where: { "course:\($0.part.rawValue)" == id }) { return course(subject) }
        return nil
    }
}

private struct AdviceOutput: Decodable {
    let version: Int
    let items: [AdviceItem]
    enum CodingKeys: String, CodingKey { case version, items }
    init(from decoder: any Decoder) throws {
        try requireKeys(decoder, ["version", "items"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        items = try c.decode([AdviceItem].self, forKey: .items)
    }
}
private enum AdviceStatus: String, Decodable { case suggested, insufficient }
private enum AdviceAction: String, Decodable { case weight, pace, practice }
private enum AdviceUnit: String, Decodable { case kg, lb, secondsPerKm, secondsPerMachineCal }
private enum InsufficientReason: String, Decodable {
    case missingAbility, unknownUnit, insufficientEvidence
    var text: String {
        switch self {
        case .missingAbility: "相关能力资料不足，保留场馆原要求"
        case .unknownUnit: "课表单位未明确，保留原文，请核对单位"
        case .insufficientEvidence: "本项目依据不足，保留场馆原要求"
        }
    }
}
private struct AdviceItem: Decodable {
    let subjectID: String
    let status: AdviceStatus
    let action: AdviceAction?
    let value: Double?
    let unit: AdviceUnit?
    let abilityID: AbilityRecordID?
    let basisIDs: [String]
    let reason: InsufficientReason?
    enum CodingKeys: String, CodingKey { case subjectID, status, action, value, unit, abilityID, basisIDs, reason }
    init(from decoder: any Decoder) throws {
        try requireKeys(decoder, ["subjectID", "status", "action", "value", "unit", "abilityID", "basisIDs", "reason"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        subjectID = try c.decode(String.self, forKey: .subjectID)
        status = try c.decode(AdviceStatus.self, forKey: .status)
        action = try c.decodeIfPresent(AdviceAction.self, forKey: .action)
        value = try c.decodeIfPresent(Double.self, forKey: .value)
        unit = try c.decodeIfPresent(AdviceUnit.self, forKey: .unit)
        abilityID = try c.decodeIfPresent(AbilityRecordID.self, forKey: .abilityID)
        basisIDs = try c.decode([String].self, forKey: .basisIDs)
        reason = try c.decodeIfPresent(InsufficientReason.self, forKey: .reason)
    }
}

private struct PartTextOutput: Decodable {
    let parts: [String: String]
    enum CodingKeys: String, CodingKey { case version, parts }
    init(from decoder: any Decoder) throws {
        try requireKeys(decoder, ["version", "parts"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parts = try c.decode([String: String].self, forKey: .parts)
    }
}

public struct ValidatedAdvice: Sendable {
    public let recommendations: RecommendationSet
    public let unavailableBodyFields: [String]
    /// 原课表完整保留，输出从来不覆盖它。
    public let originalContent: TrainingContent
}
public enum AdviceValidator {
    /// 只有验证通过才返回可展示领域值。任何非法字段抛错，调用方进入生成失败，不能降级显示原始 JSON。
    public static func validate(_ data: Data, request: AdviceRequest) throws -> ValidatedAdvice {
        struct Version: Decodable {
            let version: Int
            private enum CodingKeys: String, CodingKey { case version }
            init(from decoder: any Decoder) throws {
                try requireKeys(decoder, ["version"], allowingExtras: true)
                version = try decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .version)
            }
        }
        let version = try decodeAI(Version.self, data: data).version
        if version == 3 {
            let output = try decodeAI(PartTextOutput.self, data: data)
            var texts: [TrainingPart: String] = [:]
            for (key, value) in output.parts {
                guard let part = TrainingPart(rawValue: key),
                      !request.content[part].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw AIOutputError.invalid("unknown or absent advice part", code: .advPart)
                }
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text.count <= 4000 else {
                    throw AIOutputError.invalid("empty or oversized advice text", code: .advEmpty)
                }
                // 自由文字不能完全机器判定；至少拒绝单位未明确部分中的显式数值重量。
                if request.content[part].needsUnitClarification,
                   text.range(of: #"(?i)[0-9０-９零〇一二两三四五六七八九十百千万]+(?:[.．点][0-9０-９零〇一二两三四五六七八九]+)?\s*(?:kg|kgs|lb|lbs|公斤|千克|磅|斤)"#, options: .regularExpression) != nil {
                    // 仅丢弃这一部分；其他部分仍可正常展示。全部丢弃由下方空结果检查判失败。
                    continue
                }
                texts[part] = text.components(separatedBy: .newlines)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " ")
            }
            guard !texts.isEmpty else { throw AIOutputError.invalid("empty advice parts", code: .advEmpty) }
            return ValidatedAdvice(recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current,
                generation: .completed, partTexts: PartAdviceTexts(strengthAndSkill: texts[.strengthAndSkill],
                    wod: texts[.wod], conditioning: texts[.conditioning])),
                unavailableBodyFields: request.unavailableBodyFields, originalContent: request.content)
        }
        // v2 只接收一段说明，不再要求模型逐项回传处方和依据编号。
        // 旧 v1 输出保留兼容校验，历史数据仍可阅读。
        struct TextOutput: Decodable {
            let text: String
            init(from decoder: any Decoder) throws {
                try requireKeys(decoder, ["text"], allowingExtras: true)
                let container = try decoder.container(keyedBy: AIKey.self)
                text = try container.decode(String.self, forKey: AIKey(stringValue: "text")!)
            }
        }
        if version == 2 {
            let output = try decodeAI(TextOutput.self, data: data)
            let text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 4000 else { throw AIOutputError.invalid("empty or oversized advice text", code: .advEmpty) }
            let paragraph = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " ")
            return ValidatedAdvice(recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current,
                generation: .completed, introduction: paragraph), unavailableBodyFields: request.unavailableBodyFields,
                originalContent: request.content)
        }
        let output = try decodeAI(AdviceOutput.self, data: data)
        guard output.version == 1 else { throw AIOutputError.invalid("advice version") }
        let ids = output.items.map(\.subjectID)
        guard ids.count == request.subjects.count, Set(ids) == Set(request.subjects.map(\.id)), Set(ids).count == ids.count else {
            throw AIOutputError.invalid("subjects omitted, invented or repeated")
        }
        var recommendations: [PersonalRecommendation] = []
        var insufficient: [InsufficientRecommendation] = []
        for item in output.items {
            guard let subject = request.subjects.first(where: { $0.id == item.subjectID }) else {
                throw AIOutputError.invalid("unknown subject")
            }
            switch item.status {
            case .insufficient:
                guard item.action == nil, item.value == nil, item.unit == nil, item.abilityID == nil,
                      item.basisIDs.isEmpty, let reason = item.reason else {
                    throw AIOutputError.invalid("insufficient item cannot contain a prescription or claimed evidence")
                }
                insufficient.append(InsufficientRecommendation(part: subject.part, subject: subject.original, reason: reason.text))
            case .suggested:
                guard item.reason == nil, let action = item.action,
                      let ability = request.abilities.first(where: { $0.id == item.abilityID }),
                      ability.movement.id == subject.movement else { throw AIOutputError.invalid("unprovided or unrelated ability") }
                guard !request.content[subject.part].needsUnitClarification else {
                    throw AIOutputError.invalid("unknown course unit cannot support a prescription")
                }
                let prescription = try render(action: action, item: item, ability: ability)
                let reported = try item.basisIDs.map { id -> UsedMaterial in
                    guard let material = request.material(id) else { throw AIOutputError.invalid("unprovided basis") }
                    return material
                }
                let basis = try RecommendationBasis(usedMaterials: reported)
                // 独立从动作操作数和本次授权资料快照构造，绝不把 basisIDs 作为 actualUsed。
                // v1 规定已提供身体字段全部参与；缺失字段不补值，在独立提示中说明。
                let actualUsed = [request.course(subject), .ability(ability)] + request.body.keys.sorted().compactMap { request.body[$0] }
                try basis.validate(actualUsed: actualUsed)
                recommendations.append(PersonalRecommendation(part: subject.part,
                    text: "\(subject.original)：\(prescription)（仅供参考）", basis: basis))
            }
        }
        return ValidatedAdvice(recommendations: RecommendationSet(items: recommendations, insufficient: insufficient,
            freshness: .current, generation: recommendations.isEmpty ? .insufficientInformation : .completed),
            unavailableBodyFields: request.unavailableBodyFields, originalContent: request.content)
    }

    private static func render(action: AdviceAction, item: AdviceItem, ability: AbilityRecord) throws -> String {
        if action == .practice {
            guard case .skill(let skill) = ability.performance, skill.mastery != .unknown,
                  item.value == nil, item.unit == nil else { throw AIOutputError.invalid("practice requires known skill and no invented number") }
            return skill.mastery == .cannot ? "先练习该动作的基础技巧，暂不提供数值目标" : "按已确认掌握情况练习，暂不提供数值目标"
        }
        guard let value = item.value, value.isFinite, value > 0, let unit = item.unit else {
            throw AIOutputError.invalid("numeric prescription needs positive finite value and explicit unit")
        }
        switch (action, ability.performance, unit) {
        case (.weight, .strength, .kg), (.weight, .strength, .lb):
            return "建议重量 \(String(value)) \(unit.rawValue)"
        case (.pace, .aerobic(.distance), .secondsPerKm):
            return "该项目建议每公里 \(String(value)) 秒"
        case (.pace, .aerobic(.machineCalories), .secondsPerMachineCal):
            return "该器械项目建议每 cal \(String(value)) 秒"
        default: throw AIOutputError.invalid("action, ability and unit mismatch")
        }
    }
}

/// 依据说明只读经过验证的值快照，不接纳模型的自由文字，也不把重复次数称为 1RM。
public enum AdviceBasisSummary {
    public static func text(_ basis: RecommendationBasis, catalog: MovementCatalog) -> String {
        basis.usedMaterials.map { material in
            switch material {
            case .course(_, _, let section): return "课表：\(section.text)"
            case .ability(let record): return "已确认能力（\(catalog.movement(id: record.movement.id)?.chineseName ?? "该动作")）：\(performance(record.performance))"
            case .birthMonth(let value): return "出生年月 \(value.year)-\(value.month)"
            case .sex(let value): return "性别 \(value == .female ? "女" : "男")"
            case .height(let value): return "身高 \(value.centimetres) cm"
            case .bodyWeight(let value): return "体重 \(weight(value))"
            }
        }.joined(separator: "；")
    }
    private static func weight(_ value: Weight) -> String { "\(value.value) \(value.unit.rawValue)" }
    private static func performance(_ value: AbilityPerformance) -> String {
        switch value {
        case .strength(.oneRepMax(let w)): return "明确单次最大 \(weight(w))"
        case .strength(.repetitions(let w, let count)): return "\(weight(w)) × \(count.value) 次（完成记录）"
        case .skill(let skill):
            let legacy = skill.mastery == .can ? "会" : skill.mastery == .cannot ? "不会" : "未知"
            let mastery = skill.tier.map { "\($0.code) · \($0.title)" } ?? legacy
            guard let level = skill.level else { return mastery }
            switch level {
            case .continuousRepetitions(let count): return "\(mastery)，连续 \(count.value) 次"
            case .continuousDistance(let distance): return "\(mastery)，连续 \(distance.value) \(distance.unit.rawValue)"
            case .duration(let seconds): return "\(mastery)，持续 \(seconds.value) 秒"
            case .repetitionsInTime(let count, let seconds): return "\(mastery)，\(seconds.value) 秒内 \(count.value) 次"
            }
        case .aerobic(.distance(let distance, let elapsed, _)): return "\(distance.value) \(distance.unit.rawValue)，用时 \(elapsed.value) 秒"
        case .aerobic(.machineCalories(let calories, let elapsed, _)): return "器械 \(calories.value) cal，用时 \(elapsed.value) 秒"
        }
    }
}
