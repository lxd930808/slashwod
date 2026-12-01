import Foundation

/// T12／界面测试使用 gateway 注入；内部与直连共享同意／取消／输出校验，假实现不绕过门禁。
/// 默认挂起，便于测试关闭／重开、乱序与忽略取消的晚到响应；不访问网络。
@MainActor public final class FakeAIGateway {
    private let backend: FakeAIBackend
    public let gateway: any AIGateway
    public var sentCount: Int { backend.requests.count }
    public var settledCount: Int { backend.settledCount }
    public var imageUploads: [[Data]] {
        backend.requests.compactMap { request in
            guard case .parse(let input) = request, !input.images.isEmpty else { return nil }
            return input.images
        }
    }
    public var requests: [FakeAIRequest] { backend.requests }
    public init(enabled: Bool, grant: AIConsentGrant, service: AIServiceIdentity = .deepseek) {
        let backend = FakeAIBackend(service: service)
        self.backend = backend
        self.gateway = ConsentAIGateway(backend: backend, enabled: enabled, grant: grant)
    }
    /// index 为 requests 中的位置；即便客户端取消也可完成，模拟服务已经处理的情况。
    public func complete(_ index: Int, with result: Result<Data, AIGatewayFailure>) {
        backend.completions.removeValue(forKey: index)?.resume(with: result.mapError { $0 as any Error })
    }
}
public enum FakeAIRequest: Sendable {
    case parse(WorkoutParseRequest)
    case advice(AdviceRequest)
    case abilities(AbilityParseRequest)
    case strengthLog(StrengthLogParseRequest)
}
@MainActor final class FakeAIBackend: AIBackend {
    let supportsImageParsing = true
    let service: AIServiceIdentity
    var trainingUse = AIProviderTrainingUse.notUsed
    var requests: [FakeAIRequest] = []
    var settledCount = 0
    var completions: [Int: CheckedContinuation<Data, any Error>] = [:]
    init(service: AIServiceIdentity) { self.service = service }
    func parse(_ request: WorkoutParseRequest) async throws -> Data { try await suspend(.parse(request)) }
    func recommend(_ request: AdviceRequest) async throws -> Data { try await suspend(.advice(request)) }
    func parseAbilities(_ request: AbilityParseRequest) async throws -> Data { try await suspend(.abilities(request)) }
    func parseStrengthLog(_ request: StrengthLogParseRequest) async throws -> Data { try await suspend(.strengthLog(request)) }
    private func suspend(_ request: FakeAIRequest) async throws -> Data {
        defer { settledCount += 1 }
        let index = requests.count
        requests.append(request)
        return try await withCheckedThrowingContinuation { completions[index] = $0 }
    }
}
