import SlashWODCore
import SwiftUI
import Charts

public struct StrengthLogAIServices {
    public let gateway: any AIGateway
    public let settings: SettingsCoordinator
    public init(gateway: any AIGateway, settings: SettingsCoordinator) {
        self.gateway = gateway; self.settings = settings
    }
}
public extension EnvironmentValues {
    @Entry var strengthLogAI: StrengthLogAIServices? = nil
}

public struct StrengthLogEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var prefill: StrengthLogPrefillCoordinator
    private let settings: SettingsCoordinator?
    @State private var issue: String?
    private let record: TrainingRecord
    private let repository: any TrainingReviewRepository
    private let catalog: MovementCatalog

    public init(record: TrainingRecord, repository: any TrainingReviewRepository, catalog: MovementCatalog,
                gateway: (any AIGateway)? = nil, settings: SettingsCoordinator? = nil) {
        self.record = record; self.repository = repository; self.catalog = catalog; self.settings = settings
        _prefill = State(initialValue: StrengthLogPrefillCoordinator(record: record,
            profile: repository.snapshot().contents.abilities, catalog: catalog, gateway: gateway))
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("按实际完成修改，确认后计入相对容量。仅记录负重力量动作。")
                        .foregroundStyle(.secondary)
                }
                if let settings, prefill.eligible {
                    StrengthLogAIStatus(prefill: prefill, settings: settings)
                }
                ForEach($prefill.rows) { $row in
                    Section {
                        if let source = row.source { Text(source.label).font(.caption).foregroundStyle(.secondary) }
                        Picker("动作", selection: $row.movement) {
                            Text("选择动作").tag(Optional<MovementID>.none)
                            ForEach(catalog.movements.filter { !$0.isCustom && $0.capability == .strength }, id: \.id) { movement in
                                Text(movement.chineseName).tag(Optional(movement.id))
                            }
                        }
                        LabeledContent("重量") {
                            TextField("重量", text: $row.amount).multilineTextAlignment(.trailing)
                                #if os(iOS)
                                .keyboardType(.decimalPad)
                                #endif
                        }
                        Picker("单位", selection: $row.unit) {
                            Text("选择单位").tag(Optional<WeightUnit>.none)
                            Text("kg").tag(Optional(WeightUnit.kg))
                            Text("lb").tag(Optional(WeightUnit.lb))
                        }
                        LabeledContent("每组次数") {
                            TextField("次数", text: $row.repetitions).multilineTextAlignment(.trailing)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                        }
                        LabeledContent("组数") {
                            TextField("组数", text: $row.sets).multilineTextAlignment(.trailing)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                        }
                        if let movement = row.movement {
                            Text(referenceText(movement)).font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let notice = row.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                        Button("删除此行", role: .destructive) { prefill.rows.removeAll { $0.id == row.id } }
                    }
                }
                Section {
                    Button("添加动作") { prefill.rows.append(StrengthLogDraftRow(unit: record.startSnapshot.content.strengthAndSkill.defaultWeightUnit)) }
                    if let issue { ReviewNotice(issue) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(SlashWODColor.background.color(for: scheme))
            .navigationTitle("核对实际完成")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("确认保存", action: save).disabled(prefill.rows.isEmpty) }
            }
        }
        // 已授权时状态区起初为空，Form 不渲染空 Section，故自动识别由页面而非状态区触发。
        .onAppear { if let settings { prefill.appear(authorized: StrengthLogAIStatus.authorized(settings)) } }
        .onDisappear { prefill.cancel() }
    }

    private func referenceText(_ movement: MovementID) -> String {
        do {
            let reference: OneRepMaxReference?
            if record.strengthLog?.entries.contains(where: { $0.movement == movement }) == true {
                reference = record.strengthLog?.references.first { $0.movement == movement }
            } else {
                reference = try OneRepMaxResolver.resolve(movement, profile: repository.snapshot().contents.abilities)
            }
            guard let reference else { return "缺少 1RM，不计入" }
            return "1RM \(reference.weight.value.formatted()) \(reference.weight.unit.rawValue)\(reference.isEstimated ? " · 估算" : "")"
        } catch { return "1RM 暂不可用" }
    }
    private func save() {
        do {
            let entries = try prefill.rows.map { try $0.entry() }
            let log = try StrengthLog.confirm(entries: entries, profile: repository.snapshot().contents.abilities,
                                               previous: record.strengthLog, at: Date())
            _ = try repository.saveStrengthLog(log, for: record.id, expecting: record.strengthLog)
            dismiss()
        } catch PersistenceError.concurrentModification {
            issue = "记录已变化，请取消后重新核对。"
        } catch {
            issue = "请检查每行的动作、重量、单位、次数与组数；保存失败可重试。"
        }
    }
}

