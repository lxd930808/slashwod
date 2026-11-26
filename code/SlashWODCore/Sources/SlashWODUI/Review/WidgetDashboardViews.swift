import SlashWODCore
import SwiftUI
import WidgetKit

/// The WidgetKit providers supply the dated snapshot; the layouts also render independently.
public struct WidgetDashboardView: View {
    public enum Layout { case small, medium, readiness, month, course, inline }

    let snapshot: WidgetDashboardSnapshot?
    let layout: Layout
    @Environment(\.colorScheme) private var scheme

    public init(snapshot: WidgetDashboardSnapshot?, layout: Layout) {
        self.snapshot = snapshot
        self.layout = layout
    }

    public var body: some View {
        switch layout {
        case .small:
            VStack(alignment: .leading, spacing: 5) {
                Text("SlashWOD").font(.caption.bold()).foregroundStyle(color(.accent)).widgetAccentable()
                Spacer(minLength: 0)
                readinessLabel
                courseRows(limit: 2)
                Spacer(minLength: 0)
                monthCount
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        case .medium:
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("SlashWOD").font(.caption.bold()).foregroundStyle(color(.accent)).widgetAccentable()
                    readinessLabel
                    Spacer(minLength: 0)
                    courseRows(limit: 2)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 6) {
                    monthCount
                    heatGrid
                    Text("近 28 天").font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .readiness:
            let readiness = snapshot?.readiness
            if let score = readiness?.score {
                Gauge(value: Double(score), in: 0...100) {
                    Text("准备度")
                } currentValueLabel: {
                    Text(score, format: .number).monospacedDigit()
                }.gaugeStyle(.accessoryCircular).privacySensitive()
            } else {
                circularMetric("准备度", value: readiness.map { shortLevel($0.level) } ?? "—",
                    level: readiness?.level).privacySensitive()
            }
        case .month:
            circularMetric("本月", value: snapshot.map { "\($0.monthlyTrainingCount) 练" } ?? "—")
        case .course:
            VStack(alignment: .leading, spacing: 1) {
                Label("今日待练", systemImage: "list.bullet").font(.caption.bold()).widgetAccentable()
                courseRows(limit: 2)
            }.frame(maxWidth: .infinity, alignment: .leading)
        case .inline:
            let stage = snapshot?.stages.first
            let status = snapshot?.readiness.map { shortLevel($0.level) }
            let details = [status, stage?.title].compactMap { $0 }.joined(separator: " · ")
            Label(details.isEmpty ? "SlashWOD · 今日训练" : details, systemImage: "figure.strengthtraining.traditional")
                .privacySensitive(status != nil)
        }
    }

    private var readinessLabel: some View {
        Text(snapshot?.readiness?.level.title ?? "准备状态待更新")
            .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(color(readinessColor))
            .privacySensitive()
    }

    private var readinessColor: SlashWODColor {
        switch snapshot?.readiness?.level {
        case .reduced: .attention
        case .high, .normal: .confirmed
        case nil: .textSecondary
        }
    }

    private var monthCount: some View {
        Text(snapshot.map { "\($0.day.month) 月 · \($0.monthlyTrainingCount) 练" } ?? "本月训练 · —")
            .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
    }

    private var heatGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 3) {
            ForEach(Array((snapshot?.heatCells.map(\.count) ?? Array(repeating: 0, count: 28)).enumerated()), id: \.offset) { _, count in
                RoundedRectangle(cornerRadius: 2).fill(color(count == 0 ? .fieldBackground : count == 1 ? .accent : .attention))
                    .frame(height: 10)
            }
        }.accessibilityHidden(true)
    }

    @ViewBuilder private func courseRows(limit: Int) -> some View {
        if let stages = snapshot?.stages, !stages.isEmpty {
            ForEach(Array(stages.prefix(limit))) { stage in
                Text(stage.summary.isEmpty ? stage.title : "\(stage.title) · \(stage.summary)")
                    .font(.caption2).lineLimit(1)
            }
        } else {
            Text(snapshot == nil ? "打开 SlashWOD 更新" : "暂无待练课表").font(.caption2).lineLimit(1)
        }
    }

    private func circularMetric(_ title: String, value: String, level: ReadinessLevel? = nil) -> some View {
        ZStack {
            Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 2)
            if let level {
                let filled = level == .high ? 3 : level == .normal ? 2 : 1
                ForEach(0..<filled, id: \.self) { segment in
                    Circle().inset(by: 1).trim(from: CGFloat(segment) / 3, to: CGFloat(segment + 1) / 3 - 0.035)
                        .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90)).widgetAccentable()
                }
            }
            VStack(spacing: 1) {
                Text(title).font(.caption2)
                Text(value).font(.caption.bold()).monospacedDigit().minimumScaleFactor(0.6)
            }.lineLimit(1).padding(4)
        }.aspectRatio(1, contentMode: .fit)
    }

    private func shortLevel(_ level: ReadinessLevel) -> String {
        switch level {
        case .high: "恢复良好"
        case .normal: "正常"
        case .reduced: "调降"
        }
    }

    private func color(_ token: SlashWODColor) -> Color { token.color(for: scheme) }
}
