import CryptoKit
import Foundation
#if canImport(DeviceCheck)
import DeviceCheck
#endif
#if canImport(Security)
import Security
#endif

/// 服务端 AI 代理配置。仅保存非敏感代理地址与模型名，客户端不持有任何供应商密钥。
public struct AIProxyConfiguration: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let baseURL: URL
    public let model: String
    public let visionModel: String
    /// 仅用于本地无 App Attest 环境（如模拟器联调）的可选开发令牌，生产构建始终为空。
    fileprivate let devBypassToken: String?

    public var challengeURL: URL { baseURL.appendingPathComponent("api/v1/ai/challenge") }
    public var attestURL: URL { baseURL.appendingPathComponent("api/v1/ai/attest") }
    public var chatCompletionsURL: URL { baseURL.appendingPathComponent("api/v1/ai/chat/completions") }

    public var description: String { "AIProxyConfiguration(host=\(baseURL.host ?? "invalid"), model=\(model))" }
    public var debugDescription: String { description }

    public static func isConfigured(in bundle: Bundle = .main) -> Bool {
        (try? bundled(in: bundle)) != nil
    }

    public static func bundled(in bundle: Bundle = .main) throws -> Self {
        let rawURL = bundle.object(forInfoDictionaryKey: "SlashWODAIProxyURL") as? String ?? ""
        #if DEBUG
        let devToken = bundle.object(forInfoDictionaryKey: "SlashWODAIProxyDevToken") as? String
        let allowLocalHTTP = true
        #else
        let devToken: String? = nil
        let allowLocalHTTP = false
        #endif
        return try Self(
            baseURLString: rawURL,
            model: DeepSeekLocalConfiguration.modelName(in: bundle),
            visionModel: bundle.object(forInfoDictionaryKey: "SlashWODDeepSeekVisionModel") as? String,
            devBypassToken: devToken,
            allowLocalHTTP: allowLocalHTTP
        )
    }

    public init(
        baseURLString: String,
        model: String = "deepseek-flash",
        visionModel: String? = nil,
        devBypassToken: String? = nil,
        allowLocalHTTP: Bool = false
    ) throws {
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty,
              !trimmedURL.contains("$("),
              trimmedURL != "LOCAL_ONLY_REPLACE_ME",
              trimmedURL.rangeOfCharacter(from: .newlines) == nil,
              var components = URLComponents(string: trimmedURL),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.query == nil,
              components.fragment == nil,
              components.user == nil,
              components.password == nil else {
            throw AIGatewayFailure.missingConfiguration.withCode(.cfgMissing)
        }
        let isLocalHost = host == "127.0.0.1" || host == "localhost"
        guard scheme == "https" || (allowLocalHTTP && scheme == "http" && isLocalHost) else {
            throw AIGatewayFailure.missingConfiguration.withCode(.cfgMissing)
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        guard let normalizedURL = components.url else {
            throw AIGatewayFailure.missingConfiguration.withCode(.cfgMissing)
        }

        let trimmedVision = visionModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedVision = trimmedVision.flatMap { $0.isEmpty ? nil : $0 } ?? model
        let modelNamePattern = #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,99}\z"#
        guard [model, resolvedVision].allSatisfy({ $0.range(of: modelNamePattern, options: .regularExpression) != nil }) else {
            throw AIGatewayFailure.missingConfiguration.withCode(.cfgMissing)
        }

        let cleanDevToken = devBypassToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDevToken: String?
        if let cleanDevToken,
           !cleanDevToken.isEmpty,
           !cleanDevToken.contains("$("),
           cleanDevToken != "LOCAL_ONLY_REPLACE_ME",
           cleanDevToken.rangeOfCharacter(from: .newlines) == nil {
            resolvedDevToken = cleanDevToken
        } else {
            resolvedDevToken = nil
        }

        self.baseURL = normalizedURL
        self.model = model
        self.visionModel = resolvedVision
        self.devBypassToken = resolvedDevToken
    }
}

/// 隔离系统 DCAppAttestService，便于单元测试注入假实现。
@MainActor public protocol AppAttestDriver: AnyObject {
    var isSupported: Bool { get }
    func generateKey() async throws -> String
    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data
    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data
}

