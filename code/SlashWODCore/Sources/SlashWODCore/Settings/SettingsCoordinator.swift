import Foundation
import Combine

public enum AIConsentPurpose: String, Codable, CaseIterable, Identifiable, Sendable {
    case courseParsing, abilityParsing, abilityRecommendations, bodyInformation, providerModelTraining, recoveryWording, whiteboardImageUpload
    public var id: String { rawValue }
    public func value(in consent: AIConsent) -> Bool {
        switch self {
        case .courseParsing: consent.courseParsing
        case .abilityParsing: consent.abilityParsing
        case .abilityRecommendations: consent.abilityRecommendations
        case .bodyInformation: consent.bodyInformation
        case .providerModelTraining: consent.providerModelTraining
        case .recoveryWording: consent.recoveryWording
        case .whiteboardImageUpload: consent.whiteboardImageUpload
        }
    }
    public func setting(_ value: Bool, in c: AIConsent) -> AIConsent {
        AIConsent(courseParsing: self == .courseParsing ? value : c.courseParsing,
            abilityRecommendations: self == .abilityRecommendations ? value : c.abilityRecommendations,
            bodyInformation: self == .bodyInformation ? value : c.bodyInformation,
            providerModelTraining: self == .providerModelTraining ? value : c.providerModelTraining,
            abilityParsing: self == .abilityParsing ? value : c.abilityParsing,
            recoveryWording: self == .recoveryWording ? value : c.recoveryWording,
            whiteboardImageUpload: self == .whiteboardImageUpload ? value : c.whiteboardImageUpload)
    }
}

/// T18 的服务收据独立于冻结的 v1 训练/备份格式；备份不能转移同意。
public struct AIConsentReceipt: Codable, Equatable, Sendable {
    public let service: String
    /// 兼容旧版多供应商收据；Codable 对可选字段使用 decodeIfPresent。
    public let companionService: String?
    public let scopeVersion: Int
    public let consent: AIConsent
    public let enabled: Bool
    public let reviewedPurposes: Set<AIConsentPurpose>?
    public let quickOnboardingCompleted: Bool?
    public init(grant: AIConsentGrant, enabled: Bool, reviewedPurposes: Set<AIConsentPurpose>? = nil, companionService: String? = nil, quickOnboardingCompleted: Bool? = nil) {
        self.quickOnboardingCompleted = quickOnboardingCompleted
        self.companionService = companionService
        self.reviewedPurposes = reviewedPurposes
        service = grant.service.service; scopeVersion = grant.service.scopeVersion
        consent = grant.consent; self.enabled = enabled
    }
    public func matches(_ identity: AIServiceIdentity, consent: AIConsent, companionService: String? = nil) -> Bool {
        service == identity.service && scopeVersion == identity.scopeVersion && self.consent == consent
            && self.companionService == companionService
    }
}

@MainActor public protocol SettingsRepository: AnyObject {
    func snapshot() -> PersistenceDocument
    func saveAIConsent(_ consent: AIConsent) throws
    func savePersonalProfile(_ profile: PersonalProfile, expecting: PersonalProfile) throws
    func saveDisplayPreferences(_ preferences: DisplayPreferences) throws
    func exportBackup() throws -> Data
    func importBackup(_ bytes: Data) throws -> [String]
}

@MainActor public final class SettingsCoordinator: ObservableObject {
    @Published public private(set) var consent: AIConsent
    @Published public private(set) var isEnabled: Bool
    @Published public private(set) var needsServiceConfirmation: Bool
    // P-05 无默认参数；组合根显式传入试用占位，界面暴露两个选项，不代表产品决定。
    @Published public var recommendationRevocation: AIRecommendationRevocationHandling
    @Published public private(set) var importNotices: [String]?
    @Published public private(set) var reviewedPurposes: Set<AIConsentPurpose>
    @Published public private(set) var quickOnboardingCompleted: Bool
    private static let quickPurposes: Set<AIConsentPurpose> = [.courseParsing, .abilityParsing, .abilityRecommendations]
    public var needsQuickOnboarding: Bool {
        !quickOnboardingCompleted && !Self.quickPurposes.isSubset(of: reviewedPurposes)
    }
    public func needsExplanation(_ purpose: AIConsentPurpose) -> Bool { !reviewedPurposes.contains(purpose) }
    public var recoveryGrant: AIConsentGrant? {
        guard !needsServiceConfirmation, consent.recoveryWording, reviewedPurposes.contains(.recoveryWording) else { return nil }
        return AIConsentGrant(service: service, consent: consent)
    }
    private let repository: any SettingsRepository
    private let receiptStore: any PersistenceDocumentStore
    private var receiptBytes: Data?
    private let service: AIServiceIdentity
    private let advice: AdviceCoordinator
    private let didChangeAdvice: () -> Void
    private let didImport: () throws -> Void
    private weak var readiness: ReadinessCoordinator?

