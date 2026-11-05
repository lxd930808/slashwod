// 准备状态只有 iPhone 入口，且 DisclosureGroup 在 watchOS 不可用。
#if os(iOS) || os(macOS)
import SwiftUI
import Charts
import SlashWODCore

public enum ReadinessDisplayText {
    public static func recoveryAverages(for result: ReadinessResult) -> String {
        "近 7 天均值：HRV \(value(result.hrv.mean, suffix: "ms")) · 静息 \(value(result.restingHeartRate.mean, suffix: "bpm"))"
    }
    public static func sleep(for result: ReadinessResult) -> String {
        "睡眠：昨晚 \(value(result.lastNightSleepHours, suffix: "小时")) · 近 7 天均值 \(value(result.sleep.mean, suffix: "小时"))"
    }
    public static func shortSleepNotice(for result: ReadinessResult) -> String? {
        result.hasShortSleep ? "昨晚记录不足 6 小时，可按身体感受调整强度。这条提示不改变上方结论。" : nil
    }
    private static func value(_ value: Double?, suffix: String) -> String {
        value.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) \(suffix)" } ?? "暂无数据"
    }
}

public struct ReadinessSummaryCard: View {
    public let result: ReadinessResult
    public let wording: String
    public init(result: ReadinessResult, wording: String) { self.result = result; self.wording = wording }
    @Environment(\.colorScheme) private var scheme
    public var body: some View {
        ReviewCard {
            Label("训练决策参考", systemImage: result.level == .reduced ? "arrow.down.right" : "waveform.path.ecg")
                .font(.caption.bold())
                .foregroundStyle((result.level == .reduced ? SlashWODColor.attention : .confirmed).color(for: scheme))
            Text(result.level.title).font(.title2.bold())
            Text(wording).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("依据：\(result.basis)").font(.caption).foregroundStyle(.secondary)
            if let notice = ReadinessDisplayText.shortSleepNotice(for: result) {
                Text(notice).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !result.missingSignals.isEmpty {
                Text(result.availability == .loadOnly ? "未监测睡眠 · 未纳入睡眠与 HRV" :
                    "未纳入：\(result.missingSignals.joined(separator: "、"))（暂无近期数据或基线不足）")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

public struct ReadinessDetailsView: View {
    public let result: ReadinessResult
    public init(result: ReadinessResult) { self.result = result }
    public var body: some View {
        Text("分项状态").font(.headline)
        ReviewCard {
            row("恢复信号", state: result.recoveryState.rawValue, icon: "waveform.path.ecg")
            Text(ReadinessDisplayText.recoveryAverages(for: result))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(ReadinessDisplayText.sleep(for: result))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        ReviewCard {
            row("近 7 天负荷", state: result.loadState.rawValue, icon: "chart.bar")
            Text("TRIMP \(value(result.weeklyLoad, suffix: "AU")) · 前 4 周均值 \(value(result.baselineWeeklyLoad, suffix: "AU"))\(result.loadDeviation.map { "（\(signed($0))）" } ?? "")")
                .font(.caption).foregroundStyle(.secondary)
            if result.weeklyLoad == nil {
                Text("有训练缺少心率负荷，未补零。").font(.caption).foregroundStyle(.secondary)
            } else if result.loadDeviation == nil {
                Text("暂无有效的负荷对比基线。").font(.caption).foregroundStyle(.secondary)
            }
        }
        ReviewCard {
            row("连续训练天数", state: result.consecutiveDays >= 4 ? "留意累积负荷" : "连续 \(result.consecutiveDays) 天", icon: "clock")
            Text("连续 \(result.consecutiveDays) 天训练 · 提示阈值 ≥4 天").font(.caption).foregroundStyle(.secondary)
        }
        if result.temperature.mean != nil {
            DisclosureGroup("更多恢复读数") {
                Text("睡眠腕温 \(value(result.temperature.mean, suffix: "°C")) · 仅供查看，不参与强度结论")
                    .font(.caption)
            }
        }
    }
    private func row(_ title: String, state: String, icon: String) -> some View {
        AdaptiveRow {
            Label(title, systemImage: icon).font(.subheadline.bold())
            Spacer(minLength: 4)
            Text(state).font(.caption.bold())
        }
    }
    private func value(_ value: Double?, suffix: String) -> String {
        value.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) \(suffix)" } ?? "暂无数据"
    }
    private func signed(_ value: Double) -> String { String(format: "%+.0f%%", value * 100) }
}

public struct ReadinessTrendView: View {
    public let result: ReadinessResult
    public init(result: ReadinessResult) { self.result = result }
    @State private var selected: Date?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public var body: some View {
        ReviewCard {
            Text("7 天恢复与负荷").font(.headline)
            Text("恢复信号 · HRV 对比当前 30 天基线").font(.caption).foregroundStyle(.secondary)
            Chart(Array(result.days.enumerated()), id: \.element.id) { index, day in
                if index == 0 {
                    RectangleMark(xStart: .value("起", -0.5), xEnd: .value("止", 6.5),
                        yStart: .value("基线下界", -10.0), yEnd: .value("基线上界", 10.0))
                        .foregroundStyle(SlashWODColor.confirmed.color(for: scheme).opacity(0.08))
                }
                if let deviation = day.hrvDeviation {
                    LineMark(x: .value("日", Double(index)), y: .value("HRV 偏离 %", deviation * 100),
                        series: .value("连续数据", run(at: index)))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(SlashWODColor.confirmed.color(for: scheme))
                    PointMark(x: .value("日", Double(index)), y: .value("HRV 偏离 %", deviation * 100))
                        .symbolSize(50)
                        .foregroundStyle(SlashWODColor.confirmed.color(for: scheme))
                } else {
                    PointMark(x: .value("日", Double(index)), y: .value("缺失占位", 0.0))
                        .symbol {
                            Circle().stroke(SlashWODColor.textSecondary.color(for: scheme),
                                style: StrokeStyle(lineWidth: 1.5, dash: [2, 2])).frame(width: 9, height: 9)
                        }
                }
                if index == selectedIndex {
                    RuleMark(x: .value("所选日期", Double(index)))
                        .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme).opacity(0.5))
                }
            }
            .chartXScale(domain: -0.5...6.5)
            .chartYScale(domain: recoveryDomain)
            .chartXAxis(.hidden)
            .frame(height: dynamicTypeSize.isAccessibilitySize ? 170 : 115)
            .chartOverlay { proxy in selectionOverlay(proxy) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("HRV 偏离趋势，虚线空心圈为暂无读数或基线，详细数值见下方逐日读数")
            Text("训练负荷 · Edwards TRIMP（AU，估算）").font(.caption).foregroundStyle(.secondary)
            Chart(Array(result.days.enumerated()), id: \.element.id) { index, day in
                if let load = day.load {
                    BarMark(x: .value("日", Double(index)), y: .value("负荷 AU", load), width: 16)
                        .cornerRadius(4)
                        .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme).opacity(0.35))
                    if load == 0 {
                        RectangleMark(x: .value("日", Double(index)), y: .value("休息日零负荷", 0.0), width: 16, height: 3)
                            .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                    }
                } else {
                    PointMark(x: .value("日", Double(index)), y: .value("缺失占位", 0.0))
                        .symbol {
                            Circle().stroke(SlashWODColor.textSecondary.color(for: scheme),
                                style: StrokeStyle(lineWidth: 1.5, dash: [2, 2])).frame(width: 9, height: 9)
                        }
                }
                if index == selectedIndex {
                    RuleMark(x: .value("所选日期", Double(index)))
                        .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme).opacity(0.5))
                }
            }
            .chartXScale(domain: -0.5...6.5)
            .chartYScale(domain: 0...max(1, (result.days.compactMap(\.load).max() ?? 0) * 1.15))
            .chartXAxis {
                AxisMarks(values: dynamicTypeSize.isAccessibilitySize ? [0.0, 3.0, 6.0] : (0...6).map(Double.init)) { axis in
                    AxisValueLabel {
                        if let value = axis.as(Double.self), result.days.indices.contains(Int(value)) {
                            Text(result.days[Int(value)].date, format: .dateTime.month(.defaultDigits).day())
                                .font(.caption2)
                                .fixedSize()
                        }
                    }
                }
            }
            .frame(height: dynamicTypeSize.isAccessibilitySize ? 180 : 125)
            .chartOverlay { proxy in selectionOverlay(proxy) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("训练负荷趋势，实心零柱为休息日，空心圈为负荷缺失，详细数值见下方逐日读数")
            Text("○ 虚线空心圈：暂无数据或基线 · 实心零柱：休息日").font(.caption2).foregroundStyle(.secondary)
            if let selectedIndex, result.days.indices.contains(selectedIndex) {
                dailyReadout(result.days[selectedIndex])
            } else {
                Text("长按或拖动查看当天读数").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("逐日读数") {
                ForEach(result.days) { day in dailyReadout(day) }
            }.font(.subheadline)
        }
    }

    private var recoveryDomain: ClosedRange<Double> {
        let values = result.days.compactMap(\.hrvDeviation).map { $0 * 100 }
        return min(-15, values.min() ?? 0)...max(15, values.max() ?? 0)
    }
    private var selectedIndex: Int? { result.days.firstIndex { $0.date == selected } }
    private func run(at index: Int) -> Int {
        result.days.prefix(index + 1).filter { $0.hrvDeviation == nil }.count
    }
    private func selectionOverlay(_ proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle().fill(.clear).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    guard let frame = proxy.plotFrame else { return }
                    let position = gesture.location.x - geometry[frame].origin.x
                    guard let value = proxy.value(atX: position, as: Double.self) else { return }
                    let index = min(6, max(0, Int(value.rounded())))
                    if result.days.indices.contains(index) { selected = result.days[index].date }
                })
        }
    }
    private func dailyReadout(_ day: ReadinessDay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(day.date, format: .dateTime.month().day().weekday()).font(.caption.bold())
            Text("TRIMP \(day.load.map { $0 == 0 && day.trainingCount == 0 ? "0（休息）" : "\(number($0)) AU" } ?? "暂无数据") · HRV \(day.recovery?.hrv.map { "\(number($0)) ms" } ?? "暂无数据")")
            Text("睡眠 \(day.recovery?.sleepHours.map { "\(number($0)) 小时" } ?? "暂无数据") · HRV 偏离 \(day.hrvDeviation.map { String(format: "%+.0f%%", $0 * 100) } ?? "暂无数据或基线")")
            if let night = day.recovery {
                Text("核心 \(night.coreHours.map(number) ?? "—") · 深睡 \(night.deepHours.map(number) ?? "—") · REM \(night.remHours.map(number) ?? "—") 小时")
            }
        }
        .font(.caption).fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
    private func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }
}
#endif
