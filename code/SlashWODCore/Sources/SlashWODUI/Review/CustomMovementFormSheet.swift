#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

public struct CustomMovementFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var chineseName = ""
    @State private var englishName = ""
    @State private var aliases = ""
    @State private var metric = Metric.strength
    @State private var includeBest = false
    @State private var drafts: [Metric: BestDraft] = [:]
    @State private var weightUnit: WeightUnit
    @State private var distanceUnit = DistanceUnit.m
    @State private var failure: String?
    private let save: (String, String, String, MovementCapability, AbilityPerformance?) throws -> Void

    public init(weightUnit: WeightUnit, category: MovementBrowseCategory = .strength,
                save: @escaping (String, String, String, MovementCapability, AbilityPerformance?) throws -> Void) {
        _weightUnit = State(initialValue: weightUnit)
        _metric = State(initialValue: category == .skill ? .skill : category == .aerobic ? .distance : .strength)
        self.save = save
    }

    public var body: some View {
        NavigationStack {
            ReviewPage {
                ReviewCard {
                    field("动作中文名", prompt: "沙袋过肩", text: $chineseName)
                    field("动作英文名", prompt: "Sandbag Clean", text: $englishName)
                    field("白板常见简写（用逗号分隔）", prompt: "SB Clean, 抱沙袋", text: $aliases)
                }
                ReviewCard {
                    Text("能力计量维度").font(.headline)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                                             count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                        ForEach(Metric.allCases, id: \.self) { option in
                            metricButton(option)
                        }
                    }
                    Toggle("添加初始最佳成绩", isOn: $includeBest)
                    if includeBest { bestFields }
                }
                if let failure { ReviewNotice(failure) }
                Button("创建动作并保存到能力档案", action: submit).buttonStyle(DesignButtonStyle())
                    .disabled(!hasName)
            }
            .navigationTitle("新建自定义动作")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private var hasName: Bool {
        [chineseName, englishName].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func metricButton(_ option: Metric) -> some View {
        let selected = metric == option
        return Button {
            guard metric != option else { return }
            metric = option
            failure = nil
        } label: {
            Text(option.title).font(.subheadline.weight(.semibold))
                .foregroundStyle((selected ? SlashWODColor.accent : .textPrimary).color(for: scheme))
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 11))
                .overlay {
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder((selected ? SlashWODColor.accent : .border).color(for: scheme))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var bestFields: some View {
        let metric = self.metric
        let draft = Binding(get: { drafts[metric, default: BestDraft()] }, set: { drafts[metric] = $0 })
        switch metric {
        case .strength:
            field("重量", text: draft.amount, numeric: .decimal)
            Picker("重量单位", selection: $weightUnit) {
                ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            field("完成次数", text: draft.repetitions, numeric: .integer)
                .onChange(of: draft.repetitions.wrappedValue) { _, value in
                    if (try? ReviewText.inputRepetitions(value))?.value != 1 { draft.oneRepMax.wrappedValue = false }
                }
            if (try? ReviewText.inputRepetitions(draft.repetitions.wrappedValue))?.value == 1 {
                Toggle("单次最大（1RM）", isOn: draft.oneRepMax)
            }
        case .skill:
            SkillTierEditorView(tier: draft.tier, repetitions: draft.repetitions)
        case .distance:
            field("距离", text: draft.amount, numeric: .decimal)
            Picker("距离单位", selection: $distanceUnit) {
                ForEach(DistanceUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            field("最快用时（秒）", text: draft.time, numeric: .decimal)
        case .calories:
            field("器械卡路里（cal）", text: draft.amount, numeric: .decimal)
            field("完成用时（秒）", text: draft.time, numeric: .decimal)
        }
    }

    private func field(_ label: String, prompt: String = "", text: Binding<String>, numeric: Numeric? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline.bold())
            TextField(label, text: text, prompt: Text(prompt))
                #if os(iOS)
                .keyboardType(numeric == .integer ? .numberPad : numeric == .decimal ? .decimalPad : .default)
                #endif
                .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                .accessibilityLabel(label)
        }
    }

    private func submit() {
        let performance: AbilityPerformance?
        do {
            performance = includeBest ? try initialBest() : nil
        } catch {
            failure = metric == .skill ? "请选择掌握度，次数留空或填写正整数。" : "请填写完整的初始成绩，数值与用时须大于 0。"
            return
        }
        do {
            try save(chineseName, englishName, aliases, metric.capability, performance)
            dismiss()
        } catch {
            failure = "动作未能保存，请重试。"
        }
    }

    private func initialBest() throws -> AbilityPerformance {
        let draft = drafts[metric, default: BestDraft()]
        switch metric {
        case .strength:
            let weight = try Weight(value: ReviewText.inputDecimal(draft.amount), unit: weightUnit)
            let count = try ReviewText.inputRepetitions(draft.repetitions)
            return .strength(draft.oneRepMax && count.value == 1 ? .oneRepMax(weight: weight) : .repetitions(weight: weight, count: count))
        case .skill:
            guard let tier = draft.tier else { throw ContractError.invalidValue("missing skill tier") }
            let level = try ReviewText.optionalInputRepetitions(draft.repetitions).map(SkillLevel.continuousRepetitions)
            return .skill(SkillPerformance(tier: tier, level: level))
        case .distance:
            let distance = try Distance(value: ReviewText.inputDecimal(draft.amount), unit: distanceUnit)
            return try .aerobic(.distance(distance, elapsed: ReviewText.inputSeconds(draft.time), machineModel: nil))
        case .calories:
            let calories = try MachineCalories(value: ReviewText.inputDecimal(draft.amount))
            return try .aerobic(.machineCalories(calories, elapsed: ReviewText.inputSeconds(draft.time), machineModel: nil))
        }
    }

    private enum Numeric { case integer, decimal }

    private struct BestDraft {
        var amount = ""
        var time = ""
        var repetitions = ""
        var oneRepMax = false
        var tier: SkillMasteryTier?
    }

    private enum Metric: CaseIterable {
        case strength, skill, distance, calories

        var title: String {
            switch self {
            case .strength: "负重 × 次数"
            case .skill: "自重连续次数 + 四档"
            case .distance: "距离与最快用时"
            case .calories: "器械卡路里"
            }
        }

        var capability: MovementCapability {
            switch self {
            case .strength: .strength
            case .skill: .skill(preset: .continuousRepetitions)
            case .distance: .aerobic(machine: nil)
            case .calories: .aerobic(machine: .other)
            }
        }
    }
}
#endif
