import Accessibility
import Charts
import SlashWODCore
import SwiftUI

public struct HeartRateReviewView: View {
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .caption2) private var peakLabelSpace: CGFloat = 23
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var bandHeight = 24.0
    @State private var selectedDate: Date?
    @GestureState private var isSelecting = false
    private let selectionEnabled: Bool
    public let review: HeartRateReview
    public let roundMarkers: [HeartRateRoundMarker]
    private let showSummary: Bool
    private let recordedInterval: ClosedRange<Date>?
    public init(_ review: HeartRateReview, showSummary: Bool = true, recordedInterval: ClosedRange<Date>? = nil, rounds: [TrainingRound]? = nil, selectionEnabled: Bool = true) {
        self.selectionEnabled = selectionEnabled
        roundMarkers = HeartRateRoundMarker.make(rounds ?? [])
        self.review = review; self.showSummary = showSummary; self.recordedInterval = recordedInterval
    }

    /// 仅使用统计层已经筛出的有效连续读数；两端各留 2.5 bpm。
    public var verticalScale: HeartRateVerticalScale? {
        HeartRateVerticalScale(runs: review.runs)
    }
    private var timeBounds: ClosedRange<Date>? {
        if let recordedInterval, recordedInterval.lowerBound < recordedInterval.upperBound {
            return recordedInterval
        }
        let starts = review.segments.map(\.interval.start) +
            review.runs.compactMap { $0.samples.first?.timestamp }
        let ends = review.segments.map(\.interval.end) +
            review.runs.compactMap { $0.samples.last?.timestamp }
        guard let start = starts.min(), let end = ends.max(), start < end else { return nil }
        return start...end
    }
    var timeTicks: [Date] {
        HeartRateTimeAxis.ticks(in: timeBounds)
    }
    private var selection: HeartRateSelection? {
        HeartRateSelection.resolve(at: isSelecting ? selectedDate : nil, review: review,
                                   rounds: roundMarkers, enabled: selectionEnabled)
    }
    private var needsPartKey: Bool {
        guard let timeBounds else { return false }
        let duration = timeBounds.upperBound.timeIntervalSince(timeBounds.lowerBound)
        return dynamicTypeSize.isAccessibilitySize || review.segments.contains {
            $0.interval.end.timeIntervalSince($0.interval.start) / duration < 0.23
        }
    }
    private var intervalAccessibilityText: String {
        let segments = review.segments.map {
            "\(segmentTitle($0))：\($0.interval.start.formatted(date: .omitted, time: .shortened))至\($0.interval.end.formatted(date: .omitted, time: .shortened))"
        }
        let pauses = review.pauses.map {
            "主动暂停：\($0.interval.start.formatted(date: .omitted, time: .shortened))至\($0.interval.end.formatted(date: .omitted, time: .shortened))"
        }
        let gaps = review.gaps.map {
            "心率缺失：\($0.interval.start.formatted(date: .omitted, time: .shortened))至\($0.interval.end.formatted(date: .omitted, time: .shortened))"
        }
        let rounds = roundMarkers.map {
            "\(ReviewText.part($0.part))第 \($0.number) 轮：\($0.timestamp.formatted(date: .omitted, time: .standard))"
        }
        return (segments + pauses + gaps + rounds).joined(separator: "；")
    }

    public var body: some View {
        ReviewCard {
            HStack {
                Text("心率曲线").font(.headline)
                Spacer()
                Text("bpm").font(.caption).foregroundStyle(.secondary)
            }
            if showSummary {
                switch review.summary {
                case .noData: NoDataLabel()
                case .available(let average, let maximum, let completeness):
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 20) { heartValues(average: average.value, maximum: maximum.value) }
                        VStack(alignment: .leading, spacing: 8) { heartValues(average: average.value, maximum: maximum.value) }
                    }
                    if completeness == .incomplete, review.completeness != .incomplete { ReviewNotice("心率数据不完整") }
                }
            }
            if !review.segments.isEmpty || !review.runs.isEmpty {
                chart.padding(.top, review.segments.isEmpty ? 8 : bandHeight + 12)
                    .frame(height: dynamicTypeSize.isAccessibilitySize ? 350 + bandHeight : 250 + bandHeight)
                if needsPartKey {
                    ForEach(Array(review.segments.enumerated()), id: \.offset) { index, segment in
                        Text("\(index + 1) · \(segmentTitle(segment))")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { legend }
                VStack(alignment: .leading, spacing: 5) { legend }
            }
            .font(.caption2)
            if review.completeness == .incomplete { ReviewNotice("心率数据不完整，仅汇总有效读数") }
            if review.includesInterruption { ReviewNotice("中断记录 · 数据不完整") }
        }
    }
    @ViewBuilder private var legend: some View {
        ForEach(HeartRateLegendItem.items(for: review), id: \.self) { item in
            Label {
                Text(item.rawValue)
            } icon: {
                switch item {
                case .readings:
                    Capsule().fill(SlashWODColor.accent.color(for: scheme)).frame(width: 14, height: 2)
                case .average:
                    HeartRateLegendLine().stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .frame(width: 14, height: 1)
                case .pause:
                    PauseHatching().frame(width: 12, height: 10)
                case .missing:
                    Rectangle().fill(SlashWODColor.unknown.color(for: scheme).opacity(0.2))
                        .frame(width: 12, height: 10)
                }
            }
        }
    }
    @ViewBuilder private func heartValues(average: Double, maximum: Double) -> some View {
        Text("平均 \(average, format: .number.precision(.fractionLength(0))) bpm").monospacedDigit()
        Text("最高 \(maximum, format: .number.precision(.fractionLength(0))) bpm").monospacedDigit()
    }
    private var chart: some View {
        Chart {
            ForEach(Array(review.segments.enumerated()), id: \.offset) { _, segment in
                if segment.kind == .transition {
                    RectangleMark(xStart: .value("过渡开始", segment.interval.start),
                                  xEnd: .value("过渡结束", segment.interval.end))
                        .foregroundStyle(SlashWODColor.unknown.color(for: scheme).opacity(0.15))
                        .accessibilityHidden(true)
                }
            }
            boundaries
            readings
            if case .available(let average, _, _) = review.summary {
                RuleMark(y: .value("平均心率", average.value))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                    .annotation(position: .overlay, alignment: .trailing) {
                        Text("均 \(average.value, format: .number.precision(.fractionLength(0)))")
                            .font(.caption2).fixedSize().padding(2)
                            .background(SlashWODColor.card.color(for: scheme))
                    }
            }
            if selection == nil,
               let peak = review.runs.flatMap(\.samples).max(by: { $0.beatsPerMinute < $1.beatsPerMinute }) {
                PointMark(x: .value("最高心率时间", peak.timestamp), y: .value("最高心率", peak.beatsPerMinute))
                    .symbolSize(35)
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    .annotation(position: .top, spacing: 3,
                                 overflowResolution: .init(x: .fit(to: .plot), y: .disabled)) {
                        Text("最高 \(peak.beatsPerMinute, format: .number.precision(.fractionLength(0)))")
                            .font(.caption2.bold()).fixedSize()
                            .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    }
            }
            if let selection {
                RuleMark(x: .value("选择时间", selection.timestamp))
                    .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme).opacity(0.6))
                if case .reading(let sample) = selection.value {
                    PointMark(x: .value("读数时间", sample.timestamp), y: .value("心率", sample.beatsPerMinute))
                        .symbolSize(45).foregroundStyle(SlashWODColor.accent.color(for: scheme))
                }
            }
        }
        .chartYScale(range: .plotDimension(startPadding: 0, endPadding: peakLabelSpace))
        .chartYScale(domain: (verticalScale?.minimum ?? 0)...(verticalScale?.maximum ?? 1))
        .chartYAxis {
            if let verticalScale {
                AxisMarks(position: .leading, values: verticalScale.ticks) {
                    AxisGridLine()
                    AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0)))
                }
            }
        }
        .chartXScale(domain: (timeBounds?.lowerBound ?? Date(timeIntervalSince1970: 0))...(timeBounds?.upperBound ?? Date(timeIntervalSince1970: 1)))
        .chartXAxis {
            AxisMarks(values: timeTicks) { value in
                AxisTick()
                if let date = value.as(Date.self) {
                    // 首末向图内对齐且优先保留；其余标签交给系统处理窄屏／辅助字号碰撞。
                    let isFirst = date == timeBounds?.lowerBound
                    let isLast = date == timeBounds?.upperBound
                    AxisValueLabel(anchor: isFirst ? .topLeading : (isLast ? .topTrailing : .top),
                                   collisionResolution: .greedy(priority: isFirst || isLast ? 1 : 0)) {
                        Text(date, format: .dateTime.hour().minute()).font(.caption2)
                    }
                }
            }
        }
        #if os(iOS) || os(macOS)
        .chartXSelection(value: selectionEnabled ? $selectedDate : .constant(nil))
        .chartGesture { proxy in
            // 按住约 0.3 秒才进入查看，快速滑动仍交给详情页滚动。
            LongPressGesture(minimumDuration: 0.3)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .updating($isSelecting) { value, state, _ in
                    if selectionEnabled, case .second(true, _) = value { state = true }
                }
                .onChanged { value in
                    if selectionEnabled, case .second(true, let drag?) = value { proxy.selectXValue(at: drag.location.x) }
                }
                .onEnded { _ in selectedDate = nil }
        }
        .onChange(of: isSelecting) { _, active in
            if !active { selectedDate = nil } // 包括取消手势，不能留下提示框。
        }
        .accessibilityChartDescriptor(HeartRateAudioGraph(review: review, bounds: timeBounds,
                                                        summary: intervalAccessibilityText))
        #endif
        .accessibilityValue(Text(verbatim: intervalAccessibilityText))
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plotFrame = proxy.plotFrame {
                    let frame = geometry[plotFrame]
                    chartDecoration(proxy: proxy, frame: frame)
                    if let selection, let x = proxy.position(forX: selection.timestamp) {
                        let width = min(frame.width, dynamicTypeSize.isAccessibilitySize ? 260 : 180)
                        let left = min(max(frame.minX + x - width / 2, frame.minX), frame.maxX - width)
                        selectionCallout(selection)
                            .frame(width: width)
                            .fixedSize(horizontal: false, vertical: true)
                            .offset(x: left, y: frame.minY + 8)
                    }
                }
            }.allowsHitTesting(false)
        }
    }

    @ChartContentBuilder private var readings: some ChartContent {
        let baseline = verticalScale?.minimum ?? 0
        // 面积与线都以 T04 的 run 索引作为 series；绝不跨暂停或缺失连接／填色。
        ForEach(Array(review.runs.enumerated()), id: \.offset) { runIndex, run in
            ForEach(Array(run.samples.enumerated()), id: \.offset) { _, sample in
                AreaMark(x: .value("时间", sample.timestamp),
                         yStart: .value("下沿", baseline),
                         yEnd: .value("心率", sample.beatsPerMinute),
                         series: .value("连续读数组", runIndex))
                    .interpolationMethod(.linear)
                    .foregroundStyle(LinearGradient(colors: [SlashWODColor.accent.color(for: scheme).opacity(0.22),
                                                             SlashWODColor.accent.color(for: scheme).opacity(0)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("时间", sample.timestamp), y: .value("心率", sample.beatsPerMinute),
                         series: .value("连续读数组", runIndex))
                    .interpolationMethod(.linear)
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
            }
        }
    }

    @ChartContentBuilder private var boundaries: some ChartContent {
        ForEach(Array(review.segments.enumerated()), id: \.offset) { _, segment in
            RuleMark(x: .value("阶段边界", segment.interval.start))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme).opacity(0.5))
            RuleMark(x: .value("阶段结束", segment.interval.end))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme).opacity(0.5))
        }
        ForEach(roundMarkers) { round in
            let bottom = verticalScale?.minimum ?? 0
            let span = (verticalScale?.maximum ?? 1) - bottom
            RuleMark(x: .value("轮次", round.timestamp),
                     yStart: .value("底部", bottom), yEnd: .value("短刻度", bottom + span * 0.035))
                .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                .annotation(position: .top, spacing: 2,
                            overflowResolution: .init(x: .fit(to: .plot), y: .disabled)) {
                    Text(round.label).font(.caption2).foregroundStyle(.secondary)
                }
        }
    }

    @ViewBuilder private func chartDecoration(proxy: ChartProxy, frame: CGRect) -> some View {
        ForEach(Array(review.segments.enumerated()), id: \.offset) { index, segment in
            if let start = proxy.position(forX: segment.interval.start), let end = proxy.position(forX: segment.interval.end) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(segment.kind == .transition
                          ? SlashWODColor.unknown.color(for: scheme).opacity(0.22)
                          : SlashWODColor.accent.color(for: scheme).opacity(partOpacity(segment.part)))
                    .overlay {
                        Text(needsPartKey ? "\(index + 1)" : segmentTitle(segment))
                            .font(.caption2.bold())
                    }
                    .frame(width: max(1, end - start - 1), height: bandHeight)
                    .position(x: frame.minX + (start + end) / 2, y: frame.minY - bandHeight / 2 - 8)
            }
        }
        ForEach(Array(review.pauses.enumerated()), id: \.offset) { _, pause in
            if let start = proxy.position(forX: pause.interval.start), let end = proxy.position(forX: pause.interval.end) {
                PauseHatching().frame(width: max(1, end - start), height: frame.height)
                    .overlay(alignment: .top) { Text("暂停").font(.caption2).fixedSize() }
                    .position(x: frame.minX + (start + end) / 2, y: frame.midY)
            }
        }
        ForEach(Array(review.gaps.enumerated()), id: \.offset) { _, gap in
            if let start = proxy.position(forX: gap.interval.start), let end = proxy.position(forX: gap.interval.end) {
                Text("缺失").font(.caption2).fixedSize()
                    .position(x: frame.minX + (start + end) / 2, y: frame.maxY - 12)
            }
        }
    }

    private func selectionCallout(_ selection: HeartRateSelection) -> some View {
        VStack(spacing: 3) {
            Text(selection.valueText).font(.callout.bold())
            Text(selection.valueTimestamp, format: .dateTime.hour().minute().second()).font(.caption)
            if selection.isTransition {
                Text("阶段过渡").font(.caption)
            } else if let part = selection.part {
                Text(ReviewText.part(part) + (selection.round.map { " · \($0.label)" } ?? ""))
                    .font(.caption)
            }
        }
        .multilineTextAlignment(.center).padding(8)
        .foregroundStyle(SlashWODColor.background.color(for: scheme))
        .background(SlashWODColor.textPrimary.color(for: scheme), in: RoundedRectangle(cornerRadius: 9))
    }

    private func segmentTitle(_ segment: TimedSegment) -> String {
        segment.kind == .transition ? "阶段过渡" : ReviewText.part(segment.part)
    }

    private func partOpacity(_ part: TrainingPart) -> Double {
        switch part {
        case .strengthAndSkill: 0.16
        case .wod: 0.28
        case .conditioning: 0.4
        }
    }

}

