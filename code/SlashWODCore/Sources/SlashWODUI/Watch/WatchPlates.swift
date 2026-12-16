import SlashWODCore
import SwiftUI

extension PlateCalculator.Plate {
    var visual: (color: SlashWODColor, width: CGFloat, height: CGFloat, darkLabel: Bool) {
        switch self {
        case .red: (.plateRed, 37, 56, false)
        case .blue: (.plateBlue, 32, 56, false)
        case .yellow: (.plateYellow, 27, 56, true)
        case .green: (.plateGreen, 22, 56, false)
        case .white: (.plateWhite, 18, 46, true)
        case .black: (.plateBlack, 15, 40, false)
        case .fractional: (.plateFractional, 13, 34, true)
        }
    }
}

struct PlateChips: View {
    let plates: [PlateCalculator.Plate]
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if plates.isEmpty { Text("空杆").font(.footnote) }
        else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    ForEach(plates.indices, id: \.self) { i in
                        let plate = plates[i]
                        Text(ReviewText.decimal(plate.kilograms)).font(.footnote.bold())
                            .foregroundStyle(SlashWODColor.textPrimary.color(for: plate.visual.darkLabel ? .light : .dark))
                            .padding(.horizontal, 4).frame(minWidth: 30, minHeight: 30)
                            .background(plate.visual.color.color(for: scheme), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.2)))
                    }
                }.fixedSize()
                Text(plates.map { ReviewText.decimal($0.kilograms) }.joined(separator: " + "))
                    .font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
            }.accessibilityElement(children: .ignore).accessibilityLabel(plates.map(\.summary).joined(separator: "，"))
        }
    }
}


struct WatchPlates: View {
    @State private var editing = false
    @State private var stack: [PlateCalculator.Plate] = []
    let guide: PlateGuide
    let command: (WatchWorkoutCommand) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                let change = guide.change
                if !guide.ready && guide.steps.count > 1 {
                    ProgressView(value: Double(guide.index + 1), total: Double(guide.steps.count))
                    Text("第 \(guide.index + 1) / \(guide.steps.count) 步").font(.caption2)
                }
                Text(guide.title).font(.caption.bold()).foregroundStyle(SlashWODColor.attention.color(for: .dark))
                Text("\(change.after.totalKg.formatted()) kg").font(.largeTitle.bold()).monospacedDigit()
                if !guide.ready {
                    Text("从 \(change.before.totalKg.formatted()) kg 开始 · 每侧").font(.caption2)
                    row("保留", change.kept)
                    row("先卸", change.removed)
                    row("加片", change.added)
                }
                if guide.ready || change.added.isEmpty && change.removed.isEmpty {
                    Text("每侧 · 内 → 外").font(.caption2)
                    PlateChips(plates: change.after.platesPerSide)
                }
                if guide.ready {
                    Button("返回训练") { dismiss() }
                } else {
                    Button(guide.isFinal ? "已装好" : "完成热身 ›") { send(.next) }
                        .buttonStyle(WatchTrainingButtonStyle(primary: true, compact: true))
                    if guide.transition { Text("换片后仍在过渡，单独开始 WOD。").font(.caption2) }
                    if guide.stage.partRole == .wod {
                        Button("核对当前装片") {
                            stack = change.before.platesPerSide
                            editing = true
                        }
                    }
                    if guide.index > 0 { Button("上一步") { send(.back) } }
                    if !guide.isFinal { Button("跳至目标重量") { send(.skip) } }
                }
            }
        }
        .sheet(isPresented: $editing) {
            ScrollView {
                VStack(alignment: .leading) {
                    Text("每侧 · 由内向外").font(.caption)
                    PlateChips(plates: stack)
                    Text("\(PlateCalculator.loaded(bar: guide.change.before.bar, plates: stack).totalKg.formatted()) kg")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))]) {
                        ForEach(PlateCalculator.Plate.allCases, id: \.rawValue) { plate in
                            Button { stack.append(plate) } label: { PlateChips(plates: [plate]) }
                                .disabled(stack.count >= 24)
                        }
                    }
                    Button("撤下最外片") { _ = stack.popLast() }.disabled(stack.isEmpty)
                    Button("清空至空杆") { stack.removeAll() }
                    Button("重新计算") { send(.stack(stack)); editing = false }
                        .buttonStyle(WatchTrainingButtonStyle(primary: true, compact: true))
                }
            }
        }
        .onChange(of: guide.ready) { _, ready in if ready { dismiss() } }
    }

    @ViewBuilder private func row(_ title: String, _ plates: [PlateCalculator.Plate]) -> some View {
        if !plates.isEmpty {
            AdaptiveRow(spacing: 5) {
                Text(title).font(.caption.bold())
                PlateChips(plates: plates)
            }
        }
    }

    private func send(_ action: PlateCommand.Action) { command(.plateStep(guide.command(action))) }
}
