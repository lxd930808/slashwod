import SwiftUI
import SlashWODCore
import SlashWODUI

struct AbilityMaintenanceView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    @State private var editing: EditRoute?
    @State private var correctionMovement: CatalogMovement?
    @State private var choosingCorrectionMovement = false
    @State private var pending: PendingEdit?
    @State private var deleting: AbilityRecord?
    @State private var selecting: AbilityRecord?
    @State private var actionOriginal: AbilityProfile?
    @State private var failure: String?
    @State private var makeCurrent = false
    private var profile: AbilityProfile { services.repository.snapshot().contents.abilities }
    private var keys: [AbilityKey] {
        var result = profile.selections.map(\.key)
        for record in profile.records where !result.contains(record.key) { result.append(record.key) }
        return result
    }
    var body: some View {
        ReviewPage {
            NavigationLink("填写新的能力变化") {
                ManualAbilityView(services: services, catalog: catalog, enteredOn: enteredOn)
            }
            Text("真实能力变化请填写新记录；误录请纠错，不会新增一条能力下降历史。").font(.footnote)
            if keys.isEmpty { Text("尚未设置能力") }
            ForEach(keys, id: \.self) { key in
                ReviewCard {
                    Text(catalog.movement(id: key.movement)?.chineseName ?? key.movement.rawValue).font(.title2.bold())
                    Text(target(key.target)).font(.headline)
                    let current = profile.selections.first { $0.key == key }?.current ?? .neverSet
                    if case .selected = current {} else { Text("当前能力：未设置").accessibilityIdentifier("AbilityDetail.unset") }
                    ForEach(profile.records.filter { $0.key == key }, id: \.id) { record in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(current == .selected(record.id) ? "当前能力" : "历史记录").font(.headline)
                            performance(record)
                            Text("录入于 \(ReviewText.day(record.enteredOn))").font(.caption)
                            Text(record.performedOn.map { "完成于 \(ReviewText.day($0))" } ?? "完成日期不详").font(.caption)
                            Button("纠正误录") {
                                correctionMovement = catalog.movement(id: record.movement.id)
                                choosingCorrectionMovement = false
                                editing = EditRoute(record: record, original: profile)
                            }
                            if current != .selected(record.id) {
                                Button("设为当前") { actionOriginal = profile; selecting = record }
                            }
                            Button("删除记录", role: .destructive) { actionOriginal = profile; deleting = record }
                        }.padding(.vertical, 8)
                    }
                }
            }
            if let pending {
                ReviewCard {
                    Text("核对纠错：\(ReviewText.performance(pending.review.record.performance))")
                    Text("原记录会被修正，保留录入日，不新增历史。")
                    if pending.record.key != pending.review.record.key {
                        Toggle("设为新项目当前能力（替换该项目的当前选择）", isOn: $makeCurrent)
                        Text("原项目的当前选择会清空，不自动回退历史。").font(.caption)
                    }
                    Button("确认纠错") {
                        save(pending.original) { try $0.correct(recordID: pending.record.id, using: pending.review, makeCurrent: makeCurrent) }
                    }
                    Button("取消纠错") { self.pending = nil }
                }
            }
            if let failure { ReviewNotice(failure) }
        }.navigationTitle("能力档案").accessibilityIdentifier("AbilityDetail")
        .sheet(item: $editing) { route in
            if choosingCorrectionMovement {
                NavigationStack {
                    MovementSelectionView(catalog: catalog) { selected in
                        correctionMovement = selected; choosingCorrectionMovement = false
                    }
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("返回指标") { choosingCorrectionMovement = false }
                    } }
                }
            } else if let movement = correctionMovement {
                AbilityCandidateForm(movement: movement, enteredOn: route.record.enteredOn,
                    initial: movement.id == route.record.movement.id ? route.record : nil,
                    chooseMovement: { choosingCorrectionMovement = true }) { performance, date in
                    let editor = try AbilityProfileEditor(profile: route.original, catalog: catalog)
                    let review = try editor.review(movementID: movement.id, performance: performance, performedOn: date, enteredOn: route.record.enteredOn)
                    makeCurrent = false
                    pending = PendingEdit(record: route.record, original: route.original, review: review)
                }
            }
        }
        .confirmationDialog("删除这条记录？删除当前后显示未设置，不会自动改用历史。", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let record = deleting, let original = actionOriginal {
                Button("确认删除", role: .destructive) { save(original) { try $0.delete(recordID: record.id) }; deleting = nil }
            }
            Button("取消", role: .cancel) { deleting = nil }
        }
        .confirmationDialog("确认以此历史记录作为当前能力？", isPresented: Binding(get: { selecting != nil }, set: { if !$0 { selecting = nil } }), titleVisibility: .visible) {
            if let record = selecting, let original = actionOriginal {
                Button("确认设为当前") { save(original) { try $0.confirmCurrent(recordID: record.id) }; selecting = nil }
            }
            Button("取消", role: .cancel) { selecting = nil }
        }
    }
    private func save(_ original: AbilityProfile, edit: (inout AbilityProfileEditor) throws -> Void) {
        do {
            let updated = try AbilityMaintenance(repository: services.repository, catalog: catalog).save(expecting: original, edit: edit)
            services.coordinator.advice.abilitiesConfirmed(updated)
            services.coordinator.refreshConfirmedEffects()
            pending = nil; failure = nil
        } catch { failure = "能力未能保存，或档案已变化。请重新打开核对；原记录仍保留。" }
    }
    @ViewBuilder private func performance(_ record: AbilityRecord) -> some View {
        if case .strength(let value) = record.performance {
            let weight = switch value { case .oneRepMax(let weight), .repetitions(let weight, _): weight }
            if let display = try? WeightDisplay.display(weight, preferences: services.repository.snapshot().contents.displayPreferences) {
                Text("\(ReviewText.decimal(display.value)) \(display.unit.rawValue)")
            }
            Text("原始记录：\(ReviewText.performance(record.performance))")
        } else { Text(ReviewText.performance(record.performance)) }
    }
    private func target(_ target: AbilityTarget) -> String {
        switch target {
        case .strengthRepetitions(let count): "连续 \(count.value) 次"
        case .oneRepMax: "单次最大"
        case .skill: "技巧能力"
        case .distanceMetres(let distance): "\(ReviewText.decimal(distance.value)) m"
        case .machineCalories(let value): "器械 \(ReviewText.decimal(value.value)) cal"
        }
    }
    private struct EditRoute: Identifiable { var id: AbilityRecordID { record.id }; let record: AbilityRecord; let original: AbilityProfile }
    private struct PendingEdit { let record: AbilityRecord; let original: AbilityProfile; let review: AbilityReview }
}