/// 每阶段从 R1 起编号。缺少阶段 ID 的旧记录沿用按部分编号。
public struct HeartRateRoundMarker: Identifiable, Equatable {
    public let id: Int
    public let part: TrainingPart
    public let timestamp: Date
    public let number: Int
    let stageID: String?
    public var label: String { "R\(number)" }

    public static func make(_ rounds: [TrainingRound]) -> [Self] {
        struct Stage: Hashable {
            let part: TrainingPart
            let id: String?
        }
        var counts: [Stage: Int] = [:]
        return rounds.enumerated().map { index, round in
            let stage = Stage(part: round.part, id: round.stageID)
            counts[stage, default: 0] += 1
            return Self(id: index, part: round.part, timestamp: round.timestamp,
                        number: counts[stage, default: 0], stageID: round.stageID)
        }
    }
}

/// 052 已确认决定 5：沿用 040 的 ±2.5 bpm 范围，标签改为 20／10／5 的整数倍。
public struct HeartRateVerticalScale: Equatable {
    public let minimum: Double
    public let maximum: Double
    public let ticks: [Double]

    public init?(runs: [HeartRateCurveRun]) {
        let values = runs.flatMap(\.samples).map { Double($0.beatsPerMinute) }
        guard let lowest = values.min(), let highest = values.max() else { return nil }
        let lower = lowest - 2.5
        let upper = highest + 2.5
        minimum = lower
        maximum = upper
        func multiples(of step: Double) -> [Double] {
            Array(stride(from: ceil(lower / step) * step, through: upper, by: step))
        }
        let twenties = multiples(of: 20)
        let tens = multiples(of: 10)
        ticks = twenties.count >= 2 ? twenties : (tens.count >= 2 ? tens : multiples(of: 5))
    }
}

