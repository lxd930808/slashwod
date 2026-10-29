import Foundation
import Testing
@testable import SlashWODCore

@MainActor private final class HybridBackend: AIBackend {
    let service = AIServiceIdentity.jev
    let trainingUse = AIProviderTrainingUse.notUsed
    var started = false
    var stopped = false
    var cancelled = false
    var delay: Duration = .zero
    var hold = false
    var continuation: CheckedContinuation<Void, Never>?
    var result: Result<Data, AIGatewayFailure> = .success(Data())
    var receivedSources: [WorkoutSource] = []
    func parse(_ request: WorkoutParseRequest) async throws -> Data {
        started = true; receivedSources = request.sources
        defer { stopped = true }
        do {
            if hold { await withCheckedContinuation { continuation = $0 } }
            try await Task.sleep(for: delay)
            return try result.get()
        } catch {
            cancelled = Task.isCancelled
            throw error
        }
    }
    func recommend(_ request: AdviceRequest) async throws -> Data { throw AIGatewayFailure.serviceUseNotAllowed }
    func parseAbilities(_ request: AbilityParseRequest) async throws -> Data { throw AIGatewayFailure.serviceUseNotAllowed }
    func parseStrengthLog(_ request: StrengthLogParseRequest) async throws -> Data { throw AIGatewayFailure.serviceUseNotAllowed }
}

