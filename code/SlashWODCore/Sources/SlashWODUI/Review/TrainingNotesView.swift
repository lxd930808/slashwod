#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

/// 仅 iPhone 的组合根提供入口；Watch 不装配此编辑器。
public struct TrainingNotesView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var editor: TrainingNotesEditor
    private let catalog: MovementCatalog
    private let enteredOn: CalendarDay
    private let onAbilitiesConfirmed: () -> Void
    @State private var strength: String
    @State private var wod: String
    @State private var conditioning: String
    @State private var wantsAbilities = false
    @State private var failure: String?

    public init(record: TrainingRecord, repository: any TrainingReviewRepository, catalog: MovementCatalog,
                enteredOn: CalendarDay, onAbilitiesConfirmed: @escaping () -> Void) {
        _editor = StateObject(wrappedValue: TrainingNotesEditor(record: record, repository: repository, catalog: catalog))
        self.catalog = catalog; self.enteredOn = enteredOn; self.onAbilitiesConfirmed = onAbilitiesConfirmed
        _strength = State(initialValue: record.notes.strengthAndSkill ?? "")
        _wod = State(initialValue: record.notes.wod ?? "")
        _conditioning = State(initialValue: record.notes.conditioning ?? "")
    }
    public var body: some View {
        NavigationStack {
            ReviewPage {
                Text("按部分写下实际做了什么，可以跳过或之后再补。补记与场馆内容、个人建议分开保存。").font(.footnote)
                ForEach(TrainingPart.allCases, id: \.self) { part in
                    if !editor.record.startSnapshot.content[part].text.isEmpty || !binding(part).wrappedValue.isEmpty {
                        ReviewCard {
                            Text(ReviewText.part(part)).font(.headline)
                            Text("原安排：\(editor.record.startSnapshot.content[part].text)").font(.caption)
                            TextField("可留空", text: binding(part), axis: .vertical).lineLimit(3...8)
                                .textFieldStyle(.roundedBorder).accessibilityLabel("\(ReviewText.part(part))实际完成补记")
                        }
                    }
                }
                ReviewCard {
                    Toggle("用于更新能力档案", isOn: $wantsAbilities)
                    Text("下一步核对要更新的能力项目，确认后才写入档案。只保存补记不会改变能力。").font(.caption)
                }
                if let failure { ReviewNotice(failure) }
                if wantsAbilities {
                    Button("保存补记并核对能力") { save(reviewAbilities: true) }.buttonStyle(AccessibleButtonStyle(bordered: true)).frame(minHeight: 44)
                }
                Button("只保存补记") { save(reviewAbilities: false) }.buttonStyle(AccessibleButtonStyle(bordered: true)).frame(minHeight: 44)
                Button("跳过") { dismiss() }.frame(minHeight: 44)
            }
            .navigationTitle("补记实际完成")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .navigationDestination(isPresented: Binding(get: { editor.isReviewingAbilities }, set: { if !$0 { editor.cancelAbilityReview() } })) {
                NotesAbilityReviewView(editor: editor, catalog: catalog, enteredOn: enteredOn) {
                    onAbilitiesConfirmed(); dismiss()
                } skip: { dismiss() }
            }
        }
    }
    private func binding(_ part: TrainingPart) -> Binding<String> {
        switch part { case .strengthAndSkill: $strength; case .wod: $wod; case .conditioning: $conditioning }
    }
    private func save(reviewAbilities: Bool) {
        do {
            try editor.saveNotes(TrainingNotes(strengthAndSkill: strength, wod: wod, conditioning: conditioning))
            failure = nil
            if reviewAbilities { editor.beginAbilityReview() } else { dismiss() }
        } catch { failure = "补记未保存，请重试；若记录已在别处修改，请重新打开核对。当前文字仍保留。" }
    }
}

private struct NotesAbilityReviewView: View {
    @ObservedObject var editor: TrainingNotesEditor
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    let confirmed: () -> Void
    let skip: () -> Void
    @State private var selected = Set<AbilityRecordID>()
    @State private var editingMovement: MovementSelection?
    @State private var failure: String?

