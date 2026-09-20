import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODConnectivity
import Vision
import SlashWODHealthKit
import SlashWODWorkout

/// App 生命周期内只有这一份仓储与录入协调器；T14/T18 接入时复用，不再创建另一份库。
@MainActor final class CaptureServices {
    let coordinator: CaptureCoordinator
    let repository: LocalTrainingRepository
    let health: HealthCoordinator
    let transport: WatchConnectivityPlanTransport
    let configurationNotice: String?

    init() throws {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("SlashWOD", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let initial = LocalData(trainings: [], deletedTrainings: [],
            abilities: try AbilityProfile(records: [], selections: [], deletedRecordIDs: []),
            personalProfile: PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
            preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [],
            aiConsent: AIConsent(courseParsing: false, abilityRecommendations: false, bodyInformation: false, providerModelTraining: false),
            displayPreferences: DisplayPreferences(weightUnit: .kg))
        repository = try LocalTrainingRepository(store: SwiftDataDocumentStore(url: root.appendingPathComponent("training.store")), initialData: initial)
        transport = WatchConnectivityPlanTransport()
        health = try HealthCoordinator(repository: repository, service: OwnerHealthDeletionService(transport: transport),
            journalStore: WorkoutFileStore(url: root.appendingPathComponent("health-journal.json")))
        let local = repository.snapshot().contents
        // T18 尚未提供带服务/范围身份的持久授权，不能将旧的四个 bool 冒充有效 grant。
        let grant = AIConsentGrant(service: .bailian, consent: initial.aiConsent)
        let base: any AIGateway
        if let configuration = try? BailianLocalConfiguration.bundled(), let prompts = try? PromptTemplate.bundled() {
            base = BailianAIGateway.make(enabled: false, grant: grant, prompts: prompts, configuration: configuration)
            configurationNotice = "AI 授权尚未配置，可先手动填写。"
        } else {
            base = FakeAIGateway(enabled: false, grant: grant).gateway
            configurationNotice = "AI 服务尚未配置，可先手动填写。"
        }
        let gateway = CaptureGatewayEvents(base)
        // 初始化时无在途请求；不代表为尚未裁决的 P-05 设置实际撤权策略。
        let advice = AdviceCoordinator(gateway: gateway, grant: grant, recommendationRevocation: .discardInFlight,
            abilities: local.abilities, profile: local.personalProfile)
        let events = CaptureTransportEvents(transport)
        coordinator = CaptureCoordinator(repository: repository, files: try LocalDraftFiles(root: root.appendingPathComponent("Drafts")),
            gateway: gateway, transport: events, advice: advice)
        gateway.didDeliver = { [weak coordinator] in coordinator?.refreshConfirmedEffects() }
        events.didDeliver = { [weak coordinator] in coordinator?.refreshConfirmedEffects() }
        transport.activate()
    }
}

/// 原协议的组合根装饰器；先让原协调器核实结果，再保存其事实，不抢先解释网络回执。
@MainActor private final class CaptureTransportEvents: DeviceSyncTransport {
    let base: any DeviceSyncTransport
    var didDeliver: (() -> Void)?
    init(_ base: any DeviceSyncTransport) { self.base = base }
    var channel: SyncChannel { base.channel }
    var isReachable: Bool { base.isReachable }
    func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        base.send(packet) { [weak self] result in completion(result); self?.didDeliver?() }
    }
}
@MainActor private final class CaptureGatewayEvents: AIGateway {
    let base: any AIGateway
    var didDeliver: (() -> Void)?
    init(_ base: any AIGateway) { self.base = base }
    var isEnabled: Bool { base.isEnabled }
    func setEnabled(_ enabled: Bool) { base.setEnabled(enabled) }
    func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling) {
        base.updateConsent(grant, recommendationRevocation: recommendationRevocation)
    }
    func cancel(_ id: AIRequestID) { base.cancel(id) }
    func parse(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID {
        base.parse(sources: sources) { [weak self] value in receive(value); self?.didDeliver?() }
    }
    func recommend(_ input: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID {
        base.recommend(input) { [weak self] value in receive(value); self?.didDeliver?() }
    }
}

/// 独立于 LLM 的设备识别。不同照片/不同文本位置身份不同，绝不按动作名称合并。
/// OCR 结果仍是待核对来源；每行保留识别候选，单位先视为未明确，由用户核对。
actor CaptureTextRecognition {
    func recognize(_ images: [(ImageID, Data)]) throws -> [WorkoutSource] {
        var sources: [WorkoutSource] = []
        var identicalImages: [Data: String] = [:]
        for (imageID, data) in images {
            try Task.checkCancellation()
            let imageOccurrence = identicalImages[data] ?? imageID.rawValue.uuidString
            identicalImages[data] = imageOccurrence
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(data: data).perform([request])
            for (index, observation) in (request.results ?? []).enumerated() {
                let occurrence = "\(imageOccurrence):\(index)"
                var seen = Set<String>()
                for candidate in observation.topCandidates(3) where seen.insert(candidate.string).inserted {
                    sources.append(WorkoutSource(id: UUID().uuidString, occurrence: occurrence,
                        text: candidate.string, unitStatus: .unspecified))
                }
            }
        }
        guard !sources.isEmpty else { throw AIGatewayFailure.invalidInput }
        return sources
    }
}
