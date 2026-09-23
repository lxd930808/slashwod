import SlashWODCore
import SlashWODUI
import SwiftUI

/// 数据源只有 T02 的 TrainingPart.allCases，不能传入第四类或热身字段。
struct CaptureReviewView: View {
    @ObservedObject var model: CaptureCoordinator
    let report: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var movementPart: MovementSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveRow {
                Text(model.unsavedEdits.isEmpty ? "草稿已自动保存" : "有修改尚未保存")
                    .font(.caption).foregroundStyle(color(.textSecondary))
                Spacer()
                StatusBadge(state: .unconfirmed)
            }
            if !model.unsavedEdits.isEmpty {
                Button("重试保存修改") {
                    run { for (part, text) in model.unsavedEdits { try model.edit(part, text: text) } }
                }
            }
            Button(model.isAssociatingMovements ? "正在关联动作…" : "AI 关联动作") {
                run { try model.associateMovements() }
            }.disabled(model.isAssociatingMovements || !model.unsavedEdits.isEmpty)
                .frame(minHeight: 44)
            Text("AI 匹配仅作预填，请核对下面的动作名称；确认课表时一起确认。未匹配动作可手动关联，个人能力不会由 AI 猜测。")
                .font(.caption).foregroundStyle(color(.textSecondary))
            if let failure = model.failure { Text(failure).foregroundStyle(color(.attention)) }
            ForEach(model.review?.candidates.filter { !$0.resolved } ?? []) { group in
                VStack(alignment: .leading, spacing: 9) {
                    Label("需要你选择 · \(group.part.captureTitle)", systemImage: "exclamationmark.circle")
                        .font(.subheadline.bold())
                    Text("识别结果可能重复或存在冲突，已保留候选，未替你选值。")
                        .font(.footnote)
                    ForEach(group.sources, id: \.id) { source in
                        Button(source.text) { run { try model.resolve(group.id, sourceIDs: [source.id]) } }
                            .buttonStyle(AccessibleButtonStyle(bordered: true)).frame(minHeight: 44)
                    }
                    Button("并非重复，全部保留后编辑") {
                        run { try model.resolve(group.id, sourceIDs: Set(group.sources.map(\.id))) }
                    }.frame(minHeight: 44)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(!model.unsavedEdits.isEmpty)
                    .foregroundStyle(color(.attention))
                    .background(color(.attention).opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
            }
            ForEach(TrainingPart.allCases, id: \.self) { part in
                section(part)
            }
            Text("只保留这三个正式分类。图片中的热身安排不单独保留，需要的话可以自己写进对应分类。")
                .font(.caption).foregroundStyle(color(.textSecondary))
        }
        .sheet(item: $movementPart) { selection in
            MovementLinkSheet(model: model, part: selection.part)
        }
    }
    private func section(_ part: TrainingPart) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            AdaptiveRow(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(color(.accent)).frame(width: 4, height: 15)
                Text(part.captureTitle).font(.headline)
            }
            TextEditor(text: Binding(get: { model.unsavedEdits[part] ?? model.draft?.content[part].text ?? "" }, set: { text in
                run { try model.edit(part, text: text) }
            }))
            .font(.body).scrollContentBackground(.hidden)
            .frame(minHeight: part == .conditioning ? 100 : 140)
            .padding(8).background(color(.background).opacity(0.65), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(color(.unknown).opacity(0.20)))
            .accessibilityLabel(part.captureTitle).accessibilityIdentifier("capture.editor.\(part.rawValue)")
            if let section = model.draft?.content[part], !section.text.isEmpty {
                if section.unitStatus == .unspecified {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("单位未明确", systemImage: "exclamationmark.circle").font(.subheadline)
                        Text("请在对应重量后补上单位，或保留原文确认。")
                            .font(.caption)
                        AdaptiveRow {
                            unitMenu("kg", part: part, text: section.text)
                            unitMenu("lb", part: part, text: section.text)
                            Button("保留原文") { run { try model.edit(part, text: section.text, unitStatus: .unspecified) } }
                        }.buttonStyle(AccessibleButtonStyle(bordered: true)).frame(minHeight: 44).disabled(model.unsavedEdits[part] != nil)
                    }.padding(10).foregroundStyle(color(.attention))
                        .background(color(.attention).opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                }
                Menu("核对单位状态") {
                    Button("保留原文 · 单位未明确") { setStatus(.unspecified, part: part) }
                    Button("已逐项核对，单位在原文中明确") { setStatus(.explicitInText, part: part) }
                    Button("已核对，本部分不涉及重量单位") { setStatus(.notApplicable, part: part) }
                }.font(.caption).frame(minHeight: 44).disabled(model.unsavedEdits[part] != nil)
                Button("关联已核对动作（用于个人建议）") { movementPart = MovementSelection(part: part) }
                    .font(.caption).frame(minHeight: 44).disabled(model.unsavedEdits[part] != nil)
                ForEach(model.review?.subjects.filter { $0.part == part } ?? [], id: \.id) { subject in
                    VStack(alignment: .leading) {
                        Text("\(subject.original) → \(movementName(subject.movement))").font(.caption)
                        Button("移除此关联") { run { try model.unlinkMovement(subject.id) } }.font(.caption)
                    }
                }
                ForEach(Array((model.review?.movementSuggestions ?? []).filter { $0.part == part }.enumerated()), id: \.offset) { _, suggestion in
                    VStack(alignment: .leading) {
                        Text("动作待核对：\(suggestion.original)").font(.caption)
                        ForEach(suggestion.movementIDs, id: \.rawValue) { id in
                            Button(movementName(id)) { run { try model.linkMovement(id, part: part, original: suggestion.original) } }
                                .font(.caption).frame(minHeight: 44)
                        }
                        Text("不选候选也可确认课表；此行暂不作为个人建议依据。")
                            .font(.caption).foregroundStyle(color(.textSecondary))
                    }
                }
            }
            if part == .conditioning {
                Text("留空的分类确认后不会出现在训练内容中。")
                    .font(.caption).foregroundStyle(color(.textSecondary))
            }
        }.padding(15).background(color(.card), in: RoundedRectangle(cornerRadius: 20))
    }
    // 补单位必须由用户指定哪个数值，不能给整段所有数字默认为 kg。
    private func unitMenu(_ unit: String, part: TrainingPart, text: String) -> some View {
        Menu(unit) {
            ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { row in
                let line = String(row.element)
                if line.last?.isNumber == true {
                    Button("\(line) → \(unit)") {
                        var lines = text.components(separatedBy: "\n")
                        lines[row.offset] += " " + unit
                        run { try model.edit(part, text: lines.joined(separator: "\n"), unitStatus: .unspecified) }
                    }
                }
            }
            Text("其他位置请直接编辑原文，再核对单位状态。")
        }
    }
    private func setStatus(_ status: CourseUnitStatus, part: TrainingPart) {
        run { try model.edit(part, text: model.draft?.content[part].text ?? "", unitStatus: status) }
    }
    private func run(_ action: () throws -> Void) {
        do { try action() } catch { report("草稿修改未能保存，请重试；确认前需保存成功。") }
    }
    private func movementName(_ id: MovementID) -> String {
        (try? MovementCatalog().movement(id: id)?.chineseName) ?? id.rawValue
    }
    private func color(_ token: SlashWODColor) -> Color { token.color(for: scheme) }
}
private struct MovementSelection: Identifiable {
    let id = UUID()
    let part: TrainingPart
}
private struct MovementLinkSheet: View {
    @ObservedObject var model: CaptureCoordinator
    let part: TrainingPart
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var selectedLine = ""
    @State private var failure: String?
    private var lines: [String] { model.draft?.content[part].text.components(separatedBy: "\n").filter { !$0.isEmpty } ?? [] }
    var body: some View {
        NavigationStack {
            List {
                Section("选择要关联的原文") {
                    ForEach(Array(lines.enumerated()), id: \.offset) { row in
                        Button { selectedLine = row.element } label: {
                            AdaptiveRow { Text(row.element); if selectedLine == row.element { Image(systemName: "checkmark") } }
                        }
                    }
                }
                Section("手动选择或修正内置动作") {
                    if let catalog = try? MovementCatalog() {
                        NavigationLink("选择内置动作") {
                            MovementSelectionView(catalog: catalog, forAbility: false) { movement in
                                do {
                                    try model.linkMovement(movement.id, part: part, original: selectedLine)
                                    dismiss()
                                } catch { failure = "关联未保存，请重试。" }
                            }
                        }.disabled(selectedLine.isEmpty)
                    }
                    Text("找不到时可取消，保留课表原文。")
                }
                if let failure { Text(failure) }
            }
            .navigationTitle("核对动作关联")
        .toolbar(.hidden, for: .tabBar)
            .toolbar { Button("取消") { dismiss() } }
            .tint(SlashWODColor.accent.color(for: scheme))
        }
    }
}
