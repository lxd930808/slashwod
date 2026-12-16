#if os(iOS)
import SwiftUI
import SlashWODCore

public struct CoursePlateEditor: View {
    private struct Entry: Identifiable {
        let stage: WorkoutStage
        var id: String { stage.id }
        let choices: [Decimal]
        let source: String?
        var enabled: Bool
        var target: String
        var warmups: Int
        var compact: Bool

        func item(_ bar: PlateCalculator.Bar) -> StagePlates? {
            guard enabled, let value = Decimal(string: target.replacingOccurrences(of: ",", with: ".")),
                  target.range(of: #"^\d+(?:[.,]\d+)?$"#, options: .regularExpression) != nil else { return nil }
            return StagePlates(stage: stage, bar: bar, targetKg: value, warmups: warmups, compact: compact)
        }
    }

    @State private var entries: [Entry]
    @State private var bar: PlateCalculator.Bar
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    private let save: ([StagePlates]) throws -> Void
    @ObservedObject private var coordinator: CaptureCoordinator
    private let version: PlanVersionID

    public init(coordinator: CaptureCoordinator, plan: ConfirmedPlan, selected: WorkoutStage, abilities: AbilityProfile,
                catalog: MovementCatalog, save: @escaping ([StagePlates]) throws -> Void) {
        self.save = save
        self.coordinator = coordinator
        self.version = plan.version
        _bar = State(initialValue: plan.coursePlates?.first?.bar ?? .men)
        _entries = State(initialValue: plan.content.effectiveStages.compactMap { stage -> Entry? in
            let old = plan.coursePlates?.first { $0.stageID == stage.id }
            let options = StagePlates.choices(in: stage.text)
            guard StagePlates.offersAssistant(stage) || old != nil else { return nil }
            let percent = StagePlates.percentageTarget(stage: stage, plan: plan, abilities: abilities, catalog: catalog)
            let value = old?.targetKg ?? (options.isEmpty ? percent?.kg : options.count == 1 ? options.first : nil)
            let source = old != nil ? "本次已保存" : options.isEmpty ? percent?.source : "课表重量 · 单位 kg"
            return Entry(stage: stage, choices: options, source: source,
                         enabled: old != nil || selected.id == stage.id,
                         target: value.map { $0.description } ?? "", warmups: old?.warmups ?? 3, compact: old?.compact ?? false)
        })
    }

    private var items: [StagePlates] { entries.compactMap { $0.item(bar) } }
    public var body: some View {
        let status = coordinator.plateSaveState(version: version)
        ReviewPage {
            Picker("杠铃", selection: $bar) {
                ForEach(PlateCalculator.Bar.allCases) { bar in Text("\(bar.rawValue) kg 杆").tag(bar) }
            }.pickerStyle(.segmented)
            ForEach($entries) { $entry in
                ReviewCard {
                    Toggle(entry.stage.title, isOn: $entry.enabled).font(.headline)
                    Text(entry.stage.text).font(.subheadline).foregroundStyle(.secondary)
                    if entry.enabled { editor($entry) }
                }
            }
            Text("仅用于本次待练。空杆和热身不计正式组，转场换片不会启动 WOD。").font(.footnote)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("配重助手").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                switch status {
                case .generating:
                    HStack {
                        ProgressView()
                        Text("个人建议生成中，可继续调整，完成后即可保存。").font(.footnote)
                    }
                case .changed: ReviewNotice("待练课表已变化，请返回查看最新课表。")
                case .training: ReviewNotice("训练已开始，本次配重已锁定。")
                case .ready:
                    if let error { ReviewNotice(error) }
                }
                Button(entries.contains(where: \.enabled) ? "保存并同步到 Watch" : "清除本次配重") {
                    do { try save(items); dismiss() }
                    catch { self.error = "配重未保存，请检查训练状态后重试。" }
                }.buttonStyle(DesignButtonStyle(primary: true))
                    .disabled(status != .ready || entries.filter(\.enabled).count != items.count)
            }
            .padding().background(.bar)
        }
    }

    @ViewBuilder private func editor(_ entry: Binding<Entry>) -> some View {
        let row = entry.wrappedValue
        if let source = row.source { Text(source).font(.footnote.bold()) }
        if row.choices.count > 1 {
            Text("选择本次重量，或直接输入").font(.footnote)
            HStack {
                ForEach(row.choices.indices, id: \.self) { i in
                    Button("\(row.choices[i].formatted()) kg") { entry.target.wrappedValue = row.choices[i].description }
                        .buttonStyle(.bordered)
                        .overlay(Capsule().strokeBorder(.tint, lineWidth: row.target == row.choices[i].description ? 2 : 0))
                }
            }
        }
        HStack {
            Text("目标总重")
            TextField("含杆", text: entry.target).keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing).font(.title2.bold())
            Text("kg")
        }
        if row.stage.partRole == .strengthAndSkill {
            Picker("换片策略", selection: entry.compact) {
                Text("尽量不卸片").tag(false)
                Text("少用片").tag(true)
            }.pickerStyle(.segmented)
            Stepper("递增热身 \(row.warmups) 组", value: entry.warmups, in: 0...5)
        }
        if let item = row.item(bar), let last = item.steps.last {
            let steps = item.steps
            Text("实际配重 \(item.targetKg.formatted()) kg").font(.headline)
            if row.stage.partRole == .strengthAndSkill {
                Text(steps.map { $0.after.totalKg.formatted() }.joined(separator: " → ") + " kg").font(.subheadline.bold())
                if item.warmups < row.warmups { Text("按可用重量缩至 \(item.warmups) 组热身").font(.caption) }
                PlateDiagram(load: last.after)
            } else if let index = entries.firstIndex(where: { $0.id == row.id }), index > 0,
                      entries[index - 1].stage.partRole == .strengthAndSkill,
                      let previous = entries[index - 1].item(bar)?.steps.last?.after,
                      let swap = PlateCalculator.change(from: previous, targetKg: item.targetKg) {
                Text("沿用上一段 \(previous.totalKg.formatted()) kg 杠铃").font(.footnote)
                PlateInstructions(change: swap)
                AdaptiveRow {
                    Text("换片后每侧 · 由内向外").font(.footnote)
                    Spacer()
                    PlateChips(plates: swap.after.platesPerSide)
                }
            } else { PlateInstructions(change: last) }
        } else { Text("请输入 \(bar.rawValue) 至 1000 kg 的总重").font(.footnote) }
    }
}
#endif
