import Foundation
import SlashWODRepositoryTestSupport
import Testing
@testable import SlashWODCore

private let strengthConsent = AIConsent(courseParsing: false, abilityRecommendations: false, bodyInformation: false, providerModelTraining: false, abilityParsing: true)
private let strengthNotes = "后蹲用了 70kg，最后一组只做了 3 个；硬拉降到 90"
private let strengthCourse = "后蹲 5x5 @80kg；硬拉 3x5 @100kg"
private let strengthSection = TrainingSection(text: strengthCourse, unitStatus: .explicitInText, defaultWeightUnit: .kg)
private func strengthInput() -> StrengthLogParseInput { .init(notes: strengthNotes, section: strengthSection) }
private func strengthRequest() throws -> StrengthLogParseRequest { try .init(strengthInput(), aiEnabled: true, consent: strengthConsent) }
private func strengthRow(_ name: String = "后蹲", weight: Any = 70, unit: Any = "kg", reps: Any = 5, sets: Any = 4, quote: String = "后蹲用了 70kg，最后一组只做了 3 个") throws -> [String: Any] {
    ["movementIDs": [try MovementCatalog().movements.first { $0.chineseName == name }!.id.rawValue],
     "weight": weight, "unit": unit, "percent": NSNull(), "repetitions": reps, "sets": sets, "source": "notes", "quote": quote]
}
private func strengthOutput() throws -> Data {
    try aiJSON(["rows": [strengthRow(), strengthRow(reps: 3, sets: 1),
        strengthRow("硬拉", weight: 90, unit: NSNull(), sets: 3, quote: "硬拉降到 90")]])
}
private func strengthRecord(notes: String? = strengthNotes) throws -> TrainingRecord {
    let snapshot = TrainingStartSnapshot(planID: Fixture.planID, planVersion: Fixture.version, enteredOn: Fixture.day,
        content: TrainingContent(strengthAndSkill: strengthSection,
            wod: TrainingSection(text: "DO NOT UPLOAD WOD", unitStatus: .notApplicable),
            conditioning: TrainingSection(text: "DO NOT UPLOAD CONDITIONING", unitStatus: .notApplicable)), recommendations: Fixture.recommendations)
    return try StatsFixture.record(snapshot: snapshot, notes: .init(strengthAndSkill: notes, wod: "PRIVATE WOD", conditioning: "PRIVATE CONDITIONING"))
}

