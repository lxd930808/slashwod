import Foundation

/// 来源及产品字段映射；来源编号不充当运行时主键，名称修改不得重新分配 id。
public struct CatalogMovement: Decodable, Equatable, Sendable {
    public let sourceNumber: String
    public let id: MovementID
    public let chineseName: String
    public let englishName: String
    public let sourceURL: URL
    public let category: String
    public let isSupplement: Bool
    public let variantNotes: String
    public let aliases: [String]
    public let capability: MovementCapability
    public let pendingMapping: String?
    public let recordingRestriction: String?

    public var definition: MovementDefinition { MovementDefinition(id: id, capability: capability) }
    public var isCustom: Bool { sourceURL.scheme == "slashwod" }

    fileprivate init(custom definition: CustomMovementDefinition) {
        sourceNumber = definition.id.rawValue
        id = definition.id
        chineseName = definition.chineseName.isEmpty ? definition.englishName : definition.chineseName
        englishName = definition.englishName
        sourceURL = URL(string: "slashwod://custom-movement")!
        category = definition.category
        isSupplement = false
        variantNotes = ""
        aliases = (definition.aliases + [chineseName, englishName])
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        capability = definition.capability
        pendingMapping = nil
        recordingRestriction = nil
    }
}

public struct MovementCatalog: Sendable {
    public let movements: [CatalogMovement]
    let customMovements: [CustomMovementDefinition]

    public init(customMovements: [CustomMovementDefinition] = []) throws {
        let builtIn = try Self.builtInMovements.get()
        let ids = Set(customMovements.map(\.id))
        guard ids.count == customMovements.count, ids.isDisjoint(with: builtIn.map(\.id)),
              !ids.contains(MovementID(rawValue: "")) else {
            throw ContractError.invalidValue("empty or conflicting custom movement identity")
        }
        self.customMovements = customMovements
        movements = builtIn + customMovements.map(CatalogMovement.init(custom:))
    }

    /// Swift 的静态初始化只执行一次；成功目录及加载失败都保留，调用方仍通过 init 抛错。
    private static let builtInMovements: Result<[CatalogMovement], any Error> = Result {
        #if SWIFT_PACKAGE
        guard let url = Bundle.module.url(forResource: "movements", withExtension: "json") else {
            throw ContractError.invalidValue("missing built-in movement catalog")
        }
        let movements = try JSONDecoder().decode([CatalogMovement].self, from: Data(contentsOf: url))
        guard movements.count == 128, Set(movements.map(\.id)).count == movements.count,
              Set(movements.map(\.sourceNumber)).count == movements.count else {
            throw ContractError.invalidValue("invalid built-in movement catalog")
        }
        return movements
        #else
        // 独立契约编译探针没有资源包；实际应用必须链接 Swift Package，禁止静默加载空库。
        throw ContractError.invalidValue("movement catalog requires Swift Package resources")
        #endif
    }

    public func movement(id: MovementID) -> CatalogMovement? { movements.first { $0.id == id } }
    public func movement(sourceNumber: String) -> CatalogMovement? {
        movements.first { $0.sourceNumber == sourceNumber }
    }

    /// 精确别名优先；始终返回候选数组，绝不自动将泛称指定为某个变式。
    public func search(_ query: String) -> [CatalogMovement] {
        let query = normalized(query)
        guard !query.isEmpty else { return movements }
        let exact = movements.filter { $0.aliases.contains { normalized($0) == query } }
        if !exact.isEmpty { return exact }
        return movements.filter {
            normalized($0.sourceNumber).contains(query) || $0.aliases.contains { normalized($0).contains(query) }
        }
    }

    /// 白板原文中的自建名称仅作本机候选。拉丁缩写须有字词边界，避免把例如 SB 匹配到其他缩写内。
    public func customMatches(in whiteboardLine: String) -> [CatalogMovement] {
        guard !customMovements.isEmpty else { return [] }
        return matchingMovements(in: whiteboardLine, from: movements.filter(\.isCustom))
    }

    /// Link only an unambiguous movement with an existing personal record.
    func knownMovement(in whiteboardLine: String, among ids: Set<MovementID>) -> CatalogMovement? {
        let matches = matchingMovements(in: whiteboardLine, from: movements.filter { ids.contains($0.id) })
        return matches.count == 1 ? matches.first : nil
    }

    private func matchingMovements(in whiteboardLine: String, from candidates: [CatalogMovement]) -> [CatalogMovement] {
        let line = normalized(whiteboardLine).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let word = #"[\p{Latin}\p{Nd}]"#
        return candidates.filter { movement in
            movement.aliases.contains { alias in
                let name = normalized(alias).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !name.isEmpty else { return false }
                let first = name.prefix(1).range(of: word, options: .regularExpression) != nil
                let last = name.suffix(1).range(of: word, options: .regularExpression) != nil
                let pattern = (first ? "(?<!\(word))" : "") + NSRegularExpression.escapedPattern(for: name)
                    + (last ? "(?!\(word))" : "")
                return line.range(of: pattern, options: .regularExpression) != nil
            }
        }
    }

    private func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func validate(_ record: AbilityRecord) throws {
        guard let item = movement(id: record.movement.id), item.definition == record.movement else {
            throw ContractError.invalidValue("ability must use the exact catalog movement definition")
        }
        guard item.recordingRestriction == nil else {
            throw ContractError.invalidValue("movement requires clarification before recording")
        }
    }
}
