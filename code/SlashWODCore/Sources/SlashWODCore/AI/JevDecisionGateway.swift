import Foundation

public enum WorkoutParseProvider: String, Sendable {
    case bailian, jev
    public static func bundled(in bundle: Bundle = .main) throws -> Self {
        let value = (bundle.object(forInfoDictionaryKey: "SlashWODParseProvider") as? String ?? "bailian")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let provider = Self(rawValue: value) else { throw AIGatewayFailure.missingConfiguration }
        return provider
    }
}

/// 和百炼相同：只从本机配置展开的 Info.plist 读取，不提供可编码或公开密钥属性。
public struct JevLocalConfiguration: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    fileprivate let apiKey: String
    public var description: String { "JevLocalConfiguration(<redacted>)" }
    public var debugDescription: String { description }
    public static func bundled(in bundle: Bundle = .main) throws -> Self {
        try Self(apiKey: bundle.object(forInfoDictionaryKey: "SlashWODOpenRouterAPIKey") as? String ?? "")
    }
    init(apiKey: String) throws {
        let value = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("$("), value != "LOCAL_ONLY_REPLACE_ME",
              !value.contains("\n"), !value.contains("\r") else { throw AIGatewayFailure.missingConfiguration }
        self.apiKey = value
    }
}

@MainActor public enum JevDecisionGateway {
    /// 单一用途门禁；解析并行调用 Jev / 百炼，其余两种请求只能进入百炼后端。
    public static func makeWithBailian(enabled: Bool, grant: AIConsentGrant, prompts: PromptTemplate,
                                      jev: JevLocalConfiguration?, bailian: BailianLocalConfiguration?,
                                      bailianStagingDirectory: URL? = nil) -> any AIGateway {
        let parsing = jev.map { JevBackend(prompts: prompts, configuration: $0, transport: SingleAttemptAIHTTPTransport()) }
        let other = bailian.map { configuration in
            let transport: any AIHTTPTransport
            if let bailianStagingDirectory {
                transport = BackgroundAIHTTPTransport(identifier: "com.slashwod.ai.bailian", stagingDirectory: bailianStagingDirectory)
            } else {
                transport = SingleAttemptAIHTTPTransport()
            }
            return BailianBackend(prompts: prompts, configuration: configuration, transport: transport)
        }
        return ConsentAIGateway(backend: JevParseRoutingBackend(parsing: parsing, other: other), enabled: enabled, grant: grant)
    }
}

struct JevQuestion: Codable, Sendable {
    let type: String
    var instructions: String
    var criteria: [String: String]
}
struct JevQuestionTemplate: Decodable {
    let version: String
    let segment: JevQuestion
    let bilingual_dup: JevQuestion
    let omit: JevQuestion

    init(prompts: PromptTemplate) throws {
        do {
            self = try JSONDecoder().decode(Self.self, from: Data(contentsOf:
                prompts.directory.appendingPathComponent("jev-parse-workout.zh.json")))
            guard version == "3.0.1", segment.type == "choice",
                  Set(segment.criteria.keys) == Set(TrainingPart.allCases.map(\.rawValue) + ["omit"]),
                  bilingual_dup.type == "noul", omit.type == "choice",
                  Set(bilingual_dup.criteria.keys) == ["true", "false"],
                  Set(omit.criteria.keys) == ["keep", "omit"],
                  segment.instructions.components(separatedBy: "{{SEGMENT_ID}}").count == 2,
                  [bilingual_dup, omit].allSatisfy({
                      $0.instructions.components(separatedBy: "{{SOURCE_ID}}").count == 2
                  }) else { throw AIGatewayFailure.missingConfiguration }
        } catch { throw AIGatewayFailure.missingConfiguration }
    }

