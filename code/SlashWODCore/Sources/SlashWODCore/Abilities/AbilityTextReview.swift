import Foundation

public struct AbilityTextDraft: Identifiable, Sendable {
    public let id: UUID
    public let quote: String
    public var movementID: MovementID?
    public var fields: AbilityFormPrefill
    public var selected: Bool
    /// 核对页必须明确展示此选择；补录日期不会自动选择为当前。
    public var makeCurrent = false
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
    public static func confirmedProfile(drafts: [AbilityTextDraft], original: AbilityProfile,
                                        catalog: MovementCatalog, enteredOn: CalendarDay) throws -> AbilityProfile {
        let selected = drafts.filter(\.selected)
        guard !selected.isEmpty else { throw ContractError.invalidValue("no ability selected") }
        var editor = try AbilityProfileEditor(profile: original, catalog: catalog)
        var currentKeys = Set<AbilityKey>()
        for draft in selected {
            let review = try draft.review(catalog: catalog, enteredOn: enteredOn)
            if draft.makeCurrent, !currentKeys.insert(review.record.key).inserted {
                throw ContractError.invalidValue("choose only one current record per target")
            }
            try editor.confirm(review, makeCurrent: draft.makeCurrent)
        }
        return editor.profile
    }
}
