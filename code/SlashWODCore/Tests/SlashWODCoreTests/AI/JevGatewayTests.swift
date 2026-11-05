import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

@MainActor private final class JevHTTP: AIHTTPTransport {
    var requests: [URLRequest] = []
    var status = 200
    var body: Data?
    var pause = false
    var continuation: CheckedContinuation<Void, Never>?
    var failingCall: Int?
    func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if pause { await withCheckedContinuation { continuation = $0 } }
        let code = failingCall == requests.count ? 503 : status
        let data: Data
        if let body { data = body }
        else {
            let payload = try JSONDecoder().decode(Questions.self, from: request.httpBody!)
            let answers = payload.questions.mapValues { question -> JevAnswer in
                if question.type == "noul" { return JevAnswer(type: "noul", noul: 0) }
                let choice = question.criteria["keep"] != nil ? "keep" : (question.criteria["none"] == nil ? "strengthAndSkill" : "none")
                return JevAnswer(type: "choice", choice: choice, confidence: 1,
                    probabilities: question.criteria.mapValues { _ in 0 }.merging([choice: 1]) { _, new in new })
            }
            data = try JSONEncoder().encode(Answers(answers: answers))
        }
        return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
    struct Questions: Decodable { let questions: [String: JevQuestion] }
    struct Answers: Encodable { let answers: [String: JevAnswer] }
}