    func questions(for request: WorkoutParseRequest, indices: Range<Int>, segments: [[Int]]) throws -> [String: JevQuestion] {
        var result: [String: JevQuestion] = [:]
        // 每段只出一道题，放在含该段首行的批次；每批 state 仍有整份来源与完整切段。
        for (index, rows) in segments.enumerated() where rows.first.map(indices.contains) == true {
            var question = segment
            question.instructions = question.instructions.replacingOccurrences(of: "{{SEGMENT_ID}}", with: String(index))
            result["segment_\(index)"] = question
        }
        for index in indices {
            // 使用 JSON 字符串表示来源 ID，来源内容从不作为模板再展开。
            let id = String(decoding: try JSONEncoder().encode(request.sources[index].id), as: UTF8.self)
            for (name, template) in [("omit", omit),
                                      ("bilingual_dup", bilingual_dup)] {
                var question = template
                question.instructions = question.instructions.replacingOccurrences(of: "{{SOURCE_ID}}", with: id)
                result["\(name)_\(index)"] = question
            }
        }
        return result
    }
}

struct JevAnswer: Codable, Sendable {
    let type: String
    var choice: String?
    var confidence: Double?
    var probabilities: [String: Double]?
    var noul: Double?

    func validate(for question: JevQuestion) throws {
        func probability(_ value: Double) -> Bool { value.isFinite && (0...1).contains(value) }
        guard type == question.type else { throw AIGatewayFailure.invalidResponse }
        if type == "noul" {
            guard let noul, probability(noul) else { throw AIGatewayFailure.invalidResponse }
        } else {
            guard let choice, let confidence, probability(confidence), let probabilities,
                  Set(probabilities.keys) == Set(question.criteria.keys),
                  probabilities.values.allSatisfy(probability),
                  abs(probabilities.values.reduce(0, +) - 1) <= 0.02,
                  let selected = probabilities[choice], selected == probabilities.values.max() else {
                throw AIGatewayFailure.invalidResponse
            }
        }
    }
}

@MainActor final class JevBackend: AIBackend {
    let service = AIServiceIdentity.jev
    // 053 已授权的实验例外；不构成供应商用途控制或大陆链路已核查的结论。
    let trainingUse = AIProviderTrainingUse.notUsed
    static let model = "typesafe/jev-1.13"
    static let endpoint = URL(string: "https://openrouter.ai/api/alpha/decisions")!
    // 053 实测 2048 题可用、4096 题两次失败（确认过 max_tokens_exceeded）；2048 是保守批次预算，
    // 不是 API 硬上限（仍受总 token 限制）。去掉动作目录后按题数尽量一次发完。
    // 每行两题、段首再加一题；各批始终共享完整来源和切段，不丢上下文。
    static let questionsPerBatch = 2048
    static func rowBatches(count: Int, segments: [[Int]]) -> [Range<Int>] {
        let starts = Set(segments.compactMap(\.first))
        var batches: [Range<Int>] = []
        var start = 0, questions = 0
        for row in 0..<count {
            let added = 2 + (starts.contains(row) ? 1 : 0)
            if questions + added > questionsPerBatch {
                batches.append(start..<row); start = row; questions = 0
            }
            questions += added
        }
        if start < count { batches.append(start..<count) }
        return batches
    }
    private let prompts: PromptTemplate
    private let configuration: JevLocalConfiguration
    private let transport: any AIHTTPTransport
    init(prompts: PromptTemplate, configuration: JevLocalConfiguration, transport: any AIHTTPTransport) {
        self.prompts = prompts; self.configuration = configuration; self.transport = transport
    }
    struct Body: Encodable {
        struct State: Encodable {
            struct Source: Encodable { let id: String; let occurrence: String; let text: String }
            struct Segment: Encodable { let segment: String; let sourceIDs: [String] }
            let sources: [Source]
            let segments: [Segment]
        }
        let model = "typesafe/jev-1.13"
        let state: State
        let questions: [String: JevQuestion]
    }
    private struct Response: Decodable { let answers: [String: JevAnswer] }
    func parse(_ request: WorkoutParseRequest) async throws -> Data {
        let template = try JevQuestionTemplate(prompts: prompts)
        let segmenter = try JevSegmenter(rules: .init(prompts: prompts))
        let segments = segmenter.segments(request.sources.map(\.text))
        let state = Body.State(sources: request.sources.map { .init(id: $0.id, occurrence: $0.occurrence, text: $0.text) },
            segments: segments.enumerated().map { index, rows in
                .init(segment: String(index), sourceIDs: rows.map { request.sources[$0].id })
            })
        var answers: [String: JevAnswer] = [:]
        for indices in Self.rowBatches(count: request.sources.count, segments: segments) {
            try Task.checkCancellation()
            let questions = try template.questions(for: request, indices: indices, segments: segments)
            var http = URLRequest(url: Self.endpoint)
            http.httpMethod = "POST"
            http.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
            http.httpBody = try JSONEncoder().encode(Body(state: state, questions: questions))
            let (data, response) = try await transport.sendOnce(http)
            try Task.checkCancellation()
            switch response.statusCode {
            case 200: break
            case 401, 403: throw AIGatewayFailure.authentication
            case 429: throw AIGatewayFailure.rateLimited
            case 500...599: throw AIGatewayFailure.serviceUnavailable
            default: throw AIGatewayFailure.generationFailed
            }
            guard data.count <= 2_097_152,
                  let output = try? JSONDecoder().decode(Response.self, from: data),
                  Set(output.answers.keys) == Set(questions.keys) else { throw AIGatewayFailure.invalidResponse }
            for (key, question) in questions {
                guard let answer = output.answers[key] else { throw AIGatewayFailure.invalidResponse }
                try answer.validate(for: question)
                answers[key] = answer
            }
        }
        return try JevParseAssembler.assemble(request: request, answers: answers, segmenter: segmenter)
    }
    func recommend(_ request: AdviceRequest) async throws -> Data { throw AIGatewayFailure.serviceUseNotAllowed }
    func parseAbilities(_ request: AbilityParseRequest) async throws -> Data { throw AIGatewayFailure.serviceUseNotAllowed }
    func parseStrengthLog(_ request: StrengthLogParseRequest) async throws -> Data { throw AIGatewayFailure.serviceUseNotAllowed }
}