/// 只选择展示刻度；Calendar 让整 5／10 分钟跟随当前时区（包括半小时／45 分钟时区）。
enum HeartRateTimeAxis {
    static func ticks(in bounds: ClosedRange<Date>?, calendar: Calendar = .current) -> [Date] {
        guard let bounds, bounds.lowerBound < bounds.upperBound else { return [] }
        let start = bounds.lowerBound, end = bounds.upperBound
        let duration = end.timeIntervalSince(start)
        let step = duration < 20 * 60 ? 5 : 10
        let margin = max(5 * 60, duration * 0.12)
        guard var candidate = calendar.dateInterval(of: .minute, for: start)?.start else { return [start, end] }
        var middle: [Date] = []
        while candidate < end {
            if calendar.component(.minute, from: candidate).isMultiple(of: step),
               candidate.timeIntervalSince(start) >= margin, end.timeIntervalSince(candidate) >= margin {
                middle.append(candidate)
            }
            guard let next = calendar.date(byAdding: .minute, value: 1, to: candidate), next > candidate else { break }
            candidate = next
        }
        return [start] + middle + [end]
    }
}

enum HeartRateLegendItem: String, CaseIterable {
    case readings = "有效读数", average = "平均", pause = "暂停", missing = "缺失"

    static func items(for review: HeartRateReview) -> [Self] {
        var result: [Self] = []
        if review.runs.contains(where: { !$0.samples.isEmpty }) { result.append(.readings) }
        if case .available = review.summary { result.append(.average) }
        if !review.pauses.isEmpty { result.append(.pause) }
        if !review.gaps.isEmpty { result.append(.missing) }
        return result
    }
}

