import Foundation

/// 页面保存边界：复用 T13 编辑器，先原子落盘，再通知建议刷新。
@MainActor public struct AbilityMaintenance {
    private let repository: any TrainingReviewRepository
    private let catalog: MovementCatalog
    public init(repository: any TrainingReviewRepository, catalog: MovementCatalog) {
        self.repository = repository; self.catalog = catalog
    }
    @discardableResult public func save(expecting original: AbilityProfile,
        edit: (inout AbilityProfileEditor) throws -> Void) throws -> AbilityProfile {
        var editor = try AbilityProfileEditor(profile: original, catalog: catalog)
        try edit(&editor)
        try repository.saveConfirmedAbilities(editor.profile, expecting: original)
        return editor.profile
    }
}
