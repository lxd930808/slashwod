import Charts
import SlashWODCore
import SwiftUI

public struct HeartRateReviewView: View {
    @Environment(\.colorScheme) private var scheme
    public let review: HeartRateReview
    public init(_ review: HeartRateReview) { self.review = review }

    public var body: some View {
        ReviewCard {
            Text("心率回看").font(.headline)
            switch review.summary {
            case .noData: NoDataLabel()
            case .available(let average, let maximum, let completeness):
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { heartValues(average: average.value, maximum: maximum.value) }
                    VStack(alignment: .leading, spacing: 8) { heartValues(average: average.value, maximum: maximum.value) }
                }
                if completeness == .incomplete, review.completeness != .incomplete { ReviewNotice("心率数据不完整") }
            }
            if review.completeness == .incomplete { ReviewNotice("心率数据不完整，仅汇总有效读数") }
            if review.includesInterruption { ReviewNotice("中断记录 · 数据不完整") }
            if !review.segments.isEmpty || !review.runs.isEmpty {
                chart.frame(height: 220)
            }
            Text("有效读数 · 缺失留空不连线 · 斜纹带为主动暂停，不计入汇总")
                .font(.caption).foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
            // 图下同步给出可朗读边界，避免图内标签重叠影响信息获取。
            ForEach(Array(review.segments.enumerated()), id: \.offset) { _, segment in
                Text("\(ReviewText.part(segment.part))：\(segment.interval.start.formatted(date: .omitted, time: .standard)) – \(segment.interval.end.formatted(date: .omitted, time: .standard))").font(.caption)
            }
            ForEach(Array(review.pauses.enumerated()), id: \.offset) { _, pause in
                Label("主动暂停：\(pause.interval.start.formatted(date: .omitted, time: .standard)) – \(pause.interval.end.formatted(date: .omitted, time: .standard))", systemImage: "pause.circle").font(.caption)
            }
            ForEach(Array(review.gaps.enumerated()), id: \.offset) { _, gap in
                Text("心率缺失：\(gap.interval.start.formatted(date: .omitted, time: .standard)) – \(gap.interval.end.formatted(date: .omitted, time: .standard))").font(.caption)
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
                RuleMark(x: .value("阶段边界", segment.interval.start))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                    .annotation(position: .top, alignment: .leading) { Text(ReviewText.part(segment.part)).font(.caption2) }
                RuleMark(x: .value("阶段结束", segment.interval.end))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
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
        }
        .chartYAxisLabel("bpm")
        .chartYAxis(review.runs.isEmpty ? .hidden : .automatic)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 3)) { AxisValueLabel(format: .dateTime.hour().minute()) } }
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
