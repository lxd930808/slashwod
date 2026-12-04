import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

@MainActor private final class FakeAppAttestDriver: AppAttestDriver {
    var isSupported = true
    var generatedKeyIDs: [String] = ["key-device-001", "key-device-002"]
    var generateCount = 0
    var attestedHashes: [(keyID: String, hash: Data)] = []
    var assertedHashes: [(keyID: String, hash: Data)] = []

    func generateKey() async throws -> String {
        let index = min(generateCount, generatedKeyIDs.count - 1)
        generateCount += 1
        return generatedKeyIDs[index]
    }

    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        attestedHashes.append((keyID, clientDataHash))
        return Data("fake-cbor-attestation-\(keyID)".utf8)
    }

    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        assertedHashes.append((keyID, clientDataHash))
        return Data("fake-cbor-assertion-\(keyID)-\(assertedHashes.count)".utf8)
    }
}

private final class InMemoryAppAttestKeyStore: AppAttestKeyStore, @unchecked Sendable {
    var storedKeyID: String?
    func loadKeyID() -> String? { storedKeyID }
    func saveKeyID(_ keyID: String) throws { storedKeyID = keyID }
    func clearKeyID() { storedKeyID = nil }
}

@MainActor private final class ScriptedProxyHTTP: AIHTTPTransport {
    struct Reply {
        let status: Int
        let body: Data
        let headers: [String: String]
        init(status: Int = 200, body: Data = Data(), headers: [String: String] = [:]) {
            self.status = status
            self.body = body
            self.headers = headers
        }
    }

    var requests: [URLRequest] = []
    var handler: ((URLRequest) -> Reply)?

    func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let reply = handler?(request) ?? Reply(status: 500)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.status,
            httpVersion: "HTTP/1.1",
            headerFields: reply.headers
        )!
        return (reply.body, response)
    }
}

@Suite("AI 代理与 App Attest 协议契约") @MainActor
struct AIProxyGatewayTests {
    @Test func proxyConfigurationRejectsInsecureOrInvalidValuesAndNormalizesTrailingSlash() throws {
        for invalid in [
            "",
            "$(SLASHWOD_AI_PROXY_URL)",
            "LOCAL_ONLY_REPLACE_ME",
            "http://api.example.test",
            "https://api.example.test?token=1",
            "https://user:pass@api.example.test",
            "https://api.example.test#frag",
            "ftp://api.example.test",
        ] {
            #expect(throws: AIGatewayFailure.missingConfiguration) {
                try AIProxyConfiguration(baseURLString: invalid)
            }
        }
        let valid = try AIProxyConfiguration(baseURLString: "https://api.example.test/proxy///", model: "deepseek-flash")
        #expect(valid.baseURL.absoluteString == "https://api.example.test/proxy")
        #expect(valid.challengeURL.absoluteString == "https://api.example.test/proxy/api/v1/ai/challenge")
        #expect(valid.attestURL.absoluteString == "https://api.example.test/proxy/api/v1/ai/attest")
        #expect(valid.chatCompletionsURL.absoluteString == "https://api.example.test/proxy/api/v1/ai/chat/completions")