struct HeartRateSelection: Equatable {
    enum Value: Equatable {
        case reading(HeartRateSample), paused, missing
    }
    let timestamp: Date
    let value: Value
    let part: TrainingPart?
    let round: HeartRateRoundMarker?
    let isTransition: Bool

    /// 竖线跟随手指，数值提示则使用实际采样时刻，避免把邻近读数冒充为此刻的测量。
    var valueTimestamp: Date {
        if case .reading(let sample) = value { return sample.timestamp }
        return timestamp
    }

    var valueText: String {
        switch value {
        case .reading(let sample): sample.beatsPerMinute.formatted(.number.precision(.fractionLength(0))) + " bpm"
        case .paused: "暂停中"
        case .missing: "暂无数据"
        }
    }

    /// 提示最近的真实样本，限于手指所在的连续 run，不外推首尾，也不跨空白吸附。
    /// 轮次是当前部分最近一次已完成的计数；首次计数之前不猜测 R1。
    static func resolve(at date: Date?, review: HeartRateReview, rounds: [HeartRateRoundMarker],
                        enabled: Bool = true) -> Self? {
        guard enabled, let date else { return nil }
        let value: Value
        if review.pauses.contains(where: { $0.interval.start <= date && date < $0.interval.end }) {
            value = .paused
        } else if review.gaps.contains(where: { $0.interval.start <= date && date < $0.interval.end }) {
            value = .missing
        } else if let run = review.runs.first(where: {
            guard let first = $0.samples.first, let last = $0.samples.last else { return false }
            return first.timestamp <= date && date <= last.timestamp
        }), let sample = run.samples.min(by: {
            abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date))
        }) {
            value = .reading(sample)
        } else {
            value = .missing
        }
        let contextDate: Date
        if case .reading(let sample) = value { contextDate = sample.timestamp }
        else { contextDate = date }
        let segment = review.segments.last(where: { $0.interval.start <= contextDate && contextDate < $0.interval.end })
            ?? review.segments.last(where: { $0.interval.end == contextDate })
        let part = segment?.part
        let transition = segment?.kind == .transition
        let round = transition ? nil : rounds.last {
            $0.part == part && ($0.stageID == nil || $0.stageID == segment?.stageID) && $0.timestamp <= contextDate
        }
        return Self(timestamp: date, value: value, part: part, round: round, isTransition: transition)
    }
}