@MainActor public final class AppleAppAttestDriver: AppAttestDriver {
    public init() {}

    public var isSupported: Bool {
        #if canImport(DeviceCheck) && !os(watchOS)
        if #available(iOS 14.0, macOS 11.0, *) {
            return DCAppAttestService.shared.isSupported
        }
        return false
        #else
        return false
        #endif
    }

    public func generateKey() async throws -> String {
        #if canImport(DeviceCheck) && !os(watchOS)
        if #available(iOS 14.0, macOS 11.0, *) {
            return try await DCAppAttestService.shared.generateKey()
        }
        #endif
        throw AIGatewayFailure.authentication.withCode(.http401)
    }

    public func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        #if canImport(DeviceCheck) && !os(watchOS)
        if #available(iOS 14.0, macOS 11.0, *) {
            return try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: clientDataHash)
        }
        #endif
        throw AIGatewayFailure.authentication.withCode(.http401)
    }

    public func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        #if canImport(DeviceCheck) && !os(watchOS)
        if #available(iOS 14.0, macOS 11.0, *) {
            return try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: clientDataHash)
        }
        #endif
        throw AIGatewayFailure.authentication.withCode(.http401)
    }
}

/// 持久化已注册的 App Attest keyID（严禁 iCloud 同步，私钥绑定单台设备安全隔区）。
public protocol AppAttestKeyStore: Sendable {
    func loadKeyID() -> String?
    func saveKeyID(_ keyID: String) throws
    func clearKeyID()
}

public final class KeychainAppAttestKeyStore: AppAttestKeyStore, @unchecked Sendable {
    private let service: String
    private let account: String

    public init(service: String = "com.slashwod.SlashWOD.app-attest", account: String = "ai-proxy-key-id") {
        self.service = service
        self.account = account
    }

    public func loadKeyID() -> String? {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
        #else
        return nil
        #endif
    }

    public func saveKeyID(_ keyID: String) throws {
        #if canImport(Security)
        let data = Data(keyID.utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(matchQuery as CFDictionary)
        var addQuery = matchQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw AIGatewayFailure.authentication.withCode(.http401)
        }
        #endif
    }

    public func clearKeyID() {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        #endif
    }
}

/// 负责与 SlashWOD AI 代理完成 Challenge、首次 Attestation 注册以及逐请求 Assertion 签名。
@MainActor public final class AppAttestRequestSigner {
    private let configuration: AIProxyConfiguration
    private let driver: any AppAttestDriver
    private let keyStore: any AppAttestKeyStore
    private let controlTransport: any AIHTTPTransport
    private var inFlightAttestation: Task<String, any Error>?

    public convenience init(
        configuration: AIProxyConfiguration,
        driver: (any AppAttestDriver)? = nil,
        keyStore: any AppAttestKeyStore = KeychainAppAttestKeyStore()
    ) {
        self.init(
            configuration: configuration,
            driver: driver ?? AppleAppAttestDriver(),
            keyStore: keyStore,
            controlTransport: SingleAttemptAIHTTPTransport()
        )
    }

    init(
        configuration: AIProxyConfiguration,
        driver: any AppAttestDriver,
        keyStore: any AppAttestKeyStore,
        controlTransport: any AIHTTPTransport
    ) {
        self.configuration = configuration
        self.driver = driver
        self.keyStore = keyStore
        self.controlTransport = controlTransport
    }

    /// 与服务端 attestation.compute_request_client_data_hash 逐字节一致：
    /// SHA256("<challenge>\n<METHOD>\n<path>\n<sha256_hex(body)>")
    public static func computeRequestClientDataHash(
        challenge: String,
        method: String,
        path: String,
        body: Data
    ) -> Data {
        let bodyHashHex = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let canonical = "\(challenge)\n\(method.uppercased())\n\(path)\n\(bodyHashHex)"
        return Data(SHA256.hash(data: Data(canonical.utf8)))
    }

    public var canSignRequests: Bool {
        driver.isSupported || configuration.devBypassToken != nil
    }

