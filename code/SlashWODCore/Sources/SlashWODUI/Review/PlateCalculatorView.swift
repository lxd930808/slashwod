#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

/// 按当前力量记录或手输基准计算，普通成绩保留次数标记。
public struct PlateCalculatorView: View {
    private let references: [Reference]
    private let preferences: DisplayPreferences
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var source: Source?
    @State private var bar = PlateCalculator.Bar.men
    @State private var target = ""
    @State private var manualMax = ""
    @State private var inputUnit: WeightUnit
    @State private var percent = 75
    @State private var progressive = true
    @State private var configuring = false
    @State private var enteringTarget = false
    @State private var edited: PlateCalculator.Plan?

    public init(profile: AbilityProfile, catalog: MovementCatalog, preferences: DisplayPreferences = WeightDisplay.defaultPreferences) {
        self.preferences = preferences
        _inputUnit = State(initialValue: preferences.weightUnit)
        let currentIDs = Set(profile.selections.compactMap { selection -> AbilityRecordID? in
            guard case .selected(let id) = selection.current else { return nil }
            return id
        })
        let current = profile.records.filter { currentIDs.contains($0.id) }
        let recordsByMovement = Dictionary(grouping: current) { $0.movement.id }
        references = catalog.movements.compactMap { movement in
            let records = recordsByMovement[movement.id] ?? []
            return records.compactMap { Reference(record: $0, movement: movement) }.max { a, b in
                if (a.reps == nil) != (b.reps == nil) { return a.reps != nil }
                if a.kg != b.kg { return a.kg < b.kg }
                return (a.reps ?? 0) < (b.reps ?? 0)
            }
        }
    }

