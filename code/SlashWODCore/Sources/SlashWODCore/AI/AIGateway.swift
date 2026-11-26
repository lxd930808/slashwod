import Foundation

/// 服务或发送范围变化后必须取得新的 grant；旧服务的同意不能转用于代理。
public struct AIServiceIdentity: Equatable, Sendable {
    public let service: String
    public let scopeVersion: Int
    public init(service: String, scopeVersion: Int) {
        self.service = service; self.scopeVersion = scopeVersion
    }
    public static let jev = AIServiceIdentity(service: "openrouter-jev-1.13-api", scopeVersion: 2)
    public static let bailian = bailian(model: "qwen3.8-flash")
    public static func bailian(model: String) -> AIServiceIdentity {
        AIServiceIdentity(service: "bailian-beijing-\(model)-api", scopeVersion: 1)
    }
}
public struct AIConsentGrant: Sendable {
    public let service: AIServiceIdentity
    public let consent: AIConsent
    public init(service: AIServiceIdentity, consent: AIConsent) {
        self.service = service; self.consent = consent
    }
}

/// 仅为本机输入，故意不符合 Encodable。完整能力档案只在本机选择当前项，不传给服务。
public struct AIAdviceInput: Sendable {
    public let version: PlanVersionID
    public let content: TrainingContent
    public let subjects: [AdviceSubject]
    public let abilities: AbilityProfile
    public let profile: PersonalProfile
    public init(version: PlanVersionID, content: TrainingContent, subjects: [AdviceSubject],
                abilities: AbilityProfile, profile: PersonalProfile) {
        self.version = version; self.content = content; self.subjects = subjects
        self.abilities = abilities; self.profile = profile
    }

    func authorizedRequest(consent: AIConsent) throws -> AdviceRequest {
        let selected = Set(abilities.selections.compactMap { selection -> AbilityRecordID? in
            if case .selected(let id) = selection.current { return id }; return nil
        })
        // T10 再按 subject 的 movement 缩小范围；历史、cleared、neverSet 无发送路径。
        return try AdviceRequest(version: version, content: content, subjects: subjects,
            currentAbilities: abilities.records.filter { selected.contains($0.id) },
            profile: profile, aiEnabled: true, consent: consent)
    }
}

public struct AIRequestID: Hashable, Sendable {
    let value = UUID()
    init() {}
}

/// P-05 尚未裁决。无默认值；T18 必须在产品确认后显式选择，不能把撤回推荐当作关闭全部 AI。
public enum AIRecommendationRevocationHandling: Sendable {
    case discardInFlight
    case finishInFlight
}

public enum AIGatewayFailure: Error, Equatable, Sendable {
    case disabled, consentRequired, serviceConsentRequired, serviceUseNotAllowed
    case invalidInput, insufficientInformation, missingConfiguration
    case offline, timeout, authentication, rateLimited, serviceUnavailable
    case invalidResponse, cancelled, generationFailed

    public var message: String {
        switch self {
        case .disabled: "AI 已关闭"
        case .consentRequired: "尚未同意此 AI 用途"
        case .serviceConsentRequired: "服务或发送范围已变化，请重新确认"
        case .serviceUseNotAllowed: "服务暂不符合已同意的数据用途"
        case .invalidInput: "请核对课程与能力资料"
        case .insufficientInformation: "相关能力资料不足"
        case .missingConfiguration: "AI 服务尚未配置"
        case .offline: "网络不可用，生成失败"
        case .timeout: "请求超时，生成失败"
        case .authentication: "AI 服务认证失败"
        case .rateLimited: "AI 服务请求受限"
        case .serviceUnavailable: "AI 服务暂不可用"
        case .invalidResponse: "AI 返回内容未通过核对"
        case .cancelled: "请求已取消"
        case .generationFailed: "生成失败"
        }
    }
    /// 只供界面标示手动操作；重试仍要重新输入当前资料并通过门禁，不保留待重发请求。
    public var offersManualRetry: Bool {
        switch self {
        case .offline, .timeout, .authentication, .rateLimited, .serviceUnavailable,
             .invalidResponse, .cancelled, .generationFailed: true
        default: false
        }
    }
}

