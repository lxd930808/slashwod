// 准备状态只有 iPhone 入口，且 DisclosureGroup 在 watchOS 不可用。
#if os(iOS) || os(macOS)
import SwiftUI
import Charts
import SlashWODCore

public enum ReadinessDisplayText {
    public static func shortSleepNotice(for result: ReadinessResult) -> String? {
        result.hasShortSleep ? "昨晚记录不足 6 小时，可按身体感受调整强度。这条提示不改变上方结论。" : nil
    }
}

public struct ReadinessSummaryCard: View {
    public let result: ReadinessResult
    public let wording: String
    public let showsSignalBasis: Bool
    public init(result: ReadinessResult, wording: String, showsSignalBasis: Bool = false) {
        self.result = result; self.wording = wording; self.showsSignalBasis = showsSignalBasis
    }
    @Environment(\.colorScheme) private var scheme
    public var body: some View {
        ReviewCard {
            Label("训练决策参考", systemImage: result.level == .reduced ? "arrow.down.right" : "waveform.path.ecg")
                .font(.caption.bold())
                .foregroundStyle((result.level == .reduced ? SlashWODColor.attention : .confirmed).color(for: scheme))
            Text(result.level.title).font(.title2.bold())
            Text(wording).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Divider()
            if showsSignalBasis {
                ReadinessBasisView(result: result)
            } else {
                Text("依据：\(result.basis)").font(.caption).foregroundStyle(.secondary)
                if !result.missingSignals.isEmpty {
                    Text(result.availability == .loadOnly ? "未监测睡眠 · 未纳入睡眠与 HRV" :
                        "未纳入：\(result.missingSignals.joined(separator: "、"))（暂无近期数据或基线不足）")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let notice = ReadinessDisplayText.shortSleepNotice(for: result) {
                Text(notice).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

public struct ReadinessDetailsView: View {
    public let result: ReadinessResult
    public init(result: ReadinessResult) { self.result = result }
    @Environment(\.colorScheme) private var scheme
    public var body: some View {
        Text("分项状态").font(.headline)
        ReviewCard {
            row("恢复信号 · 近 7 天均值", state: result.recoveryState.rawValue, icon: "waveform.path.ecg")
            ForEach([ReadinessDeviationSignal.hrv, .restingHeartRate, .sleep], id: \.self) { signal in
                ReadinessDeviationView(reading: ReadinessDeviationReading(result: result, signal: signal),
                    showsAxisLabels: false)
            }
            ReadinessRecoveryAxis()
        }
        ReviewCard {
            row("近 7 天负荷", state: result.loadState.rawValue, icon: "chart.bar")
            ReadinessDeviationView(reading: ReadinessDeviationReading(result: result, signal: .load),
                showsTitle: false)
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
}

enum ReadinessDeviationSignal: CaseIterable, Hashable {
    case hrv, restingHeartRate, sleep, load

    var title: String {
        switch self {
        case .hrv: "HRV"
        case .restingHeartRate: "静息心率"
        case .sleep: "睡眠"
        case .load: "心率负荷"
        }
    }
    var unit: String {
        switch self {
        case .hrv: "ms"
        case .restingHeartRate: "bpm"
        case .sleep: "小时"
        case .load: "AU"
        }
    }
    var reversesDirection: Bool { self == .restingHeartRate || self == .load }
    var thresholds: [Double] {
        switch self {
        case .hrv, .sleep: [-0.1, -0.2]
        case .restingHeartRate: [0.05, 0.1]
        case .load: [0.1, 0.3]
        }
    }
    var displayRange: Double {
        switch self {
        case .hrv, .sleep: 0.3
        case .restingHeartRate: 0.15
        case .load: 0.45
        }
    }
    /// 轨道坐标只取决于信号本身；共用刻度轴据此定位，不必为了算坐标造一个空读数。
    func position(for value: Double) -> Double {
        let directed = reversesDirection ? -value : value
        return (min(1, max(-1, directed / displayRange)) + 1) / 2
    }
}

struct ReadinessDeviationReading {
    let signal: ReadinessDeviationSignal
    let mean: Double?
    let baseline: Double?
    let deviation: Double?
    private let lastNightSleepText: String?

    init(signal: ReadinessDeviationSignal, mean: Double?, baseline: Double?, deviation: Double?,
         lastNightSleepText: String? = nil) {
        self.signal = signal; self.mean = mean; self.baseline = baseline
        self.deviation = deviation.flatMap { $0.isFinite ? $0 : nil }
        self.lastNightSleepText = lastNightSleepText
    }

    init(result: ReadinessResult, signal: ReadinessDeviationSignal) {
        let comparison: RecoveryComparison?
        switch signal {
        case .hrv: comparison = result.hrv
        case .restingHeartRate: comparison = result.restingHeartRate
        case .sleep: comparison = result.sleep
        case .load: comparison = nil
        }
        self.init(signal: signal, mean: comparison?.mean ?? (signal == .load ? result.weeklyLoad : nil),
            baseline: comparison?.baseline ?? (signal == .load ? result.baselineWeeklyLoad : nil),
            deviation: signal == .load ? result.loadDeviation : comparison?.deviation,
            lastNightSleepText: signal == .sleep
                ? "昨晚 \(Self.formatted(result.lastNightSleepHours, unit: signal.unit))" : nil)
    }

    func position(for value: Double) -> Double { signal.position(for: value) }
    var markerPosition: Double? { deviation.map { position(for: $0) } }
    var exceedsRange: Bool { deviation.map { abs($0) > signal.displayRange } ?? false }
    var currentText: String { Self.formatted(mean, unit: signal.unit) }
    var baselineText: String { Self.formatted(baseline, unit: signal.unit) }
    /// 卡头已写明信号名时只取数值，避免相邻两行重复同一个名字。
    var valueText: String {
        guard mean != nil else { return "暂无数据" }
        return currentText + (deviation == nil ? " · 暂无基线" : "") + (exceedsRange ? " · 超出量程" : "")
    }
    var displayText: String {
        if let lastNightSleepText { return "\(signal.title)：\(lastNightSleepText) · 近 7 天均值 \(valueText)" }
        return "\(signal.title) · \(valueText)"
    }
    var deviationText: String {
        guard let deviation else { return "暂无数据" }
        if deviation == 0 { return "与基线持平" }
        let amount = (abs(deviation) * 100).formatted(.number.precision(.fractionLength(0...1)))
        return "\(deviation > 0 ? "高于" : "低于")基线 \(amount)%"
    }
    var accessibilityValue: String {
        (lastNightSleepText.map { "\($0)，" } ?? "") +
            "近 7 天读数 \(currentText)，基线 \(baselineText)，偏离\(deviation == nil ? "暂无数据" : deviationText)" +
            (exceedsRange ? "，超出轨道显示范围，标记位于边缘" : "")
    }
    private static func formatted(_ value: Double?, unit: String) -> String {
        value.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) \(unit)" } ?? "暂无数据"
    }
    static func percent(_ value: Double) -> String {
        let rounded = (value * 100).rounded()
        return rounded == 0 ? "0%" : String(format: "%+.0f%%", rounded)
    }
}

struct ReadinessDeviationView: View {
    let reading: ReadinessDeviationReading
    var showsAxisLabels: Bool = true
    var showsTitle: Bool = true
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .caption2) private var labelHeight: CGFloat = 20
    static let trackHeight: CGFloat = 32

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(showsTitle ? reading.displayText : reading.valueText).font(.subheadline)
            track
        }
        .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.signal.title)
        .accessibilityValue(reading.accessibilityValue + "，左侧为\(reading.signal == .load ? "负荷增加" : "不利方向")，刻度 " +
            reading.signal.thresholds.map(ReadinessDeviationReading.percent).joined(separator: "、"))
        .accessibilityIdentifier("readiness-signal-\(String(describing: reading.signal))")
    }

    private var track: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 16)
            let center = Self.trackHeight / 2
            ZStack(alignment: .topLeading) {
                Capsule()
                    .stroke(SlashWODColor.textSecondary.color(for: scheme),
                        style: StrokeStyle(lineWidth: 1, dash: reading.markerPosition == nil ? [3, 3] : []))
                    .frame(width: width, height: 4).offset(x: 8, y: center - 2)
                Rectangle().fill(SlashWODColor.textSecondary.color(for: scheme))
                    .frame(width: 1, height: 24).position(x: 8 + width / 2, y: center)
                if showsAxisLabels {
                    Text("0%").font(.caption2).fixedSize()
                        .position(x: 8 + width / 2, y: Self.trackHeight + labelHeight / 2)
                }
                ForEach(Array(reading.signal.thresholds.enumerated()), id: \.offset) { index, threshold in
                    let position = 8 + width * reading.position(for: threshold)
                    Rectangle().fill(SlashWODColor.textSecondary.color(for: scheme))
                        .frame(width: 1, height: index == 0 ? 12 : 20)
                        .position(x: position, y: center)
                    if showsAxisLabels {
                        Text(ReadinessDeviationReading.percent(threshold)).font(.caption2).fixedSize()
                            .position(x: position, y: Self.trackHeight + labelHeight * (index == 0 ? 1.5 : 0.5))
                    }
                }
                if let position = reading.markerPosition {
                    Circle().fill(SlashWODColor.textPrimary.color(for: scheme))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(SlashWODColor.card.color(for: scheme), lineWidth: 2))
                        .position(x: 8 + width * position, y: center)
                }
            }
        }
        .frame(height: Self.trackHeight + (showsAxisLabels ? labelHeight * 2 : 0))
        .accessibilityHidden(true)
    }
}

