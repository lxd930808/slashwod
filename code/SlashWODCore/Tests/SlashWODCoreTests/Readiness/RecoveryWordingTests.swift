import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

@MainActor final class ReadinessTestSource: RecoveryDataSource {
    var values = ReadinessFixture.nights()
    var requests = 0
    var fails = false
    func requestReadAccess() async throws { requests += 1 }
    func nights(through date: Date, calendar: Calendar) async throws -> [RecoveryNight] {
        if fails { throw AIGatewayFailure.generationFailed }
        return values
    }
}

@MainActor final class ReadinessTestWording: RecoveryWordingService {
    let service = AIServiceIdentity.deepseek
    var received: [RecoveryWordingRequest] = []
    var pending: [CheckedContinuation<String, any Error>] = []
    func rewrite(_ request: RecoveryWordingRequest) async throws -> String {
        received.append(request)
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func complete(_ result: Result<String, any Error>) {
        pending.removeFirst().resume(with: result)
    }
}

@MainActor func readinessEventually(_ condition: () -> Bool) async {
    for _ in 0..<10_000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("066 未到达预期异步边界")
}

@Suite("066 独立同意与 AI 档位门禁") struct RecoveryWordingTests {
    func request(consent: Bool = true) throws -> RecoveryWordingRequest {
        try RecoveryWordingRequest(result: ReadinessFixture.calculate(ReadinessFixture.nights()),
            enabled: true, grant: ReadinessFixture.grant(consent), service: .deepseek)
    }

