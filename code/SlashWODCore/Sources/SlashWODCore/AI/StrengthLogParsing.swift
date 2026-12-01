import Foundation

/// Deliberately cannot encode a record/profile: only this section crosses the gateway.
public struct StrengthLogParseInput: Sendable {
    public let notes: String
    public let section: TrainingSection
    public init(notes: String, section: TrainingSection) { self.notes = notes; self.section = section }
}

public struct StrengthLogParseRequest: Encodable, Sendable {
    public let notes: String
    public let course: String
    public let defaultWeightUnit: WeightUnit?
    public let movements: [MovementOption]
    public struct MovementOption: Encodable, Sendable {
        public let id: String
        public let chineseName: String
        public let englishName: String
        public let aliases: [String]
    }
    public init(_ input: StrengthLogParseInput, aiEnabled: Bool, consent: AIConsent) throws {
        guard aiEnabled, consent.abilityParsing else { throw AIOutputError.notAuthorized }
        guard !input.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              input.notes.count <= 2000, input.section.text.count <= 20000 else {
            throw AIOutputError.invalid("strength input")
        }
        notes = input.notes; course = input.section.text; defaultWeightUnit = input.section.defaultWeightUnit
        movements = try MovementCatalog().movements.filter { $0.capability == .strength }.map {
            .init(id: $0.id.rawValue, chineseName: $0.chineseName, englishName: $0.englishName, aliases: $0.aliases)
        }
    }
}

public enum StrengthLogSource: String, Codable, Sendable {
    case notes, course
    public var label: String { self == .notes ? "来自补记" : "来自课表" }
}

public struct ParsedStrengthLogRow: Decodable, Sendable {
    public let movementIDs: [String]
    public let weight: Decimal?
    public let unit: WeightUnit?
    public let percent: Decimal?
    public let repetitions: Int?
    public let sets: Int?
    public let source: StrengthLogSource
    public let quote: String

    public func draft(section: TrainingSection, profile: AbilityProfile) throws -> StrengthLogDraftRow {
        let movement = movementIDs.count == 1 ? MovementID(rawValue: movementIDs[0]) : nil
        var amount = weight.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
        var resolvedUnit = weight == nil ? nil : (unit ?? section.defaultWeightUnit)
        var notice: String?
        if let percent {
            notice = "按百分比换算，请核对"
            if let movement, let reference = try OneRepMaxResolver.resolve(movement, profile: profile) {
                var value = reference.weight.value * percent / 100
                var rounded = Decimal()
                NSDecimalRound(&rounded, &value, 2, .plain)
                amount = NSDecimalNumber(decimal: rounded).stringValue; resolvedUnit = reference.weight.unit
            } else { notice = "缺少明确动作或 1RM，百分比重量待填写" }
        }
        return StrengthLogDraftRow(movement: movement, amount: amount, unit: resolvedUnit,
            repetitions: repetitions.map(String.init) ?? "", sets: sets.map(String.init) ?? "",
            notice: notice, source: source)
    }
}

public enum StrengthLogParseValidator {
    private struct Output: Decodable { let rows: [ParsedStrengthLogRow] }
    public static func validate(_ data: Data, request: StrengthLogParseRequest) throws -> [ParsedStrengthLogRow] {
        let root = try decodeAIObject(data)
        guard Set(root.keys) == ["rows"] else {
            throw AIOutputError.invalid("strength output keys", code: .jsonKeys)
        }
        guard let rows = root["rows"] as? [[String: Any]] else {
            throw AIOutputError.invalid("expected strength row objects", code: .jsonDecode)
        }
        guard rows.count <= 100 else {
            throw AIOutputError.invalid("too many strength rows", code: .strengthSchema)
        }
        guard rows.allSatisfy({ Set($0.keys) == ["movementIDs", "weight", "unit", "percent", "repetitions", "sets", "source", "quote"] }) else {
            throw AIOutputError.invalid("strength row keys", code: .jsonKeys)
        }
        let output = try decodeAI(Output.self, data: data)
        let allowed = Set(request.movements.map(\.id))
        // The model normalizes prose and numerals; the user checks meaning in the editable draft.
        for row in output.rows {
            let text = row.source == .notes ? request.notes : request.course
            guard !row.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.contains(row.quote),
                  Set(row.movementIDs).count == row.movementIDs.count,
                  Set(row.movementIDs).isSubset(of: allowed),
                  [row.weight, row.percent].compactMap({ $0 }).allSatisfy({ !$0.isNaN && $0 > 0 && $0 <= 100000 }),
                  [row.repetitions, row.sets].compactMap({ $0 }).allSatisfy({ $0 > 0 && $0 <= 10000 }),
                  !(row.weight != nil && row.percent != nil), row.unit == nil || row.weight != nil else {
                throw AIOutputError.invalid("strength values or source", code: .strengthSchema)
            }
        }
        return output.rows
    }
}
