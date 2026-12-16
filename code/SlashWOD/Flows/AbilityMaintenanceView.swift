import Charts
import SwiftUI
import SlashWODCore
import SlashWODUI

struct AbilityMaintenanceView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    var movementID: MovementID? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var entry: AbilityEntryRoute?
    @State private var deleting: AbilityRecord?
    @State private var selecting: AbilityRecord?
    @State private var actionOriginal: AbilityProfile?
    @State private var failure: String?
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
            AdaptiveRow {
                V3SectionTitle("当前能力")
                Spacer()
                if let movementID, case .strength = catalog.movement(id: movementID)?.capability {
                    Picker("重量显示单位", selection: Binding(get: {
                        services.repository.snapshot().contents.displayPreferences.weightUnit
                    }, set: { unit in
                        do { try services.settings.setWeightUnit(unit); failure = nil }
                        catch { failure = "显示单位未能保存，请重试。" }
                    })) { Text("kg").tag(WeightUnit.kg); Text("lb").tag(WeightUnit.lb) }
                        .pickerStyle(.segmented).frame(width: 116)
                }
            }
            if keys.isEmpty { Text("尚未设置能力") }
            ForEach(keys, id: \.self) { key in
                ReviewCard {
                    if movementID == nil { Text(catalog.movement(id: key.movement)?.chineseName ?? key.movement.rawValue).font(.headline) }
                    let current = currentRecord(for: key)
                    AdaptiveRow {
                        Text(key.target.profileLabel).font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        if let current { Button("纠正误录") { edit(current) }.font(.footnote) }
                    }
                    if let current {
                        Text(display(current)).font(.largeTitle.bold())
                        Text(recordDates(current)).font(.caption).foregroundStyle(.secondary)
                        if usesConvertedWeight(current) {
                            Text("原始录入：\(ReviewText.performance(current.performance))").font(.caption).foregroundStyle(.secondary)
                        }
                        trend(key)
                    } else { Text("当前能力：未设置").accessibilityIdentifier("AbilityDetail.unset") }
                }
            }
            Text("录错了请纠正误录，成绩变化请记录新成绩。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(keys, id: \.self) { key in
                V3SectionTitle("能力历史 · \(key.target.profileLabel)")
                ReviewCard {
                    ForEach(history(for: key).reversed(), id: \.id) { record in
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
                    Button("删除当前记录 · \(key.target.profileLabel)", role: .destructive) { actionOriginal = profile; deleting = current }
                        .buttonStyle(DesignButtonStyle(primary: false))
                }
            }
            Text("删除当前记录后该项显示「未设置」，不会自动改用历史成绩。").font(.caption).foregroundStyle(.secondary)
            if let failure { ReviewNotice(failure) }
        }.navigationTitle(movementID.flatMap { catalog.movement(id: $0)?.chineseName } ?? "能力档案").accessibilityIdentifier("AbilityDetail")
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if let movementID, let movement = catalog.movement(id: movementID), movement.recordingRestriction == nil {
                Button {
                    entry = AbilityEntryRoute(movement: movement, record: nil, original: profile)
                } label: { Label("记录新成绩", systemImage: "plus") }
                    .buttonStyle(DesignButtonStyle()).padding().background(.regularMaterial)
            }
        }
        .sheet(item: $entry) { route in
            // 快速关闭再打开同一动作时，新会话不能沿用上一次纠错的草稿。
            ManualAbilityView(services: services, catalog: catalog, enteredOn: enteredOn, route: route)
                .id(route.id)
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
            failure = nil
        } catch { failure = "能力未能保存，或档案已变化。请重新打开核对；原记录仍保留。" }
    }
    private func currentRecord(for key: AbilityKey) -> AbilityRecord? {
        guard let selection = profile.selections.first(where: { $0.key == key }),
              case .selected(let id) = selection.current else { return nil }
        return profile.records.first { $0.id == id }
    }
    private func edit(_ record: AbilityRecord) {
        guard let movement = catalog.movement(id: record.movement.id) else {
            failure = "当前动作不可用，请重新打开档案。"
            return
        }
        entry = AbilityEntryRoute(movement: movement, record: record, original: profile)
    }
    private func recordDates(_ record: AbilityRecord) -> String {
        let performed = record.performedOn.map { "完成 \(shortDate($0))" } ?? "完成日期不详"
        return "\(performed) · 录入 \(shortDate(record.enteredOn))"
    }
    private func shortDate(_ day: CalendarDay) -> String {
        day.year == enteredOn.year ? "\(day.month)月\(day.day)日" : ReviewText.day(day)
    }
    private func usesConvertedWeight(_ record: AbilityRecord) -> Bool {
        switch record.performance {
        case .strength(.oneRepMax(let weight)), .strength(.repetitions(let weight, _)):
            return weight.unit != services.repository.snapshot().contents.displayPreferences.weightUnit
        default: return false
        }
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
    private func history(for key: AbilityKey) -> [AbilityRecord] {
        profile.records.filter { $0.key == key }.sorted {
            let lhs = $0.enteredOn, rhs = $1.enteredOn
            return (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
        }
    }

    @ViewBuilder private func trend(_ key: AbilityKey) -> some View {
        let preferences = services.repository.snapshot().contents.displayPreferences
        let values = history(for: key).compactMap { record -> Double? in
            switch record.performance {
            case .strength(.oneRepMax(let weight)), .strength(.repetitions(let weight, _)):
                guard let shown = try? WeightDisplay.display(weight, preferences: preferences) else { return nil }
                return NSDecimalNumber(decimal: shown.value).doubleValue
            case .aerobic(.distance(_, let time, _)), .aerobic(.machineCalories(_, let time, _)):
                return Double(time.value)
            case .skill: return nil
            }
        }
        if values.count > 1 {
            let unit = switch key.target {
            case .oneRepMax, .strengthRepetitions: preferences.weightUnit.rawValue
            default: "秒"
            }
            Chart(values.indices, id: \.self) { index in
                LineMark(x: .value("录入顺序", index + 1), y: .value(unit, values[index]))
                    .symbol(.circle)
            }
            .chartXScale(domain: 1...values.count)
            .chartXScale(range: .plotDimension(startPadding: 8, endPadding: 8))
            .chartXAxis(.hidden).chartYScale(domain: .automatic(includesZero: false))
            .foregroundStyle(SlashWODColor.accent.color(for: scheme)).frame(height: 96)
            Text("按录入顺序 · \(unit) · 共 \(values.count) 条").font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension AbilityTarget {
    var profileLabel: String {
        switch self {
        case .strengthRepetitions(let count): "连续 \(count.value) 次"
        case .oneRepMax: "单次最大"
        case .skill: "技巧能力"
        case .distanceMetres(let distance): "\(ReviewText.decimal(distance.value)) m"
        case .machineCalories(let value): "器械 \(ReviewText.decimal(value.value)) cal"
        }
    }
}