        let local = try AIProxyConfiguration(baseURLString: "http://127.0.0.1:8081/", allowLocalHTTP: true)
        #expect(local.chatCompletionsURL.absoluteString == "http://127.0.0.1:8081/api/v1/ai/chat/completions")
    }

    @Test func clientDataHashMatchesServerVectorByteForByte() {
        let hash = AppAttestRequestSigner.computeRequestClientDataHash(
            challenge: "ch-123",
            method: "POST",
            path: "/api/v1/ai/chat/completions",
            body: Data("{\"model\":\"deepseek-flash\"}".utf8)
        )
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        #expect(hex == "2393475c7eb60abc824d03b3e2f25b77dfd34c6611523c5adfe8d77970d1badf")
    }

    @Test func firstRequestAttestsOnceAndSubsequentRequestsReuseKeyWithoutBearerSecret() async throws {
        let config = try AIProxyConfiguration(baseURLString: "https://proxy.example.test", model: "deepseek-flash")
        let driver = FakeAppAttestDriver()
        let keyStore = InMemoryAppAttestKeyStore()
        let controlHTTP = ScriptedProxyHTTP()
        let chatHTTP = ScriptedProxyHTTP()

        var challengeSeq = 0
        controlHTTP.handler = { req in
            if req.url == config.challengeURL {
                challengeSeq += 1
                return .init(status: 200, body: Data("{\"challenge\":\"ch-\(challengeSeq)\"}".utf8))
            }
            if req.url == config.attestURL {
                return .init(status: 200, body: Data("{\"status\":\"attested\"}".utf8))
            }
            return .init(status: 404)
        }

        let (fixture, raw) = try AIFixture.load("normal")
        let expected = try aiJSON(try #require(raw["parseOutput"]))
        let chatEnvelope = try aiJSON([
            "choices": [[
                "finish_reason": "stop",
                "message": ["content": String(decoding: expected, as: UTF8.self)],
            ]]
        ])
        chatHTTP.handler = { _ in .init(status: 200, body: chatEnvelope) }

        let signer = AppAttestRequestSigner(
            configuration: config,
            driver: driver,
            keyStore: keyStore,
            controlTransport: controlHTTP
        )
        let backend = DeepSeekBackend(
            prompts: .init(directory: TestRepository.codeURL("Prompts")),
            proxyConfiguration: config,
            signer: signer,
            transport: chatHTTP
        )
        let allowed = AIConsentPurpose.providerModelTraining.setting(true, in: aiConsent)
        let gateway = ConsentAIGateway(
            backend: backend,
            enabled: true,
            grant: .init(service: .deepseekProxy(model: "deepseek-flash"), consent: allowed)
        )

        var firstSucceeded = false
        gateway.parse(sources: fixture.sources) { result in
            if case .success = result { firstSucceeded = true }
            else { Issue.record("Expected proxy parse to succeed: \(result)") }
        }
        await gatewayEventually { firstSucceeded }

        #expect(driver.generateCount == 1)
        #expect(driver.attestedHashes.count == 1)
        #expect(driver.assertedHashes.count == 1)
        #expect(keyStore.storedKeyID == "key-device-001")
        #expect(chatHTTP.requests.count == 1)

        let firstChatReq = try #require(chatHTTP.requests.first)
        #expect(firstChatReq.url == config.chatCompletionsURL)
        #expect(firstChatReq.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(firstChatReq.value(forHTTPHeaderField: "X-SlashWOD-Key-ID") == "key-device-001")
        #expect(firstChatReq.value(forHTTPHeaderField: "X-SlashWOD-Challenge") == "ch-2")
        #expect(firstChatReq.value(forHTTPHeaderField: "X-SlashWOD-Assertion") != nil)

        // Second request should reuse stored key without re-attesting.
        var secondSucceeded = false
        gateway.parse(sources: fixture.sources) { result in
            if case .success = result { secondSucceeded = true }
            else { Issue.record("Expected second proxy parse to succeed: \(result)") }
        }
        await gatewayEventually { secondSucceeded }

        #expect(driver.generateCount == 1)
        #expect(driver.attestedHashes.count == 1)
        #expect(driver.assertedHashes.count == 2)
        #expect(chatHTTP.requests.count == 2)
    }

    @Test func deviceNotAttested401TriggersSingleAutomaticReAttestationAndRecovery() async throws {
        let config = try AIProxyConfiguration(baseURLString: "https://proxy.example.test", model: "deepseek-flash")
        let driver = FakeAppAttestDriver()
        let keyStore = InMemoryAppAttestKeyStore()
        keyStore.storedKeyID = "stale-key-from-old-db"
        let controlHTTP = ScriptedProxyHTTP()
        let chatHTTP = ScriptedProxyHTTP()

        var challengeSeq = 0
        controlHTTP.handler = { req in
            if req.url == config.challengeURL {
                challengeSeq += 1
                return .init(status: 200, body: Data("{\"challenge\":\"ch-\(challengeSeq)\"}".utf8))
            }
            if req.url == config.attestURL {
                return .init(status: 200, body: Data("{\"status\":\"attested\"}".utf8))
            }
            return .init(status: 404)
        }

        let (fixture, raw) = try AIFixture.load("normal")
        let expected = try aiJSON(try #require(raw["parseOutput"]))
        let chatEnvelope = try aiJSON([
            "choices": [[
                "finish_reason": "stop",
                "message": ["content": String(decoding: expected, as: UTF8.self)],
            ]]
        ])
        var chatAttempt = 0
        chatHTTP.handler = { _ in
            chatAttempt += 1
            if chatAttempt == 1 {
                return .init(status: 401, headers: ["X-SlashWOD-Auth-Error": "device_not_attested"])
            }
            return .init(status: 200, body: chatEnvelope)
        }

        let signer = AppAttestRequestSigner(
            configuration: config,
            driver: driver,
            keyStore: keyStore,
            controlTransport: controlHTTP
        )
        let backend = DeepSeekBackend(
            prompts: .init(directory: TestRepository.codeURL("Prompts")),
            proxyConfiguration: config,
            signer: signer,
            transport: chatHTTP
        )
        let allowed = AIConsentPurpose.providerModelTraining.setting(true, in: aiConsent)
        let gateway = ConsentAIGateway(
            backend: backend,
            enabled: true,
            grant: .init(service: .deepseekProxy(model: "deepseek-flash"), consent: allowed)
        )

        var recovered = false
        gateway.parse(sources: fixture.sources) { result in
            if case .success = result { recovered = true }
            else { Issue.record("Expected recovery after single re-attestation: \(result)") }
        }
        await gatewayEventually { recovered }

        #expect(chatAttempt == 2)
        #expect(driver.generateCount == 1)
        #expect(keyStore.storedKeyID == "key-device-001")
    }

    @Test func switchingFromDirectToProxyRequiresFreshServiceConsent() {
        let directGrant = AIConsentGrant(service: .deepseek(model: "deepseek-flash"), consent: aiConsent)
        let receipt = AIConsentReceipt(grant: directGrant, enabled: true)
        #expect(!receipt.matches(.deepseekProxy(model: "deepseek-flash"), consent: aiConsent))
    }

    @Test func boxChannelGatewaySignsWriteRequestsAndSkipsReadRequests() async throws {
        @MainActor final class RecordingBoxTransport: BoxChannelHTTPTransport {
            var requests: [URLRequest] = []
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                requests.append(request)
                let body: Data
                let status: Int
                if request.httpMethod == "POST" {
                    status = 201
                    body = Data("""
                        {"id":"box-001","name":"IronBox","city":"上海","default_tracks":["常规团课 WOD"],"member_count":0,"created_at":"2026-12-04T00:00:00Z"}
                        """.utf8)
                } else {
                    status = 200
                    body = Data("""
                        {"boxes":[]}
                        """.utf8)
                }
                return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
            }
        }

        let config = try AIProxyConfiguration(baseURLString: "https://api.example.test", model: "deepseek-flash")
        let driver = FakeAppAttestDriver()
        let keyStore = InMemoryAppAttestKeyStore()
        keyStore.storedKeyID = "key-device-001"
        let controlHTTP = ScriptedProxyHTTP()
        controlHTTP.handler = { req in
            if req.url == config.challengeURL {
                return .init(status: 200, body: Data("{\"challenge\":\"ch-box-1\"}".utf8))
            }
            return .init(status: 404)
        }
        let signer = AppAttestRequestSigner(
            configuration: config,
            driver: driver,
            keyStore: keyStore,
            controlTransport: controlHTTP
        )
        let boxHTTP = RecordingBoxTransport()
        let gateway = try URLSessionBoxChannelGateway(
            baseURL: URL(string: "https://api.example.test")!,
            transport: boxHTTP,
            writeSigner: signer
        )

        _ = try await gateway.search("Iron")
        let created = try await gateway.create(try NewBoxChannel(name: "IronBox", city: "上海"), locally: false)
        #expect(created.id == "box-001")
        #expect(boxHTTP.requests.count == 2)

        let readReq = boxHTTP.requests[0]
        #expect(readReq.value(forHTTPHeaderField: "X-SlashWOD-Assertion") == nil)

        let writeReq = boxHTTP.requests[1]
        #expect(writeReq.value(forHTTPHeaderField: "X-SlashWOD-Key-ID") == "key-device-001")
        #expect(writeReq.value(forHTTPHeaderField: "X-SlashWOD-Challenge") == "ch-box-1")
        #expect(writeReq.value(forHTTPHeaderField: "X-SlashWOD-Assertion") != nil)
    }
}
