import SwiftUI
import SlashWODCore
import SlashWODWorkout

/// 浏览选项只影响展示；训练控制继续由 Watch 的镜像状态决定。
public struct PhoneLiveWorkoutView: View {
    @ObservedObject private var model: PhoneLiveWorkout
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showKiosk = false
    @State private var browsingPart: TrainingPart?
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize: CGFloat = 44
    private let maximum: HeartRateValue?
    private let onAwake: (Bool) -> Void
    private let onOrientation: (Bool) -> Void
    public init(model: PhoneLiveWorkout, maximum: HeartRateValue? = nil,
                onAwake: @escaping (Bool) -> Void = { _ in }, onOrientation: @escaping (Bool) -> Void = { _ in }) {
        self.model = model; self.maximum = maximum; self.onAwake = onAwake; self.onOrientation = onOrientation
    }
    private let independentRecording = "与手表断开。手表独立守护记录中，靠近后自动合并。"
    public var body: some View {
        ReviewPage {
            if let state = model.state {
                liveSummary(state)
                if let guide = state.plateGuide {
                    ReviewCard {
                        Text(model.disconnected ? "配重 · 上次同步" : "配重 · Apple Watch").font(.caption.bold())
                        Text("\(guide.title) · \(guide.change.after.totalKg.formatted()) kg").font(.title2.bold())
                        Text(guide.change.after.summary)
                        #if os(iOS) || os(macOS)
                        if !guide.ready { PlateInstructions(change: guide.change) }
                        #endif
                    }
                }
                if model.isActive && model.disconnected { ReviewNotice(independentRecording)
                    .accessibilityHint("阶段与计时停留在最近核实状态；恢复连接不会自动执行失败操作") }
                if typeSize.isAccessibilitySize { trainingControls }
                if state.timing == .paused {
                    ReviewCard { ReviewNotice("已暂停，不计入时长、心率汇总和活动热量。") }
                }
                AdaptiveRow(spacing: 10) {
                    ReviewCard {
                        Label("心率", systemImage: "heart.fill").font(.caption).foregroundStyle(.secondary)
                        if let sample = model.heartRate, model.heartRateChanged, !model.disconnected {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text("\(sample.beatsPerMinute, format: .number.precision(.fractionLength(0)))").font(.largeTitle.bold())
                                Text("bpm").font(.caption)
                            }
                        } else { NoDataLabel().font(.headline) }
                        Text(model.heartRateNotice).font(.caption2).foregroundStyle(.secondary)
                    }
                    ReviewCard {
                        Label("活动热量", systemImage: "flame.fill").font(.caption).foregroundStyle(.secondary)
                        if let energy = model.energy, let value = energy.kilocalories {
                            Text(ReviewText.kilocalories(value)).font(.largeTitle.bold())
                            Text("kcal（估算）").font(.caption)
                            if let message = ReviewText.energyCompleteness(energy.completeness) { Text(message).font(.caption2) }
                        } else { NoDataLabel().font(.headline); Text("估算值").font(.caption) }
                    }
                }
                if let sample = model.heartRate {
                    Text("最近读数 \(sample.beatsPerMinute, format: .number.precision(.fractionLength(0))) bpm · \(sample.timestamp.formatted(date: .omitted, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let snapshot = state.snapshot, let part = browsingPart ?? state.currentPart ?? state.availableParts.first {
                    ReviewCard {
                        AdaptiveRow {
                            DesignSectionTitle(WatchWorkoutPresentation.title(part))
                            Spacer()
                            if part != state.currentPart {
                                Text("仅浏览").font(.caption.bold()).foregroundStyle(.secondary)
                            } else if model.isActive {
                                Text(state.timing == .paused ? "已暂停" : "当前部分")
                                    .font(.caption.bold()).foregroundStyle(SlashWODColor.accent.color(for: .dark))
                            }
                        }
                        Text(snapshot.content[part].text).lineSpacing(5)
                        if let unitNote = snapshot.content[part].weightUnitNote { ReviewNotice(unitNote) }
                        if let text = snapshot.recommendations.partTexts?[part] ?? snapshot.recommendations.introduction {
                            Divider()
                            Text("个人建议").font(.caption.bold()).foregroundStyle(SlashWODColor.accent.color(for: .dark))
                            Text(text).font(.subheadline).lineSpacing(4)
                        }
                        ForEach(Array(snapshot.recommendations.items.filter { $0.part == part }.enumerated()), id: \.offset) { _, item in
                            Divider(); Text("开练时建议：\(item.text)")
                        }
                    }
                    AdaptiveRow(spacing: 8) {
                        ForEach(state.availableParts, id: \.self) { option in
                            Button(WatchWorkoutPresentation.title(option)) { browsingPart = option }
                                .buttonStyle(DesignButtonStyle(primary: false))
                                .accessibilityAddTraits(option == part ? .isSelected : [])
                                .accessibilityHint("浏览其他部分不会切换阶段，也不生成分段")
                                .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(option == part ? SlashWODColor.accent.color(for: .dark) : .clear))
                        }
                    }
                    if snapshot.recommendations.freshness == .outdated { ReviewNotice("建议依据未更新") }
                    if !snapshot.recommendations.hasAdvice { Text("暂无个人建议").font(.caption) }
                    Text("个人建议仅供参考，保持开练时状态。").font(.caption).foregroundStyle(.secondary)
                }
                #if os(iOS)
                if let snapshot = state.snapshot { WhiteboardPhotosView(ids: snapshot.whiteboardImages) }
                #endif
                if let notice = model.notice { ReviewNotice(notice) }
                if model.connection == .awaitingAlignment { Button("重新核对连接") { model.retryAlignment() } }
            } else { Text("等待 Watch 镜像训练状态"); Button("重新核对连接") { model.retryAlignment() } }
        }
        .safeAreaInset(edge: .bottom) {
            if !typeSize.isAccessibilitySize && !model.controls.isEmpty {
                trainingControls.padding(20).background(SlashWODColor.background.color(for: .dark))
            }
        }
        .navigationTitle("训练中")
        #if os(iOS)
        .fullScreenCover(isPresented: $showKiosk) {
            if let state = model.state {
                PhoneFloorKiosk(state: state, heartRate: model.recentHeartRate(), energy: model.energy,
                    maximum: maximum, source: "Apple Watch 联动", controlsAvailable: model.kioskControlsAvailable,
                    notice: model.disconnected ? independentRecording
                        : model.connection == .aligned ? model.notice : "Watch 状态未更新，请在手表上核对",
                    onAction: kioskAction, onClose: { showKiosk = false },
                    onAwake: onAwake, onOrientation: onOrientation)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        #endif
        .accessibilityIdentifier(model.state?.timing == .paused ? "LivePaused" : "Live")
        .preferredColorScheme(.dark)
        .sheet(isPresented: Binding(get: { model.endConfirmation }, set: { if !$0 { model.cancelEnd() } })) {
            ReviewPage {
                Text("确认结束训练？").font(.title2.bold())
                Text(model.state?.timing == .paused ? "保持暂停；确认后才结束，取消后仍暂停。" : "计时仍在继续，点击确认结束才结束。").foregroundStyle(.secondary)
                ReviewCard {
                    Text("本次训练").font(.caption)
                    if let state = model.state, let total = try? state.recordedDuration() {
                        Text(WatchWorkoutPresentation.duration(total)).font(.largeTitle.bold())
                        if let segments = try? state.recordedSegments(), let pauses = try? state.recordedPauses() {
                            ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                                AdaptiveRow {
                                    Text(ReviewText.part(segment.part))
                                    Spacer()
                                    Text(WatchWorkoutPresentation.duration(segment.totalDuration(excluding: pauses)))
                                }.font(.subheadline)
                            }
                            let skipped = state.availableParts.filter { part in !segments.contains { $0.part == part } }
                            if !skipped.isEmpty {
                                Text("未记录：" + skipped.map(ReviewText.part).joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Text("已扣除主动暂停 " + WatchWorkoutPresentation.duration(pauses.reduce(0) { $0 + $1.interval.end.timeIntervalSince($1.interval.start) }))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else { NoDataLabel() }
                    Text("文字补记可稍后在 iPhone 完成。").font(.footnote)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button("确认结束") { model.confirmEnd() }.buttonStyle(DesignButtonStyle())
                    Button(model.state?.timing == .paused ? "返回暂停" : "继续训练") { model.cancelEnd() }
                        .buttonStyle(DesignButtonStyle(primary: false))
                }.padding(.horizontal, 20).padding(.vertical, 10)
                    .background(SlashWODColor.background.color(for: .dark))
            }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible).preferredColorScheme(.dark)
        }
    }

    @ViewBuilder private var trainingControls: some View {
        if !model.controls.isEmpty {
            VStack(spacing: 10) {
                AdaptiveRow(spacing: 10) {
                    ForEach(model.controls, id: \.self) { control in
                        Button { model.perform(control) } label: { Label(title(control), systemImage: icon(control)) }
                            .buttonStyle(DesignButtonStyle(primary: control == .resume || (control == .requestEnd && model.state?.timing != .paused), accent: control == .resume ? .attention : .accent))
                            .accessibilityIdentifier("PhoneLive.\(control.rawValue)")
                    }
                }
                Text("正式切换阶段请使用 Watch").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func liveSummary(_ state: TrainingSessionState) -> some View {
        let paused = state.timing == .paused
        let stale = model.isActive && model.connection != .aligned
        let status = state.phase == .finished ? "训练已结束" : stale ? "上次同步" : paused ? "已暂停" : "记录中"
        return V3HeroCard {
            HStack(spacing: 8) {
                SlashBrandMark()
                Text("\(status) · Apple Watch").font(.subheadline.bold())
            }.foregroundStyle((paused || stale ? SlashWODColor.attention : .heroAccent).color(for: .dark))
            if state.openSegment?.kind == .transition {
                Text("阶段过渡").font(.title2.bold())
            } else if let title = state.currentStage?.title ?? state.currentPart.map(WatchWorkoutPresentation.title) {
                Text(title).font(.title2.bold())
            }
            if model.isActive {
                let duration = stageDuration(state)
                Text(duration)
                    .font(.system(size: timerSize, weight: .black, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.45).lineLimit(1)
                    .accessibilityLabel("本段用时 " + duration)
                Button("打开地面常亮看板") { showKiosk = true }
                    .buttonStyle(DesignButtonStyle())
            }
        }
    }

    private func kioskAction(_ action: PhoneFloorKiosk.Action) {
        switch action {
        case .countRound: model.performKiosk(.countRound)
        case .undoLastRound: model.performKiosk(.undoLastRound)
        case .finishStage: model.performKiosk(.finishStage)
        case .startNextStage: model.performKiosk(.startNextStage)
        case .pause: model.perform(.pause)
        case .resume: model.perform(.resume)
        case .end: model.perform(.requestEnd); model.confirmEnd()
        }
    }

    private func stageDuration(_ state: TrainingSessionState) -> String {
        guard let open = state.openSegment, let cutoff = state.reliableThrough else { return "暂无数据" }
        if cutoff == open.startedAt { return "00:00" }
        guard let interval = try? RecordedInterval(start: open.startedAt, end: cutoff), let pauses = try? state.recordedPauses() else { return "暂无数据" }
        return WatchWorkoutPresentation.duration(TimedSegment(part: open.part, interval: interval).totalDuration(excluding: pauses))
    }
    private func title(_ control: PhoneLiveWorkout.Control) -> String {
        switch control { case .pause: "暂停"; case .resume: "继续训练"; case .requestEnd: "结束训练" }
    }
    private func icon(_ control: PhoneLiveWorkout.Control) -> String {
        switch control { case .pause: "pause.fill"; case .resume: "play.fill"; case .requestEnd: "stop.fill" }
    }
}