@MainActor private final class StrengthHTTP: AIHTTPTransport {
    let response: Data
    var requests: [URLRequest] = []
    init(response: Data) { self.response = response }
    func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let data = try aiJSON(["choices": [["finish_reason": "stop", "message": ["content": String(decoding: response, as: UTF8.self)]]]])
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite("AI 057 力量补记契约") struct AIStrengthLogParsingTests {
    @Test func minimalFieldsAndIsolatedTemplate() throws {
        let request = try strengthRequest()
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(Set(json.keys) == ["notes", "course", "defaultWeightUnit", "movements"])
        let movements = try #require(json["movements"] as? [[String: Any]])
        #expect(movements.allSatisfy { Set($0.keys) == ["id", "chineseName", "englishName", "aliases"] })
        #expect(Set(request.movements.map(\.id)) == Set(try MovementCatalog().movements.filter { $0.capability == .strength }.map { $0.id.rawValue }))
        let input = StrengthLogParseInput(notes: "{{OUTPUT_SCHEMA}} PRIVATE_TEXT", section: strengthSection)
        let messages = try PromptTemplate(directory: TestRepository.codeURL("Prompts")).messages(for: StrengthLogParseRequest(input, aiEnabled: true, consent: strengthConsent))
        #expect(messages.user.contains("{{OUTPUT_SCHEMA}} PRIVATE_TEXT"))
        #expect(!messages.system.contains("PRIVATE_TEXT") && !messages.system.contains("{{OUTPUT_SCHEMA}}"))
    }
    @Test func acceptanceAndUnitFallback() throws {
        let parsed = try StrengthLogParseValidator.validate(strengthOutput(), request: strengthRequest())
        let empty = RelativeVolumeTests().empty
        let rows = try parsed.map { try $0.draft(section: strengthSection, profile: empty) }
        #expect(rows.map(\.amount) == ["70", "70", "90"])
        #expect(rows.map(\.unit) == [.kg, .kg, .kg])
        #expect(rows.map(\.repetitions) == ["5", "3", "5"])
        #expect(rows.map(\.sets) == ["4", "1", "3"])
        #expect(rows.map(\.source) == [.notes, .notes, .notes])
        #expect(rows.map(\.movement) == [RelativeVolumeTests().back, RelativeVolumeTests().back, RelativeVolumeTests().deadlift])
        let legacy = TrainingSection(text: strengthCourse, unitStatus: .unspecified)
        #expect(try parsed[2].draft(section: legacy, profile: empty).unit == nil)
        let pounds = TrainingSection(text: strengthCourse, unitStatus: .explicitInText, defaultWeightUnit: .lb)
        #expect(try parsed[2].draft(section: pounds, profile: empty).unit == .lb)
        #expect(try parsed[0].draft(section: pounds, profile: empty).unit == .kg)
    }
    @Test func ambiguousAndPercentageStayLocal() throws {
        let fixture = RelativeVolumeTests()
        var row = try strengthRow(weight: NSNull(), unit: NSNull(), quote: "后蹲 @75%")
        row["percent"] = 75
        let input = StrengthLogParseInput(notes: "后蹲 @75%", section: strengthSection)
        let request = try StrengthLogParseRequest(input, aiEnabled: true, consent: strengthConsent)
        let parsed = try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: request)
        let profile = try fixture.profile([fixture.ability(fixture.back, 100)])
        let draft = try parsed[0].draft(section: strengthSection, profile: profile)
        #expect(draft.amount == "75" && draft.unit == .kg && draft.notice == "按百分比换算，请核对")
        row["movementIDs"] = [fixture.back.rawValue, fixture.front.rawValue]
        let ambiguous = try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: request)[0].draft(section: strengthSection, profile: profile)
        #expect(ambiguous.movement == nil && ambiguous.amount.isEmpty)
        #expect(try parsed[0].draft(section: strengthSection, profile: fixture.empty).amount.isEmpty)
    }
    @Test func rejectsInvalidStructureSourcesAndNumbers() throws {
        let invalid: [(String, Any)] = [("movementIDs", ["invented"]), ("quote", "不存在的原文"), ("source", "wod"),
            ("weight", -1), ("weight", 0), ("weight", 100001), ("weight", "NaN"), ("repetitions", 0), ("sets", -1),
            ("sets", 1.5), ("unit", "吨"), ("percent", 70), ("extra", "injection"), ("sets", true)]
        for (key, value) in invalid {
            var row = try strengthRow(); row[key] = value
            #expect(throws: (any Error).self) { try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: strengthRequest()) }
        }
        var row = try strengthRow(); row.removeValue(forKey: "unit")
        #expect(throws: (any Error).self) { try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: strengthRequest()) }
        #expect(try StrengthLogParseValidator.validate(aiJSON(["rows": []]), request: strengthRequest()).isEmpty)
    }
    @Test func notesOnlyChangeCountsAndCourseSuppliesWeight() throws {
        let request = try StrengthLogParseRequest(.init(notes: "后蹲只做3组", section: strengthSection), aiEnabled: true, consent: strengthConsent)
        let row = try strengthRow(weight: 80, sets: 3, quote: "后蹲只做3组")
        let parsed = try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: request)
        #expect(parsed[0].weight == 80 && parsed[0].source == .notes)
    }
    @Test func courseSourceAndModelInterpretedUnits() throws {
        var row = try strengthRow(weight: 100, unit: "kg", quote: "硬拉 3x5 @100kg")
        row["source"] = "course"
        let parsed = try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: strengthRequest())
        #expect(parsed[0].source == .course)
        let request = try StrengthLogParseRequest(.init(notes: "后蹲七十磅，五组五个", section: strengthSection), aiEnabled: true, consent: strengthConsent)
        row = try strengthRow(unit: "lb", sets: 5, quote: request.notes)
        let draft = try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: request)[0]
            .draft(section: strengthSection, profile: RelativeVolumeTests().empty)
        #expect(draft.amount == "70" && draft.unit == .lb)
    }
    @Test(arguments: [
        "后蹲七十公斤，五组，每组五个",
        "后蹲：７０公斤；５组，５次！！",
        "back squat 七十公斤\n做了五组 每组五个",
    ])
    func normalizedNumbersReachEditableDraft(notes: String) throws {
        let request = try StrengthLogParseRequest(.init(notes: notes, section: strengthSection), aiEnabled: true, consent: strengthConsent)
        let row = try strengthRow(sets: 5, quote: notes)
        let draft = try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: request)[0]
            .draft(section: strengthSection, profile: RelativeVolumeTests().empty)
        #expect(draft.movement == RelativeVolumeTests().back && draft.amount == "70")
        #expect(draft.unit == .kg && draft.repetitions == "5" && draft.sets == "5")
    }
    @Test func proseSplitSetsAndMissingValues() throws {
        let notes = "后蹲前三组七十点五公斤，后两组七十五公斤，每组五个；硬拉做了几组没记清"
        let request = try StrengthLogParseRequest(.init(notes: notes, section: strengthSection), aiEnabled: true, consent: strengthConsent)
        let rows = try [
            strengthRow(weight: 70.5, sets: 3, quote: "后蹲前三组七十点五公斤，后两组七十五公斤，每组五个"),
            strengthRow(weight: 75, sets: 2, quote: "后蹲前三组七十点五公斤，后两组七十五公斤，每组五个"),
            strengthRow("硬拉", weight: NSNull(), unit: NSNull(), reps: NSNull(), sets: NSNull(), quote: "硬拉做了几组没记清"),
        ]
        let drafts = try StrengthLogParseValidator.validate(aiJSON(["rows": rows]), request: request)
            .map { try $0.draft(section: strengthSection, profile: RelativeVolumeTests().empty) }
        #expect(drafts.map(\.amount) == ["70.5", "75", ""])
        #expect(drafts.map(\.sets) == ["3", "2", ""])
        #expect(drafts.map(\.repetitions) == ["5", "5", ""])
    }
    @Test func spokenPercentageStillConvertsLocally() throws {
        let notes = "后蹲按百分之七十五做了三组，每组五个"
        let request = try StrengthLogParseRequest(.init(notes: notes, section: strengthSection), aiEnabled: true, consent: strengthConsent)
        var row = try strengthRow(weight: NSNull(), unit: NSNull(), sets: 3, quote: notes)
        row["percent"] = 75
        let fixture = RelativeVolumeTests()
        let profile = try fixture.profile([fixture.ability(fixture.back, 100)])
        let draft = try StrengthLogParseValidator.validate(aiJSON(["rows": [row]]), request: request)[0]
            .draft(section: strengthSection, profile: profile)
        #expect(draft.amount == "75" && draft.unit == .kg && draft.notice == "按百分比换算，请核对")
    }
}

