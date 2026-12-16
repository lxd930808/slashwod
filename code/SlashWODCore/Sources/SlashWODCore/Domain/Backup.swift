import Foundation

/// 备份采用白名单。已确认的白板缩略图只保留引用，草稿和图片文件不导出。
/// 健康及同步状态只保留历史事实，不能作为可执行的重试任务。
public struct BackupContents: Codable, Equatable, Sendable {
    public let preWorkoutCheckIns: [PreWorkoutCheckIn]
    public let trainings: [TrainingRecord]
    public let deletedTrainings: [DeletedTraining]
    public let abilities: AbilityProfile
    public let personalProfile: PersonalProfile
    public let pendingPlan: ConfirmedPlan?
    public let retiredPlans: [RetiredPlan]
    public let queuedPlans: [ConfirmedPlan]

    public init(trainings: [TrainingRecord], deletedTrainings: [DeletedTraining], abilities: AbilityProfile,
                personalProfile: PersonalProfile, pendingPlan: ConfirmedPlan?, retiredPlans: [RetiredPlan],
                queuedPlans: [ConfirmedPlan] = [], preWorkoutCheckIns: [PreWorkoutCheckIn] = []) throws {
        guard Set(trainings.map(\.id)).count == trainings.count,
              Set(deletedTrainings.map(\.id)).count == deletedTrainings.count,
              Set(trainings.map(\.id)).isDisjoint(with: deletedTrainings.map(\.id)),
              trainings.allSatisfy({ $0.localSave == .saved }) else {
            throw ContractError.invalidValue("backup must contain unique locally saved live records and tombstones")
        }
        let planIDs = queuedPlans.map(\.id) + [pendingPlan?.id].compactMap { $0 }
        guard Set(planIDs).count == planIDs.count, Set(planIDs).isDisjoint(with: retiredPlans.map(\.id)) else {
            throw ContractError.invalidValue("pending and queued plans must be unique and not retired")
        }
        self.preWorkoutCheckIns = preWorkoutCheckIns
        self.trainings = trainings
        self.deletedTrainings = deletedTrainings
        self.abilities = abilities
        self.personalProfile = personalProfile
        self.pendingPlan = pendingPlan
        self.retiredPlans = retiredPlans
        self.queuedPlans = queuedPlans
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(trainings, forKey: .trainings)
        try c.encode(deletedTrainings, forKey: .deletedTrainings)
        try c.encode(abilities, forKey: .abilities)
        try c.encode(personalProfile, forKey: .personalProfile)
        try c.encodeIfPresent(pendingPlan, forKey: .pendingPlan)
        try c.encode(retiredPlans, forKey: .retiredPlans)
        try c.encode(queuedPlans, forKey: .queuedPlans)
        if !preWorkoutCheckIns.isEmpty { try c.encode(preWorkoutCheckIns, forKey: .preWorkoutCheckIns) }
    }

    private enum CodingKeys: String, CodingKey {
        case preWorkoutCheckIns, trainings, deletedTrainings, abilities, personalProfile, pendingPlan, retiredPlans, queuedPlans
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            trainings: c.decode([TrainingRecord].self, forKey: .trainings),
            deletedTrainings: c.decode([DeletedTraining].self, forKey: .deletedTrainings),
            abilities: c.decode(AbilityProfile.self, forKey: .abilities),
            personalProfile: c.decode(PersonalProfile.self, forKey: .personalProfile),
            pendingPlan: c.decodeIfPresent(ConfirmedPlan.self, forKey: .pendingPlan),
            retiredPlans: c.decode([RetiredPlan].self, forKey: .retiredPlans),
            queuedPlans: c.decodeIfPresent([ConfirmedPlan].self, forKey: .queuedPlans) ?? [],
            preWorkoutCheckIns: c.decodeIfPresent([PreWorkoutCheckIn].self, forKey: .preWorkoutCheckIns) ?? []
        )
    }
}

/// 本地结构包含草稿、当前待练和排期队列。
/// 导出须显式构造 BackupContents；序列化 LocalData 不等于备份。
public struct LocalData: Codable, Equatable, Sendable {
    public let preWorkoutCheckIns: [PreWorkoutCheckIn]
    public let trainings: [TrainingRecord]
    public let deletedTrainings: [DeletedTraining]
    public let abilities: AbilityProfile
    public let personalProfile: PersonalProfile
    public let preparation: TrainingPreparation
    public let retiredPlans: [RetiredPlan]
    public let aiConsent: AIConsent
    public let displayPreferences: DisplayPreferences

    public init(trainings: [TrainingRecord], deletedTrainings: [DeletedTraining], abilities: AbilityProfile, personalProfile: PersonalProfile, preparation: TrainingPreparation, retiredPlans: [RetiredPlan], aiConsent: AIConsent, displayPreferences: DisplayPreferences,
                preWorkoutCheckIns: [PreWorkoutCheckIn] = []) {
        self.preWorkoutCheckIns = preWorkoutCheckIns
        self.trainings = trainings
        self.deletedTrainings = deletedTrainings
        self.abilities = abilities
        self.personalProfile = personalProfile
        self.preparation = preparation
        self.retiredPlans = retiredPlans
        self.aiConsent = aiConsent
        self.displayPreferences = displayPreferences
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(trainings: c.decode([TrainingRecord].self, forKey: .trainings),
            deletedTrainings: c.decode([DeletedTraining].self, forKey: .deletedTrainings),
            abilities: c.decode(AbilityProfile.self, forKey: .abilities),
            personalProfile: c.decode(PersonalProfile.self, forKey: .personalProfile),
            preparation: c.decode(TrainingPreparation.self, forKey: .preparation),
            retiredPlans: c.decode([RetiredPlan].self, forKey: .retiredPlans),
            aiConsent: c.decode(AIConsent.self, forKey: .aiConsent),
            displayPreferences: c.decode(DisplayPreferences.self, forKey: .displayPreferences),
            preWorkoutCheckIns: c.decodeIfPresent([PreWorkoutCheckIn].self, forKey: .preWorkoutCheckIns) ?? [])
    }
}

public struct BackupFile: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version: Int { Self.currentVersion }
    public let contents: BackupContents
    public init(contents: BackupContents) { self.contents = contents }
    private enum CodingKeys: String, CodingKey { case version, contents }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw ContractError.unsupportedVersion(kind: "backup format", found: version)
        }
        contents = try c.decode(BackupContents.self, forKey: .contents)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(contents, forKey: .contents)
    }
}

public struct PersistenceDocument: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version: Int { Self.currentVersion }
    public let contents: LocalData
    public init(contents: LocalData) { self.contents = contents }
    private enum CodingKeys: String, CodingKey { case version, contents }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw ContractError.unsupportedVersion(kind: "persistence schema", found: version)
        }
        contents = try c.decode(LocalData.self, forKey: .contents)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(contents, forKey: .contents)
    }
}

