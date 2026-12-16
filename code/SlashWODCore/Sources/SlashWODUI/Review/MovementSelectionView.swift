#if os(iOS) || os(macOS)
import SwiftUI
import SlashWODCore

public struct MovementIdentityView: View {
    let movement: CatalogMovement
    public init(_ movement: CatalogMovement) { self.movement = movement }
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(movement.chineseName).font(.headline)
            if !movement.englishName.isEmpty && movement.englishName != movement.chineseName {
                Text(movement.englishName).font(.subheadline)
            }
            Text(movement.category).font(.caption)
            if movement.variantNotes != "—" && !movement.variantNotes.isEmpty {
                Text(movement.variantNotes).font(.footnote)
            }
            if let pending = movement.pendingMapping { Text(pending).font(.caption) }
            if let restriction = movement.recordingRestriction { ReviewNotice(restriction) }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

public struct MovementSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browse: MovementBrowse
    @State private var confirmedChoice: CatalogMovement?
    private let catalog: MovementCatalog
    private let dismissOnSelection: Bool
    private let forAbility: Bool
    private let choose: (CatalogMovement) -> Void
    public init(catalog: MovementCatalog, forAbility: Bool = true,
                initialCategory: MovementBrowseCategory = .all, dismissOnSelection: Bool = true,
                choose: @escaping (CatalogMovement) -> Void) {
        var selection = MovementBrowse(catalog: catalog)
        selection.category = initialCategory
        _browse = State(initialValue: selection)
        self.dismissOnSelection = dismissOnSelection
        self.catalog = catalog; self.forAbility = forAbility; self.choose = choose
    }
    public var body: some View {
        ReviewPage {
            if let selected = browse.selected {
                Text("你选择的是").font(.headline)
                ReviewCard { MovementIdentityView(selected) }
                Button("使用此动作") { finish(selected) }
                    .accessibilityHint("请核对完整名称与变式")
                Button("重新选择") { browse = clearedSelection }
            } else {
                Picker("动作分类", selection: $browse.category) {
                    ForEach(MovementBrowseCategory.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu)
                if browse.candidates.isEmpty {
                    Text("没有找到匹配动作").font(.headline)
                    Button("返回分类浏览") { browse.query = ""; browse.category = .all }
                }
                ForEach(browse.candidates, id: \.id) { movement in
                    Button {
                        if !browse.query.isEmpty && browse.candidates.count > 1 { browse.choose(movement.id) }
                        else { finish(movement) }
                    } label: {
                        ReviewCard { MovementIdentityView(movement) }
                    }.disabled(forAbility && movement.recordingRestriction != nil)
                }
            }
            Button("取消选择") { dismiss() }
        }
        .navigationTitle(browse.selected == nil ? "选择动作" : "核对所选动作")
        .searchable(text: $browse.query, prompt: "搜索中英文名或别名")
        .onChange(of: catalog.movements) { _, _ in browse.refresh(using: catalog) }
        .onDisappear {
            // 等选择器退出后再让调用方打开指标面板，避免两次导航相互抢占。
            if let confirmedChoice { self.confirmedChoice = nil; choose(confirmedChoice) }
        }
    }
    private func finish(_ movement: CatalogMovement) {
        guard dismissOnSelection else { choose(movement); return }
        confirmedChoice = movement
        dismiss()
    }
    private var clearedSelection: MovementBrowse {
        var value = browse
        value.query = browse.query
        return value
    }
}
#endif
