import Foundation
#if canImport(Security)
import Security
#endif
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

@MainActor private final class RecordingAIHTTP: AIHTTPTransport {
    var requests: [URLRequest] = []
    var status = 200
    var error: (any Error)?
    var response = Data()
    var responseURL: URL?
    func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let error { throw error }
        return (response, HTTPURLResponse(url: responseURL ?? request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "0"])!)
    }
}
@Suite("T09 DeepSeek 离线协议与单次传输") @MainActor
struct DeepSeekGatewayTests {
    private func gateway(_ http: RecordingAIHTTP, consent: AIConsent = aiConsent, model: String = "deepseek-flash",
                         diagnostics: AIDiagnosticsLogger = .shared) throws -> any AIGateway {
        let backend = DeepSeekBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only", model: model), transport: http)
        let allowed = AIConsentPurpose.providerModelTraining.setting(true, in: consent)
        return ConsentAIGateway(backend: backend, enabled: true,
            grant: .init(service: .deepseek(model: model), consent: allowed), diagnostics: diagnostics)
    }
    @Test(arguments: ["deepseek-flash", "deepseek-v4-pro"]) func adviceUsesHighEffortAndSendsOnlyAuthorizedFields(_ model: String) async throws {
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
            else { Issue.record("Expected validated advice") }
            delivered = true
        }
        await gatewayEventually { delivered }
        #expect(http.requests.count == 1)
        let request = try #require(http.requests.first)
        #expect(request.url?.absoluteString == "https://api.deepseek.com/chat/completions" && request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fictional-test-only")
        let requestData = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: requestData) as? [String: Any])
        #expect(Set(body.keys) == ["model", "messages", "stream", "thinking", "reasoning_effort", "response_format"])
        #expect(body["model"] as? String == model)
        #expect(body["stream"] as? Bool == false)
        #expect(body["reasoning_effort"] as? String == "high")
        #expect((body["thinking"] as? [String: String]) == ["type": "enabled"])
        #expect((body["response_format"] as? [String: String]) == ["type": "json_object"])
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
        let backend = DeepSeekBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only", model: "deepseek-v4-pro"), transport: http)
        let gateway = ConsentAIGateway(backend: backend, enabled: true, grant: gatewayGrant())
        var failure: AIGatewayFailure?
        gateway.parse(sources: [.init(id: "s", occurrence: "s", text: "前蹲60kg", unitStatus: .explicitInText)]) {
            if case .failure(let value) = $0 { failure = value }
        }
        await gatewayEventually { failure != nil }
        #expect(failure == .serviceConsentRequired && http.requests.isEmpty)
        let receipt = AIConsentReceipt(grant: gatewayGrant(), enabled: true)
        #expect(!receipt.matches(.deepseek(model: "deepseek-v4-pro"), consent: aiConsent))
    }
    @Test func invalidModelConfigurationNeverFallsBackSilently() throws {
        for model in ["", "$(SLASHWOD_DEEPSEEK_MODEL)", "invalid\nmodel", "https://other", "invalid model", "deepseek-flash\n"] {
            #expect(throws: AIGatewayFailure.missingConfiguration) { try DeepSeekLocalConfiguration(apiKey: "fictional", model: model) }
        }
        #expect(try DeepSeekLocalConfiguration(apiKey: "fictional", model: "deepseek-v4-pro", visionModel: "").visionModel == "deepseek-v4-pro")
        #expect(try DeepSeekLocalConfiguration(apiKey: "fictional", model: "deepseek-v4-pro", visionModel: "  \n ").visionModel == "deepseek-v4-pro")
        #expect(throws: AIGatewayFailure.missingConfiguration) {
            try DeepSeekLocalConfiguration(apiKey: "fictional", model: "deepseek-v4-pro", visionModel: "https://other")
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
        case 401: .authentication.withCode(.http401)
        case 403: .authentication.withCode(.http403)
        case 429: .rateLimited.withCode(.http429)
        case 500, 503: .serviceUnavailable.withCode(.http5xx)
        case 307: .invalidResponse(.netRedirect)
        default: .generationFailed(.httpOther)
        }
        #expect(failure == expected && failure?.offersManualRetry == true)
        #expect(failure?.diagnosticCode == expected.diagnosticCode)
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
        case .notConnectedToInternet, .networkConnectionLost: .offline.withCode(.netOffline)
        case .timedOut: .timeout.withCode(.netTimeout)
        case .cancelled: .cancelled.withCode(.reqCancelled)
        default: .generationFailed(.netURL)
        }
        http.error = nil
        for _ in 0..<100 { await Task.yield() }
        #expect(http.requests.count == 1 && failure == expected)
        #expect(failure?.diagnosticCode == expected.diagnosticCode)
    }

    @Test func envelopeAndContentFailuresHaveDistinctCodes() async throws {
        let missingFinish = try aiJSON(["choices": [["message": ["content": "{}"]]]])
        let fixtures: [(Data, AIDiagnosticCode)] = [
            (Data("not json".utf8), .envDecode),
            (try aiJSON(["choices": []]), .envDecode),
            (try envelope("{}", finish: "length"), .envFinish),
            (try envelope("{}", finish: "content_filter"), .envFinish),
            (missingFinish, .envFinish),
            (try envelope("  \n\t  "), .envEmpty),
            (try envelope(nil), .envEmpty),
            (try envelope(String(repeating: "x", count: 1_048_577)), .envEmpty),
            (Data(repeating: 0x20, count: 4_194_305), .netSize),
            (try envelope("{}"), .jsonKeys),
            (try envelope(#"{"version":1,"groups":null}"#), .jsonDecode),
            (try envelope(#"{"version":1,"groups":[]}"#), .parseSchema)
        ]
        for (body, code) in fixtures {
            let http = RecordingAIHTTP()
            http.response = body
            let gateway = try gateway(http)
            let failure = try await parseFailure(gateway)
            #expect(failure == .invalidResponse && failure.diagnosticCode == code)
            #expect(http.requests.count == 1)
        }
    }

    @Test func successfulTextParseIgnoresReasoningAndUsesHighEffort() async throws {
        let (fixture, raw) = try AIFixture.load("normal")
        let output = try aiJSON(try #require(raw["parseOutput"]))
        let http = RecordingAIHTTP()
        http.response = try envelope(String(decoding: output, as: UTF8.self),
            reasoning: String(repeating: "r", count: 2_200_000))
        let gateway = try gateway(http)
        let result: Result<WorkoutParseReview, AIGatewayFailure> = await withCheckedContinuation { continuation in
            gateway.parse(sources: fixture.sources) { continuation.resume(returning: $0) }
        }
        let review = try result.get()
        #expect(review.content == fixture.expectedContent)
        let body = try requestBody(http)
        #expect(body["reasoning_effort"] as? String == "high")
        #expect(body["model"] as? String == "deepseek-flash")
        #expect((body["thinking"] as? [String: String]) == ["type": "enabled"])
        #expect((body["response_format"] as? [String: String]) == ["type": "json_object"])
    }

    @Test func changedResponseURLIsRejectedEvenWithStatus200() async throws {
        let http = RecordingAIHTTP()
        http.responseURL = URL(string: "https://example.invalid/chat/completions")
        let failure = try await parseFailure(gateway(http))
        #expect(failure.diagnosticCode == .netRedirect)
        #expect(http.requests.count == 1)
    }

    @Test func providerTrainingGrantIsIndependentOfPurposeAndOldServiceIdentity() async throws {
        let http = RecordingAIHTTP()
        let backend = DeepSeekBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-test-only"), transport: http)
        let gateway = ConsentAIGateway(backend: backend, enabled: true, grant: gatewayGrant())
        #expect(try await parseFailure(gateway).diagnosticCode == .authTraining)
        let old = AIServiceIdentity(service: "bailian-beijing-qwen3.8-max-api", scopeVersion: 1)
        let consent = AIConsentPurpose.providerModelTraining.setting(true, in: aiConsent)
        gateway.updateConsent(.init(service: old, consent: consent), recommendationRevocation: .discardInFlight)
        #expect(try await parseFailure(gateway).diagnosticCode == .authService)
        #expect(http.requests.isEmpty)
    }

    @Test func recoveryUsesLowEffortAndRetainsLocalTextOnRejection() async throws {
        let http = RecordingAIHTTP()
        let service = DeepSeekRecoveryWordingService(configuration: try .init(apiKey: "fictional-test-only"),
            prompts: .init(directory: TestRepository.codeURL("Prompts")), transport: http)
        let diagnostics = AIDiagnosticsLogger()
        let coordinator = ReadinessCoordinator(source: ReadinessTestSource(), service: service,
            at: ReadinessFixture.now, calendar: ReadinessFixture.calendar, diagnostics: diagnostics)
        let consent = ReadinessFixture.grant(true).consent
        coordinator.updateWording(enabled: true, grant: gatewayGrant(consent))
        await readinessEventually { coordinator.wordingFailure != nil }
        #expect(http.requests.isEmpty)
        #expect(diagnostics.recentEvents().map(\.code) == [.authTraining])
        let allowed = AIConsentPurpose.providerModelTraining.setting(true, in: consent)
        let oldService = AIServiceIdentity(service: "previous-service", scopeVersion: 1)
        let oldRequest = try RecoveryWordingRequest(result: coordinator.result, enabled: true,
            grant: .init(service: oldService, consent: allowed), service: oldService)
        let failure = await #expect(throws: AIGatewayFailure.self) { try await service.rewrite(oldRequest) }
        #expect(failure?.diagnosticCode == .authService && http.requests.isEmpty)
        http.response = try envelope(#"{"level":"unrecognized","wording":"unapproved private text"}"#)
        coordinator.updateWording(enabled: true, grant: gatewayGrant(allowed))
        await readinessEventually { diagnostics.recentEvents().count == 2 }
        #expect(coordinator.wordingFailure?.hasSuffix("（E-REC-WORDING）") == true)
        #expect(coordinator.wording == coordinator.result.level.message && !coordinator.usesAIWording)
        #expect(diagnostics.recentEvents().last?.code == .recWording)
        let body = try requestBody(http)
        #expect(body["reasoning_effort"] as? String == "low")
        #expect((body["thinking"] as? [String: String]) == ["type": "enabled"])
        let messages = try #require(body["messages"] as? [[String: String]])
        let user = try #require(messages.last?["content"])
        let data = try #require(JSONSerialization.jsonObject(with: Data(user.utf8)) as? [String: Any])
        #expect(Set(data.keys) == ["level", "hrv", "restingHeartRate", "sleep", "allowedWording"])
    }

    @Test func failuresLogOnlySafeMetadataAndTrimPersistentRing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let diagnostics = AIDiagnosticsLogger(directory: directory)
        let http = RecordingAIHTTP()
        let gateway = try gateway(http, diagnostics: diagnostics)
        http.status = 429
        _ = try await parseFailure(gateway)
        http.status = 200
        http.response = try envelope("private-health-data", finish: "private-457", reasoning: "private-course-text")
        _ = try await parseFailure(gateway)
        let initial = diagnostics.recentEvents()
        #expect(initial.map(\.code) == [.http429, .envFinish])
        #expect(initial.map(\.httpStatus) == [429, 200])
        #expect(initial[1].finishReason == .other)
        #expect(initial[1].model == "deepseek-flash" && initial[1].effort == .high)
        #expect(initial[1].purpose == .parseWorkout && initial[1].durationMs >= 0)
        let file = directory.appendingPathComponent("ai-diagnostics.jsonl")
        let jsonl = try String(contentsOf: file, encoding: .utf8)
        for secret in ["private-health-data", "private-457", "private-course-text", "fictional-test-only"] {
            #expect(!jsonl.contains(secret))
        }
        for _ in 0..<49 { _ = try await parseFailure(gateway) }
        let recent = diagnostics.recentEvents()
        #expect(recent.count == 50 && recent.allSatisfy { $0.code == .envFinish })
        #expect(AIDiagnosticsLogger(directory: directory).recentEvents() == recent)
        #if os(iOS)
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif
    }

    @Test func formattedDiagnosticReportCoversEmptyAndPersistedFailures() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let utc = try #require(TimeZone(secondsFromGMT: 0))
        let fixedNow = Date(timeIntervalSince1970: 1_798_099_200)
        let diagnostics = AIDiagnosticsLogger(directory: directory)

        let emptyReport = diagnostics.formattedReport(
            appVersion: "0.1.2 (38)",
            service: "slashwod-proxy-deepseek-deepseek-flash-v1",
            exportedAt: fixedNow,
            timeZone: utc
        )
        #expect(emptyReport.contains("SlashWOD AI 诊断记录 (0.1.2 (38))"))
        #expect(emptyReport.contains("service=slashwod-proxy-deepseek-deepseek-flash-v1"))
        #expect(emptyReport.contains("count=0"))
        #expect(emptyReport.contains("暂无 AI 异常诊断记录"))

        let unconfigured = DeepSeekAIGateway.makeUnconfigured(
            enabled: true,
            grant: gatewayGrant(),
            diagnostics: diagnostics
        )
        let failure = try await parseFailure(unconfigured)
        #expect(failure.diagnosticCode == .cfgMissing)

        let reloaded = AIDiagnosticsLogger(directory: directory)
        let report = reloaded.formattedReport(
            appVersion: "0.1.2 (38)",
            service: "slashwod-proxy-deepseek-deepseek-flash-v1",
            exportedAt: fixedNow,
            timeZone: utc
        )
        #expect(report.contains("count=1"))
        #expect(report.contains("purpose=\(PromptPurpose.parseWorkout.rawValue)"))
        #expect(report.contains("code=E-CFG-MISSING"))
        #expect(report.contains("http=-"))
        #expect(report.contains("durationMs="))
        #expect(!report.contains("WOD: 100"))
    }

    @Test func failureKindEqualityHashPatternsAndLegacyMessage() {
        let coded = AIGatewayFailure.invalidResponse(.advPart)
        #expect(coded == .invalidResponse)
        #expect(Set([coded, .invalidResponse, .invalidResponse(.advEmpty)]).count == 1)
        switch coded {
        case .invalidResponse: break
        default: Issue.record("Expected the old pattern to match by kind")
        }
        #expect(coded.message == "AI 返回内容未通过核对（E-ADV-PART）")
        #expect(AIGatewayFailure.retryableMatch(forDisplayMessage: coded.message)?.diagnosticCode == .advPart)
        #expect(AIGatewayFailure.retryableMatch(forDisplayMessage: coded.baseMessage) == .invalidResponse)
        #expect(AIGatewayFailure.retryableMatch(forDisplayMessage: AIGatewayFailure.disabled.withCode(.authDisabled).message) == nil)
    }

    private func envelope(_ content: String?, finish: String = "stop", reasoning: String = "") throws -> Data {
        try aiJSON(["choices": [["finish_reason": finish,
            "message": ["content": content as Any? ?? NSNull(), "reasoning_content": reasoning]]]])
    }

    private func parseFailure(_ gateway: any AIGateway) async throws -> AIGatewayFailure {
        let (fixture, _) = try AIFixture.load("normal")
        let result: Result<WorkoutParseReview, AIGatewayFailure> = await withCheckedContinuation { continuation in
            gateway.parse(sources: fixture.sources) { continuation.resume(returning: $0) }
        }
        guard case .failure(let failure) = result else {
            throw ContractError.invalidValue("expected parse failure")
        }
        return failure
    }

    private func requestBody(_ http: RecordingAIHTTP) throws -> [String: Any] {
        let body = try #require(http.requests.last?.httpBody)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test func sessionCannotQueueOnConnectivityOrRedirect() async throws {
        let configuration = SingleAttemptAIHTTPTransport.configuration()
        #expect(!configuration.waitsForConnectivity && !configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil && configuration.httpCookieStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.timeoutIntervalForRequest == 120 && configuration.timeoutIntervalForResource == 180)
    }

    @Test func backgroundConfigurationUsesFileUploadSettings() {
        let identifier = "com.slashwod.ai.deepseek.test"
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
        let request = URLRequest(url: DeepSeekBackend.endpoint)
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

    @Test func backgroundUploadCollectsBodyAndStatusWithoutDidReceiveResponse() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bg-upload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = BackgroundAIHTTPTransport(identifier: "com.slashwod.ai.bg.test.\(UUID().uuidString)", stagingDirectory: dir)
        let url = URL(string: "https://proxy.example.test/api/v1/ai/chat/completions")!
        let okResponse = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/2", headerFields: nil)!

        // 1. iOS 后台上传典型顺序：不回调 didReceive response，直接在 didReceive data 与 finished 通过 task.response 提供响应。
        let payload = Data("{\"choices\":[{\"finish_reason\":\"stop\",\"message\":{\"content\":\"{}\"}}]}".utf8)
        let (body1, resp1) = try await transport.awaitSyntheticTransfer(id: 1, url: url) { key in
            transport.receive(payload.prefix(20), response: okResponse, for: key)
            transport.receive(payload.dropFirst(20), response: okResponse, for: key)
            transport.finished(key, response: okResponse, error: nil)
        }
        #expect(resp1.statusCode == 200 && body1 == payload)

        // 2. 即使 didReceive data 时 task.response 仍为空、仅 finished 时可见，也保留正文并校验。
        let (body2, resp2) = try await transport.awaitSyntheticTransfer(id: 2, url: url) { key in
            transport.receive(payload, response: nil, for: key)
            transport.finished(key, response: okResponse, error: nil)
        }
        #expect(resp2.statusCode == 200 && body2 == payload)

        // 3. 非 200 响应不回调 didReceive response 时，返回对应状态码与空正文，不误报 E-ENV-DECODE。
        let unauthorized = HTTPURLResponse(url: url, statusCode: 401, httpVersion: "HTTP/2", headerFields: nil)!
        let (body3, resp3) = try await transport.awaitSyntheticTransfer(id: 3, url: url) { key in
            transport.receive(Data("{\"error\":\"invalid_assertion\"}".utf8), response: unauthorized, for: key)
            transport.finished(key, response: unauthorized, error: nil)
        }
        #expect(resp3.statusCode == 401 && body3.isEmpty)

        // 4. 响应地址被重定向到不同 URL 时拒收。
        let redirected = HTTPURLResponse(url: URL(string: "https://other.example.invalid/chat")!, statusCode: 200, httpVersion: "HTTP/2", headerFields: nil)!
        do {
            _ = try await transport.awaitSyntheticTransfer(id: 4, url: url) { key in
                transport.receive(payload, response: redirected, for: key)
                transport.finished(key, response: redirected, error: nil)
            }
            Issue.record("Expected redirect failure")
        } catch let failure as AIGatewayFailure {
            #expect(failure.diagnosticCode == .netRedirect)
        }
    }

    @Test func tls12FallbackOnlyAppliesToHandshakeResetAndCapsProtocolCleanly() {
        TLSHandshakeFallback.resetForTesting()
        defer { TLSHandshakeFallback.resetForTesting() }

        #expect(TLSHandshakeFallback.shouldRetryWithTLS12(after: URLError(.secureConnectionFailed)))
        #expect(!TLSHandshakeFallback.shouldRetryWithTLS12(after: URLError(.serverCertificateUntrusted)))
        #expect(!TLSHandshakeFallback.shouldRetryWithTLS12(after: URLError(.serverCertificateHasBadDate)))
        #expect(!TLSHandshakeFallback.shouldRetryWithTLS12(after: URLError(.timedOut)))
        #expect(!TLSHandshakeFallback.shouldRetryWithTLS12(after: URLError(.notConnectedToInternet)))
        #expect(!TLSHandshakeFallback.shouldRetryWithTLS12(after: CancellationError()))

        let hostURL = URL(string: "https://proxy.example.test/api/v1/ai/challenge")!
        let sameHostOtherPath = URL(string: "https://PROXY.EXAMPLE.TEST/api/v1/ai/chat/completions")!
        let otherHost = URL(string: "https://other.example.test/api/v1/ai/challenge")!
        #expect(!TLSHandshakeFallback.prefersTLS12(for: hostURL))
        TLSHandshakeFallback.recordTLS12Needed(for: hostURL)
        #expect(TLSHandshakeFallback.prefersTLS12(for: sameHostOtherPath))
        #expect(!TLSHandshakeFallback.prefersTLS12(for: otherHost))

        let single = SingleAttemptAIHTTPTransport.configuration(capTLS12: true)
        #expect(!single.waitsForConnectivity && !single.httpShouldSetCookies && single.urlCache == nil)
        let background = BackgroundAIHTTPTransport.configuration(identifier: "com.slashwod.ai.tls12.test", capTLS12: true)
        #expect(!background.waitsForConnectivity && !background.httpShouldSetCookies && background.urlCache == nil)
        #if canImport(Security)
        #expect(single.tlsMinimumSupportedProtocolVersion == .TLSv12)
        #expect(single.tlsMaximumSupportedProtocolVersion == .TLSv12)
        #expect(background.tlsMinimumSupportedProtocolVersion == .TLSv12)
        #expect(background.tlsMaximumSupportedProtocolVersion == .TLSv12)
        #endif
    }

    @Test func brokenPromptConfigurationDoesNotBlameUserOrSend() async throws {
        let http = RecordingAIHTTP()
        let backend = DeepSeekBackend(prompts: .init(directory: TestRepository.codeURL("missing-t09-prompts")),
            configuration: try .init(apiKey: "fictional-test-only"), transport: http)
        let consent = AIConsentPurpose.providerModelTraining.setting(true, in: aiConsent)
        let gateway: any AIGateway = ConsentAIGateway(backend: backend, enabled: true, grant: gatewayGrant(consent))
        let (f, _) = try AIFixture.load("normal")
        var failure: AIGatewayFailure?
        gateway.parse(sources: f.sources) { if case .failure(let error) = $0 { failure = error } }
        await gatewayEventually { failure != nil }
        #expect(failure == .missingConfiguration && failure?.diagnosticCode == .cfgMissing && http.requests.isEmpty)
    }

    @Test func missingKeysFailLocallyAndDescriptionsRedact() throws {
        for key in ["", " ", "LOCAL_ONLY_REPLACE_ME", "$(SLASHWOD_DEEPSEEK_API_KEY)", "bad\rheader", "bad\n"] {
            #expect(throws: AIGatewayFailure.missingConfiguration) { try DeepSeekLocalConfiguration(apiKey: key) }
        }
        let configuration = try DeepSeekLocalConfiguration(apiKey: "fictional-test-only")
        #expect(!String(describing: configuration).contains("fictional-test-only"))
        #expect(!String(reflecting: configuration).contains("fictional-test-only"))
    }
}