@Suite("053 第3轮并行、合并及降级") @MainActor
struct JevHybridTests {
    private func request() throws -> WorkoutParseRequest {
        try .init(sources: (0..<3).map {
            .init(id: "s\($0)", occurrence: "o\($0)", text: "前蹲 \($0 + 1) 次", unitStatus: .notApplicable)
        }, aiEnabled: true, consent: aiConsent)
    }
    private func output(_ sources: [String], part: TrainingPart = .wod,
                        movements: [JevParseAssembler.Movement] = []) throws -> Data {
        try JSONEncoder().encode(JevParseAssembler.Output(groups: [.init(part: part, sourceIDs: sources, decision: "keep")], movements: movements))
    }
    private func pair() throws -> (HybridBackend, HybridBackend) {
        let jev = HybridBackend(), qwen = HybridBackend()
        jev.result = .success(try output(["s0", "s1"]))
        qwen.result = .success(try output(["s0", "s1", "s2"], part: .conditioning,
            movements: [.init(sourceID: "s0", movementIDs: [request().movements[0].id])]))
        return (jev, qwen)
    }
    @Test func pureMergeKeepsJevGroupsAndFiltersOmittedUnknownAndConflictingAssociations() throws {
        let request = try request()
        let id = request.movements[0].id
        let grouping = try output(["s0", "s1"])
        let qwen = try output(["s0", "s1", "s2"], part: .conditioning, movements: [
            .init(sourceID: "s0", movementIDs: [id, id]),
            .init(sourceID: "s1", movementIDs: [id]), .init(sourceID: "s1", movementIDs: ["invented"]),
            .init(sourceID: "s2", movementIDs: [id]), .init(sourceID: "invented", movementIDs: [id])])
        let merged = try JevParseAssembler.merge(groups: grouping, movements: qwen, request: request)
        let result = try JSONDecoder().decode(JevParseAssembler.Output.self, from: merged)
        #expect(result.groups.count == 1 && result.groups[0].part == .wod && result.groups[0].sourceIDs == ["s0", "s1"])
        #expect(result.movements.count == 1 && result.movements[0].sourceID == "s0" && result.movements[0].movementIDs == [id])
        let review = try WorkoutParseValidator.validate(merged, request: request)
        #expect(review.subjects.count == 1 && review.subjects[0].part == .wod)
    }
    @Test(arguments: ["duplicate", "candidates"])
    func onlyKeepGroupsMayReceiveMovements(_ decision: String) throws {
        let sources = [WorkoutSource(id: "a", occurrence: "same", text: "前蹲", unitStatus: .notApplicable),
                       WorkoutSource(id: "b", occurrence: "same", text: "前蹲", unitStatus: .notApplicable)]
        let request = try WorkoutParseRequest(sources: sources, aiEnabled: true, consent: aiConsent)
        let grouping = JevParseAssembler.Output(groups: [.init(part: .wod, sourceIDs: ["a", "b"], decision: decision)])
        var qwen = grouping
        qwen.movements = [.init(sourceID: "a", movementIDs: [request.movements[0].id])]
        let merged = try JevParseAssembler.merge(groups: JSONEncoder().encode(grouping), movements: JSONEncoder().encode(qwen), request: request)
        #expect(try JSONDecoder().decode(JevParseAssembler.Output.self, from: merged).movements.isEmpty)
    }
    @Test func bothStartBeforeEitherFinishesAndUseSameSources() async throws {
        let (jev, qwen) = try pair()
        // 用显式屏障验证并行，不依赖整包测试负载下100ms内能重新调度本测试。
        jev.hold = true; qwen.hold = true
        let request = try request()
        let router = JevParseRoutingBackend(parsing: jev, other: qwen)
        let task = Task { try await router.parse(request) }
        await gatewayEventually { jev.continuation != nil && qwen.continuation != nil }
        #expect(jev.started && qwen.started && !jev.stopped && !qwen.stopped)
        // 即使并行性回归导致第二个请求尚未进入，也允许失败路径继续结束。
        jev.hold = false; qwen.hold = false
        jev.continuation?.resume(); qwen.continuation?.resume()
        let review = try WorkoutParseValidator.validate(await task.value, request: request)
        #expect(review.subjects.count == 1 && review.subjects[0].part == .wod)
        #expect(jev.receivedSources == request.sources && qwen.receivedSources == request.sources)
    }
    @Test(arguments: [AIGatewayFailure.offline, .timeout, .authentication, .invalidResponse, .generationFailed])
    func qwenFailuresStillDeliverGrouping(_ failure: AIGatewayFailure) async throws {
        let (jev, qwen) = try pair(); qwen.result = .failure(failure)
        let request = try request()
        let data = try await JevParseRoutingBackend(parsing: jev, other: qwen).parse(request)
        let review = try WorkoutParseValidator.validate(data, request: request)
        #expect(!review.content.wod.text.isEmpty && review.subjects.isEmpty && review.movementSuggestions.isEmpty)
    }
    @Test(arguments: ["not-json", "{\"version\":2,\"groups\":[],\"movements\":[]}",
                      "{\"version\":1,\"groups\":[{\"part\":\"wod\",\"sourceIDs\":[\"invented\"],\"decision\":\"keep\"}],\"movements\":[]}"])
    func invalidQwenCannotDestroyJev(_ response: String) async throws {
        let (jev, qwen) = try pair(); qwen.result = .success(Data(response.utf8))
        let request = try request()
        let data = try await JevParseRoutingBackend(parsing: jev, other: qwen).parse(request)
        let review = try WorkoutParseValidator.validate(data, request: request)
        #expect(!review.content.wod.text.isEmpty && review.subjects.isEmpty)
    }
    @Test func qwenDeadlineCancelsRequestAndPreservesJevEvenWhenJevIsSlower() async throws {
        let (jev, qwen) = try pair()
        jev.delay = .milliseconds(50); qwen.delay = .seconds(60)
        let clock = ContinuousClock(), start = ContinuousClock.now
        let request = try request()
        let data = try await JevParseRoutingBackend(parsing: jev, other: qwen, timeout: .milliseconds(20)).parse(request)
        let review = try WorkoutParseValidator.validate(data, request: request)
        #expect(clock.now - start < .seconds(2))
        #expect(qwen.cancelled && qwen.stopped && !jev.cancelled && review.subjects.isEmpty)
    }
    @Test(arguments: [false, true])
    func jevFailureCancelsQwenAndNeverFallsBack(_ invalidGroups: Bool) async throws {
        let (jev, qwen) = try pair()
        jev.hold = true
        jev.result = invalidGroups ? .success(try output(["invented"])) : .failure(.serviceUnavailable)
        qwen.delay = .seconds(60)
        let request = try request()
        let task = Task { try await JevParseRoutingBackend(parsing: jev, other: qwen).parse(request) }
        await gatewayEventually { jev.continuation != nil && qwen.started }
        jev.continuation?.resume(); jev.continuation = nil
        await #expect(throws: invalidGroups ? AIGatewayFailure.invalidResponse : .serviceUnavailable) { try await task.value }
        #expect(qwen.started && qwen.cancelled && qwen.stopped)
    }
    @Test(arguments: ["cancel", "disable", "revoke", "service"])
    func cancellationStopsBothWithoutDelivery(_ action: String) async throws {
        let (jev, qwen) = try pair(); jev.delay = .seconds(60); qwen.delay = .seconds(60)
        let gateway = ConsentAIGateway(backend: JevParseRoutingBackend(parsing: jev, other: qwen), enabled: true,
            grant: .init(service: .jev, consent: aiConsent))
        var delivered = false
        let id = gateway.parse(sources: try request().sources) { _ in delivered = true }
        await gatewayEventually { jev.started && qwen.started }
        switch action {
        case "disable": gateway.setEnabled(false)
        case "revoke": gateway.updateConsent(.init(service: .jev, consent: AIConsentPurpose.courseParsing.setting(false, in: aiConsent)), recommendationRevocation: .discardInFlight)
        case "service": gateway.updateConsent(gatewayGrant(), recommendationRevocation: .discardInFlight)
        default: gateway.cancel(id)
        }
        await gatewayEventually { jev.stopped && qwen.stopped }
        #expect(jev.cancelled && qwen.cancelled && !delivered)
    }
    @Test(arguments: ["cancel", "disable", "revoke", "service"])
    func cancellationAfterGroupingDiscardsLateQwen(_ action: String) async throws {
        let (jev, qwen) = try pair(); qwen.hold = true
        let gateway = ConsentAIGateway(backend: JevParseRoutingBackend(parsing: jev, other: qwen), enabled: true,
            grant: .init(service: .jev, consent: aiConsent))
        var delivered = false
        let id = gateway.parse(sources: try request().sources) { _ in delivered = true }
        await gatewayEventually { jev.stopped && qwen.continuation != nil }
        switch action {
        case "disable": gateway.setEnabled(false)
        case "revoke": gateway.updateConsent(.init(service: .jev, consent: AIConsentPurpose.courseParsing.setting(false, in: aiConsent)), recommendationRevocation: .discardInFlight)
        case "service": gateway.updateConsent(gatewayGrant(), recommendationRevocation: .discardInFlight)
        default: gateway.cancel(id)
        }
        qwen.continuation?.resume(); qwen.continuation = nil
        await gatewayEventually { qwen.stopped }
        #expect(!delivered && qwen.cancelled)
    }
    @Test func missingQwenConfigurationStillDeliversGrouping() async throws {
        let (jev, _) = try pair(), request = try request()
        let data = try await JevParseRoutingBackend(parsing: jev, other: nil).parse(request)
        #expect(try WorkoutParseValidator.validate(data, request: request).subjects.isEmpty)
    }
}