/// 不共享请求体；不存在把 AdviceRequest / AbilityParseRequest 转换成 Jev state 的路径。
@MainActor final class JevParseRoutingBackend: AIBackend {
    let service = AIServiceIdentity.jev
    let trainingUse = AIProviderTrainingUse.notUsed
    private let parsing: (any AIBackend)?
    private let other: (any AIBackend)?
    // 从并行开始起最多等待 15 秒，小于百炼请求与资源超时。
    // 仅本组合解析使用此期限；百炼独立模式、建议及能力解析不变。
    static let movementTimeout: Duration = .seconds(15)
    private let timeout: Duration
    init(parsing: (any AIBackend)?, other: (any AIBackend)?, timeout: Duration = movementTimeout) {
        self.parsing = parsing; self.other = other; self.timeout = timeout
    }
    func parse(_ request: WorkoutParseRequest) async throws -> Data {
        guard let parsing else { throw AIGatewayFailure.missingConfiguration }
        try Task.checkCancellation()
        async let movementData = optionalMovements(request)
        let grouping = try await parsing.parse(request)
        do { _ = try WorkoutParseValidator.validate(grouping, request: request) }
        catch { throw AIGatewayFailure.invalidResponse }
        let movements = await movementData
        try Task.checkCancellation()
        return try JevParseAssembler.merge(groups: grouping, movements: movements, request: request)
    }
    private func parseMovements(_ request: WorkoutParseRequest) async -> Data? {
        guard let other, !Task.isCancelled else { return nil }
        return try? await other.parse(request)
    }
    private func optionalMovements(_ request: WorkoutParseRequest) async -> Data? {
        guard other != nil, !Task.isCancelled else { return nil }
        return await withTaskGroup(of: Data?.self) { group in
            group.addTask { [self] in await parseMovements(request) }
            group.addTask { [timeout] in
                try? await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }
    func recommend(_ request: AdviceRequest) async throws -> Data {
        guard let other else { throw AIGatewayFailure.missingConfiguration }
        return try await other.recommend(request)
    }
    func parseStrengthLog(_ request: StrengthLogParseRequest) async throws -> Data {
        guard let other else { throw AIGatewayFailure.missingConfiguration }
        return try await other.parseStrengthLog(request)
    }
    func parseAbilities(_ request: AbilityParseRequest) async throws -> Data {
        guard let other else { throw AIGatewayFailure.missingConfiguration }
        return try await other.parseAbilities(request)
    }
}
