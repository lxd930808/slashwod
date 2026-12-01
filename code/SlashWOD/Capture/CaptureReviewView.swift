import SlashWODCore
import SlashWODUI
import SwiftUI

/// 阶段与三分类共用自动保存的草稿。
struct CaptureReviewView: View {
    @ObservedObject var model: CaptureCoordinator
    let report: (String) -> Void
    let weightUnit: WeightUnit
    let catalog: MovementCatalog
    let canUseAI: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var showCategories = false
    @State private var movementPart: MovementSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveRow {
                Text(model.unsavedEdits.isEmpty && model.unsavedStages == nil ? "草稿已自动保存" : "有修改尚未保存")
                    .font(.caption).foregroundStyle(color(.textSecondary))
                Spacer()
                StatusBadge(state: .unconfirmed)
            }
            if model.unsavedStages != nil {
                Button("重试保存阶段") { run { try model.retryStageEdits() } }
            }
            if !model.unsavedEdits.isEmpty {
                Button("重试保存修改") {
                    run { for (part, text) in model.unsavedEdits { try model.edit(part, text: text) } }
                }
            }
            if canUseAI {
                Button(model.isAssociatingMovements ? "正在关联动作…" : "AI 关联动作") {
                    run { try model.associateMovements() }
                }.disabled(model.isAssociatingMovements || !model.unsavedEdits.isEmpty || model.unsavedStages != nil)
                    .frame(minHeight: 44)
            }
            if let fallback = model.review?.parseFallback {
                ReviewNotice(fallback.notice(images: model.review?.reviewedUsingLocalOCR == true, code: model.review?.parseDiagnosticCode))
                if model.review?.reviewedUsingLocalOCR == true {
                    Text("核对后即可确认开练。原图暂存在草稿中，联网后也可重新解析。").font(.caption).foregroundStyle(color(.textSecondary))
                }
            } else if model.review?.reviewedUsingLocalOCR == true {
                ReviewNotice("已使用本机离线 OCR，核对白板后即可确认开练。")
            } else if model.review?.reviewedUsingVision == true {
                Label("DeepSeek 视觉模型直读 · 请核对白板", systemImage: "viewfinder")
                    .font(.caption.bold()).foregroundStyle(color(.confirmed))
            } else if model.review?.subjects.isEmpty == false {
                Text("已关联动作，请核对。").font(.caption).foregroundStyle(color(.textSecondary))
            }
            Text("未标单位的重量按 \(weightUnit.rawValue) 理解，与设置中的“重量显示单位”一致；原文写明 kg 或 lb 的以原文为准。")
                .font(.caption).foregroundStyle(color(.textSecondary))
            if let failure = model.failure { Text(failure).foregroundStyle(color(.attention)) }
            ForEach(model.review?.candidates.filter { !$0.dismissedByManualEdit } ?? []) { group in
                VStack(alignment: .leading, spacing: 9) {
                    Label("发现识别差异 · \(group.part.captureTitle)", systemImage: "exclamationmark.circle")
                        .font(.subheadline.bold())
                    Text("已默认填入推荐项，可直接确认，也可点选切换或全部保留。")
                        .font(.footnote)
                    ForEach(group.sources, id: \.id) { source in
                        let selected = group.selectedSourceIDs.contains(source.id)
                        Button {
                            run { try model.resolve(group.id, sourceIDs: [source.id]) }
                        } label: {
                            Label(source.text, systemImage: selected ? "checkmark.circle.fill" : "circle")
                        }
                        .buttonStyle(AccessibleButtonStyle(bordered: true)).frame(minHeight: 44)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    Button("并非重复，全部保留后编辑") {
                        run { try model.resolve(group.id, sourceIDs: Set(group.sources.map(\.id))) }
                    }.frame(minHeight: 44)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(!model.unsavedEdits.isEmpty || model.unsavedStages != nil)
                    .foregroundStyle(color(.attention))
                    .background(color(.attention).opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
            }
            stageEditor
            DisclosureGroup("按三分类编辑与关联动作", isExpanded: $showCategories) {
                VStack(spacing: 12) {
                    ForEach(TrainingPart.allCases, id: \.self) { part in section(part) }
                }.padding(.top, 8).disabled(model.unsavedStages != nil)
            }
        }
        .onAppear {
            showCategories = model.review?.supplementalParsedText.isEmpty == false || model.editableStages.isEmpty
        }
        .sheet(item: $movementPart) { selection in
            MovementLinkSheet(model: model, part: selection.part, catalog: catalog)
        }
    }
    private var stageEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("训练阶段").font(.headline)
            ForEach(Array(model.editableStages.enumerated()), id: \.element.id) { index, stage in
                stageCard(stage, index: index)
            }
            Menu {
                ForEach(TrainingPart.allCases, id: \.self) { part in
                    Button("新增" + part.captureTitle) { run { try model.addStage(part: part) } }
                }
                Button("新增热身参考") { run { try model.addStage(part: .wod, isWarmup: true) } }
            } label: {
                Label("新增阶段", systemImage: "plus.circle").frame(minHeight: 44)
            }
        }.disabled(!model.unsavedEdits.isEmpty)
    }

    private func stageCard(_ stage: WorkoutStage, index: Int) -> some View {
        ReviewCard {
            AdaptiveRow {
                TextField("阶段名称", text: Binding(get: { stage.title }, set: { title in
                    run { try model.editStage(stage.id, title: title) }
                })).font(.headline).accessibilityLabel("阶段名称")
                if stage.isWarmup {
                    stageBadge("热身参考")
                } else if let timer = stage.timer {
                    stageBadge(timer.todayLabel)
                }
                Menu {
                    Button("上移", systemImage: "arrow.up") { run { try model.moveStage(stage.id, by: -1) } }
                        .disabled(index == 0)
                    Button("下移", systemImage: "arrow.down") { run { try model.moveStage(stage.id, by: 1) } }
                        .disabled(index == model.editableStages.count - 1)
                    if stage.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("移除空阶段", systemImage: "trash", role: .destructive) {
                            run { try model.removeEmptyStage(stage.id) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                }.accessibilityLabel("编排阶段")
            }
            TextEditor(text: Binding(get: { stage.text }, set: { text in
                run { try model.editStage(stage.id, text: text) }
            }))
            .scrollContentBackground(.hidden).frame(minHeight: 90).padding(6)
            .background(color(.background), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityLabel("阶段要求")
            Toggle("仅作热身参考", isOn: Binding(get: { stage.isWarmup }, set: { value in
                run { try model.editStage(stage.id, isWarmup: value) }
            })).font(.subheadline)
        }
    }

    private func stageBadge(_ text: String) -> some View {
        Text(text).font(.caption.bold()).foregroundStyle(color(.accent))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color(.accent).opacity(0.10), in: Capsule())
    }

    private func section(_ part: TrainingPart) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            AdaptiveRow(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(color(.accent)).frame(width: 4, height: 15)
                Text(part.captureTitle).font(.headline)
            }
            if let extra = model.review?.supplementalParsedText[part], !extra.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已保留原待练\(part.captureTitle)，本次图片还识别到同分类内容")
                        .font(.footnote).foregroundStyle(color(.attention))
                    Text(extra).font(.footnote).foregroundStyle(color(.textSecondary))
                    AdaptiveRow {
                        Button("追加本次识别内容") {
                            run { try model.applySupplementalParsedText(part, replacing: false) }
                        }
                        Button("用本次识别替换") {
                            run { try model.applySupplementalParsedText(part, replacing: true) }
                        }
                    }.buttonStyle(AccessibleButtonStyle(bordered: true)).frame(minHeight: 44)
                }.disabled(!model.unsavedEdits.isEmpty)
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
                Button("关联已核对动作（用于个人建议）") { movementPart = MovementSelection(part: part) }
                    .font(.caption).frame(minHeight: 44).disabled(model.unsavedEdits[part] != nil)
                ForEach(model.review?.subjects.filter { $0.part == part } ?? [], id: \.id) { subject in
                    VStack(alignment: .leading) {
                        Text("\(subject.original) → \(movementName(subject.movement))").font(.caption)
                        Button("移除此关联") { run { try model.unlinkMovement(subject.id) } }.font(.caption)
                    }
                }
                ForEach(Array(movementSuggestions(for: part, text: section.text).enumerated()), id: \.offset) { _, suggestion in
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
    private func movementSuggestions(for part: TrainingPart, text: String) -> [MovementSuggestion] {
        let remote = (model.review?.movementSuggestions ?? []).filter { $0.part == part }
        guard model.unsavedEdits[part] == nil else { return remote }
        let subjects = (model.review?.subjects ?? []).filter { $0.part == part }
        var suggestions = remote
        for line in text.components(separatedBy: "\n") where !line.isEmpty {
            let ids = catalog.customMatches(in: line).map(\.id).filter { id in
                !subjects.contains { $0.original == line && $0.movement == id }
            }
            guard !ids.isEmpty else { continue }
            if let index = suggestions.firstIndex(where: { $0.original == line }) {
                let existing = suggestions[index].movementIDs
                suggestions[index] = MovementSuggestion(part: part, original: line,
                    movementIDs: existing + ids.filter { !existing.contains($0) })
            } else {
                suggestions.append(MovementSuggestion(part: part, original: line, movementIDs: ids))
            }
        }
        return suggestions
    }
    private func run(_ action: () throws -> Void) {
        do { try action() } catch { report("草稿修改未能保存，请重试；确认前需保存成功。") }
    }
    private func movementName(_ id: MovementID) -> String {
        catalog.movement(id: id)?.chineseName ?? id.rawValue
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
    let catalog: MovementCatalog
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
                Section("手动选择或修正动作") {
                    NavigationLink("选择动作") {
                        MovementSelectionView(catalog: catalog, forAbility: false) { movement in
                            do {
                                try model.linkMovement(movement.id, part: part, original: selectedLine)
                                dismiss()
                            } catch { failure = "关联未保存，请重试。" }
                        }
                    }.disabled(selectedLine.isEmpty)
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
