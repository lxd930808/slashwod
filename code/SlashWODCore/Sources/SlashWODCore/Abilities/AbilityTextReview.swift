import Foundation

public struct AbilityTextDraft: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let quote: String
    public var movementID: MovementID?
    public var fields: AbilityFormPrefill
    public var selected: Bool
    /// 新增默认当前，核对页允许改为仅历史；确认前不写入档案。
    public var makeCurrent = true
    public init(candidate: AbilityTextCandidate, selected: Bool = false) {
        id = candidate.id; quote = candidate.quote; fields = candidate.fields
        movementID = candidate.movementIDs.count == 1 ? candidate.movementIDs[0] : nil
        self.selected = selected
    }
    public func review(catalog: MovementCatalog, enteredOn: CalendarDay) throws -> AbilityReview {
        guard let movementID, let movement = catalog.movement(id: movementID) else {
            throw ContractError.invalidValue("candidate movement requires confirmation")
        }
        return try fields.review(movement: movement, enteredOn: enteredOn, catalog: catalog)
    }
}

/// 先在临时值中校验整批，再由仓库一次提交，不能部分写入。
public enum AbilityTextReview {
    /// 同目标默认最后一项为当前；显式改选时优先保留指定项。
    /// 只调整已选且完整的当前候选，历史选择和未选项不被提升。
    public static func resolvingCurrentConflicts(drafts: [AbilityTextDraft], catalog: MovementCatalog,
                                                enteredOn: CalendarDay, preferredID: UUID? = nil) -> [AbilityTextDraft] {
        var result = drafts
        var keys = Set<AbilityKey>()
        var indices = Array(result.indices.reversed())
        if let preferredID, let preferred = result.firstIndex(where: { $0.id == preferredID }) {
            indices.removeAll { $0 == preferred }
            indices.insert(preferred, at: 0)
        }
        for index in indices where result[index].selected && result[index].makeCurrent {
            guard let review = try? result[index].review(catalog: catalog, enteredOn: enteredOn) else { continue }
            if !keys.insert(review.record.key).inserted { result[index].makeCurrent = false }
        }
        return result
    }

    public static func confirmedProfile(drafts: [AbilityTextDraft], original: AbilityProfile,
                                        catalog: MovementCatalog, enteredOn: CalendarDay) throws -> AbilityProfile {
        let selected = resolvingCurrentConflicts(drafts: drafts, catalog: catalog, enteredOn: enteredOn).filter(\.selected)
        guard !selected.isEmpty else { throw ContractError.invalidValue("no ability selected") }
        var editor = try AbilityProfileEditor(profile: original, catalog: catalog)
        for draft in selected {
            let review = try draft.review(catalog: catalog, enteredOn: enteredOn)
            try editor.confirm(review, makeCurrent: draft.makeCurrent)
        }
        return editor.profile
    }
}
