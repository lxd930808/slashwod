import SlashWODCore
import SwiftUI

struct WatchLiveFocusView: View {
    let presentation: WatchWorkoutPresentation
    let command: (WatchWorkoutCommand) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var clockSize = 44.0
    @ScaledMetric(relativeTo: .title3) private var vitalSize = 23.0

    var body: some View {
        VStack(spacing: 6) {
            switch presentation.focusMode {
            case .wod: wod
            case .strength: strength
            case .free: free
            }
        }
    }

    private var wod: some View {
        let timer = presentation.focusTimer
        let spec = presentation.state.liveTimerSpec
        let counted = presentation.state.currentRoundCount
        return Group {
            card {
                AdaptiveRow(spacing: 5) {
                    clock(wodClockTitle(spec, timer: timer),
                          value: spec.kind == .forTime ? timer?.elapsed : timer?.remainingSeconds ?? timer?.elapsed)
                        .layoutPriority(1)
                    VStack(alignment: .trailing, spacing: 1) {
                        if let round = timer?.round, let total = timer?.rounds {
                            sideValue("第 \(round) / \(total) 轮")
                            caption("已记 \(counted) 轮")
                        } else {
                            sideValue("第 \(counted + 1) 轮")
                        }
                    }
                    .accessibilityIdentifier("Watch.roundCount")
                }
                AdaptiveRow(spacing: 6) {
                    if let progress = timer?.progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                            .tint(SlashWODColor.accent.color(for: .dark))
                            .accessibilityLabel("赛制进度")
                    }
                    if let split = presentation.lapSplit { splitBadge(split) }
                }
            }
            AdaptiveRow(spacing: 6) {
                heartRate("实时心率")
                vitalCard("活动热量", value: presentation.activeEnergy?.kilocalories.map(ReviewText.kilocalories),
                          unit: "kcal")
            }
            AdaptiveRow(spacing: 6) {
                roundButton("+1 轮")
                Button("撤回") { command(.undoLastRound) }
                    .font(.caption.bold())
                    .buttonStyle(WatchTrainingButtonStyle(compact: true))
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 56)
                    .disabled(!presentation.canUndoRound)
                    .accessibilityLabel("撤销上一轮")
            }
            if let summary = presentation.focusMovementSummary {
                caption(summary).frame(maxWidth: .infinity)
            }
        }
    }

    private func wodClockTitle(_ spec: StageTimerSpec, timer: LiveStageTimer?) -> String {
        if timer?.isFinished == true {
            return spec.kind == .forTime ? "已关门 · 用时" : "赛制到时"
        }
        switch spec {
        case .forTime:
            if let remaining = timer?.remainingSeconds {
                return "距关门 \(WatchWorkoutPresentation.duration(remaining))"
            }
            return "已用时间"
        case .amrap:
            return (timer?.remainingSeconds ?? .infinity) <= 10 ? "最后 10 秒" : "剩余时间"
        case .emom: return "本轮剩余"
        case .tabata: return timer?.interval == .rest ? "休息剩余" : "运动剩余"
        default: return timer?.remainingSeconds == nil ? "已用时间" : "剩余时间"
        }
    }

    private func splitBadge(_ split: LiveLapSplit) -> some View {
        let delta = split.delta.flatMap { Int(exactly: $0.rounded()) }
        let duration = WatchWorkoutPresentation.duration(split.seconds)
        let time = duration.hasPrefix("0") ? String(duration.dropFirst()) : duration
        let label = delta.map { "上轮 \(time) · \($0 > 0 ? "+" : "")\($0)s" } ?? "上轮 \(time)"
        let color: SlashWODColor = (delta ?? 0) > 0 ? .attention : (delta ?? 0) < 0 ? .confirmed : .watchText
        return Text(label)
            .font(.caption2.bold()).monospacedDigit().minimumScaleFactor(0.75).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .foregroundStyle(color.color(for: .dark))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color.color(for: .dark).opacity(0.14), in: Capsule())
            .accessibilityIdentifier("Watch.lapSplit")
    }

    private var strength: some View {
        let timer = presentation.focusTimer
        let sets = presentation.strengthSets
        let isInterval = timer?.round != nil && presentation.state.liveTimerSpec.kind == .emom
        let isResting = sets?.resting == true
        let target = presentation.focusStrengthTarget
        return Group {
            card {
                if let sets {
                    Text(sets.total.map { "第 \(sets.number) / \($0) 组" } ?? "第 \(sets.number) 组")
                        .font(.caption.bold())
                }
                AdaptiveRow(spacing: 5) {
                    clock(strengthClockTitle(sets, isInterval: isInterval),
                          value: isInterval ? timer?.remainingSeconds : isResting ? sets?.rest?.remainingSeconds : timer?.elapsed,
                          color: .confirmed)
                    if let target {
                        VStack(alignment: .trailing, spacing: 1) {
                            caption(target.title)
                            Text(target.text).font(.footnote.bold()).lineLimit(2).minimumScaleFactor(0.75)
                                .foregroundStyle(SlashWODColor.attention.color(for: .dark))
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
            heartRate(isResting ? "组间恢复心率" : "实时心率")
            AdaptiveRow(spacing: 6) {
                Button("完成本组") { command(.completeStrengthSet) }
                    .font(.footnote.bold())
                    .buttonStyle(WatchTrainingButtonStyle(primary: true, compact: true))
                    .disabled(!presentation.canCompleteStrengthSet)
                    .opacity(presentation.canCompleteStrengthSet ? 1 : 0.5)
                Button("结束本段 ›") { command(.finishCurrentStageAndEnterTransition) }
                    .font(.caption.bold())
                    .buttonStyle(WatchTrainingButtonStyle(compact: true))
                    .disabled(!presentation.canCountRound)
            }
            if let summary = presentation.focusMovementSummary, summary != target?.text {
                caption(summary).frame(maxWidth: .infinity)
            }
        }
    }

    private func strengthClockTitle(_ sets: LiveStrengthSets?, isInterval: Bool) -> String {
        if isInterval {
            if presentation.focusTimer?.isFinished == true { return "赛制到时" }
            if sets?.resting == true && sets?.number != sets?.total { return "下组开表倒计时" }
            return "本组剩余"
        }
        if sets?.resting == true { return "组间休息" }
        return sets?.canComplete == false ? "组数已完成 · 已用时间" : "已用时间"
    }

    private var free: some View {
        Group {
            card {
                AdaptiveRow(spacing: 4) {
                    if let segment = presentation.state.openSegment?.stageID {
                        Text("分段 \(segment)").font(.caption.bold())
                    }
                    Spacer(minLength: 0)
                    if let duration = presentation.totalDuration {
                        caption("总长 \(WatchWorkoutPresentation.duration(duration))")
                    }
                }
                AdaptiveRow(spacing: 5) {
                    clock("本段用时", value: presentation.focusTimer?.elapsed, color: .watchText)
                        .layoutPriority(1)
                    sideValue("\(presentation.state.currentRoundCount) 轮")
                        .accessibilityIdentifier("Watch.roundCount")
                }
            }
            heartRate("实时心率")
            AdaptiveRow(spacing: 6) {
                roundButton("+1 轮打点")
                Button("切新分段 ›") { command(.startNextActiveSegment) }
                    .font(.caption.bold())
                    .buttonStyle(WatchTrainingButtonStyle(compact: true))
                    .disabled(!presentation.canCountRound)
            }
            if presentation.canUndoRound {
                Button("撤回上次打点") { command(.undoLastRound) }
                    .font(.caption2)
            }
        }
    }

    private func roundButton(_ title: String) -> some View {
        Button { command(.countRound) } label: {
            Text(title).font(.headline.bold()).minimumScaleFactor(0.75).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
        .buttonStyle(WatchTrainingButtonStyle(primary: true, compact: true))
        .disabled(!presentation.canCountRound)
        #if os(watchOS)
        .handGestureShortcut(.primaryAction, isEnabled: presentation.canCountRound)
        #endif
        .accessibilityIdentifier("Watch.countRound")
    }

    private func heartRate(_ title: String) -> some View {
        let rate = presentation.focusHeartRate?.beatsPerMinute.formatted(.number.precision(.fractionLength(0)))
        return vitalCard(title, value: rate, unit: "bpm", zone: presentation.focusHeartRateZone)
    }

    private func vitalCard(_ title: String, value: String?, unit: String, zone: LiveHeartRateZone? = nil) -> some View {
        let color = zone?.color ?? .watchText
        return card {
            Text(title).font(.caption2).foregroundStyle(SlashWODColor.watchSecondary.color(for: .dark))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "—").font(.system(size: vitalSize, weight: .bold, design: .rounded))
                    .foregroundStyle(color.color(for: .dark)).monospacedDigit()
                if value != nil { caption(unit) }
            }.lineLimit(1).minimumScaleFactor(0.7)
            if let zone {
                Text(zone.label).font(.caption2.bold()).minimumScaleFactor(0.75).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .foregroundStyle(color.color(for: .dark))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(color.color(for: .dark).opacity(0.14), in: Capsule())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, value.map { "\($0) \(unit)" } ?? "暂无数据", zone?.label]
            .compactMap { $0 }.joined(separator: "，"))
    }

    private func clock(_ title: String, value: TimeInterval?, color: SlashWODColor = .accent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            caption(title)
            Text(value.map(WatchWorkoutPresentation.duration) ?? "—")
                .font(.system(size: clockSize, weight: .heavy, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.4)
                .foregroundStyle((presentation.state.timing == .paused ? SlashWODColor.attention : color).color(for: .dark))
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    private func sideValue(_ label: String) -> some View {
        Text(label).font(.footnote.bold()).monospacedDigit().minimumScaleFactor(0.75).lineLimit(typeSize.isAccessibilitySize ? nil : 1)
    }

    private func caption(_ label: String) -> some View {
        Text(label).font(.caption2).lineLimit(typeSize.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.75)
            .foregroundStyle(SlashWODColor.watchSecondary.color(for: .dark))
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3, content: content)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(SlashWODColor.watchCard.color(for: .dark), in: RoundedRectangle(cornerRadius: 14))
    }
}
