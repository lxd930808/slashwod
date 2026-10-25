import SlashWODCore
import SwiftUI
import Charts

public struct StrengthLogEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var rows: [StrengthLogDraftRow]
    @State private var issue: String?
    private let record: TrainingRecord
    private let repository: any TrainingReviewRepository
    private let catalog: MovementCatalog

    public init(record: TrainingRecord, repository: any TrainingReviewRepository, catalog: MovementCatalog) {
        self.record = record; self.repository = repository; self.catalog = catalog
        _rows = State(initialValue: record.strengthLog?.entries.map(StrengthLogDraftRow.init(entry:))
            ?? ((try? LocalStrengthLogParser(catalog: catalog).parse(record.startSnapshot.content.strengthAndSkill,
                    profile: repository.snapshot().contents.abilities)) ?? []))
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("按实际完成修改，确认后计入相对容量。仅记录负重力量动作。")
                        .foregroundStyle(.secondary)
                }
                ForEach($rows) { $row in
                    Section {
                        Picker("动作", selection: $row.movement) {
                            Text("选择动作").tag(Optional<MovementID>.none)
                            ForEach(catalog.movements.filter { $0.capability == .strength }, id: \.id) { movement in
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
                        Button("删除此行", role: .destructive) { rows.removeAll { $0.id == row.id } }
                    }
                }
                Section {
                    Button("添加动作") { rows.append(StrengthLogDraftRow(unit: record.startSnapshot.content.strengthAndSkill.defaultWeightUnit)) }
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
                ToolbarItem(placement: .confirmationAction) { Button("确认保存", action: save).disabled(rows.isEmpty) }
            }
        }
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
            let entries = try rows.map { try $0.entry() }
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