    public func bindReadiness(_ coordinator: ReadinessCoordinator) {
        readiness = coordinator
        refreshRecoveryWording()
    }
    public func refreshRecoveryWording(force: Bool = false) {
        readiness?.updateWording(enabled: isEnabled, grant: recoveryGrant, force: force)
    }

    public static let noConsent = AIConsent(courseParsing: false, abilityRecommendations: false,
        bodyInformation: false, providerModelTraining: false)

    public init(repository: any SettingsRepository, receiptStore: any PersistenceDocumentStore,
                service: AIServiceIdentity, advice: AdviceCoordinator,
                recommendationRevocation: AIRecommendationRevocationHandling,
                didChangeAdvice: @escaping () -> Void, didImport: @escaping () throws -> Void) throws {
        self.repository = repository; self.receiptStore = receiptStore; self.service = service
        self.advice = advice; self.recommendationRevocation = recommendationRevocation
        self.didChangeAdvice = didChangeAdvice; self.didImport = didImport
        let loadedBytes = try receiptStore.read()
        receiptBytes = loadedBytes
        let receipt = try loadedBytes.map { try JSONDecoder().decode(AIConsentReceipt.self, from: $0) }
        let local = repository.snapshot().contents.aiConsent
        let valid = receipt?.matches(service, consent: local) == true
        reviewedPurposes = valid ? (receipt?.reviewedPurposes ?? Set(AIConsentPurpose.allCases.filter { $0.value(in: local) })) : []
        consent = valid ? local : Self.noConsent
        quickOnboardingCompleted = valid && receipt?.quickOnboardingCompleted == true
        isEnabled = valid ? receipt!.enabled : true
        needsServiceConfirmation = !valid
        advice.updateConsent(AIConsentGrant(service: service, consent: consent), recommendationRevocation: recommendationRevocation)
        advice.setEnabled(isEnabled)
    }

    public func setConsent(_ purpose: AIConsentPurpose, to value: Bool) throws {
        let next = purpose.setting(value, in: consent)
        guard next != consent || needsServiceConfirmation || needsExplanation(purpose) else { return }
        try applyConsent(next, enabled: isEnabled, reviewed: reviewedPurposes.union([purpose]),
            quickCompleted: quickOnboardingCompleted)
    }

    public func setCourseImportConsent(allow: Bool, includesImages: Bool, providerModelTraining: Bool? = nil) throws {
        let purposes: Set<AIConsentPurpose> = includesImages ? [.courseParsing, .whiteboardImageUpload] : [.courseParsing]
        let updatedPurposes = allow ? purposes : purposes.filter { needsExplanation($0) }
        var next = updatedPurposes.reduce(consent) { $1.setting(allow, in: $0) }
        var reviewed = reviewedPurposes.union(updatedPurposes)
        if let providerModelTraining {
            next = AIConsentPurpose.providerModelTraining.setting(providerModelTraining, in: next)
            reviewed.insert(.providerModelTraining)
        }
        try applyConsent(next, enabled: isEnabled, reviewed: reviewed,
            quickCompleted: quickOnboardingCompleted)
    }

    public func enableQuickAI(whiteboardImageUpload: Bool, providerModelTraining: Bool? = nil) throws {
        var next = Self.quickPurposes.reduce(consent) { $1.setting(true, in: $0) }
        next = AIConsentPurpose.whiteboardImageUpload.setting(whiteboardImageUpload, in: next)
        var reviewed = reviewedPurposes.union(Self.quickPurposes).union([.whiteboardImageUpload])
        if let providerModelTraining {
            next = AIConsentPurpose.providerModelTraining.setting(providerModelTraining, in: next)
            reviewed.insert(.providerModelTraining)
        }
        try applyConsent(next, enabled: true, reviewed: reviewed, quickCompleted: true)
    }

