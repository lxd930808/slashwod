#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

public struct TodayAdjustmentSheet: View {
    let content: TrainingContent
    let apply: (ScalingAssistant.Adjustment) throws -> Void
    let edit: () -> Void
    let tools: () -> Void
    let standard: () -> Void
    @State private var choice = ScalingAssistant.Adjustment.lighter
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    public init(content: TrainingContent, apply: @escaping (ScalingAssistant.Adjustment) throws -> Void,
                edit: @escaping () -> Void, tools: @escaping () -> Void, standard: @escaping () -> Void) {
        self.content = content
        self.apply = apply
        self.edit = edit
        self.tools = tools
        self.standard = standard
    }

    public var body: some View {
        ReviewPage {
            Text("调整今日训练").font(.title.bold())
            ReviewCard {
                option("降重约 10% · 放慢配速", .lighter)
                Text("按部位替代").font(.caption.bold()).foregroundStyle(.secondary)
                AdaptiveRow(spacing: 8) {
                    ForEach(ScalingAssistant.Limitation.allCases) { option($0.rawValue, .protect($0)) }
                }
                Text("换用器械 · 按相近用时估算").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(ScalingAssistant.Equipment.allCases) { option($0.rawValue, .replace($0)) }
            }
            TodayAdjustmentComparison(content: content, choice: choice)
            if failed { ReviewNotice("未能应用，请检查待练课表是否已变化或已开练。") }
            Button("按调整方案应用") {
                do { try apply(choice); dismiss() }
                catch { failed = true }
            }.buttonStyle(DesignButtonStyle()).disabled(choice != .lighter && choice.cues(for: content).isEmpty)
            Button("保留原计划") { dismiss() }.buttonStyle(DesignButtonStyle(primary: false))
            Button("切回标准能力档（1RM）") { standard(); dismiss() }
            Button("手动换算与临场 Scaling") { tools(); dismiss() }
            Button("手动编辑课表") { edit(); dismiss() }
        }
    }

    private func option(_ name: String, _ value: ScalingAssistant.Adjustment) -> some View {
        Button { choice = value } label: {
            HStack(spacing: 4) {
                Image(systemName: choice == value ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                Text(name).font(.subheadline)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(choice == value ? [.isSelected] : [])
    }
}

public struct TodayAdjustmentComparison: View {
    let content: TrainingContent
    let choice: ScalingAssistant.Adjustment
    public init(content: TrainingContent, choice: ScalingAssistant.Adjustment) {
        self.content = content
        self.choice = choice
    }
    public var body: some View {
        let stages = content.effectiveStages.filter { !$0.isWarmup }
        ReviewCard {
            Text("原计划").font(.headline)
            ForEach(stages) { stage in
                Text(stage.title).font(.caption.bold())
                Text(stage.text).font(.subheadline)
            }
        }
        ReviewCard {
            Text("调整预览").font(.headline)
            if choice == .lighter {
                Text(ScalingAssistant.adjustmentDescription)
                Text("仅调整本次建议和配片计算，已锁定重量请另行核对。").font(.footnote)
            } else if choice.cues(for: content).isEmpty {
                Text("未找到可替代的动作，可手动换算或编辑课表。")
            } else {
                Text("将替换本次临场 Scaling 提示，保留原课表与锁定配重。").font(.footnote)
            }
            ForEach(stages) { stage in
                if let text = choice.preview(for: stage) {
                    Text(stage.title).font(.caption.bold())
                    Text(text).font(.subheadline)
                }
            }
        }
    }
}
#endif