struct ReadinessRecoveryAxis: View {
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .caption2) private var labelHeight: CGFloat = 20

    /// 三条恢复轨道的量程使两档阈值落在同一归一化位置，刻度数字因此只画一次。
    /// 每行自带信号名，不另设需要来回对照的图例。
    private static let rows: [(name: String, signal: ReadinessDeviationSignal)] = [
        ("HRV · 睡眠", .hrv), ("静息心率", .restingHeartRate)
    ]

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 16)
            ZStack(alignment: .topLeading) {
                // 0% 对两行都成立，放在两行之间的轴中线上。
                Text("0%").lineLimit(1).fixedSize()
                    .position(x: 8 + width / 2, y: labelHeight)
                ForEach(Array(Self.rows.enumerated()), id: \.offset) { index, row in
                    let centre = labelHeight * (CGFloat(index) + 0.5)
                    ForEach(Array(row.signal.thresholds.enumerated()), id: \.offset) { _, threshold in
                        // 槽宽小于两档刻度的间距，辅助字号下也不会相互压盖。
                        Text(ReadinessDeviationReading.percent(threshold))
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(width: max(1, width * 0.16))
                            .position(x: 8 + width * row.signal.position(for: threshold), y: centre)
                    }
                    Text(row.name).lineLimit(1).minimumScaleFactor(0.6)
                        .frame(width: width, alignment: .trailing)
                        .position(x: 8 + width / 2, y: centre)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
        .frame(height: labelHeight * 2)
        .accessibilityHidden(true)
    }
}

