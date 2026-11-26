#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

public struct SkillTierEditorView: View {
    @Binding private var tier: SkillMasteryTier?
    @Binding private var repetitions: String
    @Environment(\.colorScheme) private var scheme

    public init(tier: Binding<SkillMasteryTier?>, repetitions: Binding<String>) {
        _tier = tier
        _repetitions = repetitions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("四档体操掌握度").font(.headline)
            ForEach(SkillMasteryTier.allCases, id: \.self) { option in
                tierCard(option)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("无疲劳最大连续次数（可选）").font(.subheadline.bold())
                TextField("次数", text: $repetitions)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: 44)
                    .accessibilityLabel("无疲劳最大连续次数")
            }
            if let tier {
                VStack(alignment: .leading, spacing: 4) {
                    Label("AI 处方联动预览", systemImage: "sparkles").font(.subheadline.bold())
                    Text(tier.advicePreview(maxUnbroken: try? ReviewText.inputRepetitions(repetitions)))
                        .font(.footnote)
                }
                .foregroundStyle(SlashWODColor.attention.color(for: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(SlashWODColor.attention.color(for: scheme).opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func tierCard(_ option: SkillMasteryTier) -> some View {
        let selected = tier == option
        return Button { tier = option } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(option.code)
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(SlashWODColor.accent.color(for: scheme).opacity(0.10), in: Capsule())
                VStack(alignment: .leading, spacing: 4) {
                    Text(option.title).font(.subheadline.bold())
                    Text(detail(option)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SlashWODColor.accent.color(for: scheme)).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(10)
            .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder((selected ? SlashWODColor.accent : .border).color(for: scheme))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func detail(_ tier: SkillMasteryTier) -> String {
        switch tier {
        case .unmastered: "先练基础，WOD 用已掌握的前置动作。"
        case .assisted: "技巧段练动作路径，WOD 用熟练的辅助变式。"
        case .singleBreakthrough: "大次数降量，拆成少量单下。"
        case .fatigueUnbroken: "按当天状态保留原动作，用最大连做数规划拆组。"
        }
    }
}
#endif
