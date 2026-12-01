import Foundation

public enum PromptPurpose: String, Codable, Sendable { case parseWorkout = "parse-workout", parseAbility = "parse-ability", parseStrengthLog = "parse-strength-log", advice, recoveryWording = "recovery-wording" }

/// 仅组装消息，不访问网络。system 与 user 分离，用户内容绝不当作模板再展开。
public struct PromptMessages: Sendable {
    public let system: String
    public let user: String
}

public struct PromptTemplate: Sendable {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }

    /// Xcode 将 code/Prompts 作为文件夹资源复制到两端 App；测试可使用独立临时目录。
    public static func bundled(in bundle: Bundle = .main) throws -> PromptTemplate {
        guard let url = bundle.url(forResource: "Prompts", withExtension: nil) else {
            throw AIOutputError.invalid("missing prompt directory")
        }
        return PromptTemplate(directory: url)
    }

    public func messages(for request: AdviceRequest) throws -> PromptMessages {
        try render(.advice, request: request)
    }
    public func messages(for request: WorkoutParseRequest) throws -> PromptMessages {
        try render(.parseWorkout, request: request)
    }
    public func messages(for request: AbilityParseRequest) throws -> PromptMessages {
        try render(.parseAbility, request: request)
    }
    public func messages(for request: StrengthLogParseRequest) throws -> PromptMessages {
        try render(.parseStrengthLog, request: request)
    }
    public func messages(for request: RecoveryWordingRequest) throws -> PromptMessages {
        try render(.recoveryWording, request: request)
    }
    private func render<T: Encodable>(_ purpose: PromptPurpose, request: T) throws -> PromptMessages {
        let template = try String(contentsOf: directory.appendingPathComponent("\(purpose.rawValue).zh.txt"), encoding: .utf8)
        let marker = "{{OUTPUT_SCHEMA}}"
        guard template.components(separatedBy: marker).count == 2 else {
            throw AIOutputError.invalid("template requires exactly one OUTPUT_SCHEMA")
        }
        let schema = try String(contentsOf: directory.appendingPathComponent("Schemas/\(purpose.rawValue).schema.json"), encoding: .utf8)
        let remainder = template.replacingOccurrences(of: marker, with: "")
        guard !remainder.contains("{{"), !remainder.contains("}}") else {
            throw AIOutputError.invalid("unknown template placeholder")
        }
        let system = template.replacingOccurrences(of: marker, with: schema)
        return try encoded(system: system, request: request)
    }
    private func encoded<T: Encodable>(system: String, request: T) throws -> PromptMessages {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return PromptMessages(system: system, user: String(decoding: try encoder.encode(request), as: UTF8.self))
    }
}

public enum AIOutputError: Error, Equatable, Sendable {
    case invalid(String, code: AIDiagnosticCode? = nil)

    public var code: AIDiagnosticCode? {
        if case .invalid(_, let code) = self { return code }
        return nil
    }

    case notAuthorized
}

// 模型输出比领域备份的兼容解码更严格：未知字段也失败，防止自由文案被悄悄接纳。
struct AIKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
func requireKeys(_ decoder: any Decoder, _ keys: Set<String>, allowingExtras: Bool = false) throws {
    let container = try decoder.container(keyedBy: AIKey.self)
    let actual = Set(container.allKeys.map(\.stringValue))
    guard allowingExtras ? keys.isSubset(of: actual) : actual == keys else {
        throw AIOutputError.invalid("unexpected or missing output fields", code: .jsonKeys)
    }
}
func decodeAIObject(_ data: Data) throws -> [String: Any] {
    guard data.count <= 1_048_576 else { throw AIOutputError.invalid("oversized output", code: .envEmpty) }
    guard let object = (try? JSONSerialization.jsonObject(with: stripMarkdownCodeFence(data))) as? [String: Any] else {
        throw AIOutputError.invalid("expected JSON object", code: .jsonDecode)
    }
    return object
}

func stripMarkdownCodeFence(_ data: Data) -> Data {
    guard let raw = String(data: data, encoding: .utf8) else { return data }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```") else { return data }
    var inner = trimmed.dropFirst(3)
    guard inner.count >= 3 else { return data }
    inner = inner.dropLast(3)
    if let newline = inner.firstIndex(where: \.isNewline) {
        let languageTag = inner[..<newline].trimmingCharacters(in: .whitespaces)
        if languageTag.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
            inner = inner[inner.index(after: newline)...]
        }
    } else if let brace = inner.firstIndex(where: { $0 == "{" || $0 == "[" }) {
        let languageTag = inner[..<brace].trimmingCharacters(in: .whitespaces)
        if !languageTag.isEmpty, languageTag.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
            inner = inner[brace...]
        }
    }
    let unwrapped = inner.trimmingCharacters(in: .whitespacesAndNewlines)
    return unwrapped.isEmpty ? data : Data(unwrapped.utf8)
}

func decodeAI<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
    guard data.count <= 1_048_576 else { throw AIOutputError.invalid("oversized output", code: .envEmpty) }
    do { return try JSONDecoder().decode(type, from: stripMarkdownCodeFence(data)) }
    catch is DecodingError { throw AIOutputError.invalid("malformed or mistyped output", code: .jsonDecode) }
}
