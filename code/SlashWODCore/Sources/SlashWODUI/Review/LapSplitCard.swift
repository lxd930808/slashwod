import SlashWODCore
import SwiftUI

struct TrainingScoreCard: View {
    let record: TrainingRecord

    var body: some View {
        ReviewCard {
            ForEach(record.prHighlights) { highlight in
                TrainingPRBadge(highlight: highlight)
            }
            if let score = record.wodScore {
                let name = TrainingHistorySearch.wodName(in: record) ?? "WOD 成绩"
                Text(name).font(.subheadline.bold()).foregroundStyle(.secondary)
                Text(score.formattedText + (score.value.isCapped ? " · \(score.scaling.label)" : ""))
                    .font(.title.bold()).monospacedDigit()
                if case .timeCapped(_, _, let note?) = score.value, !note.isEmpty {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct TrainingPRBadge: View {
    @Environment(\.colorScheme) private var scheme
    let highlight: PRHighlight

    var body: some View {
        Label("PR · \(highlight.title) · \(highlight.newBest)", systemImage: "trophy.fill")
            .font(.caption.bold())
            .padding(.horizontal, 8).padding(.vertical, 5)
            .foregroundStyle(SlashWODColor.attention.color(for: scheme))
            .background(SlashWODColor.attention.color(for: scheme).opacity(0.13), in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct LapSplitCard: View {
    @Environment(\.colorScheme) private var scheme
    let analyses: [LapSplitAnalysis]
    let record: TrainingRecord

    var body: some View {
        ReviewCard {
            DesignSectionTitle("每轮耗时与掉速拆解")
            ForEach(analyses, id: \.segmentIndex) { analysis in
                if analysis.segmentIndex != analyses.first?.segmentIndex { Divider() }
                let title = record.startSnapshot.content.effectiveStages.first { $0.id == analysis.stageID }?.title
                let average = "平均 \(ReviewText.duration(analysis.averageSeconds))/轮"
                let slowdown = analysis.maximumSlowdown.map { "最大掉速 R\($0.number) (\(change($0.changeFromPrevious ?? 0)))" }
                Text(title ?? ReviewText.part(analysis.part)).font(.subheadline.bold())
                Text([average, slowdown].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
                ForEach(analysis.laps) { lap in
                    lapRow(lap, analysis: analysis)
                }
                Text(stability(analysis.stability)).font(.caption).foregroundStyle(.secondary)
            }
            if analyses.flatMap(\.laps).count < (record.rounds?.count ?? 0) {
                Text("部分轮次缺少有效阶段时长").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func lapRow(_ lap: LapSplitAnalysis.Lap, analysis: LapSplitAnalysis) -> some View {
        let fastest = analysis.laps.count > 1 && analysis.fastest.id == lap.id
        let slowdown = analysis.maximumSlowdown?.id == lap.id
        let isSlowest = analysis.slowest.id == lap.id
            && analysis.slowest.durationSeconds > analysis.fastest.durationSeconds
        let tone: SlashWODColor = slowdown ? .accent : fastest ? .confirmed : .textPrimary
        let annotation = if fastest { "最快" } else if let delta = lap.changeFromPrevious, delta != 0 { change(delta) } else { "" }
        return AdaptiveRow(spacing: 8) {
            Text("R\(lap.number)").font(.caption.bold()).monospacedDigit()
            GeometryReader { geometry in
                Capsule().fill(SlashWODColor.background.color(for: scheme))
                    .overlay(alignment: .leading) {
                        Capsule().fill(tone.color(for: scheme))
                            .frame(width: geometry.size.width * lap.barFraction)
                    }
            }
            .frame(height: 9).accessibilityHidden(true)
            Text([ReviewText.duration(lap.durationSeconds), annotation].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption.weight(fastest || slowdown ? .bold : .regular)).monospacedDigit()
                .foregroundStyle(tone.color(for: scheme))
                .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(slowdown ? "相较上一轮掉速最大" : isSlowest ? "本阶段最慢一轮" : "")
    }

    private func change(_ delta: TimeInterval) -> String {
        (delta >= 0 ? "+" : "−") + abs(delta).formatted(.number.precision(.fractionLength(0...1))) + "s"
    }

    private func stability(_ value: LapSplitAnalysis.Stability) -> String {
        switch value {
        case .insufficientLaps: "有效轮次不足，暂无法判断配速稳定性"
        case .steady: "配速稳定 · 最快与最慢轮相差在均速的 15% 以内"
        case .variable: "配速有波动 · 最快与最慢轮相差超过均速的 15%"
        }
    }
}

extension WODScoreValue {
    var isCapped: Bool { if case .timeCapped = self { true } else { false } }
}
