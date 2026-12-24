import Foundation
import os

public enum AIDiagnosticCode: String, Codable, Equatable, Hashable, Sendable {
    case netOffline = "E-NET-OFFLINE", netTimeout = "E-NET-TIMEOUT", netRedirect = "E-NET-REDIRECT"
    case netSize = "E-NET-SIZE", netURL = "E-NET-URL"
    case http401 = "E-HTTP-401", http403 = "E-HTTP-403", http429 = "E-HTTP-429"
    case http5xx = "E-HTTP-5XX", httpOther = "E-HTTP-OTHER"
    case envDecode = "E-ENV-DECODE", envFinish = "E-ENV-FINISH", envEmpty = "E-ENV-EMPTY"
    case jsonDecode = "E-JSON-DECODE", jsonKeys = "E-JSON-KEYS"
    case advPart = "E-ADV-PART", advEmpty = "E-ADV-EMPTY", advSync = "E-ADV-SYNC"
    case parseSchema = "E-PARSE-SCHEMA", abilitySchema = "E-ABILITY-SCHEMA"
    case strengthSchema = "E-STRENGTH-SCHEMA", recWording = "E-REC-WORDING"
    case cfgMissing = "E-CFG-MISSING", authDisabled = "E-AUTH-DISABLED", authConsent = "E-AUTH-CONSENT"
    case authService = "E-AUTH-SERVICE", authTraining = "E-AUTH-TRAINING"
    case reqInput = "E-REQ-INPUT", reqCancelled = "E-REQ-CANCELLED", unknown = "E-UNKNOWN"
}

public struct AIDiagnosticEvent: Codable, Equatable, Sendable {
    public enum Effort: String, Codable, Sendable { case low, high }
    public enum FinishReason: String, Codable, Sendable {
        case stop, length, contentFilter = "content_filter", toolCalls = "tool_calls"
        case functionCall = "function_call", insufficientSystemResource = "insufficient_system_resource"
        case other, missing
    }
    public enum DetailTag: String, Codable, Sendable { case unexpectedKeys, invalidJSON, invalidPart, emptyAdvice, staleCourse }

    public let timestamp: Date
    public let purpose: PromptPurpose
    public let model: String?
    public let effort: Effort?
    public let durationMs: Int
    public let httpStatus: Int?
    public let finishReason: FinishReason?
    public let code: AIDiagnosticCode
    public let detailTag: DetailTag?

    @MainActor fileprivate init(context: AIRequestDiagnostics, code: AIDiagnosticCode) {
        timestamp = .now
        purpose = context.purpose
        model = context.model
        effort = context.effort
        let elapsed = context.start.duration(to: .now).components
        durationMs = Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
        httpStatus = context.httpStatus
        finishReason = context.finishReason
        self.code = code
        detailTag = switch code {
        case .jsonKeys: .unexpectedKeys
        case .jsonDecode: .invalidJSON
        case .advPart: .invalidPart
        case .advEmpty: .emptyAdvice
        case .advSync: .staleCourse
        default: nil
        }
    }
}

/// 默认仅保存在本机内存。传入应用私有目录可选启用 JSON Lines 落盘。
public final class AIDiagnosticsLogger: Sendable {
    public static let shared = AIDiagnosticsLogger()
    private static let capacity = 50
    private let logger = Logger(subsystem: "com.slashwod.SlashWOD", category: "AI")
    private let buffer: OSAllocatedUnfairLock<[AIDiagnosticEvent]>
    private let file: URL?