#if os(iOS) || os(macOS)
struct HeartRateAudioGraph: AXChartDescriptorRepresentable {
    let review: HeartRateReview
    let bounds: ClosedRange<Date>?
    let summary: String

    func makeChartDescriptor() -> AXChartDescriptor {
        let scale = HeartRateVerticalScale(runs: review.runs)
        let start = bounds?.lowerBound.timeIntervalSince1970 ?? 0
        let end = bounds?.upperBound.timeIntervalSince1970 ?? start + 1
        let xAxis = AXNumericDataAxisDescriptor(title: "时间", range: start...max(start + 1, end),
                                              gridlinePositions: HeartRateTimeAxis.ticks(in: bounds).map(\.timeIntervalSince1970)) {
            Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .standard)
        }
        let yAxis = AXNumericDataAxisDescriptor(title: "心率", range: (scale?.minimum ?? 0)...(scale?.maximum ?? 1),
                                              gridlinePositions: scale?.ticks ?? []) {
            $0.formatted(.number.precision(.fractionLength(0))) + " bpm"
        }
        // Audio Graph 同样分 run，不能让音调跨越暂停／缺失形成虚假连续数据。
        let series = review.runs.enumerated().map { index, run in
            AXDataSeriesDescriptor(name: "有效读数 \(index + 1)", isContinuous: true,
                                   dataPoints: run.samples.map {
                AXDataPoint(x: $0.timestamp.timeIntervalSince1970, y: $0.beatsPerMinute)
            })
        }
        return AXChartDescriptor(title: "心率曲线", summary: summary, xAxis: xAxis, yAxis: yAxis, series: series)
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let current = makeChartDescriptor()
        descriptor.xAxis = current.xAxis
        descriptor.yAxis = current.yAxis
        descriptor.series = current.series
        descriptor.summary = current.summary
    }
}
#endif

private struct HeartRateLegendLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

private struct PauseHatching: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Canvas { context, size in
            let rectangle = Path(CGRect(origin: .zero, size: size))
            context.fill(rectangle, with: .color(SlashWODColor.unknown.color(for: scheme).opacity(0.12)))
            context.clip(to: rectangle)
            var stripes = Path()
            for x in stride(from: -size.height, through: size.width, by: 8) {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            context.stroke(stripes, with: .color(SlashWODColor.unknown.color(for: scheme).opacity(0.4)), lineWidth: 1)
        }
        .accessibilityLabel("主动暂停，斜纹区间不计入汇总")
    }
}
