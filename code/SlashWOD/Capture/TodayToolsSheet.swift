import Foundation
import SlashWODCore
import SlashWODUI
import SwiftUI

struct TodayToolRoute: Identifiable {
    enum Tool: String, CaseIterable, Identifiable {
        case plates = "快速配片"
        case scaling = "临场 Scaling"
        var id: Self { self }
    }

    let id = UUID()
    let tool: Tool
    var stage: WorkoutStage? = nil
    var limitation: ScalingAssistant.Limitation? = nil
}

struct TodayToolsSheet: View {
    let route: TodayToolRoute
    let plan: ConfirmedPlan
    let track: ScalingAssistant.ReadinessTrack
    let abilities: AbilityProfile
    let catalog: MovementCatalog
    let applyPlate: ((String) throws -> Void)?
    let applyScaling: (([TrainingPart: String]) throws -> Void)?
    @State private var tool: TodayToolRoute.Tool
    @State private var limitation: ScalingAssistant.Limitation?
    @State private var bar = PlateCalculator.Bar.men
    @State private var percent = 75
    @State private var mode = PlateMode.target
    @State private var target = ""
    @State private var oneRepMaxInput = ""
    @State private var origin: ScalingAssistant.Equipment = .row
    @State private var cardioUnit = CardioUnit.calories
    @State private var cardioAmount = ""
    @State private var replacement: ScalingAssistant.Equivalent?
    @State private var failure: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    private enum PlateMode: String, CaseIterable, Identifiable {
        case target = "目标总重", percentage = "1RM 速查"
        var id: Self { self }
    }

    private enum CardioUnit: String, CaseIterable, Identifiable {
        case calories = "Cal", distance = "米"
        var id: Self { self }
    }

    init(route: TodayToolRoute, plan: ConfirmedPlan, track: ScalingAssistant.ReadinessTrack,
         abilities: AbilityProfile, catalog: MovementCatalog, applyPlate: ((String) throws -> Void)? = nil,
         applyScaling: (([TrainingPart: String]) throws -> Void)? = nil) {
        self.route = route
        self.plan = plan
        self.track = track
        self.abilities = abilities
        self.catalog = catalog
        self.applyPlate = applyPlate
        self.applyScaling = applyScaling
        _tool = State(initialValue: route.tool)
        _limitation = State(initialValue: route.limitation)
    }