    public init(directory: URL? = nil) {
        var file: URL?
        var initial: [AIDiagnosticEvent] = []
        if var directory {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                let url = directory.appendingPathComponent("ai-diagnostics.jsonl")
                file = url
                if let handle = try? FileHandle(forReadingFrom: url) {
                    defer { try? handle.close() }
                    let decoder = JSONDecoder()
                    if let data = try? handle.read(upToCount: 65_536) {
                        initial = Array(data.split(separator: 0x0A).suffix(Self.capacity).compactMap {
                            try? decoder.decode(AIDiagnosticEvent.self, from: Data($0))
                        })
                    }
                }
            } catch {
                // 目录不可用时继续使用内存。
            }
        }
        self.file = file
        buffer = OSAllocatedUnfairLock(initialState: initial)
    }

    public func recentEvents() -> [AIDiagnosticEvent] { buffer.withLock { $0 } }

    /// 导出仅含非敏感技术指标的纯文本诊断报告（不含课表正文、图片、提示词或密钥）。
    public func formattedReport(
        appVersion: String? = nil,
        service: String? = nil,
        exportedAt: Date = .now,
        timeZone: TimeZone = .current
    ) -> String {
        let events = recentEvents()
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]

        var lines: [String] = []
        var header = "SlashWOD AI 诊断记录"
        if let appVersion, !appVersion.isEmpty { header += " (\(appVersion))" }
        lines.append(header)
        if let service, !service.isEmpty { lines.append("service=\(service)") }
        lines.append("exportedAt=\(formatter.string(from: exportedAt)) count=\(events.count)")
        if events.isEmpty {
            lines.append("暂无 AI 异常诊断记录。")
            return lines.joined(separator: "\n")
        }
        for event in events.reversed() {
            let time = formatter.string(from: event.timestamp)
            let status = event.httpStatus.map(String.init) ?? "-"
            let model = event.model ?? "-"
            let effort = event.effort?.rawValue ?? "-"
            let finish = event.finishReason?.rawValue ?? "-"
            let detail = event.detailTag?.rawValue ?? "-"
            lines.append("\(time) purpose=\(event.purpose.rawValue) code=\(event.code.rawValue) http=\(status) durationMs=\(event.durationMs) model=\(model) effort=\(effort) finish=\(finish) detail=\(detail)")
        }
        return lines.joined(separator: "\n")
    }

    @MainActor func record(_ failure: AIGatewayFailure, context: AIRequestDiagnostics) {
        let event = AIDiagnosticEvent(context: context, code: failure.diagnosticCode ?? .unknown)
        logger.error("purpose=\(event.purpose.rawValue, privacy: .public) model=\(event.model ?? "-", privacy: .public) effort=\(event.effort?.rawValue ?? "-", privacy: .public) durationMs=\(event.durationMs, privacy: .public) httpStatus=\(event.httpStatus ?? 0, privacy: .public) finishReason=\(event.finishReason?.rawValue ?? "-", privacy: .public) code=\(event.code.rawValue, privacy: .public) detailTag=\(event.detailTag?.rawValue ?? "-", privacy: .public)")
        buffer.withLock { events in
            if events.count == Self.capacity { events.removeFirst() }
            events.append(event)
            guard let file else { return }
            let encoder = JSONEncoder()
            var lines = Data()
            do {
                for entry in events {
                    lines.append(try encoder.encode(entry))
                    lines.append(0x0A)
                }
                try lines.write(to: file, options: .atomic)
            } catch {
                // 诊断写入失败不得改变 AI 结果或阻断重试。
            }
        }
    }
}

@MainActor final class AIRequestDiagnostics {
    @TaskLocal static var current: AIRequestDiagnostics?
    let purpose: PromptPurpose
    let start = ContinuousClock.now
    private(set) var model: String?
    var effort: AIDiagnosticEvent.Effort?
    var httpStatus: Int?
    var finishReason: AIDiagnosticEvent.FinishReason?

    init(_ purpose: PromptPurpose) { self.purpose = purpose }

    func setModel(_ name: String, apiKey: String) {
        // bundle 可配置任意模型。日志只接纳已知模型，防止误填的凭证被记录。
        let knownModels = ["deepseek-flash", "deepseek-v4-pro", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp"]
        model = name != apiKey && knownModels.contains(name) ? name : "custom"
    }
}
