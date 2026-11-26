import Foundation

/// 核对页持有的候选值。只有经过目录和 T02 校验的成绩才能进入核对态。
/// 此值不是档案，也不是推荐输入；调用 confirm 才表示用户已经确认。
public struct AbilityReview: Sendable {
    public let record: AbilityRecord
    fileprivate init(record: AbilityRecord) { self.record = record }
}

/// 纯值维护逻辑；调用方将成功返回后的 profile 交给现有本地文档持久化。
/// 未确认输入不保存在 profile 内，也不会进入 currentRecordsForRecommendation。
public struct AbilityProfileEditor: Sendable {
    public private(set) var profile: AbilityProfile
    private var catalog: MovementCatalog

    public init(profile: AbilityProfile, catalog: MovementCatalog) throws {
        let catalog = profile.customMovements == catalog.customMovements
            ? catalog : try MovementCatalog(customMovements: profile.customMovements)
        for record in profile.records { try catalog.validate(record) }
        for selection in profile.selections {
            guard catalog.movement(id: selection.key.movement) != nil else {
                throw ContractError.invalidValue("unknown movement selection")
            }
        }
        self.profile = profile
        self.catalog = catalog
    }

    public init(catalog: MovementCatalog) throws {
        try self.init(profile: AbilityProfile(records: [], selections: [], deletedRecordIDs: [],
            customMovements: catalog.customMovements), catalog: catalog)
    }

