import SwiftUI
import SlashWODCore
import SlashWODUI

struct AbilityEntryRoute: Identifiable {
    let id = UUID()
    let movement: CatalogMovement
    let record: AbilityRecord?
    let original: AbilityProfile
}

struct ManualAbilityView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    var category: MovementBrowseCategory = .all
    var route: AbilityEntryRoute?
    @State private var selected: CatalogMovement?
    @State private var choosing = false
    @State private var pending: Pending?
    @State private var saved = false
    @Environment(\.dismiss) private var dismiss

    private struct Pending: Identifiable {
        let id = UUID()
        let review: AbilityReview
        let original: AbilityProfile
    }

    var body: some View {
        if let movement = selected ?? route?.movement {
            let record = route?.record
            let day = record?.enteredOn ?? enteredOn
            AbilityCandidateForm(movement: movement, enteredOn: day,
                initial: record?.movement.id == movement.id ? record : nil,
                manualUnit: services.repository.snapshot().contents.displayPreferences.weightUnit,
                correction: record, requireSkillTier: record == nil,
                submitTitle: record == nil ? "核对成绩" : "核对修改",
                chooseMovement: { choosing = true }) { performance, date in
                    let original = route?.original ?? services.repository.snapshot().contents.abilities
                    let editor = try AbilityProfileEditor(profile: original, catalog: catalog)
                    let review = try editor.review(movementID: movement.id, performance: performance,
                        performedOn: date, enteredOn: day)
                    pending = Pending(review: review, original: original)
                }
                .id(movement.id)
                .sheet(isPresented: $choosing) {
                    NavigationStack {
                        MovementSelectionView(catalog: catalog) { selected = $0 }
                    }
                }
                .sheet(item: $pending, onDismiss: { if saved { dismiss() } }) { item in
                    AbilityConfirmation(catalog: catalog, old: record, new: item.review.record) { makeCurrent in
                        let updated = try AbilityMaintenance(repository: services.repository, catalog: catalog)
                            .save(expecting: item.original) { editor in
                                if let record {
                                    try editor.correct(recordID: record.id, using: item.review, makeCurrent: makeCurrent)
                                } else {
                                    try editor.confirm(item.review, makeCurrent: true)
                                }
                            }
                        services.coordinator.advice.abilitiesConfirmed(updated)
                        services.coordinator.refreshConfirmedEffects()
                        saved = true
                        pending = nil
                    }
                }
        } else {
            NavigationStack {
                MovementSelectionView(catalog: catalog, initialCategory: category, dismissOnSelection: false) {
                    selected = $0
                }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            }
        }
    }
}

private struct AbilityConfirmation: View {
    let catalog: MovementCatalog
    let old: AbilityRecord?
    let new: AbilityRecord
    let save: (Bool) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var makeCurrent = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ReviewPage {
                if let old { summary("原记录", old) }
                summary(old == nil ? "新成绩" : "修改后", new)
                if let old {
                    Text("只修正这一条，保留原录入日期。")
                    if old.key != new.key {
                        Text("如果原记录是当前能力，原项目将变为未设置。")
                        Toggle("设为新项目当前能力，替换该项目的当前选择", isOn: $makeCurrent)
                    }
                } else {
                    Text("保存后设为该项当前能力，原成绩保留在历史中。")
                }
                if failed { ReviewNotice("保存失败，原记录已保留。若档案已有变化，请重新打开核对。") }
            }
            .navigationTitle(old == nil ? "核对成绩" : "核对修改")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() }.accessibilityLabel("返回编辑") } }
            .safeAreaInset(edge: .bottom) {
                Button(old == nil ? "确认保存" : "确认纠错") {
                    do { try save(makeCurrent) } catch { failed = true }
                }.buttonStyle(DesignButtonStyle()).padding().background(.regularMaterial)
            }
        }
    }

    private func summary(_ title: String, _ record: AbilityRecord) -> some View {
        ReviewCard {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(catalog.movement(id: record.movement.id)?.chineseName ?? record.movement.id.rawValue).font(.headline)
            Text(ReviewText.performance(record.performance)).font(.title2.bold())
            Text(record.performedOn.map { "完成于 \(ReviewText.day($0))" } ?? "完成日期未填写")
            Text("录入于 \(ReviewText.day(record.enteredOn))").font(.caption).foregroundStyle(.secondary)
        }
    }
}