@MainActor private final class IgnoringCancelStrengthGateway: AIGateway {
    var isEnabled = true
    var callbacks: [(Result<[ParsedStrengthLogRow], AIGatewayFailure>) -> Void] = []
    var cancelled: [AIRequestID] = []
    func setEnabled(_ enabled: Bool) { isEnabled = enabled }
    func updateConsent(_ grant: AIConsentGrant, recommendationRevocation: AIRecommendationRevocationHandling) {}
    func cancel(_ id: AIRequestID) { cancelled.append(id) }
    func parseStrengthLog(_ input: StrengthLogParseInput, receive: @escaping @MainActor (Result<[ParsedStrengthLogRow], AIGatewayFailure>) -> Void) -> AIRequestID {
        callbacks.append(receive); return AIRequestID()
    }
    func parse(sources: [WorkoutSource], receive: @escaping @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void) -> AIRequestID { AIRequestID() }
    func parseAbilities(sources: [AbilityTextSource], receive: @escaping @MainActor (Result<AbilityParseResult, AIGatewayFailure>) -> Void) -> AIRequestID { AIRequestID() }
    func recommend(_ input: AIAdviceInput, receive: @escaping @MainActor (Result<ValidatedAdvice, AIGatewayFailure>) -> Void) -> AIRequestID { AIRequestID() }
}

