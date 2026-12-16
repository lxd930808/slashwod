#if os(iOS) || os(macOS)
import SwiftUI
import SlashWODCore

func kgLabel(_ value: Decimal) -> String { "\(ReviewText.decimal(value)) kg" }

extension PlateCalculator.Plan {
    func name(_ i: Int) -> String {
        if i == 0 { return steps[0].after.platesPerSide.isEmpty ? "空杆" : "起始" }
        return i == steps.count - 1 ? "正式组" : "热身 \(i)"
    }
}

struct PlatePlanEditor: View {
    let target: PlateCalculator.Load
    let plan: PlateCalculator.Plan
    @Binding var bar: PlateCalculator.Bar
    @Binding var configuring: Bool
    @Binding var edited: PlateCalculator.Plan?
    @State private var selection: Stage?

    private struct Stage: Identifiable { let id: Int }
    var body: some View {
        controls(plan)
        AdaptiveRow {
            V3SectionTitle("配重计划")
            Spacer()
            Picker("装片策略", selection: Binding(get: { plan.strategy }, set: { edited = plan.using($0) })) {
                Text("少换片").tag(PlateCalculator.Strategy.preserve)
                Text("少用片").tag(PlateCalculator.Strategy.compact)
            }.pickerStyle(.menu)
        }
        ReviewCard {
            HStack {
                Text("阶段与总重")
                Spacer()
                Text("每侧 · 由内向外（kg）")
            }.font(.caption).foregroundStyle(.secondary)
            VStack(spacing: 4) {
                ForEach(plan.steps.indices, id: \.self) { i in
                    if i > 0 { Divider() }
                    let step = plan.steps[i]
                    Button {
                        if i == plan.steps.count - 1 { configuring = true }
                        else { selection = Stage(id: i) }
                    } label: {
                        AdaptiveRow(spacing: 8) {
                            HStack {
                                Image(systemName: i == plan.steps.count - 1 ? "checkmark.circle.fill" : "\(i).circle")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(kgLabel(step.after.totalKg)).font(.headline)
                                    Text(plan.name(i)).font(.caption).foregroundStyle(.secondary)
                                }.fixedSize(horizontal: true, vertical: false)
                            }
                            Spacer(minLength: 0)
                            PlateChips(plates: step.after.platesPerSide)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        Text("点选起始或热身组可调整总重。修改组数会重新分配中间重量。配片按标准公斤片计算，请核对两侧实际装片。")
            .font(.footnote).foregroundStyle(.secondary)
            .sheet(item: $selection) { stage in
                PlateStageEditor(plan: plan, index: stage.id) { edited = $0 }
            }
    }

    private func controls(_ plan: PlateCalculator.Plan) -> some View {
        let start = plan.steps[0].after.totalKg
        let ticks = NSDecimalNumber(decimal: (target.totalKg - start) / 2.5).intValue
        return AdaptiveRow {
            Picker("杠铃杆", selection: $bar) {
                Text("20 kg 杆").tag(PlateCalculator.Bar.men)
                Text("15 kg 杆").tag(PlateCalculator.Bar.women)
            }.pickerStyle(.menu)
            Spacer(minLength: 0)
            Stepper("热身 \(plan.warmups) 组", value: Binding(get: { plan.warmups }, set: { count in
                edited = PlateCalculator.Plan(bar: target.bar, startKg: start, targetKg: target.totalKg,
                                              warmups: count, strategy: plan.strategy)
            }), in: 0...min(5, max(0, ticks - 1))).font(.subheadline.bold())
        }.padding(.horizontal, 12).padding(.vertical, 4)
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct PlateStageEditor: View {
    let plan: PlateCalculator.Plan
    let index: Int
    let save: (PlateCalculator.Plan) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(plan: PlateCalculator.Plan, index: Int, save: @escaping (PlateCalculator.Plan) -> Void) {
        self.plan = plan
        self.index = index
        self.save = save
        _text = State(initialValue: ReviewText.decimal(plan.steps[index].after.totalKg))
    }

    var body: some View {
        let updated = (try? ReviewText.inputDecimal(text)).flatMap { plan.editing(index: index, kg: $0) }
        NavigationStack {
            ReviewPage {
                ReviewCard {
                    Text("含杆总重（kg）").font(.headline)
                    TextField("总重", text: $text).font(.largeTitle.bold())
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    HStack {
                        ForEach([-5, -2.5, 2.5, 5] as [Decimal], id: \.self) { delta in
                            Button((delta > 0 ? "+" : "") + ReviewText.decimal(delta)) {
                                if let value = try? ReviewText.inputDecimal(text) {
                                    text = ReviewText.decimal(value + delta)
                                }
                            }.buttonStyle(.bordered).frame(maxWidth: .infinity)
                                .accessibilityLabel("\(delta > 0 ? "增加" : "减少")总重 \(ReviewText.decimal(abs(delta))) 公斤")
                        }
                    }
                    if let updated { Text(updated.steps[index].after.summary) }
                    else { ReviewNotice("请按 2.5 kg 调整，不能低于杆重，且各组必须严格递增。") }
                }
                Button("应用到计划") {
                    if let updated { save(updated); dismiss() }
                }.buttonStyle(DesignButtonStyle()).disabled(updated == nil)
            }
            .navigationTitle(index == 0 ? "调整起始重量" : "调整热身 \(index)")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .frame(minWidth: 300, minHeight: 360)
        .presentationDetents([.medium, .large])
    }
}
#endif
