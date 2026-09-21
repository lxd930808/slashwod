#if os(iOS) || os(macOS)
import SwiftUI
import SlashWODCore

public struct MovementIdentityView: View {
    let movement: CatalogMovement
    public init(_ movement: CatalogMovement) { self.movement = movement }
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(movement.chineseName).font(.headline)
            Text(movement.englishName).font(.subheadline)
            Text(movement.category).font(.caption)
            Text(movement.variantNotes).font(.footnote)
            if let pending = movement.pendingMapping { Text(pending).font(.caption) }
            if let restriction = movement.recordingRestriction { ReviewNotice(restriction) }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

public struct MovementSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browse: MovementBrowse
    private let forAbility: Bool
    private let choose: (CatalogMovement) -> Void
    public init(catalog: MovementCatalog, forAbility: Bool = true, choose: @escaping (CatalogMovement) -> Void) {
        _browse = State(initialValue: MovementBrowse(catalog: catalog))
        self.forAbility = forAbility; self.choose = choose
    }
    public var body: some View {
        ReviewPage {
            Picker("动作分类", selection: $browse.category) {
                ForEach(MovementBrowseCategory.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.menu)
            Text("内置 128 条 · 先分清完整名称、器械与方式。含糊名称不会替你选择第一项。").font(.footnote)
            if browse.candidates.isEmpty {
                Text("没有找到匹配动作").font(.headline)
                Text("可更换中文名、英文名或别名，也可返回分类浏览。课表无法匹配的文字仍可保留并核对，不会删除课程内容。")
                Button("返回分类浏览") { browse.query = ""; browse.category = .all }
            }
            ForEach(browse.candidates, id: \.id) { movement in
                Button {
                    if !browse.query.isEmpty && browse.candidates.count > 1 { browse.choose(movement.id) }
                    else { dismiss(); choose(movement) }
                } label: {
                    ReviewCard { MovementIdentityView(movement) }
                }.disabled(forAbility && movement.recordingRestriction != nil)
            }
            Button("取消选择") { dismiss() }
        }
        .navigationTitle("选择内置动作")
        .searchable(text: $browse.query, prompt: "中文、英文或别名")
        .navigationDestination(isPresented: Binding(get: { browse.selected != nil }, set: { if !$0 { browse = clearedSelection } })) {
            if let selected = browse.selected {
                ReviewPage {
                    Text("你选择的是").font(.headline)
                    ReviewCard { MovementIdentityView(selected) }
                    Text("请核对完整名称与变式；不同动作的能力分别保存。确认保存前，不写入能力档案。")
                    Button("使用此动作") { dismiss(); choose(selected) }
                    Button("重新选择") { browse = clearedSelection }
                }.navigationTitle("核对所选动作")
            }
        }
    }
    private var clearedSelection: MovementBrowse {
        var value = browse
        value.query = browse.query
        return value
    }
}
#endif
