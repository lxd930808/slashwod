import Foundation
import Testing
@testable import SlashWODCore

@MainActor func gatewayEventually(_ predicate: () -> Bool) async {
    for _ in 0..<10_000 {
        if predicate() { return }
        await Task.yield()
    }
    Issue.record("Gateway task did not reach the expected boundary")
}
func gatewayInput(_ fixture: AIFixture, extra: [AbilityRecord] = []) throws -> AIAdviceInput {
    let advice = try #require(fixture.advice)
    let profile = try AbilityProfile(records: advice.abilities + extra,
        selections: advice.abilities.map { AbilitySelection(key: $0.key, current: .selected($0.id)) }, deletedRecordIDs: [])
    return AIAdviceInput(version: fixture.version, content: fixture.expectedContent, subjects: advice.subjects,
        abilities: profile, profile: advice.profile)
}
func gatewayGrant(_ consent: AIConsent = aiConsent) -> AIConsentGrant { .init(service: .deepseek, consent: consent) }

@Suite("T09 网关授权与失效隔离") @MainActor
struct AIGatewayTests {
    @Test(arguments: Array(0..<16))
    func fourIndependentConsents(_ bits: Int) async throws {
        let consent = AIConsent(courseParsing: bits & 1 != 0, abilityRecommendations: bits & 2 != 0,
            bodyInformation: bits & 4 != 0, providerModelTraining: bits & 8 != 0)
        let fake = FakeAIGateway(enabled: true, grant: gatewayGrant(consent))
        let (fixture, raw) = try AIFixture.load("normal")
        var parseFinished = false
        var adviceFinished = false
        fake.gateway.parse(sources: fixture.sources) { result in
            parseFinished = true
            if !consent.courseParsing { #expect(result.failure == .consentRequired) }
            else { #expect(result.failure == nil) }
        }
        fake.gateway.recommend(try gatewayInput(fixture)) { result in
            adviceFinished = true
            if !consent.abilityRecommendations { #expect(result.failure == .consentRequired) }
            else { #expect(result.failure == nil) }
        }
        let expected = (consent.courseParsing ? 1 : 0) + (consent.abilityRecommendations ? 1 : 0)
        await gatewayEventually { fake.sentCount == expected && (consent.courseParsing || parseFinished) && (consent.abilityRecommendations || adviceFinished) }
        for (index, request) in fake.requests.enumerated() {
            switch request {
            case .parse(let request):
                let payload = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
                #expect(Set(payload.keys) == ["sources", "movements"])
                fake.complete(index, with: .success(try aiJSON(try #require(raw["parseOutput"]))))
            case .abilities, .strengthLog: Issue.record("Unexpected text parsing request")
            case .advice(let request):
                #expect(consent.abilityRecommendations)
                #expect(request.body.isEmpty == !consent.bodyInformation)
                let data = try JSONEncoder().encode(request)
                let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                #expect(Set(payload.keys) == ["version", "content", "subjects", "abilities", "body"])
                if !consent.bodyInformation {
                    let text = String(decoding: data, as: UTF8.self)
                    for field in ["birthMonth", "sex", "height", "bodyWeight"] { #expect(!text.contains(field)) }
                }
                // 仅拒绝训练用途时，仍可正常通过 no-training 服务获得有效建议。
                var (_, output, item) = try normalAdvice()
                if !consent.bodyInformation {
                    item["basisIDs"] = ["course:strengthAndSkill", "ability:00000000-0000-0000-0000-000000000004"]
                    output["items"] = [item]
                }
                fake.complete(index, with: .success(try aiJSON(output)))
            }
        }
        await gatewayEventually { parseFinished && adviceFinished }
        #expect(fake.sentCount == expected)
    }

    @Test func onlyRelevantCurrentAbilityCanReachWire() async throws {
        let (f, _, _) = try normalAdvice(); let a = try #require(f.advice)
        let old = try AbilityRecord(id: AbilityRecordID(UUID()), movement: a.abilities[0].movement,
            performance: a.abilities[0].performance, performedOn: nil, enteredOn: a.abilities[0].enteredOn)
        let unrelated = try AbilityRecord(id: AbilityRecordID(UUID()),
            movement: .init(id: .init(rawValue: "back-squat"), capability: .strength),
            performance: old.performance, performedOn: nil, enteredOn: old.enteredOn)
        let profile = try AbilityProfile(records: a.abilities + [old, unrelated],
            selections: a.abilities.map { .init(key: $0.key, current: .selected($0.id)) } + [.init(key: unrelated.key, current: .selected(unrelated.id))], deletedRecordIDs: [])
        let input = AIAdviceInput(version: f.version, content: f.expectedContent, subjects: a.subjects, abilities: profile, profile: a.profile)
        let fake = FakeAIGateway(enabled: true, grant: gatewayGrant())
        var finished = false
        fake.gateway.recommend(input) { _ in finished = true }
        await gatewayEventually { fake.sentCount == 1 }
        guard case .advice(let request) = fake.requests[0] else { Issue.record("Expected advice"); return }
        #expect(request.abilities == a.abilities)
        let payload = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        for banned in [old.id.rawValue.uuidString, unrelated.id.rawValue.uuidString, "nickname", "heartRate", "activeEnergy", "history", "records", "images"] {
            #expect(!payload.contains(banned))
        }
        fake.complete(0, with: .failure(.generationFailed))
        await gatewayEventually { finished }
    }

    @Test(arguments: [false, true])
    func disableDiscardsBothKindsEvenAfterReenableAndPreservesOldState(_ reopenBeforeReturn: Bool) async throws {
        let (f, output, _) = try normalAdvice(); let (_, raw) = try AIFixture.load("normal")
        let existing = try AdviceValidator.validate(aiJSON(output), request: f.adviceRequest()).recommendations
        let old = RecommendationSet(items: existing.items, insufficient: existing.insufficient, freshness: .outdated, generation: .completed)
        var saved = old; var displayed = old; var draft = f.expectedContent; var writeCount = 0
        let fake = FakeAIGateway(enabled: true, grant: gatewayGrant())
        fake.gateway.recommend(try gatewayInput(f)) { result in
            if case .success(let value) = result { saved = value.recommendations; displayed = value.recommendations; writeCount += 1 }
        }
        fake.gateway.parse(sources: f.sources) { result in
            if case .success(let value) = result { draft = value.content; writeCount += 1 }
        }
        await gatewayEventually { fake.sentCount == 2 }
        fake.gateway.setEnabled(false)
        var rejected: AIGatewayFailure?
        fake.gateway.retryRecommendation(try gatewayInput(f)) { rejected = $0.failure }
        #expect(rejected == .disabled)
        if reopenBeforeReturn { fake.gateway.setEnabled(true) }
        #expect(fake.sentCount == 2) // 重开只改变开关，不恢复旧任务、不上传草稿。
        for (i, request) in fake.requests.enumerated() {
            switch request {
            case .abilities, .strengthLog: Issue.record("Unexpected text parsing request")
            case .advice: fake.complete(i, with: .success(try aiJSON(output)))
            case .parse: fake.complete(i, with: .success(try aiJSON(try #require(raw["parseOutput"]))))
            }
        }
        await gatewayEventually { fake.settledCount == 2 }
        #expect(writeCount == 0 && saved == old && displayed == old)
        fake.gateway.setEnabled(true)
        // 新请求作为 actor 队列屏障，旧结果仍不得复用。
        var freshCompleted = false
        fake.gateway.retryRecommendation(try gatewayInput(f)) { result in
            #expect(result.failure == nil); freshCompleted = true
        }
        await gatewayEventually { fake.sentCount == 3 }
        fake.complete(2, with: .success(try aiJSON(output)))
        await gatewayEventually { freshCompleted }
        #expect(writeCount == 0 && saved == old && displayed == old && draft == f.expectedContent)
        #expect(saved.freshness == .outdated && displayed.items == existing.items)
    }

    @Test func disableBeforeTaskStartsNeverSendsAndOffParsingIsRejected() async throws {
        let (f, _) = try AIFixture.load("normal")
        let fake = FakeAIGateway(enabled: true, grant: gatewayGrant())
        var deliveries = 0
        fake.gateway.parse(sources: f.sources) { _ in deliveries += 1 }
        fake.gateway.setEnabled(false)
        fake.gateway.parse(sources: f.sources) { #expect($0.failure == .disabled); deliveries += 1 }
        fake.gateway.setEnabled(true)
        for _ in 0..<50 { await Task.yield() }
        #expect(fake.sentCount == 0 && deliveries == 1)
    }

    @Test func retryRechecksCurrentConsentDataAndService() async throws {
        let (f, _) = try AIFixture.load("normal")
        let fake = FakeAIGateway(enabled: true, grant: gatewayGrant())
        var error: AIGatewayFailure?
        fake.gateway.recommend(try gatewayInput(f)) { error = $0.failure }
        await gatewayEventually { fake.sentCount == 1 }
        fake.complete(0, with: .failure(.offline))
        await gatewayEventually { error == .offline }
        // 网络恢复无入口、无定时器；状态与调用计数保持失败，直到明确手动调用。
        for _ in 0..<100 { await Task.yield() }
        #expect(error == .offline && fake.sentCount == 1)
        let off = AIConsent(courseParsing: true, abilityRecommendations: false, bodyInformation: false, providerModelTraining: true)
        fake.gateway.updateConsent(gatewayGrant(off), recommendationRevocation: .discardInFlight) // 无在途，不裁决 P-05。
        fake.gateway.retryRecommendation(try gatewayInput(f)) { error = $0.failure }
        await gatewayEventually { error == .consentRequired }
        #expect(fake.sentCount == 1)
        fake.gateway.updateConsent(gatewayGrant(), recommendationRevocation: .discardInFlight)
        let a = try #require(f.advice)
        let empty = AIAdviceInput(version: f.version, content: f.expectedContent, subjects: a.subjects,
            abilities: try .init(records: a.abilities, selections: [.init(key: a.abilities[0].key, current: .cleared)], deletedRecordIDs: []), profile: a.profile)
        fake.gateway.retryRecommendation(empty) { error = $0.failure }
        await gatewayEventually { fake.sentCount == 2 }
        guard case .advice(let general) = fake.requests[1] else { Issue.record("expected advice"); return }
        #expect(general.abilities.isEmpty)
        fake.complete(1, with: .success(Data(#"{"version":2,"text":"缺少个人能力记录，先按课表与教练指导训练。"}"#.utf8)))
        await gatewayEventually { error == nil }
        #expect(fake.sentCount == 2)
        fake.gateway.updateConsent(.init(service: .init(service: "new-proxy", scopeVersion: 1), consent: aiConsent), recommendationRevocation: .discardInFlight)
        fake.gateway.retryParsing(sources: f.sources) { error = $0.failure }
        await gatewayEventually { error == .serviceConsentRequired }
        #expect(fake.sentCount == 2)
        fake.gateway.updateConsent(gatewayGrant(), recommendationRevocation: .discardInFlight)
        fake.gateway.retryParsing(sources: f.sources) { error = $0.failure }
        await gatewayEventually { fake.sentCount == 3 }
        fake.complete(2, with: .failure(.timeout))
        await gatewayEventually { error == .timeout }
    }

    @Test func consentIsCheckedAtActualSendNotEnqueueTime() async throws {
        let (f, _) = try AIFixture.load("normal")
        let fake = FakeAIGateway(enabled: true, grant: gatewayGrant())
        var failure: AIGatewayFailure?
        fake.gateway.parse(sources: f.sources) { failure = $0.failure }
        let off = AIConsent(courseParsing: false, abilityRecommendations: true, bodyInformation: true, providerModelTraining: true)
        fake.gateway.updateConsent(gatewayGrant(off), recommendationRevocation: .discardInFlight)
        await gatewayEventually { failure == .consentRequired }
        #expect(fake.sentCount == 0)
    }

    @Test func queuedBodyConsentUsesLatestGrantAndCancelIsPermanent() async throws {
        let (f, output, _) = try normalAdvice()
        let fake = FakeAIGateway(enabled: true, grant: gatewayGrant())
        var deliveries = 0
        let id = fake.gateway.recommend(try gatewayInput(f)) { _ in deliveries += 1 }
        let bodyOff = AIConsent(courseParsing: true, abilityRecommendations: true, bodyInformation: false, providerModelTraining: false)
        fake.gateway.updateConsent(gatewayGrant(bodyOff), recommendationRevocation: .discardInFlight)
        await gatewayEventually { fake.sentCount == 1 }
        guard case .advice(let request) = fake.requests[0] else { Issue.record("Expected advice"); return }
        #expect(request.body.isEmpty)
        fake.gateway.cancel(id)
        fake.complete(0, with: .success(try aiJSON(output)))
        await gatewayEventually { fake.settledCount == 1 }
        #expect(deliveries == 0)
    }

    @Test func trainingServicePolicyNeverBorrowsOtherGrants() async throws {
        let (f, _) = try AIFixture.load("normal")
        for policy in [AIProviderTrainingUse.requiresSeparateConsent, .unknown] {
            let backend = FakeAIBackend(service: .deepseek); backend.trainingUse = policy
            let gateway: any AIGateway = ConsentAIGateway(backend: backend, enabled: true, grant: gatewayGrant())
            var error: AIGatewayFailure?
            gateway.parse(sources: f.sources) { error = $0.failure }
            await gatewayEventually { error != nil }
            #expect(error == .serviceUseNotAllowed && backend.requests.isEmpty)
        }
    }

    @Test func invalidModelOutputNeverBecomesDisplayable() async throws {
        let (f, _) = try AIFixture.load("normal")
        let fake = FakeAIGateway(enabled: true, grant: gatewayGrant())
        var failure: AIGatewayFailure?
        fake.gateway.parse(sources: f.sources) { failure = $0.failure }
        await gatewayEventually { fake.sentCount == 1 }
        fake.complete(0, with: .success(Data("{\"invented\":true}".utf8)))
        await gatewayEventually { failure == .invalidResponse }
        #expect(fake.sentCount == 1 && failure?.offersManualRetry == true)
    }
}

private extension Result where Failure == AIGatewayFailure {
    var failure: AIGatewayFailure? { if case .failure(let value) = self { value } else { nil } }
}