    public func keepQuickAIOffline() throws {
        try applyConsent(consent, enabled: false, reviewed: reviewedPurposes, quickCompleted: true)
    }

    private func applyConsent(_ next: AIConsent, enabled: Bool, reviewed: Set<AIConsentPurpose>, quickCompleted: Bool) throws {
        let previous = repository.snapshot().contents.aiConsent
        if next != previous { try repository.saveAIConsent(next) }
        do { try saveReceipt(consent: next, enabled: enabled, reviewed: reviewed, quickCompleted: quickCompleted) }
        catch {
            if next != previous { try? repository.saveAIConsent(previous) }
            throw error
        }
        consent = next
        needsServiceConfirmation = false
        reviewedPurposes = reviewed
        quickOnboardingCompleted = quickCompleted
        let enabledChanged = isEnabled != enabled
        isEnabled = enabled
        advice.updateConsent(AIConsentGrant(service: service, consent: next), recommendationRevocation: recommendationRevocation)
        if enabledChanged { advice.setEnabled(enabled) }
        refreshRecoveryWording()
        didChangeAdvice()
    }

    /// 独立的暂停动作不更改各项授权，也不作为它们的父开关。
    public func setEnabled(_ enabled: Bool) throws {
        try saveReceipt(consent: consent, enabled: enabled)
        isEnabled = enabled
        refreshRecoveryWording()
        advice.setEnabled(enabled)
        didChangeAdvice()
    }

    public func saveProfile(_ profile: PersonalProfile, expecting: PersonalProfile) throws {
        try repository.savePersonalProfile(profile, expecting: expecting)
        advice.personalProfileConfirmed(profile)
        didChangeAdvice()
    }
    public func setWeightUnit(_ unit: WeightUnit) throws {
        // 只写显示偏好；不通知 AdviceCoordinator，不写个人资料、能力或训练记录。
        try repository.saveDisplayPreferences(DisplayPreferences(weightUnit: unit))
    }
    public func exportBackup() throws -> Data { try repository.exportBackup() }
    public func importBackup(_ bytes: Data) throws {
        importNotices = nil
        let incoming = try BackupService.decode(bytes).contents
        let before = repository.snapshot().contents
        let notices = try repository.importBackup(bytes)
        let after = repository.snapshot().contents
        advice.restoreSavedInputs(abilities: after.abilities, profile: after.personalProfile)
        let addedTrainings = after.trainings.count - before.trainings.count
        let addedAbilities = after.abilities.records.count - before.abilities.records.count
        let skippedPlan = incoming.pendingPlan != nil && (before.preparation.pendingPlan != nil || after.preparation.pendingPlan == nil) ? 1 : 0
        let skipped = incoming.trainings.count - addedTrainings + incoming.abilities.records.count - addedAbilities + skippedPlan
        importNotices = ["跳过 \(skipped) 条记录／课表", "新增 \(after.trainings.count - before.trainings.count) 条训练记录、\(after.abilities.records.count - before.abilities.records.count) 条能力历史"] + notices
            + ["导入不会向 Apple「健康」补写旧训练，也不会自动开始训练。"]
        // 已持久化的导入成功与运行时恢复失败分开报告，不误导用户反复导入。
        do { try didImport() }
        catch { importNotices?.append("备份已合并；待练连接尚未恢复，请重新打开 App 后同步 Watch。") }
    }
    private func saveReceipt(consent: AIConsent, enabled: Bool, reviewed: Set<AIConsentPurpose>? = nil, quickCompleted: Bool? = nil) throws {
        let bytes = try JSONEncoder().encode(AIConsentReceipt(grant: AIConsentGrant(service: service, consent: consent), enabled: enabled, reviewedPurposes: reviewed ?? reviewedPurposes,
            quickOnboardingCompleted: quickCompleted ?? quickOnboardingCompleted))
        try receiptStore.replace(with: bytes, expecting: receiptBytes)
        receiptBytes = bytes
    }
}