    /// 将动作和可选首条当前成绩作为同一次档案变更，任一步校验失败时保留原档案。
    @discardableResult public mutating func createCustomMovement(
        chineseName: String, englishName: String, aliases: String, capability: MovementCapability,
        initialBest: AbilityPerformance?, enteredOn: CalendarDay
    ) throws -> MovementID {
        let chinese = chineseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let english = englishName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chinese.isEmpty || !english.isEmpty else {
            throw ContractError.invalidValue("custom movement requires a name")
        }
        var seenAliases: Set<String> = []
        let names = aliases.split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenAliases.insert($0.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX"))).inserted }
        let category: String
        switch capability {
        case .strength: category = "力量"
        case .skill: category = "技巧"
        case .aerobic: category = "有氧"
        }
        let id = MovementID(rawValue: UUID().uuidString.lowercased())
        let definition = CustomMovementDefinition(id: id, chineseName: chinese, englishName: english,
                                                   aliases: names, category: category, capability: capability)
        let definitions = profile.customMovements + [definition]
        let updated = try AbilityProfile(records: profile.records, selections: profile.selections,
                                         deletedRecordIDs: profile.deletedRecordIDs, customMovements: definitions)
        var editor = try AbilityProfileEditor(profile: updated, catalog: MovementCatalog(customMovements: definitions))
        if let initialBest {
            let review = try editor.review(movementID: id, performance: initialBest, performedOn: nil, enteredOn: enteredOn)
            try editor.confirm(review, makeCurrent: true)
        }
        self = editor
        return id
    }

    public func review(movementID: MovementID, performance: AbilityPerformance,
                       performedOn: CalendarDay?, enteredOn: CalendarDay) throws -> AbilityReview {
        guard let item = catalog.movement(id: movementID) else {
            throw ContractError.invalidValue("unknown movement")
        }
        let record = try AbilityRecord(id: AbilityRecordID(UUID()), movement: item.definition, performance: performance,
                                       performedOn: performedOn, enteredOn: enteredOn)
        try catalog.validate(record)
        return AbilityReview(record: record)
    }

    /// 手动或未来解析输入共用：单位没有默认值，缺单位在核对前明确报错。
    public func reviewStrength(movementID: MovementID, value: Decimal, unit: WeightUnit?,
                               repetitions: RepetitionCount, isOneRepMax: Bool,
                               performedOn: CalendarDay?, enteredOn: CalendarDay) throws -> AbilityReview {
        guard let unit else { throw ContractError.invalidValue("weight unit requires confirmation") }
        guard !isOneRepMax || repetitions.value == 1 else {
            throw ContractError.invalidValue("one rep max requires exactly one repetition")
        }
        let weight = try Weight(value: value, unit: unit)
        let strength: StrengthPerformance = isOneRepMax ? .oneRepMax(weight: weight) : .repetitions(weight: weight, count: repetitions)
        return try review(movementID: movementID, performance: .strength(strength), performedOn: performedOn, enteredOn: enteredOn)
    }

    /// 保存为历史还是当前必须由调用方明确传入；不根据完成日期、大小或新旧推断。
    public mutating func confirm(_ review: AbilityReview, makeCurrent: Bool) throws {
        let record = review.record
        try catalog.validate(record)
        guard !profile.records.contains(where: { $0.id == record.id }), !profile.deletedRecordIDs.contains(record.id) else {
            throw ContractError.invalidValue("duplicate or deleted ability confirmation")
        }
        let selections = makeCurrent ? selecting(record.id, for: record.key, in: profile.selections) : profile.selections
        profile = try AbilityProfile(records: profile.records + [record], selections: selections,
            deletedRecordIDs: profile.deletedRecordIDs, customMovements: profile.customMovements)
    }

    public func currentSelection(for key: AbilityKey) -> CurrentAbility {
        profile.selections.first { $0.key == key }?.current ?? .neverSet
    }

    public func currentRecord(for key: AbilityKey) -> AbilityRecord? {
        guard case .selected(let id) = currentSelection(for: key) else { return nil }
        return profile.records.first { $0.id == id }
    }

    /// 同组全部有效成绩（含当前）；显示层可凭当前 ID 标记，不自动排序为最好成绩。
    public func records(for key: AbilityKey) -> [AbilityRecord] { profile.records.filter { $0.key == key } }

    public var currentRecordsForRecommendation: [AbilityRecord] {
        profile.selections.compactMap { currentRecord(for: $0.key) }
    }

    public mutating func confirmCurrent(recordID: AbilityRecordID) throws {
        let record = try requireRecord(recordID)
        profile = try AbilityProfile(records: profile.records, selections: selecting(record.id, for: record.key, in: profile.selections),
                                     deletedRecordIDs: profile.deletedRecordIDs, customMovements: profile.customMovements)
    }

    /// 纠错原地替换、保留身份和录入日，不新增一条“能力下降”。
    /// 改变动作或目标时清空原组当前；新组是否替换当前需再次明确确认。
    public mutating func correct(recordID: AbilityRecordID, using review: AbilityReview, makeCurrent: Bool) throws {
        let original = try requireRecord(recordID)
        let corrected = try AbilityRecord(id: original.id, movement: review.record.movement, performance: review.record.performance,
                                          performedOn: review.record.performedOn, enteredOn: original.enteredOn)
        try catalog.validate(corrected)
        var selections = profile.selections
        if original.key != corrected.key {
            selections = clearing(original.id, in: selections)
        }
        if makeCurrent { selections = selecting(corrected.id, for: corrected.key, in: selections) }
        profile = try AbilityProfile(records: profile.records.map { $0.id == original.id ? corrected : $0 },
                                     selections: selections, deletedRecordIDs: profile.deletedRecordIDs,
                                     customMovements: profile.customMovements)
    }

    public mutating func delete(recordID: AbilityRecordID) throws {
        _ = try requireRecord(recordID)
        profile = try AbilityProfile(records: profile.records.filter { $0.id != recordID },
                                     selections: clearing(recordID, in: profile.selections),
                                     deletedRecordIDs: profile.deletedRecordIDs.union([recordID]),
                                     customMovements: profile.customMovements)
    }

    private func requireRecord(_ id: AbilityRecordID) throws -> AbilityRecord {
        guard let record = profile.records.first(where: { $0.id == id }) else {
            throw ContractError.invalidValue("ability record not found")
        }
        return record
    }

    private func selecting(_ id: AbilityRecordID, for key: AbilityKey, in selections: [AbilitySelection]) -> [AbilitySelection] {
        selections.filter { $0.key != key } + [AbilitySelection(key: key, current: .selected(id))]
    }

    private func clearing(_ id: AbilityRecordID, in selections: [AbilitySelection]) -> [AbilitySelection] {
        selections.map { $0.current == .selected(id) ? AbilitySelection(key: $0.key, current: .cleared) : $0 }
    }
}