    var body: some View {
        ReviewPage {
            Text("补记已保存。根据补记选择内置动作并填写要更新的指标，核对确认前不会写入档案。").font(.footnote)
            ReviewCard {
                ForEach(TrainingPart.allCases, id: \.self) { part in
                    if let text = ReviewText.notes(editor.record.notes, part: part), !text.isEmpty {
                        Text("\(ReviewText.part(part))：\(text)")
                    }
                }
            }
            NavigationLink("选择要更新的能力项目") {
                MovementSelectionView(catalog: catalog) { movement in editingMovement = MovementSelection(movement: movement) }
            }.frame(minHeight: 44)
            ForEach(editor.candidates, id: \.record.id) { review in
                ReviewCard {
                    Toggle(catalog.movement(id: review.record.movement.id)?.chineseName ?? review.record.movement.id.rawValue,
                        isOn: Binding(get: { selected.contains(review.record.id) }, set: { enabled in
                            if enabled { selected.insert(review.record.id) } else { selected.remove(review.record.id) }
                        }))
                    Text(ReviewText.performance(review.record.performance))
                    if let current = try? editor.currentRecord(for: review) {
                        Text("当前能力：\(ReviewText.performance(current.performance))").font(.footnote)
                        Text("录入日期：\(ReviewText.day(current.enteredOn))").font(.caption)
                    } else { Text("当前能力：未设置").font(.footnote) }
                    Text("确认后旧值和日期保留在能力历史中。").font(.caption)
                    Button("修改指标") {
                        if let movement = catalog.movement(id: review.record.movement.id) { editingMovement = MovementSelection(movement: movement, initial: review.record) }
                    }.frame(minHeight: 44)
                }
            }
            Text("之后修改补记不会再改变能力档案；能力误录需在能力档案单独更正。普通完成记录不会自动标记为极限。").font(.footnote)
            if let failure { ReviewNotice(failure) }
            Button("确认更新 \(selected.intersection(Set(editor.candidates.map { $0.record.id })).count) 项能力") {
                do {
                    try editor.confirmAbilities(selected: selected.intersection(Set(editor.candidates.map { $0.record.id })))
                    confirmed()
                } catch { failure = "能力未更新，请重试。若档案已变化，请返回重新核对；已保存的补记不受影响。" }
            }.buttonStyle(AccessibleButtonStyle(bordered: true)).disabled(selected.isDisjoint(with: editor.candidates.map { $0.record.id }))
                .frame(minHeight: 44)
            Button("暂不更新") { editor.cancelAbilityReview(); skip() }.frame(minHeight: 44)
        }
        .navigationTitle("核对要更新的能力")
        .sheet(item: $editingMovement) { selection in
            AbilityCandidateForm(movement: selection.movement, enteredOn: enteredOn, initial: selection.initial) { performance, performedOn in
                try editor.addCandidate(movement: selection.movement.id, performance: performance, performedOn: performedOn, enteredOn: enteredOn, replacing: selection.initial?.id)
                if let candidate = editor.candidates.last { selected.insert(candidate.record.id) }
            }
        }
    }
}

private struct MovementSelection: Identifiable {
    var id: MovementID { movement.id }
    let movement: CatalogMovement
    var initial: AbilityRecord? = nil
}

private struct MovementSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    let catalog: MovementCatalog
    let choose: (CatalogMovement) -> Void
    @State private var search = ""
    var body: some View {
        ReviewPage {
            ForEach(catalog.search(search), id: \.id) { movement in
                Button {
                    dismiss(); choose(movement)
                } label: {
                    ReviewCard {
                        Text(movement.chineseName)
                        Text(movement.englishName).font(.caption)
                        if let restriction = movement.recordingRestriction { Text(restriction).font(.caption) }
                    }
                }.disabled(movement.recordingRestriction != nil)
            }
        }.navigationTitle("选择内置动作").searchable(text: $search)
    }
}

#endif
