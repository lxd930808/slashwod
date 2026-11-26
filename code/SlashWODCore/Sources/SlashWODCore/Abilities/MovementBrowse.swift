import Foundation

public enum MovementBrowseCategory: String, CaseIterable, Sendable {
    case all = "全部", strength = "力量", skill = "技巧", aerobic = "有氧"
    public func includes(_ item: CatalogMovement) -> Bool {
        switch (self, item.capability) {
        case (.all, _), (.strength, .strength), (.skill, .skill), (.aerobic, .aerobic): true
        default: false
        }
    }
}

/// 搜索与分类变化只改变候选，不产生选中值；只有用户点选内置行才能选择。
public struct MovementBrowse: Sendable {
    public var query = "" { didSet { selected = nil } }
    public var category = MovementBrowseCategory.all { didSet { selected = nil } }
    public private(set) var selected: CatalogMovement?
    private var catalog: MovementCatalog
    public init(catalog: MovementCatalog) { self.catalog = catalog }
    public var candidates: [CatalogMovement] { catalog.search(query).filter(category.includes) }
    public mutating func choose(_ id: MovementID) {
        selected = candidates.first { $0.id == id }
    }

    public mutating func refresh(using catalog: MovementCatalog) {
        self.catalog = catalog
        if let id = selected?.id { choose(id) }
    }
}