@Suite("053 Jev 传输、授权和本地拼装") @MainActor
struct JevGatewayTests {
    private var prompts: PromptTemplate { .init(directory: TestRepository.codeURL("Prompts")) }
    private func backend(_ http: JevHTTP) throws -> JevBackend {
        JevBackend(prompts: prompts, configuration: try .init(apiKey: "fictional-test-only"), transport: http)
    }
    private func request(_ count: Int = 1) throws -> WorkoutParseRequest {
        try .init(sources: (0..<count).map { .init(id: "s\($0)", occurrence: "o\($0)", text: "前蹲 5次", unitStatus: .unspecified) },
                  aiEnabled: true, consent: aiConsent)
    }
    @Test func sendsOnlySourcesWithoutCatalogInOneRequest() async throws {
        let http = JevHTTP()
        let request = try request(9)
        let output = try await backend(http).parse(request)
        let review = try WorkoutParseValidator.validate(output, request: request)
        #expect(review.content.strengthAndSkill.text.components(separatedBy: "\n").count == 9)
        #expect(http.requests.count == 1)
        for httpRequest in http.requests {
            #expect(httpRequest.url == JevBackend.endpoint && httpRequest.httpMethod == "POST")
            #expect(httpRequest.value(forHTTPHeaderField: "Authorization") == "Bearer fictional-test-only")
            let body = try #require(JSONSerialization.jsonObject(with: httpRequest.httpBody!) as? [String: Any])
            #expect(Set(body.keys) == ["model", "state", "questions"])
            #expect(body["model"] as? String == "typesafe/jev-1.13")
            let state = try #require(body["state"] as? [String: Any])
            #expect(Set(state.keys) == ["sources", "segments"])
            let sources = try #require(state["sources"] as? [[String: String]])
            #expect(sources.count == 9 && sources.allSatisfy { Set($0.keys) == ["id", "occurrence", "text"] })
            let segments = try #require(state["segments"] as? [[String: Any]])
            #expect(segments.count == 1)
            #expect(segments[0]["sourceIDs"] as? [String] == request.sources.map(\.id))
            let questions = try JSONDecoder().decode(JevHTTP.Questions.self, from: httpRequest.httpBody!).questions
            #expect(questions.count == 19)
            #expect(questions.keys.filter { $0.hasPrefix("segment_") }.count == 1)
            #expect(!questions.keys.contains { $0.hasPrefix("part_") || $0.hasPrefix("new_segment_") })
            #expect(!questions.keys.contains { $0.hasPrefix("movement_") })
            let wire = String(decoding: httpRequest.httpBody!, as: UTF8.self)
            for forbidden in ["nickname", "heartRate", "activeEnergy", "bodyWeight", "image_url", "unitStatus", "fictional-test-only"] {
                #expect(!wire.contains(forbidden))
            }
        }
    }
    @Test func batchesUseQuestionBudgetAndAskEachSegmentOnce() async throws {
        let http = JevHTTP()
        let sources: [WorkoutSource] = (0..<1100).map { index in
            .init(id: "s\(index)", occurrence: "o\(index)",
                  text: index % 2 == 0 ? "WOD" : "10 Burpees", unitStatus: .notApplicable)
        }
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        _ = try await backend(http).parse(request)
        #expect(http.requests.count == 2)
        var names = Set<String>()
        for call in http.requests {
            let questions = try JSONDecoder().decode(JevHTTP.Questions.self, from: call.httpBody!).questions
            #expect(questions.count <= 2048)
            #expect(names.isDisjoint(with: questions.keys))
            names.formUnion(questions.keys)
            let body = try #require(JSONSerialization.jsonObject(with: call.httpBody!) as? [String: Any])
            let state = try #require(body["state"] as? [String: Any])
            #expect((state["sources"] as? [Any])?.count == 1100)
            #expect((state["segments"] as? [Any])?.count == 550)
        }
        #expect(names.count == 2750)
        #expect(JevBackend.rowBatches(count: 1024, segments: [Array(0..<1024)]) == [0..<1023, 1023..<1024])
        #expect(JevBackend.rowBatches(count: 0, segments: []).isEmpty)
    }
    @Test(arguments: [400, 401, 403, 429, 500, 503, 307])
    func statusErrorsDoNotRetryOrLeakProviderText(_ status: Int) async throws {
        let http = JevHTTP(); http.status = status; http.body = Data("private provider failure".utf8)
        let expected: AIGatewayFailure = switch status {
        case 401, 403: .authentication
        case 429: .rateLimited
        case 500...599: .serviceUnavailable
        default: .generationFailed
        }
        await #expect(throws: expected) { try await backend(http).parse(request(9)) }
        #expect(http.requests.count == 1)
    }
    @Test func failedSecondBatchDoesNotReturnPartialReview() async throws {
        let http = JevHTTP(); http.failingCall = 2
        await #expect(throws: AIGatewayFailure.serviceUnavailable) { try await backend(http).parse(request(2100)) }
        #expect(http.requests.count == 2)
    }
    @Test(arguments: ["cancel", "disable", "revoke", "service"])
    func cancellationDiscardsLateResponseAndStopsFurtherBatches(_ action: String) async throws {
        let http = JevHTTP(); http.pause = true
        let gateway = ConsentAIGateway(backend: try backend(http), enabled: true,
            grant: .init(service: .jev, consent: aiConsent))
        var delivered = false
        let id = gateway.parse(sources: try request(9).sources) { _ in delivered = true }
        await gatewayEventually { http.continuation != nil }
        switch action {
        case "disable": gateway.setEnabled(false)
        case "revoke": gateway.updateConsent(.init(service: .jev, consent: AIConsentPurpose.courseParsing.setting(false, in: aiConsent)), recommendationRevocation: .discardInFlight)
        case "service": gateway.updateConsent(gatewayGrant(), recommendationRevocation: .discardInFlight)
        default: gateway.cancel(id)
        }
        http.continuation?.resume(); http.continuation = nil
        for _ in 0..<100 { await Task.yield() }
        #expect(!delivered && http.requests.count == 1)
    }
    @Test func oldBailianGrantCannotSendJev() async throws {
        let http = JevHTTP()
        let gateway = ConsentAIGateway(backend: try backend(http), enabled: true, grant: gatewayGrant())
        var failure: AIGatewayFailure?
        gateway.parse(sources: try request().sources) { if case .failure(let error) = $0 { failure = error } }
        await gatewayEventually { failure != nil }
        #expect(failure == .serviceConsentRequired && http.requests.isEmpty)
        let receipt = AIConsentReceipt(grant: gatewayGrant(), enabled: true)
        #expect(!receipt.matches(.jev, consent: aiConsent))
        let oldJev = AIServiceIdentity(service: AIServiceIdentity.jev.service, scopeVersion: 1)
        #expect(!AIConsentReceipt(grant: .init(service: oldJev, consent: aiConsent), enabled: true).matches(.jev, consent: aiConsent))
        let oldGateway = ConsentAIGateway(backend: try backend(http), enabled: true,
            grant: .init(service: oldJev, consent: aiConsent))
        failure = nil
        oldGateway.parse(sources: try request().sources) { if case .failure(let error) = $0 { failure = error } }
        await gatewayEventually { failure != nil }
        #expect(failure == .serviceConsentRequired && http.requests.isEmpty)
        let mixed = AIConsentReceipt(grant: .init(service: .jev, consent: aiConsent), enabled: true,
            companionService: AIServiceIdentity.bailian(model: "qwen3.8-max").service)
        #expect(!mixed.matches(.jev, consent: aiConsent, companionService: AIServiceIdentity.bailian.service))
    }
    @Test func badResponsesAndMissingAnswersFailClosed() async throws {
        for body in [Data("not-json".utf8), Data(#"{"answers":{}}"#.utf8), Data(repeating: 32, count: 2_097_153)] {
            let http = JevHTTP(); http.body = body
            await #expect(throws: AIGatewayFailure.invalidResponse) { try await backend(http).parse(request()) }
        }
        let q = JevQuestion(type: "choice", instructions: "", criteria: ["a": "A", "none": "none"])
        let bad = [JevAnswer(type: "noul", noul: 1),
            JevAnswer(type: "choice", choice: "a", confidence: 1, probabilities: ["a": 1]),
            JevAnswer(type: "choice", choice: "invented", confidence: 1, probabilities: ["a": 1, "none": 0]),
            JevAnswer(type: "choice", choice: "a", confidence: 1, probabilities: ["a": 0.2, "none": 0.8]),
            JevAnswer(type: "choice", choice: "a", confidence: 1, probabilities: ["a": 1, "none": 1]),
            JevAnswer(type: "choice", choice: "a", confidence: .nan, probabilities: ["a": 1, "none": 0])]
        for answer in bad { #expect(throws: AIGatewayFailure.invalidResponse) { try answer.validate(for: q) } }
        let noul = JevQuestion(type: "noul", instructions: "", criteria: ["true": "", "false": ""])
        for value in [-0.1, 1.1, Double.infinity] {
            #expect(throws: AIGatewayFailure.invalidResponse) { try JevAnswer(type: "noul", noul: value).validate(for: noul) }
        }
    }
    @Test func missingConfigurationAndUnsupportedPurposesNeverSend() async throws {
        for key in ["", " ", "LOCAL_ONLY_REPLACE_ME", "$(SLASHWOD_OPENROUTER_API_KEY)", "bad\rheader"] {
            #expect(throws: AIGatewayFailure.missingConfiguration) { try JevLocalConfiguration(apiKey: key) }
        }
        let config = try JevLocalConfiguration(apiKey: "fictional-test-only")
        #expect(!String(describing: config).contains("fictional-test-only"))
        #expect(!String(reflecting: config).contains("fictional-test-only"))
        let http = JevHTTP()
        let bad = JevBackend(prompts: .init(directory: TestRepository.codeURL("missing")), configuration: config, transport: http)
        await #expect(throws: AIGatewayFailure.missingConfiguration) { try await bad.parse(request()) }
        let (fixture, _, _) = try normalAdvice()
        let advice = try gatewayInput(fixture).authorizedRequest(consent: aiConsent)
        await #expect(throws: AIGatewayFailure.serviceUseNotAllowed) { try await backend(http).recommend(advice) }
        let ability = try AbilityParseRequest(sources: [.init(id: "s", text: "前蹲50kg")], aiEnabled: true,
            consent: AIConsent(courseParsing: true, abilityRecommendations: true, bodyInformation: true, providerModelTraining: false, abilityParsing: true))
        await #expect(throws: AIGatewayFailure.serviceUseNotAllowed) { try await backend(http).parseAbilities(ability) }
        #expect(http.requests.isEmpty)
    }
}
