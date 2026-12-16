#if os(iOS) || os(macOS)
import SwiftUI
import SlashWODCore

struct PlateTransferView: View {
    let initial: PlateCalculator.Load
    @State private var current: PlateCalculator.Load
    @State private var editing = false
    @State private var target = ""
    @State private var complete = false
    @Environment(\.colorScheme) private var scheme

    init(initial: PlateCalculator.Load) {
        self.initial = initial
        _current = State(initialValue: initial)
    }

    private var change: PlateCalculator.Change? {
        guard let kg = try? ReviewText.inputDecimal(target) else { return nil }
        return PlateCalculator.change(from: current, targetKg: kg)
    }

    var body: some View {
        ReviewPage(topPadding: 8) {
            AdaptiveRow {
                Text("从当前重量开始").font(.title2.bold())
                Spacer()
                if current != initial {
                    Button("恢复起始") { current = initial; complete = false }.font(.footnote)
                }
            }
            ReviewCard {
                AdaptiveRow {
                    Text("杆上已有 · \(current.bar.rawValue) kg 杆").font(.headline)
                    Spacer()
                    Button("核对装片") { editing = true }
                }
                Text(kgLabel(current.totalKg)).font(.largeTitle.bold())
                PlateDiagram(load: current)
            }
            V3HeroCard {
                Text("WOD 目标总重（含杆）").font(.headline)
                HStack {
                    TextField("输入重量", text: $target, prompt: Text("输入重量")
                        .foregroundColor(SlashWODColor.heroTextSecondary.color(for: scheme)))
                        .textFieldStyle(.plain).font(.largeTitle.bold())
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                        .onChange(of: target) { complete = false }
                    Text("kg").bold()
                }
                HStack {
                    ForEach([-10, -5, 5, 10], id: \.self) { delta in
                        let next = ((try? ReviewText.inputDecimal(target)) ?? current.totalKg) + Decimal(delta)
                        Button {
                            target = ReviewText.decimal(next)
                        } label: {
                            Text(delta > 0 ? "+\(delta)" : "\(delta)").font(.subheadline.bold())
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                            .accessibilityLabel("\(delta > 0 ? "增加" : "减少")总重 \(abs(delta)) 公斤")
                            .disabled(next < Decimal(current.bar.rawValue) || next > 1000)
                    }
                }
            }
            if complete {
                Label("已完成换片，杆上重量已更新", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(SlashWODColor.confirmed.color(for: scheme))
            } else if let change {
                if (try? ReviewText.inputDecimal(target)) != change.after.totalKg {
                    ReviewNotice("按可装重量取整为 \(kgLabel(change.after.totalKg))。")
                }
                PlateInstructions(change: change)
                ReviewCard {
                    AdaptiveRow {
                        Text("完成后每侧").font(.footnote)
                        Spacer()
                        PlateChips(plates: change.after.platesPerSide)
                    }
                }
                Text("两侧相同。卸片从外到内，加片按显示顺序。").font(.footnote).foregroundStyle(.secondary)
            } else if !target.isEmpty {
                ReviewNotice("请输入 \(current.bar.rawValue) 至 1000 kg 的总重。")
            } else {
                Text("核对杆上已有的片，再输入目标或从当前重量加减。").foregroundStyle(.secondary)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("WOD 转场")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .safeAreaInset(edge: .bottom) {
            Button(complete ? "再次调整重量" : "已完成换片") {
                if complete { target = ""; complete = false }
                else if let change { current = change.after; complete = true }
            }.buttonStyle(DesignButtonStyle()).disabled(!complete && change == nil)
                .padding().background(.regularMaterial)
        }
        .sheet(isPresented: $editing) {
            PlateStackEditor(load: current) { current = $0; complete = false }
        }
    }
}

private struct PlateStackEditor: View {
    @State private var bar: PlateCalculator.Bar
    @State private var stack: [PlateCalculator.Plate]
    let save: (PlateCalculator.Load) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    init(load: PlateCalculator.Load, save: @escaping (PlateCalculator.Load) -> Void) {
        _bar = State(initialValue: load.bar)
        _stack = State(initialValue: load.platesPerSide)
        self.save = save
    }

    var body: some View {
        let load = PlateCalculator.loaded(bar: bar, plates: stack)
        NavigationStack {
            ReviewPage {
                Picker("杠铃杆", selection: $bar) {
                    Text("20 kg 杆").tag(PlateCalculator.Bar.men)
                    Text("15 kg 杆").tag(PlateCalculator.Bar.women)
                }.pickerStyle(.segmented)
                Text("每侧从内向外点选，重复点选可添加多片。")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))]) {
                    ForEach(PlateCalculator.Plate.allCases, id: \.self) { plate in
                        Button { stack.append(plate) } label: {
                            PlateChips(plates: [plate]).frame(maxWidth: .infinity, minHeight: 48)
                                .background(SlashWODColor.card.color(for: scheme), in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain)
                            .disabled(load.totalKg + 2 * plate.kilograms > 1000)
                    }
                }
                ReviewCard {
                    Text(kgLabel(load.totalKg)).font(.title.bold())
                    PlateDiagram(load: load)
                    HStack {
                        Button("清空重选") { stack.removeAll() }
                        Spacer()
                        Button("撤销一片") { _ = stack.popLast() }
                    }.disabled(stack.isEmpty)
                }
                Button("确认两侧相同") { save(load); dismiss() }
                    .buttonStyle(DesignButtonStyle()).disabled(load.totalKg > 1000)
            }.navigationTitle("核对当前装片")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }.frame(minWidth: 300, minHeight: 420)
    }
}
#endif