    @Test("旧同意无新字段时默认关闭，新用途独立切换")
    func consentCompatibility() throws {
        let bytes = Data(#"{"courseParsing":true,"abilityRecommendations":true,"bodyInformation":true,"providerModelTraining":true}"#.utf8)
        let old = try JSONDecoder().decode(AIConsent.self, from: bytes)
        #expect(!old.recoveryWording)
        let enabled = AIConsentPurpose.recoveryWording.setting(true, in: old)
        #expect(enabled.recoveryWording && enabled.courseParsing && enabled.abilityRecommendations && enabled.bodyInformation)
        #expect(!AIConsentPurpose.recoveryWording.setting(false, in: enabled).recoveryWording)
        #expect(try JSONDecoder().decode(AIConsent.self, from: JSONEncoder().encode(enabled)) == enabled)
    }
    @Test("未同意、总开关关闭或服务变化均无发送凭证")
    func gate() throws {
        #expect(throws: AIGatewayFailure.consentRequired) { try request(consent: false) }
        let result = ReadinessFixture.calculate([])
        #expect(throws: AIGatewayFailure.disabled) {
            try RecoveryWordingRequest(result: result, enabled: false, grant: ReadinessFixture.grant(true), service: .deepseek)
        }
        #expect(throws: AIGatewayFailure.serviceConsentRequired) {
            try RecoveryWordingRequest(result: result, enabled: true, grant: ReadinessFixture.grant(true), service: AIServiceIdentity(service: "other-service", scopeVersion: 1))
        }
    }
    @Test("请求严格白名单，无原始日期、序列、课表、能力与身份")
    func whitelist() throws {
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request())) as? [String: Any])
        #expect(Set(object.keys) == ["level", "hrv", "sleep", "restingHeartRate", "allowedWording"])
        for key in ["hrv", "sleep", "restingHeartRate"] {
            let signal = try #require(object[key] as? [String: Any])
            #expect(Set(signal.keys) == ["sevenDayMean", "baselineDeviation"])
        }
        let template = PromptTemplate(directory: TestRepository.codeURL("Prompts"))
        let prompt = try template.messages(for: request())
        #expect(!prompt.system.contains("{{OUTPUT_SCHEMA}}"))
        #expect(prompt.system.contains("只能从 allowedWording"))
    }
    @Test("三个档位中试图改档、相反文案、额外字段或医疗内容均拒绝", arguments: ReadinessLevel.allCases)
    func rejectsChangedLevel(_ level: ReadinessLevel) throws {
        let result: ReadinessResult = switch level {
        case .high: ReadinessFixture.calculate(ReadinessFixture.nights())
        case .normal: ReadinessFixture.calculate([])
        case .reduced: ReadinessFixture.calculate(ReadinessFixture.nights(hrv: 35))
        }
        #expect(result.level == level)
        let request = try RecoveryWordingRequest(result: result, enabled: true, grant: ReadinessFixture.grant(true), service: .deepseek)
        func output(_ other: ReadinessLevel, text: String, extra: Bool = false) throws -> Data {
            var object: [String: Any] = ["level": other.rawValue, "wording": text]
            if extra { object["score"] = 80 }
            return try JSONSerialization.data(withJSONObject: object)
        }
        #expect(try RecoveryWordingValidator.validate(output(level, text: request.allowedWording[1]), request: request) == request.allowedWording[1])
        for other in ReadinessLevel.allCases where other != level {
            #expect(throws: (any Error).self) {
                try RecoveryWordingValidator.validate(output(other, text: request.allowedWording[0]), request: request)
            }
            #expect(throws: (any Error).self) {
                try RecoveryWordingValidator.validate(output(level, text: other.message), request: request)
            }
        }
        #expect(throws: (any Error).self) {
            try RecoveryWordingValidator.validate(output(level, text: "可能生病，建议休息"), request: request)
        }
        #expect(throws: (any Error).self) {
            try RecoveryWordingValidator.validate(output(level, text: request.allowedWording[0], extra: true), request: request)
        }
    }

    @MainActor @Test("关闭时全流程本地可用；页面加载不自动申请读权限")
    func localOnly() async {
        let source = ReadinessTestSource()
        let service = ReadinessTestWording()
        let coordinator = ReadinessCoordinator(source: source, service: service, at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        await coordinator.refresh(records: [], at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(false))
        await Task.yield()
        #expect(source.requests == 0 && service.received.isEmpty)
        #expect(coordinator.wording == coordinator.result.level.message)
        await coordinator.refresh(records: [], at: ReadinessFixture.now, calendar: ReadinessFixture.calendar, requestAccess: true)
        #expect(source.requests == 1)
    }
    @MainActor @Test("失败、超时与未配置均回落本地", arguments: [AIGatewayFailure.offline, .timeout, .invalidResponse])
    func failureFallback(_ failure: AIGatewayFailure) async {
        let source = ReadinessTestSource()
        let service = ReadinessTestWording()
        let coordinator = ReadinessCoordinator(source: source, service: service, at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        await coordinator.refresh(records: [], at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(true))
        await readinessEventually { service.pending.count == 1 }
        service.complete(.failure(failure))
        await readinessEventually { coordinator.wordingFailure != nil }
        #expect(coordinator.wording == coordinator.result.level.message && !coordinator.usesAIWording)
        let unconfigured = ReadinessCoordinator(source: source, service: nil, at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        unconfigured.updateWording(enabled: true, grant: ReadinessFixture.grant(true))
        #expect(unconfigured.wordingFailure != nil && unconfigured.wording == unconfigured.result.level.message)
    }
    @MainActor @Test("撤权后忽略取消的晚到响应不能覆盖本地；重开可改措辞")
    func lateReply() async {
        let service = ReadinessTestWording()
        let coordinator = ReadinessCoordinator(source: ReadinessTestSource(), service: service,
            at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(true))
        await readinessEventually { service.pending.count == 1 }
        let wording = service.received[0].allowedWording[1]
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(false))
        service.complete(.success(wording))
        for _ in 0..<20 { await Task.yield() }
        #expect(coordinator.wording == coordinator.result.level.message && !coordinator.usesAIWording)
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(true))
        await readinessEventually { service.pending.count == 1 }
        service.complete(.success(wording))
        await readinessEventually { coordinator.usesAIWording }
        #expect(coordinator.wording == wording)
        coordinator.updateWording(enabled: false, grant: ReadinessFixture.grant(true))
        #expect(coordinator.wording == coordinator.result.level.message && !coordinator.usesAIWording)
    }
    @MainActor @Test("恢复查询失败清除旧读数，负荷侧仍可用")
    func readFailure() async {
        let source = ReadinessTestSource()
        let coordinator = ReadinessCoordinator(source: source, service: nil, at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        await coordinator.refresh(records: [], at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        #expect(coordinator.result.availability == .complete)
        source.fails = true
        await coordinator.refresh(records: [], at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        #expect(coordinator.result.availability == .loadOnly && coordinator.readFailure != nil)
        #expect(coordinator.result.weeklyLoad == 0)
    }
    @MainActor @Test("相同输入去重，失败不因刷新自动重发，手动重试才重新请求")
    func duplicateRequests() async {
        let service = ReadinessTestWording()
        let coordinator = ReadinessCoordinator(source: ReadinessTestSource(), service: service,
            at: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(true))
        await readinessEventually { service.pending.count == 1 }
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(true))
        #expect(service.received.count == 1)
        service.complete(.failure(AIGatewayFailure.timeout))
        await readinessEventually { coordinator.wordingFailure != nil }
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(true))
        #expect(service.received.count == 1)
        coordinator.updateWording(enabled: true, grant: ReadinessFixture.grant(true), force: true)
        await readinessEventually { service.pending.count == 1 }
        #expect(service.received.count == 2)
        service.complete(.success(service.received[1].allowedWording[0]))
        await readinessEventually { coordinator.usesAIWording }
    }
}