    var body: some View {
        ReviewPage {
            if let stage = route.stage {
                Text(stage.title).font(.headline)
                Text(stage.text).font(.subheadline).foregroundStyle(.secondary)
            }
            Picker("临场工具", selection: $tool) {
                ForEach(TodayToolRoute.Tool.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(minHeight: 44)
            if let failure { ReviewNotice(failure) }
            switch tool {
            case .plates: plateTool
            case .scaling: scalingTool
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .onAppear(perform: seedInputs)
    }

    private var strengthText: String { route.stage?.text ?? plan.content[.strengthAndSkill].text }
    private var linkedOneRepMax: (name: String, kg: Decimal)? {
        let subjects = plan.subjects.filter { $0.part == .strengthAndSkill && strengthText.contains($0.original) }
        let distinctMovements = Set(subjects.map(\.movement))
        guard distinctMovements.count == 1, let id = distinctMovements.first,
              let movement = catalog.movement(id: id),
              let editor = try? AbilityProfileEditor(profile: abilities, catalog: catalog),
              let record = editor.currentRecord(for: AbilityKey(movement: id, target: .oneRepMax)),
              case .strength(.oneRepMax(let weight)) = record.performance else { return nil }
        return (movement.chineseName, Self.kg(weight.value, unit: weight.unit))
    }

    private var targetLoad: PlateCalculator.Load? {
        switch mode {
        case .target:
            guard let standard = Self.number(target), standard > 0 else { return nil }
            return ScalingAssistant.targetLoad(standardKg: standard, track: track, bar: bar)
        case .percentage:
            guard let max = Self.number(oneRepMaxInput), max > 0 else { return nil }
            return ScalingAssistant.targetLoad(standardKg: max * Decimal(percent) / 100, track: track, bar: bar)
        }
    }

    private var plateTool: some View {
        ReviewCard {
            Text(linkedOneRepMax.map { "\($0.name)配片速算" } ?? "杠铃配片速算").font(.title3.bold())
            if let linkedOneRepMax {
                Text("当前档案 1RM · \(linkedOneRepMax.kg.formatted(.number.precision(.fractionLength(0...2)))) kg")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Picker("杠铃", selection: $bar) {
                Text("20 kg 男杆").tag(PlateCalculator.Bar.men)
                Text("15 kg 女杆").tag(PlateCalculator.Bar.women)
            }.pickerStyle(.segmented).frame(minHeight: 44)
            Picker("重量来源", selection: $mode) {
                ForEach(PlateMode.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(minHeight: 44)
            if mode == .percentage {
                TextField("输入 1RM（kg）", text: $oneRepMaxInput).keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                if let max = Self.number(oneRepMaxInput), max > 0 { percentageTable(max) }
            } else {
                TextField("目标总重 kg（含杠铃杆）", text: $target).keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    .accessibilityLabel("目标总重 kg")
            }
            if track == .adjusted {
                Text("按今日状态计算 · 目标先调降约 10%").font(.caption.bold()).foregroundStyle(.secondary)
            }
            if let load = targetLoad {
                Text("\(load.totalKg) kg").font(.largeTitle.bold()).monospacedDigit()
                plateStrip(load)
                Text(load.summary).font(.subheadline).accessibilityLabel(load.summary)
                if let applyPlate {
                    Button("锁定此重量并同步给 Watch") {
                        save { try applyPlate("临场配重 · \(load.totalKg) kg（\(load.summary)）") }
                    }.buttonStyle(DesignButtonStyle())
                }
            }
        }
    }

    private func percentageTable(_ max: Decimal) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(PlateCalculator.referenceTable(oneRepMaxKg: max, bar: bar)) { entry in
                    if let load = ScalingAssistant.targetLoad(standardKg: max * Decimal(entry.percent) / 100, track: track, bar: bar) {
                        Button {
                            percent = entry.percent
                        } label: {
                            VStack {
                                Text("\(entry.percent)%").font(.caption.bold())
                                Text("\(load.totalKg) kg").font(.footnote.monospacedDigit())
                            }.padding(8).frame(minWidth: 70, minHeight: 52)
                                .background((entry.percent == percent ? SlashWODColor.accent : .unknown)
                                    .color(for: scheme).opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(entry.percent == percent ? [.isSelected] : [])
                    }
                }
            }
        }.scrollIndicators(.hidden)
    }

    private func plateStrip(_ load: PlateCalculator.Load) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                Text("\(load.bar.rawValue) kg").font(.caption.bold()).padding(8)
                    .background(SlashWODColor.background.color(for: scheme), in: Capsule())
                ForEach(Array(load.platesPerSide.enumerated()), id: \.offset) { _, plate in
                    Text("\(plate.kilograms)").font(.caption2.weight(.heavy)).foregroundStyle(plate.foreground)
                        .padding(.horizontal, 4).frame(minWidth: 27, minHeight: 26 + CGFloat(plate.rawValue))
                        .background(plate.color, in: RoundedRectangle(cornerRadius: 5))
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(SlashWODColor.border.color(for: scheme)) }
                }
            }.padding(.vertical, 3)
        }.accessibilityHidden(true)
    }

    private var stages: [WorkoutStage] { plan.content.effectiveStages.filter { !$0.isWarmup } }

    private var workoutText: String { stages.map(\.text).joined(separator: "\n") }

    private var substitutions: [ScalingAssistant.Substitution] {
        limitation.map { ScalingAssistant.substitutions(for: $0, courseText: workoutText) } ?? []
    }

    private var equivalents: [ScalingAssistant.Equivalent] {
        guard let value = Self.number(cardioAmount) else { return [] }
        let number = NSDecimalNumber(decimal: value).doubleValue
        let effort: ScalingAssistant.Effort = cardioUnit == .distance ? .metres(number) : .calories(number)
        return ScalingAssistant.equivalents(from: origin, effort: effort).filter { $0.equipment != origin }
    }

    private var scalingTool: some View {
        Group {
            ReviewCard {
                Text("临场动作保护").font(.title3.bold())
                Picker("保护部位", selection: $limitation) {
                    Text("选择部位").tag(nil as ScalingAssistant.Limitation?)
                    ForEach(ScalingAssistant.Limitation.allCases) { Text($0.rawValue).tag(Optional($0)) }
                }.frame(minHeight: 44)
                if substitutions.isEmpty {
                    Text(limitation == nil ? "选择今日需要保护的部位，查看课表中的替代动作。"
                         : "课表中未识别到可自动替换的对应动作。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(substitutions) { suggestion in
                    Text(suggestion.movement).font(.subheadline.bold())
                    Text(suggestion.alternative).font(.subheadline)
                }
            }
            ReviewCard {
                Text("有氧器械等效换算").font(.title3.bold())
                AdaptiveRow {
                    Picker("原定动作", selection: $origin) {
                        ForEach(ScalingAssistant.Equipment.allCases) { Text($0.rawValue).tag($0) }
                    }.frame(minHeight: 44)
                    Picker("输入单位", selection: $cardioUnit) {
                        Text("距离 m").tag(CardioUnit.distance)
                        if origin != .run { Text("卡路里 Cal").tag(CardioUnit.calories) }
                    }.frame(minHeight: 44)
                }
                TextField("输入\(cardioUnit.rawValue)", text: $cardioAmount).keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                ForEach(equivalents) { option in
                    Button {
                        replacement = replacement?.id == option.id ? nil : option
                    } label: {
                        HStack {
                            Text(option.equipment.rawValue)
                            Spacer()
                            Text(equivalentLabel(option)).monospacedDigit()
                            Image(systemName: replacement?.id == option.id ? "checkmark.circle.fill" : "circle")
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(replacement?.id == option.id ? [.isSelected] : [])
                }
                Text("按接近用时估算。选择与你的训练配速相近的替代方案。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let applyScaling {
                Button("应用本次临时替换 · Scaled") {
                    save { try applyScaling(scalingCues) }
                }.buttonStyle(DesignButtonStyle()).disabled(scalingCues.isEmpty)
                if plan.sessionScaling == .scaled {
                    Button("清除本次临时替换") { save { try applyScaling([:]) } }
                        .frame(minHeight: 44)
                }
            }
        }
        .onChange(of: origin) { if origin == .run { cardioUnit = .distance }; replacement = nil }
        .onChange(of: cardioUnit) { replacement = nil }
        .onChange(of: cardioAmount) { replacement = nil }
    }

    private var scalingCues: [TrainingPart: String] {
        var cues: [TrainingPart: [String]] = [:]
        for stage in stages {
            if let limitation {
                let movements = ScalingAssistant.substitutions(for: limitation, courseText: stage.text)
                let lines = movements.map { "\($0.movement) · \($0.alternative)" }
                if !lines.isEmpty { cues[stage.partRole ?? .wod, default: []] += lines }
            }
        }
        if let replacement {
            let sourceStage = stages.first { ScalingAssistant.cardioPrescription(in: $0.text)?.equipment == origin }
            let part = sourceStage?.partRole ?? stages.first(where: { $0.partRole == .wod })?.partRole ?? stages.first?.partRole ?? .wod
            cues[part, default: []].append("\(origin.rawValue) → \(replacement.equipment.rawValue) \(equivalentLabel(replacement))")
        }
        return cues.mapValues { "临场 Scaled · " + $0.joined(separator: "\n") }
    }

    private func equivalentLabel(_ result: ScalingAssistant.Equivalent) -> String {
        let metres = "\(result.metres.formatted(.number.precision(.fractionLength(0)))) m"
        guard cardioUnit == .calories, let calories = result.calories else { return metres }
        return "\(calories.formatted(.number.precision(.fractionLength(0...1)))) Cal · \(metres)"
    }

    private func seedInputs() {
        if let linkedOneRepMax {
            oneRepMaxInput = linkedOneRepMax.kg.formatted(.number.precision(.fractionLength(0...2)))
        }
        let percentage = /([0-9]+)\s*(?:%?\s*[-–~～]\s*[0-9]+)?\s*%/
        if let match = strengthText.firstMatch(of: percentage), let value = Int(match.1), (50...100).contains(value) {
            percent = value
            mode = .percentage
        } else if let value = PlateCalculator.prescribedTargetKg(in: strengthText) {
            target = value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
        }
        if let cardio = ScalingAssistant.cardioPrescription(in: workoutText) {
            origin = cardio.equipment
            switch cardio.effort {
            case .metres(let value): cardioUnit = .distance; cardioAmount = value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
            case .calories(let value): cardioUnit = .calories; cardioAmount = value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
            }
        }
    }

    private static func number(_ text: String) -> Decimal? {
        try? Decimal(text, format: .number)
    }

    private static func kg(_ value: Decimal, unit: WeightUnit) -> Decimal {
        unit == .kg ? value : value * 0.45359237
    }

    private func save(_ action: () throws -> Void) {
        do { try action(); dismiss() }
        catch { failure = "本次提示未能保存，待练课表可能已变化。" }
    }
}

private extension PlateCalculator.Plate {
    var color: Color {
        switch self {
        case .red: .red
        case .blue: .blue
        case .yellow: .yellow
        case .green: .green
        case .white: .white
        case .black: .black
        case .fractional: .gray
        }
    }

    var foreground: Color { self == .white || self == .yellow ? .black : .white }
}