@Suite("AI 057 自动预填与取消") @MainActor struct AIStrengthLogCoordinatorTests {
    // Do not add more yield-spin loops to the shared main actor (053 has a 100ms window).
    // Conditions, not timing, are the assertion; sleeping yields CPU while waiting for delivery.
    private func gatewayEventually(_ predicate: () -> Bool) async {
        for _ in 0..<200 {
            if predicate() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Strength gateway did not reach expected boundary")
    }
    func fake(enabled: Bool = true, consent: AIConsent = strengthConsent, service: AIServiceIdentity = .deepseek) -> FakeAIGateway {
        .init(enabled: enabled, grant: .init(service: service, consent: consent))
    }
    func coordinator(_ fake: FakeAIGateway, record: TrainingRecord? = nil) throws -> StrengthLogPrefillCoordinator {
        try .init(record: record ?? strengthRecord(), profile: RelativeVolumeTests().empty, catalog: MovementCatalog(), gateway: fake.gateway)
    }
    @Test func viewGenerationDiscardsEvenNonCooperativeGateway() throws {
        let gateway = IgnoringCancelStrengthGateway()
        let model = try StrengthLogPrefillCoordinator(record: strengthRecord(), profile: RelativeVolumeTests().empty, catalog: MovementCatalog(), gateway: gateway)
        let original = model.rows
        model.appear(authorized: true); model.cancel()
        #expect(gateway.cancelled.count == 1 && !model.parsing)
        model.start(authorized: true)
        let result = try StrengthLogParseValidator.validate(strengthOutput(), request: strengthRequest())
        gateway.callbacks[0](.success(result))
        #expect(model.rows == original && model.parsing && !model.completed)
        gateway.callbacks[1](.success(result))
        #expect(model.completed && model.rows.count == 3 && !model.parsing)
    }
    @Test func automaticSuccessAndMinimalRecordRequest() async throws {
        let fake = fake(), model = try coordinator(fake)
        #expect(model.rows.map(\.amount) == ["80", "100"])
        model.appear(authorized: true); model.appear(authorized: true)
        await gatewayEventually { fake.sentCount == 1 }
        guard case .strengthLog(let request) = try #require(fake.requests.first) else { Issue.record("wrong route"); return }
        #expect(request.notes == strengthNotes && request.course == strengthCourse)
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        #expect(!json.contains("PRIVATE") && !json.contains("DO NOT UPLOAD"))
        fake.complete(0, with: .success(try strengthOutput()))
        await gatewayEventually { model.completed }
        #expect(model.rows.map(\.amount) == ["70", "70", "90"] && model.recognized == nil)
    }
    @Test func normalizedNotesPopulateDraftAndRemainEditable() async throws {
        let notes = "后蹲七十公斤，五组，每组五个"
        let fake = fake(), model = try coordinator(fake, record: strengthRecord(notes: notes))
        model.appear(authorized: true)
        await gatewayEventually { fake.sentCount == 1 }
        fake.complete(0, with: .success(try aiJSON(["rows": [strengthRow(sets: 5, quote: notes)]])))
        await gatewayEventually { model.completed || model.failure != nil }
        #expect(model.completed && model.failure == nil)
        #expect(model.rows.map(\.amount) == ["70"] && model.rows.map(\.sets) == ["5"])
        var edited = model.rows
        edited[0].amount = "72.5"
        model.rows = edited
        #expect(model.rows[0].amount == "72.5")
    }
    @Test func editingNeverOverwrittenEvenWhenChangedBack() async throws {
        let fake = fake(), model = try coordinator(fake)
        model.appear(authorized: true)
        await gatewayEventually { fake.sentCount == 1 }
        model.rows[0].amount = "65"; model.rows[0].amount = "80"
        fake.complete(0, with: .success(try strengthOutput()))
        await gatewayEventually { model.completed }
        #expect(model.rows[0].amount == "80" && model.recognized?.count == 3)
        model.useRecognized()
        #expect(model.rows[0].amount == "70" && model.recognized == nil)
    }
    @Test(arguments: [AIGatewayFailure.offline, .timeout, .invalidResponse])
    func failureRetainsLocalAndOnlyManualRetry(_ failure: AIGatewayFailure) async throws {
        let fake = fake(), model = try coordinator(fake), original = model.rows
        model.appear(authorized: true); await gatewayEventually { fake.sentCount == 1 }
        fake.complete(0, with: failure == .invalidResponse ? .success(Data("{}".utf8)) : .failure(failure))
        await gatewayEventually { model.failure != nil }
        #expect(model.failure == failure && model.rows == original && fake.sentCount == 1)
        model.appear(authorized: true); #expect(fake.sentCount == 1)
        model.start(authorized: true); await gatewayEventually { fake.sentCount == 2 }
        model.cancel(); fake.complete(1, with: .failure(.cancelled))
        await gatewayEventually { fake.settledCount == 2 }
    }
    @Test func noNotesSavedLogAndUnauthorizedNeverCall() async throws {
        let fixture = RelativeVolumeTests()
        let log = try fixture.log([fixture.entry(fixture.back)], fixture.empty)
        let saved = try strengthRecord().deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(log))
        for record in [try strengthRecord(notes: nil), try strengthRecord(notes: "  \n"), saved] {
            let fake = fake(), model = try coordinator(fake, record: record)
            model.appear(authorized: true); #expect(!model.eligible)
            #expect(fake.sentCount == 0)
        }
        let fake = fake(), model = try coordinator(fake)
        model.appear(authorized: false); #expect(fake.sentCount == 0)
        for fake in [self.fake(enabled: false), self.fake(consent: Fixture.consent), self.fake(service: AIServiceIdentity(service: "other-service", scopeVersion: 1))] {
            var finished = false
            fake.gateway.parseStrengthLog(strengthInput()) { _ in finished = true }
            await gatewayEventually { finished }
            #expect(fake.sentCount == 0)
        }
    }
    @Test(arguments: ["close", "disable", "revoke", "service"])
    func lateResultsDiscarded(_ action: String) async throws {
        let fake = fake(), model = try coordinator(fake), original = model.rows
        model.appear(authorized: true); await gatewayEventually { fake.sentCount == 1 }
        switch action {
        case "close": model.cancel()
        case "disable": fake.gateway.setEnabled(false); fake.gateway.setEnabled(true)
        case "revoke": fake.gateway.updateConsent(.init(service: .deepseek, consent: Fixture.consent), recommendationRevocation: .discardInFlight)
        default: fake.gateway.updateConsent(.init(service: AIServiceIdentity(service: "other-service", scopeVersion: 1), consent: strengthConsent), recommendationRevocation: .discardInFlight)
        }
        fake.complete(0, with: .success(try strengthOutput())); await gatewayEventually { fake.settledCount == 1 }
        #expect(model.rows == original && !model.completed)
        model.cancel()
    }
    @Test func deepseekUsesStrengthPromptAndOneRequest() async throws {
        let http = StrengthHTTP(response: try strengthOutput())
        let backend = DeepSeekBackend(prompts: .init(directory: TestRepository.codeURL("Prompts")),
            configuration: try .init(apiKey: "fictional-only"), transport: http)
        let consent = AIConsentPurpose.providerModelTraining.setting(true, in: strengthConsent)
        let gateway = ConsentAIGateway(backend: backend, enabled: true, grant: gatewayGrant(consent))
        var completed = false
        gateway.parseStrengthLog(strengthInput()) { result in
            if case .success(let rows) = result { #expect(rows.count == 3) }
            else { Issue.record("expected success") }
            completed = true
        }
        await gatewayEventually { completed }
        #expect(http.requests.count == 1)
        let bodyData = try #require(http.requests.first?.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(body["reasoning_effort"] as? String == "low")
        #expect((body["thinking"] as? [String: String]) == ["type": "enabled"])
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages[0]["content"]?.contains("力量实际完成草稿解析 v1.1.0") == true)
        let user = try #require(messages[1]["content"])
        let json = try #require(JSONSerialization.jsonObject(with: Data(user.utf8)) as? [String: Any])
        #expect(Set(json.keys) == ["notes", "course", "defaultWeightUnit", "movements"])
    }
    @Test func queuedRevocationDoesNotSend() async throws {
        let fake = fake()
        fake.gateway.parseStrengthLog(strengthInput()) { _ in Issue.record("revoked callback") }
        fake.gateway.updateConsent(.init(service: .deepseek, consent: Fixture.consent), recommendationRevocation: .discardInFlight)
        await Task.yield()
        #expect(fake.sentCount == 0)
    }
}
