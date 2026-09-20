import Foundation

public enum TrainingPart: String, Codable, CaseIterable, Sendable {
    case strengthAndSkill, wod, conditioning
}
/// 自由文本可以包含多种明确单位，不为整个部分推断单一单位。
public enum CourseUnitStatus: String, Codable, Sendable {
    case notApplicable, explicitInText, unspecified
}
public struct TrainingSection: Codable, Equatable, Sendable {
    public let text: String
    public let unitStatus: CourseUnitStatus

    public init(text: String, unitStatus: CourseUnitStatus) {
        self.text = text
        self.unitStatus = unitStatus
    }
}

public struct TrainingContent: Codable, Equatable, Sendable {
    public let strengthAndSkill: TrainingSection
    public let wod: TrainingSection
    public let conditioning: TrainingSection

    public init(strengthAndSkill: TrainingSection, wod: TrainingSection, conditioning: TrainingSection) {
        self.strengthAndSkill = strengthAndSkill
        self.wod = wod
        self.conditioning = conditioning
    }
    public subscript(part: TrainingPart) -> TrainingSection {
        switch part {
        case .strengthAndSkill: strengthAndSkill
        case .wod: wod
        case .conditioning: conditioning
        }
    }
}

public struct SelectedImages: Codable, Equatable, Sendable {
    public let references: [ImageID]

    public init(references: [ImageID]) throws {
        guard references.count <= 5 else { throw ContractError.invalidValue("at most five images") }
        self.references = references
    }

    private enum CodingKeys: String, CodingKey { case references }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            references: c.decode([ImageID].self, forKey: .references)
        )
    }
}

public enum ConfirmationStatus: String, Codable, Sendable { case draft, confirmed }
public enum PlanSyncStatus: Codable, Equatable, Sendable {
    case notRequested
    case awaitingAcknowledgement(MessageID)
    case acknowledged(version: PlanVersionID)
    case failed(OperationFailure)
}
public struct TrainingDraft: Codable, Equatable, Sendable {
    public let id: PlanID
    public let version: PlanVersionID
    public let enteredOn: CalendarDay
    public let content: TrainingContent
    public let images: SelectedImages

    public init(id: PlanID, version: PlanVersionID, enteredOn: CalendarDay, content: TrainingContent, images: SelectedImages) {
        self.id = id
        self.version = version
        self.enteredOn = enteredOn
        self.content = content
        self.images = images
    }
    public var confirmation: ConfirmationStatus { .draft }
}

public struct ConfirmedPlan: Codable, Equatable, Sendable {
    public let id: PlanID
    public let version: PlanVersionID
    public let enteredOn: CalendarDay
    public let content: TrainingContent
    public let watchSync: PlanSyncStatus
    public let recommendations: RecommendationSet

    public init(id: PlanID, version: PlanVersionID, enteredOn: CalendarDay, content: TrainingContent, watchSync: PlanSyncStatus, recommendations: RecommendationSet) throws {
        if case .acknowledged(let acknowledgedVersion) = watchSync, acknowledgedVersion != version {
            throw ContractError.invalidValue("acknowledgement belongs to another plan version")
        }
        self.id = id
        self.version = version
        self.enteredOn = enteredOn
        self.content = content
        self.watchSync = watchSync
        self.recommendations = recommendations
    }
    private enum CodingKeys: String, CodingKey {
        case id, version, enteredOn, content, watchSync, recommendations
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(PlanID.self, forKey: .id),
                      version: c.decode(PlanVersionID.self, forKey: .version),
                      enteredOn: c.decode(CalendarDay.self, forKey: .enteredOn),
                      content: c.decode(TrainingContent.self, forKey: .content),
                      watchSync: c.decode(PlanSyncStatus.self, forKey: .watchSync),
                      recommendations: c.decode(RecommendationSet.self, forKey: .recommendations))
    }
    public var confirmation: ConfirmationStatus { .confirmed }
}

public struct TrainingPreparation: Codable, Equatable, Sendable {
    public let draft: TrainingDraft?
    public let pendingPlan: ConfirmedPlan?

    public init(draft: TrainingDraft?, pendingPlan: ConfirmedPlan?) {
        self.draft = draft
        self.pendingPlan = pendingPlan
    }
}

/// 独立于待练槽持久保存，防止旧备份恢复已使用的课表。
public enum RetiredPlanReason: String, Codable, Sendable { case used, replaced }
public struct RetiredPlan: Codable, Equatable, Sendable {
    public let id: PlanID
    public let version: PlanVersionID
    public let reason: RetiredPlanReason

    public init(id: PlanID, version: PlanVersionID, reason: RetiredPlanReason) {
        self.id = id
        self.version = version
        self.reason = reason
    }
}