    public var body: some View {
        ReviewPage(topPadding: 8) {
            Picker("配重模式", selection: $progressive) {
                Text("单次配重").tag(false)
                Text("渐进配重").tag(true)
            }.pickerStyle(.segmented)
            if progressive, !enteringTarget, let request, let load {
                Button { configuring = true } label: {
                    V3HeroCard {
                        AdaptiveRow {
                            Text(selectedReference?.label ?? (activeSource == .target ? "手输目标总重" : "手输 1RM"))
                                .font(.headline)
                            Spacer()
                            Image(systemName: "slider.horizontal.3")
                        }
                        AdaptiveRow {
                            Text(kgLabel(load.totalKg)).font(.largeTitle.bold())
                            Spacer()
                            VStack(alignment: .trailing) {
                                if activeSource != .target, let baseKg {
                                    Text("\(selectedReference.map { weightText($0.weight) } ?? kgLabel(baseKg)) × \(percent)%").font(.subheadline.bold())
                                }
                                Text("含杆总重").font(.caption)
                            }
                        }
                        if request != load.totalKg {
                            Text("目标 \(request.formatted(.number.precision(.fractionLength(0...2)))) kg，按可装重量取整。").font(.footnote)
                        }
                    }
                }.buttonStyle(.plain).accessibilityHint("修改重量来源、百分比或杠铃杆")
                if let plan {
                    PlatePlanEditor(target: load, plan: plan, bar: $bar, configuring: $configuring, edited: $edited)
                } else {
                    ReviewNotice("目标不超过空杆或不足以加片，请调整目标或选择更轻的杆。")
                    Button("修改配重设置") { configuring = true }
                }
            } else {
                configuration
                    .onAppear { if progressive { enteringTarget = true } }
                if progressive, request != nil {
                    Button("生成配重计划") { enteringTarget = false }.buttonStyle(DesignButtonStyle())
                }
                if progressive, request == nil {
                    Text("输入目标总重，或选择档案里的力量成绩按比例配重。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                PlateTransferView(initial: PlateCalculator.loaded(bar: bar, plates: []))
            } label: { Label("从杆上已有配重转入 WOD", systemImage: "arrow.left.arrow.right") }
                .buttonStyle(DesignButtonStyle(primary: false))
        }
        .onChange(of: progressive) { enteringTarget = request == nil }
        .onChange(of: load) { edited = nil }
        .safeAreaInset(edge: .bottom) {
            if progressive, !enteringTarget, let plan {
                NavigationLink {
                    PlateSessionView(plan: plan, title: selectedReference?.movement.chineseName ?? "配重")
                } label: { Label("开始渐进配重", systemImage: "play.fill") }
                    .buttonStyle(DesignButtonStyle()).padding().background(.regularMaterial)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $configuring) {
            NavigationStack {
                ReviewPage { configuration }
                    .navigationTitle("配重设置")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { configuring = false }
                        }
                    }
            }.frame(minWidth: 300, minHeight: 420)
        }
    }

    private var load: PlateCalculator.Load? {
        request.flatMap { PlateCalculator.calculate(targetKg: $0, bar: bar) }
    }

    private var plan: PlateCalculator.Plan? {
        guard let load else { return nil }
        if let edited, edited.steps.last?.after.totalKg == load.totalKg, edited.steps.first?.after.bar == bar {
            return edited
        }
        return PlateCalculator.Plan(bar: bar, startKg: Decimal(bar.rawValue), targetKg: load.totalKg, warmups: 3)
    }

    private var request: Decimal? {
        guard let kg = baseKg, kg > 0, kg <= 1_000 else { return nil }
        return activeSource == .target ? kg : kg * Decimal(percent) / 100
    }

    private var configuration: some View {
        ReviewCard {
            Picker("重量来源", selection: sourceSelection) {
                Text("手输目标总重").tag(Source.target)
                Text("手输 1RM").tag(Source.manualMax)
                ForEach(references) { reference in
                    Text(reference.label).tag(Source.saved(reference.id))
                }
            }
            .pickerStyle(.menu).frame(minHeight: 44)
            switch activeSource {
            case .saved:
                if let reference = selectedReference {
                    Text("\(reference.basisName) · \(weightText(reference.weight))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            case .target: numberField("目标总重（含杆）", text: $target)
            case .manualMax: numberField("1RM", text: $manualMax)
            }
            Picker("杠铃", selection: $bar) {
                Text("20 kg 男杆").tag(PlateCalculator.Bar.men)
                Text("15 kg 女杆").tag(PlateCalculator.Bar.women)
            }
            .pickerStyle(.segmented).frame(minHeight: 44)

            if let kg = baseKg, kg > 0, kg <= 1_000 {
                let requested = activeSource == .target ? kg : kg * Decimal(percent) / 100
                if let load = PlateCalculator.calculate(targetKg: requested, bar: bar) {
                    loadPanel(load, requested: requested)
                }
                if activeSource != .target { percentageGrid(PlateCalculator.referenceTable(oneRepMaxKg: kg, bar: bar)) }
            } else if !manualInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ReviewNotice("请输入大于 0 且不超过 1,000 kg 的重量（按公斤换算）。")
            } else if references.isEmpty && activeSource == .target {
                Text("可切到手输 1RM，或选用档案里的力量成绩速查百分比。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var activeSource: Source {
        switch source {
        case .target: return .target
        case .manualMax: return .manualMax
        case .saved(let id) where references.contains(where: { $0.id == id }): return .saved(id)
        default: return references.first.map { .saved($0.id) } ?? .target
        }
    }

    private var sourceSelection: Binding<Source> {
        Binding(get: { activeSource }, set: { source = $0 })
    }

    private var selectedReference: Reference? {
        guard case .saved(let id) = activeSource else { return nil }
        return references.first { $0.id == id }
    }

    private var baseKg: Decimal? {
        if let reference = selectedReference { return reference.kg }
        guard let weight = try? Weight(value: ReviewText.inputDecimal(manualInput), unit: inputUnit) else { return nil }
        return try? WeightDisplay.convertedValue(weight, to: .kg)
    }

    private var manualInput: String {
        switch activeSource {
        case .target: target
        case .manualMax: manualMax
        case .saved: ""
        }
    }

    private func numberField(_ title: String, text: Binding<String>) -> some View {
        AdaptiveRow(spacing: 8) {
            TextField(title, text: text)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
                .textFieldStyle(.roundedBorder).frame(minHeight: 44)
            Picker("输入单位", selection: $inputUnit) {
                ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(maxWidth: 112)
        }
    }

    private func weightText(_ weight: Weight) -> String {
        guard let shown = try? WeightDisplay.display(weight, preferences: preferences) else { return ReviewText.weightText(weight) }
        return "\(ReviewText.decimal(shown.value)) \(shown.unit.rawValue)"
    }

    private func loadText(_ load: PlateCalculator.Load) -> String {
        guard let weight = try? Weight(value: load.totalKg, unit: .kg) else { return "\(ReviewText.decimal(load.totalKg)) kg" }
        return weightText(weight)
    }

    private func percentageGrid(_ entries: [PlateCalculator.PercentageLoad]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 115 : 66), spacing: 6)], spacing: 6) {
            ForEach(entries) { entry in
                let isSelected = entry.percent == percent
                let token = isSelected ? SlashWODColor.accent : .textSecondary
                Button {
                    percent = entry.percent
                } label: {
                    VStack(spacing: 3) {
                        Text("\(entry.percent)%").font(.caption.bold())
                        Text(loadText(entry.load)).font(.footnote.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(token.color(for: scheme))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .padding(.vertical, 2)
                    .background(isSelected ? token.color(for: scheme).opacity(0.10) : SlashWODColor.background.color(for: scheme),
                                in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 10).strokeBorder(token.color(for: scheme))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func loadPanel(_ load: PlateCalculator.Load, requested: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            AdaptiveRow(spacing: 6) {
                Text(activeSource == .target ? "实际配重" : "\(percent)% · 实际配重").font(.subheadline.bold())
                Spacer(minLength: 0)
                Text(loadText(load))
                    .font(.title2.weight(.heavy))
                    .foregroundStyle(SlashWODColor.accent.color(for: .dark))
            }
            sleeve(load)
            Text(load.summary).font(.footnote.weight(.semibold))
                .foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
            if requested < Decimal(bar.rawValue) {
                Text("目标低于杆重，图中显示空杆。").font(.caption)
            } else if requested != load.totalKg {
                let target = requested.formatted(.number.precision(.fractionLength(0...2)))
                Text("原目标 \(target) kg，按 2.5 kg 档位配片。").font(.caption)
            }
        }
        .foregroundStyle(SlashWODColor.textPrimary.color(for: .dark))
        .padding(12)
        .background(SlashWODColor.card.color(for: .dark), in: RoundedRectangle(cornerRadius: 16))
    }

    private func sleeve(_ load: PlateCalculator.Load) -> some View {
        let steel = SlashWODColor.barbellSleeve.color(for: scheme)
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                Text("\(load.bar.rawValue) kg").font(.caption2.bold())
                    .foregroundStyle(SlashWODColor.textPrimary.color(for: .light))
                    .padding(.horizontal, 6).frame(height: 17)
                    .background(steel, in: UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4))
                RoundedRectangle(cornerRadius: 2).fill(steel).frame(width: 8, height: 32)
                ForEach(Array(load.platesPerSide.enumerated()), id: \.offset) { _, plate in
                    let visual = plate.visual
                    RoundedRectangle(cornerRadius: 4).fill(visual.color.color(for: scheme))
                        .overlay {
                            Text(ReviewText.decimal(plate.kilograms)).font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(SlashWODColor.textPrimary.color(for: visual.darkLabel ? .light : .dark))
                                .fixedSize().rotationEffect(.degrees(-90))
                        }
                        .frame(width: visual.width, height: visual.height)
                        .padding(.trailing, 2)
                }
                RoundedRectangle(cornerRadius: 2).fill(steel).frame(width: 44, height: 12)
            }
            .background { Capsule().fill(steel).frame(height: 10) }
            .frame(minHeight: 64)
        }
        .contentMargins(.horizontal, 8)
        .background(SlashWODColor.background.color(for: .dark), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private enum Source: Hashable { case target, manualMax, saved(MovementID) }

    private struct Reference: Identifiable {
        var id: MovementID { movement.id }
        var label: String { "\(movement.chineseName) · \(basisName)" }
        var basisName: String { reps.map { "当前 \($0) 次记录" } ?? "当前 1RM" }
        let movement: CatalogMovement
        let weight: Weight
        let reps: Int?
        let kg: Decimal

        init?(record: AbilityRecord, movement: CatalogMovement) {
            switch record.performance {
            case .strength(.oneRepMax(let weight)):
                self.weight = weight
                reps = nil
            case .strength(.repetitions(let weight, let count)):
                self.weight = weight
                reps = count.value
            default: return nil
            }
            guard let kg = try? WeightDisplay.convertedValue(weight, to: .kg), kg <= 1_000 else { return nil }
            self.kg = kg
            self.movement = movement
        }
    }
}

#endif
