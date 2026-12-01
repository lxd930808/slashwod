import Foundation
import Combine

public struct RecoveryWordingRequest: Encodable, Equatable, Sendable {
    public struct Signal: Encodable, Equatable, Sendable {
        public let sevenDayMean: Double?
        public let baselineDeviation: Double?
    }
    public let level: ReadinessLevel
    public let hrv: Signal
    public let restingHeartRate: Signal
    public let sleep: Signal
    public let allowedWording: [String]
    let authorizedService: AIServiceIdentity
    let providerModelTrainingAllowed: Bool

    private enum CodingKeys: String, CodingKey {
        case level, hrv, restingHeartRate, sleep, allowedWording
    }

    public init(result: ReadinessResult, enabled: Bool, grant: AIConsentGrant,
                service: AIServiceIdentity) throws {
        guard enabled else { throw AIGatewayFailure.disabled }
        guard grant.service == service else { throw AIGatewayFailure.serviceConsentRequired }
        guard grant.consent.recoveryWording else { throw AIGatewayFailure.consentRequired }
        authorizedService = grant.service
        providerModelTrainingAllowed = grant.consent.providerModelTraining
        level = result.level
        hrv = Signal(sevenDayMean: result.hrv.mean, baselineDeviation: result.hrv.deviation)
        restingHeartRate = Signal(sevenDayMean: result.restingHeartRate.mean, baselineDeviation: result.restingHeartRate.deviation)
        sleep = Signal(sevenDayMean: result.sleep.mean, baselineDeviation: result.sleep.deviation)
        allowedWording = RecoveryWordingValidator.allowed(for: result.level)
    }
}

public enum RecoveryWordingValidator {
    public static func allowed(for level: ReadinessLevel) -> [String] {
        let alternative: String = switch level {
        case .high: "今天可以按计划挑战高强度，训练时继续留意自己的感受。"
        case .normal: "今天按原计划训练即可，根据实际感受调整节奏。"
        case .reduced: "今天放轻一些，优先练技巧、轻重量或轻松有氧。"
        }
        return [level.message, alternative]
    }
    public static func validate(_ data: Data, request: RecoveryWordingRequest) throws -> String {
        struct Response: Decodable {
            let level: String
            let wording: String
            init(from decoder: any Decoder) throws {
                try requireKeys(decoder, ["level", "wording"])
                let container = try decoder.container(keyedBy: AIKey.self)
                level = try container.decode(String.self, forKey: AIKey(stringValue: "level")!)
                wording = try container.decode(String.self, forKey: AIKey(stringValue: "wording")!)
            }
        }
        let response = try decodeAI(Response.self, data: data)
        guard response.level == request.level.rawValue, request.allowedWording.contains(response.wording) else {
            throw AIGatewayFailure.invalidResponse(.recWording)
        }
        return response.wording
    }
}

@MainActor public protocol RecoveryWordingService: AnyObject {
    var service: AIServiceIdentity { get }
    func rewrite(_ request: RecoveryWordingRequest) async throws -> String
}

@MainActor public final class ReadinessCoordinator: ObservableObject {
    @Published public private(set) var result: ReadinessResult
    @Published public private(set) var wording: String
    @Published public private(set) var isReading = false
    @Published public private(set) var readFailure: String?
    @Published public private(set) var wordingFailure: String?
    @Published public private(set) var usesAIWording = false
    private let diagnostics: AIDiagnosticsLogger
    private let source: any RecoveryDataSource
    private let service: (any RecoveryWordingService)?
    private var nights: [RecoveryNight] = []
    private var generation = UUID()
    private var rewriteTask: Task<Void, Never>?
    private var readGeneration = UUID()
    private var lastRequest: RecoveryWordingRequest?

    public init(source: any RecoveryDataSource, service: (any RecoveryWordingService)?,
                at date: Date, calendar: Calendar, diagnostics: AIDiagnosticsLogger = .shared) {
        self.diagnostics = diagnostics
        self.source = source; self.service = service
        let initial = ReadinessCalculator.calculate(nights: [], trainings: [], at: date, calendar: calendar)
        result = initial
        wording = initial.level.message
    }

    public func refresh(records: [TrainingRecord], at date: Date, calendar: Calendar, requestAccess: Bool = false) async {
        guard !isReading else { return }
        isReading = true
        let token = UUID()
        readGeneration = token
        defer { if token == readGeneration { isReading = false } }
        do {
            if requestAccess { try await source.requestReadAccess() }
            let values = try await source.nights(through: date, calendar: calendar)
            guard !Task.isCancelled, token == readGeneration else { return }
            nights = values; readFailure = nil
        } catch {
            nights = []
            readFailure = "恢复数据暂不可用，当前仅参考本机训练记录。"
        }
        recalculate(records: records, at: date, calendar: calendar)
    }

    public func recalculate(records: [TrainingRecord], at date: Date, calendar: Calendar) {
        let updated = ReadinessCalculator.calculate(nights: nights, records: records, at: date, calendar: calendar)
        let changed = result.level != updated.level || result.hrv != updated.hrv
            || result.sleep != updated.sleep || result.restingHeartRate != updated.restingHeartRate
        result = updated
        if changed { resetWording() }
    }

    public func updateWording(enabled: Bool, grant: AIConsentGrant?, force: Bool = false) {
        guard enabled, let grant, grant.consent.recoveryWording else { resetWording(); return }
        let context = AIRequestDiagnostics(.recoveryWording)
        guard let service else {
            resetWording()
            reportWordingFailure(.missingConfiguration, context: context)
            return
        }
        guard let request = try? RecoveryWordingRequest(result: result, enabled: enabled, grant: grant, service: service.service) else {
            resetWording()
            reportWordingFailure(.serviceConsentRequired, context: context)
            return
        }
        guard force || request != lastRequest else { return }
        resetWording()
        lastRequest = request
        let token = generation
        rewriteTask = Task { [weak self] in
            do {
                let text = try await AIRequestDiagnostics.$current.withValue(context) {
                    try await service.rewrite(request)
                }
                guard let self, self.generation == token, !Task.isCancelled else { return }
                guard request.allowedWording.contains(text) else { throw AIGatewayFailure.invalidResponse(.recWording) }
                self.wording = text; self.usesAIWording = true
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.reportWordingFailure(ConsentAIGateway.classify(error), context: context)
            }
        }
    }

    private func reportWordingFailure(_ reason: AIGatewayFailure, context: AIRequestDiagnostics) {
        let reason = reason.withDefaultDiagnostic()
        diagnostics.record(reason, context: context)
        let message: String = switch reason.kind {
        case .missingConfiguration: "AI 服务尚未配置，使用本地文案。"
        case .serviceConsentRequired: "AI 用途需要重新确认，使用本地文案。"
        case .serviceUseNotAllowed: "尚未同意供应商模型训练，使用本地文案。"
        default: "AI 文案暂不可用，使用本地文案。"
        }
        wordingFailure = message + (reason.diagnosticCode.map { "（\($0.rawValue)）" } ?? "")
    }

    private func resetWording() {
        generation = UUID()
        rewriteTask?.cancel(); rewriteTask = nil
        lastRequest = nil
        wording = result.level.message; usesAIWording = false; wordingFailure = nil
    }
}