/// 回调在 MainActor 同步交付，关闭后的旧请求不会调用回调。
/// T12 在回调内同步检查课表版本／开练状态并更新展示或仓储，不再另开无门禁的延迟写回任务。
@MainActor public protocol AIGateway: AnyObject {
    var isEnabled: Bool { get }
    var canParseImages: Bool { get }
    func setEnabled(_ enabled: Bool)
    func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling)
    @discardableResult func parse(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID
    @discardableResult func parse(sources: [WorkoutSource], targetDay: CalendarDay?,
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID
    @discardableResult func parseMultimodal(images: [Data], fallbackSources: [WorkoutSource],
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID
    @discardableResult func parseMultimodal(images: [Data], fallbackSources: [WorkoutSource], targetDay: CalendarDay?,
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID
    @discardableResult func recommend(_ input: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID
    @discardableResult func parseAbilities(sources: [AbilityTextSource], receive: @escaping @MainActor (Result<AbilityParseResult, AIGatewayFailure>) -> Void) -> AIRequestID
    @discardableResult func parseStrengthLog(_ input: StrengthLogParseInput, receive: @escaping @MainActor (Result<[ParsedStrengthLogRow], AIGatewayFailure>) -> Void) -> AIRequestID
    func cancel(_ id: AIRequestID)
}

public extension AIGateway {
    var canParseImages: Bool { false }

    @discardableResult func parse(sources: [WorkoutSource], targetDay: CalendarDay?,
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parse(sources: sources, receive: receive)
    }

    @discardableResult func parseMultimodal(images: [Data], fallbackSources: [WorkoutSource],
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parse(sources: fallbackSources, receive: receive)
    }

    @discardableResult func parseMultimodal(images: [Data], fallbackSources: [WorkoutSource], targetDay: CalendarDay?,
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parseMultimodal(images: images, fallbackSources: fallbackSources, receive: receive)
    }

    @discardableResult func retryParsing(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parse(sources: sources, receive: receive)
    }
    @discardableResult func retryRecommendation(_ currentInput: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID {
        recommend(currentInput, receive: receive)
    }
}

// 传输边界只接受 T10 授权类型。外部业务模块看不到它，也无法提交任意 messages/Data/URL。
enum AIProviderTrainingUse: Sendable { case notUsed, requiresSeparateConsent, unknown }
@MainActor protocol AIBackend: AnyObject {
    var service: AIServiceIdentity { get }
    var trainingUse: AIProviderTrainingUse { get }
    var supportsImageParsing: Bool { get }
    func parse(_ request: WorkoutParseRequest) async throws -> Data
    func recommend(_ request: AdviceRequest) async throws -> Data
    func parseAbilities(_ request: AbilityParseRequest) async throws -> Data
    func parseStrengthLog(_ request: StrengthLogParseRequest) async throws -> Data
}

extension AIBackend {
    var supportsImageParsing: Bool { false }
}

@MainActor final class ConsentAIGateway: AIGateway {
    private let backend: any AIBackend
    private var grant: AIConsentGrant
    private(set) var isEnabled: Bool
    var canParseImages: Bool {
        guard backend.supportsImageParsing, let consent = try? consentForSending() else { return false }
        return consent.courseParsing && consent.whiteboardImageUpload
    }
    private struct Pending {
        let purpose: PromptPurpose
        let task: Task<Void, Never>
        let mayUploadImages: Bool
    }
    private var pending: [AIRequestID: Pending] = [:]

    init(backend: any AIBackend, enabled: Bool, grant: AIConsentGrant) {
        self.backend = backend; isEnabled = enabled; self.grant = grant
    }
    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled { invalidate(Array(pending.keys)) }
    }
    func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling) {
        let revoked = self.grant.consent.abilityRecommendations && !grant.consent.abilityRecommendations
        if self.grant.service != grant.service { invalidate(Array(pending.keys)) }
        // 053 并行课表调用：撤回解析授权立即取消两路及后续批次，并丢弃在途结果。
        // 默认百炼的既有单次请求行为保持不变。
        if backend.service == .jev && self.grant.consent.courseParsing && !grant.consent.courseParsing {
            invalidate(pending.filter { $0.value.purpose == .parseWorkout }.map(\.key))
        }
        if (self.grant.consent.courseParsing && !grant.consent.courseParsing)
            || (self.grant.consent.whiteboardImageUpload && !grant.consent.whiteboardImageUpload) {
            invalidate(pending.filter { $0.value.mayUploadImages }.map(\.key))
        }
        if self.grant.consent.abilityParsing && !grant.consent.abilityParsing {
            invalidate(pending.filter { ($0.value.purpose == .parseAbility || $0.value.purpose == .parseStrengthLog) }.map(\.key))
        }
        self.grant = grant
        if revoked && recommendationRevocation == .discardInFlight {
            invalidate(pending.filter { $0.value.purpose == .advice }.map(\.key))
        }
        // 不自动生成、不排队，也不更改已有建议或 freshness。
    }
    func cancel(_ id: AIRequestID) { invalidate([id]) }
    private func invalidate(_ ids: [AIRequestID]) {
        for id in ids { pending.removeValue(forKey: id)?.task.cancel() }
    }
    private func consentForSending() throws -> AIConsent {
        guard isEnabled else { throw AIGatewayFailure.disabled }
        guard grant.service == backend.service else { throw AIGatewayFailure.serviceConsentRequired }
        switch backend.trainingUse {
        case .notUsed: break
        case .requiresSeparateConsent:
            guard grant.consent.providerModelTraining else { throw AIGatewayFailure.serviceUseNotAllowed }
        case .unknown: throw AIGatewayFailure.serviceUseNotAllowed
        }
        return grant.consent
    }
    @discardableResult func parse(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parse(sources: sources, targetDay: nil, receive: receive)
    }

    @discardableResult func parse(sources: [WorkoutSource], targetDay: CalendarDay?,
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parseMultimodal(images: [], fallbackSources: sources, targetDay: targetDay, receive: receive)
    }

    @discardableResult func parseMultimodal(images: [Data], fallbackSources: [WorkoutSource],
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        parseMultimodal(images: images, fallbackSources: fallbackSources, targetDay: nil, receive: receive)
    }

    @discardableResult func parseMultimodal(images: [Data], fallbackSources: [WorkoutSource], targetDay: CalendarDay?,
        receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        let mayUploadImages = !images.isEmpty && canParseImages
        return start(purpose: .parseWorkout, mayUploadImages: mayUploadImages, receive: receive) { [self] in
            let consent = try consentForSending()
            let request = try WorkoutParseRequest(sources: fallbackSources,
                images: mayUploadImages && consent.whiteboardImageUpload ? images : [],
                targetDay: targetDay, aiEnabled: true, consent: consent)
            return { [backend] in
                let data = try await backend.parse(request)
                do {
                    if !request.images.isEmpty { return try VisualWorkoutParseValidator.validate(data) }
                    return try WorkoutParseValidator.validate(data, request: request)
                } catch { throw AIGatewayFailure.invalidResponse }
            }
        }
    }

    @discardableResult func recommend(_ input: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID {
        start(purpose: .advice, receive: receive) { [self] in
            let request = try input.authorizedRequest(consent: consentForSending())
            return { [backend] in
                let data = try await backend.recommend(request)
                do { return try AdviceValidator.validate(data, request: request) }
                catch { throw AIGatewayFailure.invalidResponse }
            }
        }
    }
    @discardableResult func parseAbilities(sources: [AbilityTextSource], receive: @escaping @MainActor (Result<AbilityParseResult, AIGatewayFailure>) -> Void) -> AIRequestID {
        start(purpose: .parseAbility, receive: receive) { [self] in
            let request = try AbilityParseRequest(sources: sources, aiEnabled: true, consent: consentForSending())
            return { [backend] in
                let data = try await backend.parseAbilities(request)
                do { return try AbilityParseValidator.validate(data, request: request) }
                catch { throw AIGatewayFailure.invalidResponse }
            }
        }
    }
    @discardableResult func parseStrengthLog(_ input: StrengthLogParseInput, receive: @escaping @MainActor (Result<[ParsedStrengthLogRow], AIGatewayFailure>) -> Void) -> AIRequestID {
        start(purpose: .parseStrengthLog, receive: receive) { [self] in
            let request = try StrengthLogParseRequest(input, aiEnabled: true, consent: consentForSending())
            return { [backend] in
                let data = try await backend.parseStrengthLog(request)
                do { return try StrengthLogParseValidator.validate(data, request: request) }
                catch { throw AIGatewayFailure.invalidResponse }
            }
        }
    }
    private func start<Value: Sendable>(purpose: PromptPurpose, mayUploadImages: Bool = false,
        receive: @escaping @MainActor (Result<Value, AIGatewayFailure>) -> Void,
        prepare: @escaping @MainActor () throws -> (@MainActor () async throws -> Value)) -> AIRequestID {
        let id = AIRequestID()
        guard isEnabled else { receive(.failure(.disabled)); return id }
        // 授权与请求构造在任务实际开始时完成，中间没有 await。排队期间撤权也不能发送旧快照。
        let task = Task { @MainActor [weak self] in
            guard let self, self.pending[id] != nil else { return }
            let result: Result<Value, AIGatewayFailure>
            do { result = .success(try await prepare()()) }
            catch { result = .failure(Self.classify(error)) }
            // 即使底层忽略取消并成功返回，永久移除的 id 也不能再次被消费。
            guard self.pending.removeValue(forKey: id) != nil, self.isEnabled else { return }
            receive(result) // 检查到交付之间无 suspension；不暴露原始响应或可缓存的交付凭证。
        }
        pending[id] = Pending(purpose: purpose, task: task, mayUploadImages: mayUploadImages)
        return id
    }
    static func classify(_ error: any Error) -> AIGatewayFailure {
        if let failure = error as? AIGatewayFailure { return failure }
        if let failure = error as? AIOutputError {
            return failure == .notAuthorized ? .consentRequired : .invalidInput
        }
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost: return .offline
            case .timedOut: return .timeout
            case .cancelled: return .cancelled
            default: return .generationFailed
            }
        }
        return .generationFailed
    }
}