struct StrengthLogAIStatus: View {
    let prefill: StrengthLogPrefillCoordinator
    @ObservedObject var settings: SettingsCoordinator
    var draftNotes: String? = nil
    @State private var consentIssue: String?
    static func authorized(_ settings: SettingsCoordinator) -> Bool {
        settings.isEnabled && settings.consent.abilityParsing && !settings.needsServiceConfirmation
    }
    private var authorized: Bool { Self.authorized(settings) }
    var body: some View {
        Section {
            if prefill.parsing { ProgressView("正在按补记识别…") }
            if prefill.completed {
                Text("补记识别完成")
                if prefill.recognized != nil { Button("使用识别结果") { prefill.useRecognized() } }
            }
            if let failure = prefill.failure {
                Text("补记识别失败，已按课表预填").font(.footnote)
                Text(failure.message).font(.caption).foregroundStyle(.secondary)
                if failure.offersManualRetry {
                    Button("重试") { prefill.start(authorized: authorized, notes: draftNotes) }.disabled(!authorized)
                }
            }
            if !authorized {
                Text("可开启补记解析授权，按补记预填；当前使用本机课表预填。")
                Text("仅发送力量／技巧补记、该部分课表、默认重量单位及公开力量动作目录，不发送能力档案或健康数据。")
                    .font(.footnote).foregroundStyle(.secondary)
                #if os(iOS) || os(macOS)
                NavigationLink("数据用途与留存详情") { AIDataDisclosureView() }
                #endif
                Button(settings.isEnabled ? "同意并识别" : "开启 AI 并同意识别") {
                    do {
                        try settings.setConsent(.abilityParsing, to: true)
                        if !settings.isEnabled { try settings.setEnabled(true) }
                        prefill.start(authorized: authorized, notes: draftNotes)
                    } catch { consentIssue = "授权选择未能保存，尚未发送文字。" }
                }
            }
            if authorized, let draftNotes, !prefill.parsing {
                Button("从力量备注识别") { prefill.start(authorized: true, notes: draftNotes) }
            }
            if let consentIssue { Text(consentIssue) }
        }
        .onChange(of: settings.isEnabled) { _, value in if !value { prefill.cancel() } }
        .onChange(of: settings.consent.abilityParsing) { _, value in if !value { prefill.cancel() } }
        .onChange(of: settings.needsServiceConfirmation) { _, value in if value { prefill.cancel() } }
    }
}

struct StrengthVolumeSummary: View {
    let log: StrengthLog
    let catalog: MovementCatalog?
    var body: some View {
        switch Result(catching: { try RelativeVolume.calculate(log) }) {
        case .success(let result):
            Text(result.total.map(RelativeVolume.formatted) ?? "暂无数据").font(.title.bold())
            Text("折合满负荷次数").font(.caption).foregroundStyle(.secondary)
            ForEach(Array(log.entries.enumerated()), id: \.offset) { _, entry in
                Text("\(name(entry.movement)) · \(entry.weight.value.formatted()) \(entry.weight.unit.rawValue) × \(entry.repetitions.value) 次 × \(entry.sets) 组")
                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ForEach(result.movements, id: \.movement) { item in
                AdaptiveRow {
                    Text(name(item.movement))
                    Text(RelativeVolume.formatted(item.value)).fontWeight(.semibold)
                }
                if let reference = log.references.first(where: { $0.movement == item.movement }) {
                    Text("1RM \(reference.weight.value.formatted()) \(reference.weight.unit.rawValue)\(reference.isEstimated ? " · 估算" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(result.excludedMovements.sorted { $0.rawValue < $1.rawValue }, id: \.self) { movement in
                Text("\(name(movement)) · 缺少 1RM，不计入").font(.footnote).foregroundStyle(.secondary)
            }
            if !result.excludedMovements.isEmpty { ReviewNotice("有动作未计入合计") }
            if result.exceedsReference { ReviewNotice("实际重量超过 1RM，参考可能过期") }
        case .failure: ReviewNotice("相对容量暂不可用")
        }
    }
    private func name(_ movement: MovementID) -> String { catalog?.movement(id: movement)?.chineseName ?? "力量动作" }
}

struct RelativeVolumeStatisticsCard: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    let records: [TrainingRecord]
    let month: YearMonth
    let calendar: Calendar
    let catalog: MovementCatalog?

    var body: some View {
        ReviewCard {
            Text("相对容量").font(.headline)
            switch Result(catching: { try TrainingStatistics.relativeVolumeTrend(records: records, through: month, calendar: calendar) }) {
            case .success(let trend):
                if let current = trend.last {
                    Text(current.total.map(RelativeVolume.formatted) ?? "暂无数据").font(.title.bold())
                    Text("折合满负荷次数").font(.caption).foregroundStyle(.secondary)
                    Text("本月 \(current.trainingCount) 次训练中 \(current.confirmedCount) 次已核对")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    if trend.contains(where: { $0.total != nil }) {
                        Text("近 6 个月").font(.subheadline)
                        Chart(Array(trend.enumerated()), id: \.offset) { index, value in
                            if let total = value.total {
                                BarMark(x: .value("月份", "\(value.month.month)月"), y: .value("相对容量", NSDecimalNumber(decimal: total).doubleValue))
                                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                                    .accessibilityLabel("\(value.month.year)年\(value.month.month)月")
                                    .accessibilityValue(RelativeVolume.formatted(total))
                            }
                        }
                        .chartXScale(domain: trend.map { "\($0.month.month)月" })
                        .chartXAxis(size.isAccessibilitySize ? .hidden : .automatic)
                        .frame(height: size.isAccessibilitySize ? 240 : 160)
                        // 大字号提供完整文本，图中缺数据月份不伪造零柱。
                        if size.isAccessibilitySize {
                            ForEach(Array(trend.enumerated()), id: \.offset) { _, value in
                                Text("\(value.month.month)月 · \(value.total.map(RelativeVolume.formatted) ?? "暂无数据")")
                                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    ForEach(current.movements, id: \.movement) { item in
                        AdaptiveRow {
                            Text(catalog?.movement(id: item.movement)?.chineseName ?? "力量动作")
                            Text(RelativeVolume.formatted(item.value)).fontWeight(.semibold)
                        }
                    }
                    if current.usesEstimatedReference { ReviewNotice("含估算 1RM") }
                    if !current.excludedMovements.isEmpty { ReviewNotice("有动作缺少 1RM，未计入合计") }
                    if current.exceedsReference { ReviewNotice("有重量超过 1RM，参考可能过期") }
                }
            case .failure: ReviewNotice("相对容量暂不可用")
            }
            Text("仅统计已核对的力量／技巧部分").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
