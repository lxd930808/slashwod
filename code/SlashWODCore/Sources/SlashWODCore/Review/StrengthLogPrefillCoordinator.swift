import Foundation
import Observation

/// Owns only editable drafts; never writes a record or uploads the ability profile.
@MainActor @Observable public final class StrengthLogPrefillCoordinator {
    public var rows: [StrengthLogDraftRow] { didSet { if !applying { edited = true } } }
    public private(set) var parsing = false
    public private(set) var failure: AIGatewayFailure?
    public private(set) var recognized: [StrengthLogDraftRow]?
    public private(set) var completed = false
    public let eligible: Bool
    private let input: StrengthLogParseInput
    private let profile: AbilityProfile
    private let gateway: (any AIGateway)?
    private var requestID: AIRequestID?
    private var generation: UUID?
    private var started = false
    private var edited = false
    private var applying = false

    public init(record: TrainingRecord, profile: AbilityProfile, catalog: MovementCatalog, gateway: (any AIGateway)?) {
        self.profile = profile; self.gateway = gateway
        input = StrengthLogParseInput(notes: record.notes.strengthAndSkill ?? "", section: record.startSnapshot.content.strengthAndSkill)
        eligible = record.strengthLog == nil && !input.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        rows = record.strengthLog?.entries.map(StrengthLogDraftRow.init(entry:))
            ?? ((try? LocalStrengthLogParser(catalog: catalog).parse(input.section, profile: profile)) ?? [])
    }
    public func appear(authorized: Bool) {
        guard !started else { return }
        started = true
        start(authorized: authorized)
    }
    public func start(authorized: Bool, notes: String? = nil) {
        let input = notes.map { StrengthLogParseInput(notes: $0, section: self.input.section) } ?? self.input
        guard (eligible || notes != nil), !input.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              authorized, !parsing, let gateway else { return }
        cancel(); failure = nil; completed = false; recognized = nil; parsing = true
        let token = UUID(); generation = token
        let id = gateway.parseStrengthLog(input) { [weak self] result in
            guard let self, self.generation == token else { return }
            self.generation = nil; self.requestID = nil; self.parsing = false
            do {
                switch result {
                case .success(let value):
                    let drafts = try value.map { try $0.draft(section: self.input.section, profile: self.profile) }
                    self.completed = true; self.recognized = drafts
                    if !self.edited { self.useRecognized() }
                case .failure(let reason): self.failure = reason
                }
            } catch { self.failure = .invalidResponse }
        }
        if generation == token { requestID = id }
    }
    public func useRecognized() {
        guard let recognized else { return }
        applying = true; rows = recognized; applying = false
        self.recognized = nil
    }
    public func cancel() {
        generation = nil; parsing = false; recognized = nil
        if let requestID { gateway?.cancel(requestID) }
        requestID = nil
    }
}
