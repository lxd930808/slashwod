import Foundation

/// 只在组合根创建；业务层保存 any AIGateway。代理可复用 ConsentAIGateway 和 T10 类型。
@MainActor public enum BailianAIGateway {
    public static func make(enabled: Bool, grant: AIConsentGrant, prompts: PromptTemplate,
                            configuration: BailianLocalConfiguration) -> any AIGateway {
        ConsentAIGateway(backend: BailianBackend(prompts: prompts, configuration: configuration,
            transport: SingleAttemptAIHTTPTransport()), enabled: enabled, grant: grant)
    }
}

/// 密钥来自本机 xcconfig 展开后的 bundle；不提供 Codable、公开读取或正文日志。
public struct BailianLocalConfiguration: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    fileprivate let apiKey: String
    public let model: String
    /// 非敏感配置，界面与授权身份复用同一来源；旧安装缺少该键时兼容 flash。
    public static func modelName(in bundle: Bundle = .main) -> String {
        (bundle.object(forInfoDictionaryKey: "SlashWODBailianModel") as? String ?? "qwen3.8-flash")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public var description: String { "BailianLocalConfiguration(<redacted>)" }
    public var debugDescription: String { description }
    public static func bundled(in bundle: Bundle = .main) throws -> Self {
        try Self(apiKey: bundle.object(forInfoDictionaryKey: "SlashWODBailianAPIKey") as? String ?? "", model: modelName(in: bundle))
    }
    // internal：测试只传虚构占位值；业务构建统一从 bundle 加载。
    init(apiKey: String, model: String = "qwen3.8-flash") throws {
        guard model.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$"#, options: .regularExpression) != nil else {
            throw AIGatewayFailure.missingConfiguration
        }
        self.model = model
        let value = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("$("), value != "LOCAL_ONLY_REPLACE_ME",
              !value.contains("\n"), !value.contains("\r") else { throw AIGatewayFailure.missingConfiguration }
        self.apiKey = value
    }
}

@MainActor protocol AIHTTPTransport: AnyObject {
    func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// 不使用 shared session：不缓存、不附加 cookie、不等待网络恢复、不转向另一地址。
final class AIHTTPRedirectBlocker: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
@MainActor final class SingleAttemptAIHTTPTransport: AIHTTPTransport {
    private let session: URLSession
    init() {
        let configuration = Self.configuration()
        session = URLSession(configuration: configuration, delegate: AIHTTPRedirectBlocker(), delegateQueue: nil)
    }
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 60
        return configuration
    }
    func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw AIGatewayFailure.generationFailed }
        return (data, response)
    }
    deinit { session.invalidateAndCancel() }
}

@MainActor final class BailianBackend: AIBackend {
    var service: AIServiceIdentity { .bailian(model: configuration.model) }
    // 限按量 API 服务；不将同意开关当作供应商已执行用途控制的证据（P-01 未闭合）。
    let trainingUse = AIProviderTrainingUse.notUsed
    private let prompts: PromptTemplate
    private let configuration: BailianLocalConfiguration
    private let transport: any AIHTTPTransport
    // 固定北京现有域名，官方仍支持；没有境外 fallback 或任意 URL 配置。
    static let endpoint = URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")!
    init(prompts: PromptTemplate, configuration: BailianLocalConfiguration, transport: any AIHTTPTransport) {
        self.prompts = prompts; self.configuration = configuration; self.transport = transport
    }
    func parse(_ request: WorkoutParseRequest) async throws -> Data {
        let messages: PromptMessages
        do { messages = try prompts.messages(for: request) }
        catch { throw AIGatewayFailure.missingConfiguration }
        return try await complete(messages)
    }
    func recommend(_ request: AdviceRequest) async throws -> Data {
        let messages: PromptMessages
        do { messages = try prompts.messages(for: request) }
        catch { throw AIGatewayFailure.missingConfiguration }
        return try await complete(messages)
    }
    func parseAbilities(_ request: AbilityParseRequest) async throws -> Data {
        let messages: PromptMessages
        do { messages = try prompts.messages(for: request) }
        catch { throw AIGatewayFailure.missingConfiguration }
        return try await complete(messages)
    }
    func parseStrengthLog(_ request: StrengthLogParseRequest) async throws -> Data {
        let messages: PromptMessages
        do { messages = try prompts.messages(for: request) }
        catch { throw AIGatewayFailure.missingConfiguration }
        return try await complete(messages)
    }
    private struct Body: Encodable {
        struct Message: Encodable { let role: String; let content: String }
        struct Format: Encodable { let type = "json_object" }
        let model: String
        let messages: [Message]
        let stream = false
        let enable_thinking = false
        let response_format = Format()
    }
    private struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
            let finish_reason: String
        }
        let choices: [Choice]
    }
    fileprivate func complete(_ messages: PromptMessages) async throws -> Data {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(model: configuration.model, messages: [
            .init(role: "system", content: messages.system), .init(role: "user", content: messages.user)
        ]))
        let (data, response) = try await transport.sendOnce(request) // 唯一调用，无循环／重发／网络恢复监听。
        switch response.statusCode {
        case 200: break
        case 401, 403: throw AIGatewayFailure.authentication
        case 429: throw AIGatewayFailure.rateLimited
        case 500...599: throw AIGatewayFailure.serviceUnavailable
        default: throw AIGatewayFailure.generationFailed // 不转发供应商正文，不猜测 400 等具体原因。
        }
        guard data.count <= 2_097_152,
              let output = try? JSONDecoder().decode(Response.self, from: data),
              output.choices.count == 1, let choice = output.choices.first,
              choice.finish_reason == "stop", let content = choice.message.content,
              content.utf8.count <= 1_048_576 else { throw AIGatewayFailure.invalidResponse }
        return Data(content.utf8)
    }
}

@MainActor public final class BailianRecoveryWordingService: RecoveryWordingService {
    private let configuration: BailianLocalConfiguration
    private let prompts: PromptTemplate
    private let backend: BailianBackend
    public var service: AIServiceIdentity { .bailian(model: configuration.model) }
    public init(configuration: BailianLocalConfiguration, prompts: PromptTemplate) {
        self.configuration = configuration; self.prompts = prompts
        backend = BailianBackend(prompts: prompts, configuration: configuration, transport: SingleAttemptAIHTTPTransport())
    }
    public func rewrite(_ request: RecoveryWordingRequest) async throws -> String {
        let messages = try prompts.messages(for: request)
        let data = try await backend.complete(messages)
        return try RecoveryWordingValidator.validate(data, request: request)
    }
}
