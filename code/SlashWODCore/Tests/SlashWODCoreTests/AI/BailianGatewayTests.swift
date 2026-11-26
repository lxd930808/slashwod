import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

@MainActor private final class RecordingAIHTTP: AIHTTPTransport {
    var requests: [URLRequest] = []
    var status = 200
    var error: (any Error)?
    var response = Data()
    func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let error { throw error }
        return (response, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "0"])!)
    }
}
@Suite("T09 百炼离线协议与单次传输") @MainActor
struct BailianGatewayTests {
    private func gateway(_ http: RecordingAIHTTP, consent: AIConsent = aiConsent, model: String = "qwen3.8-flash") throws -> any AIGateway {
        let backend = BailianBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only", model: model), transport: http)
        return ConsentAIGateway(backend: backend, enabled: true, grant: .init(service: .bailian(model: model), consent: consent))
    }
    @Test(arguments: ["qwen3.8-flash", "qwen3.8-max"]) func wireWhitelistAndNoTrainingConsentStillWorks(_ model: String) async throws {
        let (f, _, _) = try normalAdvice()
        var (_, output, item) = try normalAdvice()
        item["basisIDs"] = ["course:strengthAndSkill", "ability:00000000-0000-0000-0000-000000000004"]
        output["items"] = [item]
        let http = RecordingAIHTTP()
        http.response = try aiJSON(["choices": [["finish_reason": "stop", "message": ["content": String(decoding: try aiJSON(output), as: UTF8.self)]]]])
        let consent = AIConsent(courseParsing: false, abilityRecommendations: true, bodyInformation: false, providerModelTraining: false)
        let gateway = try gateway(http, consent: consent, model: model)
        var delivered = false
        gateway.recommend(try gatewayInput(f)) { result in
            if case .success(let advice) = result { #expect(advice.recommendations.items.count == 1) }
            else { Issue.record("Expected validated no-training advice") }
            delivered = true
        }
        await gatewayEventually { delivered }
        #expect(http.requests.count == 1)
        let request = try #require(http.requests.first)
        #expect(request.url == BailianBackend.endpoint && request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fictional-test-only")
        let requestData = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: requestData) as? [String: Any])
        #expect(Set(body.keys) == ["model", "messages", "stream", "enable_thinking", "response_format"])
        #expect(body["model"] as? String == model)
        #expect(body["stream"] as? Bool == false && body["enable_thinking"] as? Bool == false)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["system", "user"])
        let user = try #require(messages.last?["content"])
        let fields = try #require(JSONSerialization.jsonObject(with: Data(user.utf8)) as? [String: Any])
        #expect(Set(fields.keys) == ["version", "content", "subjects", "abilities", "body"])
        #expect((fields["body"] as? [String: Any])?.isEmpty == true)
        for forbidden in ["birthMonth", "sex", "height", "bodyWeight", "nickname", "heartRate", "activeEnergy", "history", "image_url"] {
            #expect(!user.contains(forbidden))
        }
    }

    @Test func changingModelRequiresMatchingServiceGrant() async throws {
        let http = RecordingAIHTTP()
        let backend = BailianBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only", model: "qwen3.8-max"), transport: http)
        let gateway = ConsentAIGateway(backend: backend, enabled: true, grant: gatewayGrant())
        var failure: AIGatewayFailure?
        gateway.parse(sources: [.init(id: "s", occurrence: "s", text: "前蹲60kg", unitStatus: .explicitInText)]) {
            if case .failure(let value) = $0 { failure = value }
        }
        await gatewayEventually { failure != nil }
        #expect(failure == .serviceConsentRequired && http.requests.isEmpty)
        let receipt = AIConsentReceipt(grant: gatewayGrant(), enabled: true)
        #expect(!receipt.matches(.bailian(model: "qwen3.8-max"), consent: aiConsent))
    }
    @Test func invalidModelConfigurationNeverFallsBackSilently() throws {
        for model in ["", "$(SLASHWOD_BAILIAN_MODEL)", "qwen\nother", "https://other", "qwen max"] {
            #expect(throws: AIGatewayFailure.missingConfiguration) { try BailianLocalConfiguration(apiKey: "fictional", model: model) }
        }
        #expect(try BailianLocalConfiguration(apiKey: "fictional", model: "qwen3.8-max", visionModel: "").visionModel == "qwen3.8-max")
        #expect(try BailianLocalConfiguration(apiKey: "fictional", model: "qwen3.8-max", visionModel: "  \n ").visionModel == "qwen3.8-max")
        #expect(throws: AIGatewayFailure.missingConfiguration) {
            try BailianLocalConfiguration(apiKey: "fictional", model: "qwen3.8-max", visionModel: "https://other")
        }
    }

    @Test(arguments: [400, 401, 403, 429, 500, 503, 307])
    func everyHTTPFailureHasExactlyOneAttempt(_ status: Int) async throws {
        let http = RecordingAIHTTP(); http.status = status
        http.response = Data("供应商原始错误，不能当成安全的用户提示".utf8)
        let gateway = try gateway(http); let (f, _) = try AIFixture.load("normal")
        var failure: AIGatewayFailure?
        gateway.parse(sources: f.sources) { if case .failure(let error) = $0 { failure = error } }
        await gatewayEventually { failure != nil }
        let expected: AIGatewayFailure = switch status {
        case 401, 403: .authentication
        case 429: .rateLimited
        case 500, 503: .serviceUnavailable
        default: .generationFailed
        }
        #expect(failure == expected && failure?.offersManualRetry == true)
        http.status = 200 // 模拟服务恢复，未触发任何 API 调用。
        for _ in 0..<100 { await Task.yield() }
        #expect(http.requests.count == 1 && failure == expected)
        http.status = status
        var retried = false
        gateway.retryParsing(sources: f.sources) { _ in retried = true }
        await gatewayEventually { retried }
        #expect(http.requests.count == 2)
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cancelled])
    func transportErrorsAreHonestAndNeverRetried(_ code: URLError.Code) async throws {
        let http = RecordingAIHTTP(); http.error = URLError(code)
        let gateway = try gateway(http); let (f, _) = try AIFixture.load("normal")
        var failure: AIGatewayFailure?
        gateway.parse(sources: f.sources) { if case .failure(let error) = $0 { failure = error } }
        await gatewayEventually { failure != nil }
        let expected: AIGatewayFailure = switch code {
        case .notConnectedToInternet, .networkConnectionLost: .offline
        case .timedOut: .timeout
        case .cancelled: .cancelled
        default: .generationFailed
        }
        http.error = nil
        for _ in 0..<100 { await Task.yield() }
        #expect(http.requests.count == 1 && failure == expected)
    }

    @Test func malformedTruncatedAndUnvalidatedResponsesFail() async throws {
        let (f, _) = try AIFixture.load("normal")
        let bodies = [Data("not json".utf8), try aiJSON(["choices": []]),
            try aiJSON(["choices": [["finish_reason": "length", "message": ["content": "{}"]]]]),
            try aiJSON(["choices": [["finish_reason": "stop", "message": ["content": "{}"]]]])]
        for body in bodies {
            let http = RecordingAIHTTP(); http.response = body
            let gateway = try gateway(http); var failure: AIGatewayFailure?
            gateway.parse(sources: f.sources) { if case .failure(let error) = $0 { failure = error } }
            await gatewayEventually { failure != nil }
            #expect(failure == .invalidResponse && http.requests.count == 1)
        }
    }

    @Test func sessionCannotQueueOnConnectivityOrRedirect() async throws {
        let configuration = SingleAttemptAIHTTPTransport.configuration()
        #expect(!configuration.waitsForConnectivity && !configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil && configuration.httpCookieStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.timeoutIntervalForRequest == 120 && configuration.timeoutIntervalForResource == 180)
    }

    @Test func backgroundConfigurationUsesFileUploadSettings() {
        let identifier = "com.slashwod.ai.bailian.test"
        let configuration = BackgroundAIHTTPTransport.configuration(identifier: identifier)
        #expect(configuration.identifier == identifier)
        #expect(!configuration.isDiscretionary && configuration.sessionSendsLaunchEvents)
        #expect(!configuration.waitsForConnectivity && !configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil && configuration.httpCookieStorage == nil && configuration.urlCredentialStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.timeoutIntervalForRequest == 120 && configuration.timeoutIntervalForResource == 180)
    }

    @Test(arguments: [false, true])
    func redirectDelegateDeclines307(background: Bool) async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        // 仅创建未 resume 的 task；直接测试 delegate，不发出网络请求。
        let request = URLRequest(url: BailianBackend.endpoint)
        let task = session.dataTask(with: request)
        let response = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: nil)!
        let delegate = background ? BackgroundAIDelegate() : AIHTTPRedirectBlocker()
        let redirected: URLRequest? = await withCheckedContinuation { continuation in
            // 后台守护进程不会调用该方法，真实后台跳转由响应地址和指标校验拒收。
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: response,
                newRequest: URLRequest(url: URL(string: "https://example.invalid/overseas")!)) { continuation.resume(returning: $0) }
        }
        #expect(redirected == nil)
    }

    @Test func backgroundEventsCompleteOnceForMatchingSession() {
        let events = BackgroundURLSessionEvents()
        var deliveries: [String] = []
        events.register(for: "first") { deliveries.append("first") }
        events.register(for: "second") { deliveries.append("second") }
        events.completeEvents(for: "other")
        events.completeEvents(for: "second")
        events.completeEvents(for: "second")
        #expect(deliveries == ["second"])
        events.completeEvents(for: "first")
        #expect(deliveries == ["second", "first"])
    }

    @Test func brokenPromptConfigurationDoesNotBlameUserOrSend() async throws {
        let http = RecordingAIHTTP()
        let backend = BailianBackend(prompts: .init(directory: TestRepository.codeURL("missing-t09-prompts")),
            configuration: try .init(apiKey: "fictional-test-only"), transport: http)
        let gateway: any AIGateway = ConsentAIGateway(backend: backend, enabled: true, grant: gatewayGrant())
        let (f, _) = try AIFixture.load("normal")
        var failure: AIGatewayFailure?
        gateway.parse(sources: f.sources) { if case .failure(let error) = $0 { failure = error } }
        await gatewayEventually { failure != nil }
        #expect(failure == .missingConfiguration && http.requests.isEmpty)
    }

    @Test func missingKeysFailLocallyAndDescriptionsRedact() throws {
        for key in ["", " ", "LOCAL_ONLY_REPLACE_ME", "$(SLASHWOD_BAILIAN_API_KEY)", "bad\rheader"] {
            #expect(throws: AIGatewayFailure.missingConfiguration) { try BailianLocalConfiguration(apiKey: key) }
        }
        let configuration = try BailianLocalConfiguration(apiKey: "fictional-test-only")
        #expect(!String(describing: configuration).contains("fictional-test-only"))
        #expect(!String(reflecting: configuration).contains("fictional-test-only"))
    }
}
