#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

public struct PreWorkoutCheckInSheet: View {
    let summary: ReadinessCheckInSummary
    let save: (PreWorkoutFeeling) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var draft: PreWorkoutDraft
    @State private var failed = false

    public init(summary: ReadinessCheckInSummary, save: @escaping (PreWorkoutFeeling) throws -> Void) {
        self.summary = summary
        self.save = save
        _draft = State(initialValue: PreWorkoutDraft(current: summary.checkIn))
    }

    public var body: some View {
        ReviewPage {
            Text("今天感觉如何？").font(.title.bold())
            ReviewCard {
                Text(summary.systemEstimate).font(.headline)
                if let result = summary.result {
                    if !result.basis.isEmpty { Text(result.basis).font(.subheadline) }
                    if !result.missingSignals.isEmpty {
                        Text("未纳入 · " + result.missingSignals.joined(separator: "、")).font(.caption)
                    }
                }
                Text("你的感受会单独记录，不覆盖设备读数").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(PreWorkoutFeeling.allCases) { feeling in
                let selected = draft.feeling == feeling
                Button { draft.feeling = feeling } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(feeling.label).font(.headline)
                            Text(feeling.description).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle((selected ? SlashWODColor.accent : .textSecondary).color(for: scheme))
                    }
                    .frame(minHeight: 44).padding()
                    .background(SlashWODColor.card.color(for: scheme), in: RoundedRectangle(cornerRadius: 18))
                    .overlay {
                        if selected { RoundedRectangle(cornerRadius: 18).stroke(SlashWODColor.accent.color(for: scheme), lineWidth: 2) }
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
            }
            if failed { ReviewNotice("自评未能保存，请重试。") }
            Button("确认自评") {
                do { try draft.confirm(save); dismiss() }
                catch { failed = true }
            }.buttonStyle(DesignButtonStyle()).disabled(draft.feeling == nil)
            Button("暂时跳过") { dismiss() }.buttonStyle(DesignButtonStyle(primary: false))
        }
    }
}

public struct PreWorkoutCheckInCard: View {
    let summary: ReadinessCheckInSummary
    let edit: () -> Void
    let today: () -> Void
    let adjust: (() -> Void)?
    public init(summary: ReadinessCheckInSummary, edit: @escaping () -> Void,
                today: @escaping () -> Void, adjust: (() -> Void)? = nil) {
        self.summary = summary
        self.edit = edit
        self.today = today
        self.adjust = adjust
    }
    public var body: some View {
        ReviewCard {
            Text("今天感觉如何？").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if let feeling = summary.checkIn?.feeling {
                AdaptiveRow {
                    Text("练前自评 · " + feeling.label).font(.headline)
                    Spacer(minLength: 0)
                    Button("修改", action: edit)
                }
                Text(summary.systemEstimate).font(.caption).foregroundStyle(.secondary)
                Text(summary.advice).font(.subheadline)
                if feeling == .tired, let adjust {
                    Button("查看调整方案", action: adjust).buttonStyle(DesignButtonStyle())
                } else {
                    Button("返回今日训练", action: today).buttonStyle(DesignButtonStyle(primary: false))
                }
            } else {
                Text("你的感受会单独记录，不覆盖设备读数").font(.subheadline).foregroundStyle(.secondary)
                Button("说说体感", action: edit).buttonStyle(DesignButtonStyle())
            }
        }
    }
}
#endif
