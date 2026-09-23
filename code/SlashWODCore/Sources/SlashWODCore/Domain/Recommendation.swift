import Foundation

/// 保存值快照；编辑或删除资料不能改写历史依据。
/// 不包含昵称、心率、热量及完整训练历史。
public enum UsedMaterial: Codable, Equatable, Sendable {
    case course(version: PlanVersionID, part: TrainingPart, section: TrainingSection)
    case ability(AbilityRecord)
    case birthMonth(YearMonth)
    case sex(KnownSex)
    case height(Height)
    case bodyWeight(Weight)
}
public struct RecommendationBasis: Codable, Equatable, Sendable {
    public let usedMaterials: [UsedMaterial]

    public init(usedMaterials: [UsedMaterial]) throws {
        guard !usedMaterials.isEmpty else { throw ContractError.invalidValue("recommendation requires used materials") }
        self.usedMaterials = usedMaterials
    }

    private enum CodingKeys: String, CodingKey { case usedMaterials }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            usedMaterials: c.decode([UsedMaterial].self, forKey: .usedMaterials)
        )
    }
    /// T09/T10 提供经过核对的实际使用子集，不传入全部可用个人资料。
    /// 拒绝虚构或遗漏的依据；模型实际使用情况仍需 T10 评估。
    public func validate(actualUsed: [UsedMaterial]) throws {
        guard usedMaterials.count == actualUsed.count,
              usedMaterials.allSatisfy({ material in
                  actualUsed.filter { $0 == material }.count == usedMaterials.filter { $0 == material }.count
              }) else { throw ContractError.invalidValue("reported evidence differs from actual used materials") }
    }
}

public struct PersonalRecommendation: Codable, Equatable, Sendable {
    public let part: TrainingPart
    public let text: String
    public let basis: RecommendationBasis

    public init(part: TrainingPart, text: String, basis: RecommendationBasis) {
        self.part = part
        self.text = text
        self.basis = basis
    }
}

public struct InsufficientRecommendation: Codable, Equatable, Sendable {
    public let part: TrainingPart
    public let subject: String
    public let reason: String?

    public init(part: TrainingPart, subject: String, reason: String?) {
        self.part = part
        self.subject = subject
        self.reason = reason
    }
}

public enum BasisFreshness: String, Codable, Sendable { case current, outdated }
public enum RecommendationGeneration: Codable, Equatable, Sendable {
    case notRequested
    case generating
    case completed
    case insufficientInformation
    case failed(OperationFailure)
}
public struct RecommendationSet: Codable, Equatable, Sendable {
    public let introduction: String?
    public var hasAdvice: Bool { introduction != nil || !items.isEmpty }
    public let items: [PersonalRecommendation]
    public let insufficient: [InsufficientRecommendation]
    public let freshness: BasisFreshness
    public let generation: RecommendationGeneration

    public init(items: [PersonalRecommendation], insufficient: [InsufficientRecommendation], freshness: BasisFreshness, generation: RecommendationGeneration, introduction: String? = nil) {
        self.introduction = introduction
        self.items = items
        self.insufficient = insufficient
        self.freshness = freshness
        self.generation = generation
    }
}

public struct TrainingStartSnapshot: Codable, Equatable, Sendable {
    public let planID: PlanID
    public let planVersion: PlanVersionID
    public let enteredOn: CalendarDay
    public let content: TrainingContent
    public let recommendations: RecommendationSet

    public init(planID: PlanID, planVersion: PlanVersionID, enteredOn: CalendarDay, content: TrainingContent, recommendations: RecommendationSet) {
        self.planID = planID
        self.planVersion = planVersion
        self.enteredOn = enteredOn
        self.content = content
        self.recommendations = recommendations
    }
}

