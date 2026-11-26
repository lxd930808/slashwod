import SwiftUI
import SlashWODCore
import SlashWODUI

struct AbilityMaintenanceView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    var movementID: MovementID? = nil
    @Environment(\.colorScheme) private var scheme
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
        return result.filter { movementID == nil || $0.movement == movementID }
    }
    var body: some View {
        ReviewPage {
            if let movementID, let movement = catalog.movement(id: movementID) {
                Text(movement.isCustom ? "自建动作" : "\(movement.englishName) · 内置动作库")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Text("当前能力").font(.subheadline.bold()).foregroundStyle(.secondary)
                Spacer()
                Picker("重量显示单位", selection: Binding(get: {
                    services.repository.snapshot().contents.displayPreferences.weightUnit
                }, set: { unit in
                    do { try services.settings.setWeightUnit(unit); failure = nil }
                    catch { failure = "显示单位未能保存，请重试。" }
                })) { Text("kg").tag(WeightUnit.kg); Text("lb").tag(WeightUnit.lb) }
                    .pickerStyle(.segmented).frame(width: 116)
            }
            if keys.isEmpty { Text("尚未设置能力") }
            ForEach(keys, id: \.self) { key in
                ReviewCard {
                    if movementID == nil { Text(catalog.movement(id: key.movement)?.chineseName ?? key.movement.rawValue).font(.headline) }
                    let current = currentRecord(for: key)
                    AdaptiveRow {
                        Text(target(key.target)).font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        if let current { Button("纠正误录") { edit(current) }.font(.footnote) }
                    }
                    if let current {
                        Text(display(current)).font(.largeTitle.bold())
                        Text(recordDates(current)).font(.caption).foregroundStyle(.secondary)
                        if case .strength = current.performance {
                            Text("原始录入：\(ReviewText.performance(current.performance))").font(.caption).foregroundStyle(.secondary)
                        }
                    } else { Text("当前能力：未设置").accessibilityIdentifier("AbilityDetail.unset") }
                }
            }
            Text("不同指标互不覆盖。连续完成记录不代表该次数的极限；误录请纠错，真实能力变化请新增记录。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(keys, id: \.self) { key in
                Text("能力历史 · \(target(key.target))").font(.subheadline.bold()).foregroundStyle(.secondary)
                ReviewCard {
                    ForEach(profile.records.filter { $0.key == key }.sorted { ($0.enteredOn.year, $0.enteredOn.month, $0.enteredOn.day) > ($1.enteredOn.year, $1.enteredOn.month, $1.enteredOn.day) }, id: \.id) { record in
                        let isCurrent = currentRecord(for: key)?.id == record.id
                        AdaptiveRow(spacing: 8) {
                            Circle().fill((isCurrent ? SlashWODColor.accent : .unknown).color(for: scheme)).frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(display(record)).font(.body.weight(isCurrent ? .semibold : .regular))
                                Text(recordDates(record)).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if isCurrent { Text("当前").font(.caption.bold()).foregroundStyle(SlashWODColor.accent.color(for: scheme)) }
                            else { Button("设为当前") { actionOriginal = profile; selecting = record }.font(.caption) }
                            Menu {
                                Button("纠正误录") { edit(record) }
                                Button("删除记录", role: .destructive) { actionOriginal = profile; deleting = record }
                            } label: { Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44) }
                                .accessibilityLabel("\(display(record))，记录操作")
                        }
                        Divider()
                    }
                }
                if let current = currentRecord(for: key) {
                    Button("删除当前记录 · \(target(key.target))", role: .destructive) { actionOriginal = profile; deleting = current }
                        .buttonStyle(DesignButtonStyle(primary: false))
                }
            }
            Text("删除后该项显示「未设置」，不会自动改用历史成绩。").font(.caption).foregroundStyle(.secondary)
            NavigationLink("填写新的能力变化") {
                ManualAbilityView(services: services, catalog: catalog, enteredOn: enteredOn)
            }.buttonStyle(DesignButtonStyle())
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
        }.navigationTitle(movementID.flatMap { catalog.movement(id: $0)?.chineseName } ?? "能力档案").accessibilityIdentifier("AbilityDetail")
        .toolbar(.hidden, for: .tabBar)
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
    private func currentRecord(for key: AbilityKey) -> AbilityRecord? {
        guard let selection = profile.selections.first(where: { $0.key == key }),
              case .selected(let id) = selection.current else { return nil }
        return profile.records.first { $0.id == id }
    }
    private func edit(_ record: AbilityRecord) {
        correctionMovement = catalog.movement(id: record.movement.id)
        choosingCorrectionMovement = false
        editing = EditRoute(record: record, original: profile)
    }
    private func recordDates(_ record: AbilityRecord) -> String {
        let performed = record.performedOn.map { "完成 \(shortDate($0))" } ?? "完成日期不详"
        return "\(performed) · 录入 \(shortDate(record.enteredOn))"
    }
    private func shortDate(_ day: CalendarDay) -> String {
        day.year == enteredOn.year ? "\(day.month)月\(day.day)日" : ReviewText.day(day)
    }
    private func display(_ record: AbilityRecord) -> String {
        guard case .strength(let value) = record.performance else { return ReviewText.performance(record.performance) }
        let weight: Weight
        let suffix: String
        switch value {
        case .oneRepMax(let v): weight = v; suffix = ""
        case .repetitions(let v, let count): weight = v; suffix = " × \(count.value) 次"
        }
        guard let shown = try? WeightDisplay.display(weight, preferences: services.repository.snapshot().contents.displayPreferences) else { return "暂无数据" }
        return "\(ReviewText.decimal(shown.value)) \(shown.unit.rawValue)\(suffix)"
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
