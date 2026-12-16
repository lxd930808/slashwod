#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

struct PlateDiagram: View {
    let load: PlateCalculator.Load
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let steel = SlashWODColor.barbellSleeve.color(for: scheme)
        let metal = LinearGradient(colors: [steel.opacity(0.7), .white, steel, .gray, steel],
                                   startPoint: .top, endPoint: .bottom)
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                let width = load.platesPerSide.reduce(CGFloat.zero) { $0 + $1.visual.width }
                let scale = min(1, max(0, proxy.size.width - 90) / max(1, width))
                HStack(spacing: 0) {
                    Rectangle().fill(metal).frame(width: 42, height: 12)
                    RoundedRectangle(cornerRadius: 2).fill(metal).frame(width: 13, height: 34)
                    ForEach(load.platesPerSide.indices, id: \.self) { i in
                        let visual = load.platesPerSide[i].visual
                        let color = visual.color.color(for: scheme)
                        RoundedRectangle(cornerRadius: 4).fill(color.gradient)
                            .overlay(alignment: .trailing) {
                                Ellipse().fill(color).overlay(Ellipse().stroke(.black.opacity(0.24)))
                                    .frame(width: visual.width * scale * 0.48)
                            }.frame(width: visual.width * scale, height: visual.height * 1.8)
                    }
                    RoundedRectangle(cornerRadius: 2).fill(metal).frame(height: 20)
                }.frame(maxHeight: .infinity)
            }.frame(height: 106).accessibilityHidden(true)
            AdaptiveRow {
                Text("每侧 \(kgLabel(load.perSideKg))").font(.subheadline.bold())
                Spacer(minLength: 0)
                PlateChips(plates: load.platesPerSide)
            }
        }
    }
}

struct PlateInstructions: View {
    let change: PlateCalculator.Change
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        AdaptiveRow {
            V3SectionTitle("每侧操作")
            Spacer()
            Text("\(ReviewText.decimal(change.before.totalKg)) → \(kgLabel(change.after.totalKg))")
                .font(.footnote).foregroundStyle(.secondary)
        }
        ReviewCard {
            if change.removed.isEmpty && change.added.isEmpty { Text("保持当前配重") }
            if !change.removed.isEmpty { action("卸下", change.removed, .accent) }
            if !change.added.isEmpty { action("加上", change.added, .confirmed) }
            if !change.kept.isEmpty {
                Divider()
                Text("内侧保留 " + change.kept.map { ReviewText.decimal($0.kilograms) }.joined(separator: " + ") + " kg")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    private func action(_ verb: String, _ plates: [PlateCalculator.Plate], _ token: SlashWODColor) -> some View {
        AdaptiveRow {
            Text(verb).font(.title3.bold()).foregroundStyle(token.color(for: scheme))
            Spacer()
            PlateChips(plates: plates)
        }
    }
}

struct PlateSessionView: View {
    let plan: PlateCalculator.Plan
    let title: String
    @State private var index = 0
    @State private var finished = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let step = plan.steps[index]
        let last = index == plan.steps.count - 1
        ReviewPage(topPadding: 8) {
            AdaptiveRow {
                Text(title).font(.headline)
                Spacer()
                Text("\(step.after.bar.rawValue) kg 杆").foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                ForEach(plan.steps.indices, id: \.self) { i in
                    let token: SlashWODColor = i < index || finished ? .confirmed : i == index ? .accent : .unknown
                    VStack {
                        Capsule().fill(token.color(for: scheme)).frame(height: 4)
                        Text(ReviewText.decimal(plan.steps[i].after.totalKg)).font(.caption.bold()).minimumScaleFactor(0.6)
                    }.frame(maxWidth: .infinity)
                }
            }.accessibilityHidden(true)
            V3HeroCard {
                HStack {
                    Text(finished ? "已完成" : plan.name(index)).foregroundStyle(SlashWODColor.heroAccent.color(for: scheme))
                    Spacer()
                    Text("\(index + 1) / \(plan.steps.count)").monospaced()
                }.font(.headline)
                Text(kgLabel(step.after.totalKg)).font(.system(size: 52, weight: .heavy))
                    .frame(maxWidth: .infinity).minimumScaleFactor(0.6)
                PlateDiagram(load: step.after)
            }
            if finished {
                Text("已达到目标重量。转入 WOD 前请核对杆上实际装片。")
            } else if index == 0 {
                Text("先核对两侧起始装片，图中从左到右为内侧到外侧。")
            } else { PlateInstructions(change: step) }
            if !last {
                ReviewCard {
                    AdaptiveRow {
                        Text("下一组 · \(plan.name(index + 1))").foregroundStyle(.secondary)
                        Spacer()
                        Text(kgLabel(plan.steps[index + 1].after.totalKg)).bold()
                    }
                }
            }
        }
        .navigationTitle("渐进配重")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .safeAreaInset(edge: .bottom) {
            HStack {
                if index > 0 || finished {
                    Button {
                        if finished { finished = false } else { index -= 1 }
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 48)
                    }.buttonStyle(.plain).accessibilityLabel("查看上一步")
                }
                if finished {
                    NavigationLink("用当前配重转入 WOD") { PlateTransferView(initial: step.after) }
                        .buttonStyle(DesignButtonStyle())
                } else {
                    Button(last ? "完成正式组" : "完成，下一组") {
                        if last { finished = true } else { index += 1 }
                    }.buttonStyle(DesignButtonStyle())
                }
            }.padding().background(.regularMaterial)
        }
    }
}
#endif