private struct ReadinessBasisView: View {
    let result: ReadinessResult
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("判断依据").font(.caption.bold())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading),
                count: size.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 8) {
                ForEach(result.basisItems, id: \.self) { name in
                    chip(name, included: true)
                }
                ForEach(result.missingSignals, id: \.self) { name in chip(name, included: false) }
                if result.loadDeviation == nil { chip("近 7 天负荷", included: false) }
            }
        }
    }
    private func chip(_ name: String, included: Bool) -> some View {
        Label("\(name) · \(included ? "已纳入" : "暂无数据")", systemImage: included ? "checkmark" : "minus")
            .font(.caption).fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
            .padding(8)
            .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 8))
    }
}

private func number(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...1)))
}

private struct SleepStages: View {
    let night: RecoveryNight
    var body: some View {
        if night.coreHours != nil || night.deepHours != nil || night.remHours != nil {
            Text("核心 \(night.coreHours.map(number) ?? "—") · 深睡 \(night.deepHours.map(number) ?? "—") · REM \(night.remHours.map(number) ?? "—") 小时")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

public struct ReadinessGaugeCard: View {
    let result: ReadinessResult
    let wording: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    @State private var expanded = false

    public init(result: ReadinessResult, wording: String) {
        self.result = result
        self.wording = wording
    }

    private var availability: String {
        switch result.availability {
        case .complete: "恢复信号完整"
        case .partial: "部分恢复信号可用"
        case .loadOnly: "仅参考训练记录"
        case .buildingBaseline: "个人基线建立中"
        }
    }

    private var bodyTitle: some View {
        VStack(spacing: 4) {
            Text(result.level.title).font(.title2.bold())
            Text(availability).font(.caption).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center).accessibilityElement(children: .combine)
    }

    public var body: some View {
        ReviewCard {
            VStack(spacing: 8) {
                ReadinessDial(level: result.level)
                    .aspectRatio(2, contentMode: .fit).frame(maxWidth: 250)
                    .overlay(alignment: .bottom) {
                        if size <= .large { bodyTitle }
                    }
                if size > .large { bodyTitle }
                Text(wording).font(.subheadline).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity)
            Divider()
            AdaptiveRow(spacing: 8) {
                metric("昨晚睡眠", result.lastNightSleepHours, "小时")
                metric("HRV", result.days.last?.recovery?.hrv, "ms")
                metric("静息心率", result.days.last?.recovery?.restingHeartRate, "bpm")
            }
            if let notice = ReadinessDisplayText.shortSleepNotice(for: result) {
                Text(notice).font(.caption).foregroundStyle(SlashWODColor.attention.color(for: scheme))
            }
            Divider()
            Button { expanded.toggle() } label: {
                HStack {
                    Text(expanded ? "收起判断依据" : "查看判断依据")
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.right")
                }.font(.subheadline.bold()).frame(minHeight: 44).contentShape(Rectangle())
            }
            if expanded {
                ReadinessBasisView(result: result)
                if let night = result.days.last?.recovery { SleepStages(night: night) }
                Text("用近 7 天均值对比近 30 天个人基线。每项至少需要 7 晚基线读数。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if expanded { ReadinessDetailsView(result: result) }
    }

    private func metric(_ title: String, _ value: Double?, _ unit: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.map(number) ?? "—").font(.title2.bold()).monospacedDigit()
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .ignore)
            .accessibilityLabel(title).accessibilityValue(value.map { "\(number($0)) \(unit)" } ?? "暂无数据")
    }
}

private struct ReadinessDial: View {
    let level: ReadinessLevel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            let radius = min(geometry.size.width / 2, geometry.size.height)
            let levels: [ReadinessLevel] = [.reduced, .normal, .high]
            ForEach(levels, id: \.self) { band in
                let active = band == level
                let start: Double = band == .reduced ? 0 : band == .normal ? 60 : 120
                let tint: SlashWODColor = band == .reduced ? .attention : .confirmed
                Path { path in
                    for tick in 0..<13 {
                        let angle = (start + 3 + Double(tick) * 4.5) * .pi / 180
                        func point(_ fraction: CGFloat) -> CGPoint {
                            CGPoint(x: geometry.size.width / 2 - radius * fraction * CGFloat(cos(angle)),
                                    y: geometry.size.height - radius * fraction * CGFloat(sin(angle)))
                        }
                        path.move(to: point(active ? 0.69 : 0.79))
                        path.addLine(to: point(0.98))
                    }
                }.stroke((active ? tint : .border).color(for: scheme), lineWidth: radius * 0.038)
            }
        }.accessibilityHidden(true)
    }
}

public struct ReadinessTrendPreview: View {
    let result: ReadinessResult
    @Environment(\.colorScheme) private var scheme
    public init(result: ReadinessResult) { self.result = result }

    public var body: some View {
        ReviewCard {
            AdaptiveRow {
                VStack(alignment: .leading, spacing: 5) {
                    Text("7 天恢复与负荷").font(.headline)
                    Text("查看每日训练、睡眠与 HRV").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 4) {
                    let peak = max(1, result.days.compactMap(\.load).max() ?? 0)
                    ForEach(result.days) { day in
                        if let load = day.load {
                            Capsule().fill((load > 0 ? SlashWODColor.accent : .border).color(for: scheme))
                                .frame(width: 7, height: max(3, CGFloat(load / peak) * 40))
                        } else {
                            Circle().stroke(style: StrokeStyle(lineWidth: 1, dash: [2, 2])).frame(width: 7, height: 7)
                        }
                    }
                    Image(systemName: "chevron.right").frame(height: 44)
                }.accessibilityHidden(true)
            }
        }.contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

public struct ReadinessTrendView: View {
    public let result: ReadinessResult
    private let calendar: Calendar
    private let lookup: ReadinessTrendLookup?
    private let currentDay: CalendarDay?
    private let onOpenToday: (() -> Void)?
    private let onOpenSession: ((SessionID) -> Void)?
    private let keys: [CalendarDay]
    @State private var selectedDay: CalendarDay?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(result: ReadinessResult, calendar: Calendar = .current,
                lookup: ReadinessTrendLookup? = nil, currentDay: CalendarDay? = nil,
                onOpenToday: (() -> Void)? = nil, onOpenSession: ((SessionID) -> Void)? = nil) {
        self.result = result
        self.calendar = calendar
        self.lookup = lookup
        self.currentDay = currentDay
        self.onOpenToday = onOpenToday
        self.onOpenSession = onOpenSession
        keys = result.days.compactMap { try? CalendarDay(date: $0.date, calendar: calendar) }
    }

    private var selection: CalendarDay? {
        if let lookup { return lookup.selection(selectedDay, in: keys) }
        if let selectedDay, keys.contains(selectedDay) { return selectedDay }
        return keys.last
    }

    private var selectedIndex: Int? { selection.flatMap { keys.firstIndex(of: $0) } }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            charts
            if let index = selectedIndex, keys.count == result.days.count {
                let day = result.days[index]
                if let lookup, let onOpenSession {
                    ReadinessSelectedDayCard(day: day, key: keys[index], lookup: lookup,
                        onOpenToday: keys[index] == currentDay ? onOpenToday : nil, onOpenSession: onOpenSession)
                } else {
                    ReviewCard { dailyReadout(day) }
                }
            }
            DisclosureGroup("逐日读数") {
                ForEach(result.days) { day in dailyReadout(day) }
            }.font(.subheadline)
        }
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .onChange(of: keys, initial: true) { _, _ in selectedDay = selection }
    }

    private var charts: some View {
        ReviewCard {
            Text("HRV 偏离 · 对比当前 30 天基线").font(.subheadline.bold())
            Text("点按或拖动选日期。虚线圈表示缺测或基线不足，短横表示零负荷。")
                .font(.caption).foregroundStyle(.secondary)
            if let index = selectedIndex {
                let hrv = result.days[index].hrvDeviation.map(ReadinessDeviationReading.percent) ?? "—"
                Text("\(keys[index].day) 日 · \(hrv)").font(.headline)
                    .foregroundStyle(SlashWODColor.confirmed.color(for: scheme))
            }
            recoveryChart
            Text("训练负荷 · Edwards TRIMP（AU，估算）").font(.caption).foregroundStyle(.secondary)
            if let index = selectedIndex {
                let load = result.days[index].load.map { "\(number($0)) AU" } ?? "—"
                Text("\(keys[index].day) 日 · \(load)").font(.headline)
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
            }
            loadChart
            dateButtons
        }
        // 320 pt 窄屏留出 7 × 44 pt，常规屏宽仍沿用页面边距。
        .frame(minWidth: 308)
        .frame(minWidth: 0, maxWidth: .infinity)
    }

    private var recoveryChart: some View {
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
        .chartYAxis {
            AxisMarks(position: .leading) { _ in AxisGridLine() }
        }
        .frame(height: dynamicTypeSize.isAccessibilitySize ? 170 : 115)
        .chartOverlay { proxy in selectionOverlay(proxy) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("HRV 偏离趋势，详细数值见下方逐日读数")
        .padding(.horizontal, -16)
    }

    private var loadChart: some View {
        Chart(Array(result.days.enumerated()), id: \.element.id) { index, day in
            if let load = day.load {
                BarMark(x: .value("日", Double(index)), y: .value("负荷 AU", load), width: 16)
                    .cornerRadius(4)
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme).opacity(index == selectedIndex ? 1 : 0.45))
                if load == 0 {
                    RectangleMark(x: .value("日", Double(index)), y: .value("零负荷", 0.0), width: 16, height: 3)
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
        .chartYScale(domain: 0...max(1, (result.days.compactMap(\.load).max() ?? 0) * 1.15),
                     range: .plotDimension(startPadding: 6, endPadding: 6))
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading) { _ in AxisGridLine() }
        }
        .frame(height: dynamicTypeSize.isAccessibilitySize ? 180 : 125)
        .chartOverlay { proxy in selectionOverlay(proxy) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("训练负荷趋势，详细数值见下方逐日读数")
        .padding(.horizontal, -16)
    }

    private var dateButtons: some View {
        HStack(spacing: 0) {
            ForEach(keys, id: \.self) { key in
                Button { selectedDay = key } label: {
                    Text("\(key.day)").font(.caption.bold())
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                        .background(SlashWODColor.accent.color(for: scheme).opacity(key == selection ? 0.1 : 0),
                                    in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(key.month) 月 \(key.day) 日")
                .accessibilityAddTraits(key == selection ? .isSelected : [])
            }
        }.padding(.horizontal, -16)
    }

    private var recoveryDomain: ClosedRange<Double> {
        let values = result.days.compactMap(\.hrvDeviation).map { $0 * 100 }
        return min(-15, values.min() ?? 0)...max(15, values.max() ?? 0)
    }

    private func run(at index: Int) -> Int {
        result.days.prefix(index + 1).filter { $0.hrvDeviation == nil }.count
    }

    private func selectionOverlay(_ proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onTapGesture { point in select(point.x, proxy: proxy, geometry: geometry) }
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { gesture in
                    guard abs(gesture.translation.width) > abs(gesture.translation.height) else { return }
                    select(gesture.location.x, proxy: proxy, geometry: geometry)
                })
        }
    }

    private func select(_ x: CGFloat, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let frame = proxy.plotFrame else { return }
        let position = x - geometry[frame].origin.x
        guard let value = proxy.value(atX: position, as: Double.self) else { return }
        if let day = Self.day(at: value, in: keys) { selectedDay = day }
    }

    static func day(at position: Double, in keys: [CalendarDay]) -> CalendarDay? {
        guard position.isFinite, !keys.isEmpty else { return nil }
        let clamped = min(Double(keys.count - 1), max(0, position))
        return keys[Int(clamped.rounded())]
    }

    private func dailyReadout(_ day: ReadinessDay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(day.date, format: .dateTime.month().day().weekday()).font(.caption.bold())
            ReadinessDayReadings(day: day, missingLoad: day.load == nil)
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

struct ReadinessSelectedDayCard: View {
    let day: ReadinessDay
    let key: CalendarDay
    let lookup: ReadinessTrendLookup
    let onOpenToday: (() -> Void)?
    let onOpenSession: (SessionID) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let sessions = lookup.sessions(on: key)
        let status = lookup.status(on: key, load: day.load)
        ReviewCard {
            AdaptiveRow {
                Text(day.date, format: .dateTime.month().day().weekday(.wide)).font(.headline)
                Spacer(minLength: 0)
                if !sessions.isEmpty { Text("\(sessions.count) 次训练").font(.subheadline.bold()) }
            }
            if sessions.isEmpty {
                Text(status == .rest ? "休息日 · 未记录训练" : "当天没有训练记录")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let onOpenToday { Button("去看今日训练", action: onOpenToday) }
            }
            ForEach(sessions) { session in
                Button { onOpenSession(session.id) } label: {
                    sessionRow(session)
                }.buttonStyle(.plain)
            }
            Divider()
            ReadinessDayReadings(day: day, missingLoad: day.load == nil || status == .missingLoad)
        }
    }

    private func sessionRow(_ session: ReadinessTrendLookup.Session) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SlashBrandMark().foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    Text(session.startedAt, format: .dateTime.hour().minute()).font(.caption.bold())
                }
                Text(session.title).font(.headline)
                if let score = session.score {
                    Text(score).font(.title3.bold())
                } else if let seconds = session.activeSeconds {
                    Text("有效时长 \(ReviewText.duration(seconds))").font(.body.bold())
                } else {
                    Text("有效时长 —")
                }
                if let rpe = session.rpe { Text("练后 RPE \(rpe)/10").font(.subheadline) }
                if session.missingLoad {
                    Text("心率负荷缺失").font(.caption).foregroundStyle(SlashWODColor.attention.color(for: scheme))
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.leading).padding(12)
        .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
        .accessibilityHint("查看训练详情")
    }
}

private struct ReadinessDayReadings: View {
    let day: ReadinessDay
    let missingLoad: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("对应前夜睡眠 · \(day.recovery?.sleepHours.map { "\(number($0)) 小时" } ?? "—")")
            if let night = day.recovery { SleepStages(night: night) }
            Text("HRV \(day.recovery?.hrv.map { "\(number($0)) ms" } ?? "—") · 偏离 \(day.hrvDeviation.map(ReadinessDeviationReading.percent) ?? "暂无数据或基线")")
            if let load = day.load, !missingLoad {
                Text("负荷估算 · \(number(load)) AU")
            } else {
                Text("负荷估算 — 负荷缺失")
            }
        }.font(.subheadline).fixedSize(horizontal: false, vertical: true)
    }
}
#endif