    public func resetAttestedKey() {
        inFlightAttestation?.cancel()
        inFlightAttestation = nil
        keyStore.clearKeyID()
    }

    public func applyAttestationHeaders(to request: inout URLRequest, body: Data) async throws {
        if !driver.isSupported, let devToken = configuration.devBypassToken {
            request.setValue(devToken, forHTTPHeaderField: "X-SlashWOD-Dev-Token")
            return
        }
        guard driver.isSupported else {
            throw AIGatewayFailure.authentication.withCode(.http401)
        }
        guard let url = request.url else {
            throw AIGatewayFailure.invalidInput.withCode(.reqInput)
        }
        let method = request.httpMethod ?? "POST"
        let keyID = try await ensureAttestedKey()
        let challenge = try await fetchChallenge()
        let clientDataHash = Self.computeRequestClientDataHash(
            challenge: challenge,
            method: method,
            path: url.path,
            body: body
        )
        let assertion: Data
        do {
            assertion = try await driver.generateAssertion(keyID, clientDataHash: clientDataHash)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AIGatewayFailure.authentication.withCode(.http401)
        }

        request.setValue(keyID, forHTTPHeaderField: "X-SlashWOD-Key-ID")
        request.setValue(challenge, forHTTPHeaderField: "X-SlashWOD-Challenge")
        request.setValue(assertion.base64EncodedString(), forHTTPHeaderField: "X-SlashWOD-Assertion")
    }

    func signedChatRequest(for body: Data) async throws -> URLRequest {
        var request = URLRequest(url: configuration.chatCompletionsURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        try await applyAttestationHeaders(to: &request, body: body)
        return request
    }

    private func ensureAttestedKey() async throws -> String {
        if let existing = keyStore.loadKeyID() {
            return existing
        }
        if let existingTask = inFlightAttestation {
            return try await existingTask.value
        }
        let task = Task<String, any Error> { @MainActor in
            defer { self.inFlightAttestation = nil }
            let keyID: String
            do {
                keyID = try await self.driver.generateKey()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw AIGatewayFailure.authentication.withCode(.http401)
            }
            let challenge = try await self.fetchChallenge()
            let challengeHash = Data(SHA256.hash(data: Data(challenge.utf8)))
            let attestation: Data
            do {
                attestation = try await self.driver.attestKey(keyID, clientDataHash: challengeHash)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw AIGatewayFailure.authentication.withCode(.http401)
            }
            try await self.submitAttestation(keyID: keyID, challenge: challenge, attestation: attestation)
            try self.keyStore.saveKeyID(keyID)
            return keyID
        }
        inFlightAttestation = task
        return try await task.value
    }

    private struct ChallengeResponse: Decodable {
        let challenge: String
    }

    private struct AttestBody: Encodable {
        let key_id: String
        let challenge: String
        let attestation: String
    }

    private func fetchChallenge() async throws -> String {
        var request = URLRequest(url: configuration.challengeURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        let (data, response) = try await controlTransport.sendOnce(request)
        try Self.validateControlHTTP(response)
        guard let decoded = try? JSONDecoder().decode(ChallengeResponse.self, from: data),
              !decoded.challenge.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIGatewayFailure.invalidResponse(.envDecode)
        }
        return decoded.challenge
    }

    private func submitAttestation(keyID: String, challenge: String, attestation: Data) async throws {
        var request = URLRequest(url: configuration.attestURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            AttestBody(key_id: keyID, challenge: challenge, attestation: attestation.base64EncodedString())
        )
        let (_, response) = try await controlTransport.sendOnce(request)
        if response.statusCode == 409 {
            // 服务端已登记同一把 key，继续保存本地 keyID 即可。
            return
        }
        try Self.validateControlHTTP(response)
    }

    private static func validateControlHTTP(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200: return
        case 401: throw AIGatewayFailure.authentication.withCode(.http401)
        case 403: throw AIGatewayFailure.authentication.withCode(.http403)
        case 429: throw AIGatewayFailure.rateLimited.withCode(.http429)
        case 500...599: throw AIGatewayFailure.serviceUnavailable.withCode(.http5xx)
        default: throw AIGatewayFailure.generationFailed(.httpOther)
        }
    }
}
