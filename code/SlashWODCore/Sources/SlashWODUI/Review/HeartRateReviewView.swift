import Charts
import SlashWODCore
import SwiftUI

public struct HeartRateReviewView: View {
    @Environment(\.colorScheme) private var scheme
    public let review: HeartRateReview
    public let roundMarkers: [HeartRateRoundMarker]
    private let showSummary: Bool
    private let recordedInterval: ClosedRange<Date>?
    public init(_ review: HeartRateReview, showSummary: Bool = true, recordedInterval: ClosedRange<Date>? = nil, rounds: [TrainingRound]? = nil) {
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
        guard let timeBounds else { return [] }
        let span = timeBounds.upperBound.timeIntervalSince(timeBounds.lowerBound)
        if span < 180 { return [timeBounds.lowerBound, timeBounds.upperBound] }
        return (0...3).map { timeBounds.lowerBound.addingTimeInterval(span * Double($0) / 3) }
    }
    private var intervalAccessibilityText: String {
        let segments = review.segments.map {
            "\(ReviewText.part($0.part))：\($0.interval.start.formatted(date: .omitted, time: .shortened))至\($0.interval.end.formatted(date: .omitted, time: .shortened))"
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
                chart.padding(.top, 16).frame(height: 236)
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
        Label {
            Text("有效读数")
        } icon: {
            Capsule().fill(SlashWODColor.accent.color(for: scheme)).frame(width: 14, height: 2)
        }
        Label {
            Text("主动暂停")
        } icon: {
            PauseHatching().frame(width: 12, height: 10)
        }
        Label {
            Text("缺失")
        } icon: {
            Rectangle().fill(SlashWODColor.unknown.color(for: scheme).opacity(0.2)).frame(width: 12, height: 10)
        }
    }
    @ViewBuilder private func heartValues(average: Double, maximum: Double) -> some View {
        Text("平均 \(average, format: .number.precision(.fractionLength(0))) bpm").monospacedDigit()
        Text("最高 \(maximum, format: .number.precision(.fractionLength(0))) bpm").monospacedDigit()
    }
    private var chart: some View {
        Chart {
            if case .available(let average, _, _) = review.summary {
                RuleMark(y: .value("平均心率", average.value))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
            }
            ForEach(Array(review.segments.enumerated()), id: \.offset) { _, segment in
                RuleMark(x: .value("阶段边界", segment.interval.start))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                    .annotation(position: .top, alignment: .leading) { Text(ReviewText.part(segment.part)).font(.caption2) }
                RuleMark(x: .value("阶段结束", segment.interval.end))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
            }
            ForEach(roundMarkers) { round in
                RuleMark(x: .value("轮次", round.timestamp))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme).opacity(0.3))
                    .annotation(position: .bottom, alignment: .center, spacing: 4) {
                        Text(round.label).font(.caption2)
                            .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                    }
            }
            // series 身份直接来自 T04 的 run 索引。禁止 flatMap 后用同一条 LineMark。
            ForEach(Array(review.runs.enumerated()), id: \.offset) { runIndex, run in
                ForEach(Array(run.samples.enumerated()), id: \.offset) { _, sample in
                    LineMark(x: .value("时间", sample.timestamp), y: .value("心率", sample.beatsPerMinute),
                             series: .value("连续读数组", runIndex))
                        .interpolationMethod(.linear)
                        .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    PointMark(x: .value("时间", sample.timestamp), y: .value("心率", sample.beatsPerMinute))
                        .symbolSize(9).foregroundStyle(SlashWODColor.accent.color(for: scheme))
                }
            }
            if let peak = review.runs.flatMap(\.samples).max(by: { $0.beatsPerMinute < $1.beatsPerMinute }) {
                PointMark(x: .value("最高心率时间", peak.timestamp), y: .value("最高心率", peak.beatsPerMinute))
                    .symbolSize(45)
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
            }
        }
        .chartYScale(domain: (verticalScale?.minimum ?? 0)...(verticalScale?.maximum ?? 1))
        .chartYAxis {
            if let verticalScale {
                AxisMarks(position: .leading, values: verticalScale.ticks) {
                    AxisGridLine()
                    AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)))
                }
            }
        }
        .chartXScale(domain: (timeBounds?.lowerBound ?? Date(timeIntervalSince1970: 0))...(timeBounds?.upperBound ?? Date(timeIntervalSince1970: 1)))
        .chartXAxis {
            // 有轮次时为短训练也预留两行；首末时间仍由原有 overlay 展示。
            AxisMarks(values: roundMarkers.isEmpty ? Array(timeTicks.dropFirst().dropLast()) : timeTicks) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date, format: .dateTime.hour().minute())
                            .padding(.top, roundMarkers.isEmpty ? 0 : 18)
                            .opacity(date == timeBounds?.lowerBound || date == timeBounds?.upperBound ? 0 : 1)
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let timeBounds {
                HStack {
                    Text(timeBounds.lowerBound, format: .dateTime.hour().minute())
                    Spacer()
                    Text(timeBounds.upperBound, format: .dateTime.hour().minute())
                }
                .font(.caption2)
                .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                .padding(.leading, 40)
            }
        }
        .accessibilityValue(Text(verbatim: intervalAccessibilityText))
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plotFrame = proxy.plotFrame {
                    let frame = geometry[plotFrame]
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
            }.allowsHitTesting(false)
        }
    }
}

/// 每部分从 R1 起编号，使用日志顺序；撤销后的记录不会产生标记。
public struct HeartRateRoundMarker: Identifiable, Equatable {
    public let id: Int
    public let part: TrainingPart
    public let timestamp: Date
    public let number: Int
    public var label: String { "R\(number)" }

    public static func make(_ rounds: [TrainingRound]) -> [Self] {
        var counts: [TrainingPart: Int] = [:]
        return rounds.enumerated().map { index, round in
            counts[round.part, default: 0] += 1
            return Self(id: index, part: round.part, timestamp: round.timestamp, number: counts[round.part]!)
        }
    }
}

/// 固定四等分，保证首末刻度就是当次有效读数上下各 2.5 bpm。
public struct HeartRateVerticalScale: Equatable {
    public let minimum: Double
    public let maximum: Double
    public let ticks: [Double]

    public init?(runs: [HeartRateCurveRun]) {
        let values = runs.flatMap(\.samples).map { Double($0.beatsPerMinute) }
        guard let lowest = values.min(), let highest = values.max() else { return nil }
        let lower = lowest - 2.5
        let upper = highest + 2.5
        let step = (upper - lower) / 4
        minimum = lower
        maximum = upper
        ticks = (0...4).map { lower + Double($0) * step }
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
