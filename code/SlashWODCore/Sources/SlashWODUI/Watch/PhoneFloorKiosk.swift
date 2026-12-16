import SwiftUI
import SlashWODCore
import SlashWODWorkout

public enum PhoneKioskLayout: Equatable {
    case portrait, landscape

    public init(size: CGSize, requestsLandscape: Bool = false) {
        self = size.width > size.height || requestsLandscape ? .landscape : .portrait
    }
}

public struct PhoneFloorKiosk: View {
    public enum Action { case countRound, undoLastRound, pause, resume, finishStage, startNextStage, end }

    let state: TrainingSessionState
    let heartRate: HeartRateSample?
    let energy: EstimatedActiveEnergy?
    let maximum: HeartRateValue?
    let source: String
    let controlsAvailable: Bool
    let notice: String?
    let onAction: (Action) -> Void
    let onClose: () -> Void
    let onSensors: (() -> Void)?
    let onAwake: (Bool) -> Void
    let onOrientation: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var requestsLandscape = false
    @State private var rotatedByRequest = false
    @State private var showEnd = false
    #if os(iOS)
    @State private var showWhiteboard = false
    #endif

    public init(state: TrainingSessionState, heartRate: HeartRateSample?, energy: EstimatedActiveEnergy?,
                maximum: HeartRateValue? = nil, source: String, controlsAvailable: Bool, notice: String? = nil,
                onAction: @escaping (Action) -> Void, onClose: @escaping () -> Void,
                onSensors: (() -> Void)? = nil, onAwake: @escaping (Bool) -> Void = { _ in },
                onOrientation: @escaping (Bool) -> Void = { _ in }) {
        self.state = state; self.heartRate = heartRate; self.energy = energy; self.maximum = maximum
        self.source = source; self.controlsAvailable = controlsAvailable; self.notice = notice
        self.onAction = onAction; self.onClose = onClose; self.onSensors = onSensors
        self.onAwake = onAwake; self.onOrientation = onOrientation
    }

    private let background = SlashWODColor.background.color(for: .dark)
    private let surface = SlashWODColor.card.color(for: .dark)
    private let accent = SlashWODColor.accent.color(for: .dark)
    private let secondary = SlashWODColor.textSecondary.color(for: .dark)
    private var active: Bool { state.phase == .active }
    private var transitioning: Bool { state.openSegment?.kind == .transition }
    private var running: Bool { state.timing == .running }
    private var stageTitle: String {
        if !active { return "训练已结束" }
        if transitioning { return "阶段过渡" }
        if state.isFreeWorkout { return "Segment \(state.openSegment?.stageID ?? "1")" }
        return state.currentStage?.title ?? "训练中"
    }

    public var body: some View {
        GeometryReader { geometry in
            let layout = PhoneKioskLayout(size: geometry.size, requestsLandscape: requestsLandscape)
            if requestsLandscape && geometry.size.width <= geometry.size.height {
                board(.landscape, width: geometry.size.height)
                    .frame(width: geometry.size.height, height: geometry.size.width)
                    .rotationEffect(.degrees(90))
                    .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                board(layout, width: geometry.size.width)
            }
        }
        .background(background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { onAwake(active) }
        .onChange(of: active) { _, value in onAwake(value) }
        .onDisappear {
            onAwake(false)
            if rotatedByRequest { onOrientation(false) }
        }
        #if os(iOS)
        .sheet(isPresented: $showWhiteboard) {
            ReviewPage {
                Button("完成") { showWhiteboard = false }.frame(minHeight: 44)
                if let images = state.snapshot?.whiteboardImages { WhiteboardPhotosView(ids: images) }
            }
            .presentationDetents([.medium, .large])
        }
        #endif
        .confirmationDialog("结束本次训练？", isPresented: $showEnd, titleVisibility: .visible) {
            Button("确认结束", role: .destructive) { onAction(.end) }
            Button("继续训练", role: .cancel) {}
        }
    }

    @ViewBuilder private func board(_ layout: PhoneKioskLayout, width: CGFloat) -> some View {
        if layout == .landscape && typeSize.isAccessibilitySize {
            // 矮屏下固定操作区会挤掉计时和课表，改为整页滚动。
            ScrollView {
                VStack(spacing: 10) {
                    sourceStatus
                    timer(landscape: true)
                    roundButtons(landscape: true)
                    controls
                    vitals
                    course
                    stageControl
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }
            .safeAreaInset(edge: .top, spacing: 4) { header(landscape: true) }
            .accessibilityIdentifier("PhoneKiosk.landscape")
        } else if layout == .landscape {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 8) {
                    ScrollView {
                        VStack(spacing: 8) {
                            timer(landscape: true)
                            roundButtons(landscape: true)
                        }
                    }
                    controls
                }.frame(width: max(0, width - 40) * 0.55)
                VStack(spacing: 8) {
                    ScrollView {
                        VStack(spacing: 8) {
                            vitals
                            course
                        }
                    }
                    stageControl
                }.frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 14)
            .safeAreaInset(edge: .top, spacing: 4) { header(landscape: true) }
            .accessibilityIdentifier("PhoneKiosk.landscape")
        } else {
            ScrollView {
                VStack(spacing: 10) {
                    if typeSize.isAccessibilitySize { sourceStatus }
                    timer(landscape: false)
                    vitals
                    roundButtons(landscape: false)
                    course
                    stageControl
                    controls
                }.padding(.horizontal, 16).padding(.bottom, 12)
            }
            .safeAreaInset(edge: .top, spacing: 4) { header(landscape: false) }
            .accessibilityIdentifier("PhoneKiosk.portrait")
        }
    }

    private func header(landscape: Bool) -> some View {
        HStack(spacing: 6) {
            Button(action: onClose) {
                Image(systemName: "chevron.down").frame(width: 44, height: 44)
            }.accessibilityLabel("离开看板")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    SlashBrandMark().foregroundStyle(accent)
                    Text(active ? "常亮看板" : "地面看板").font(.caption.bold())
                }
                if !typeSize.isAccessibilitySize { sourceStatus }
            }
            Spacer(minLength: 0)
            if let onSensors {
                Button(action: onSensors) { Image(systemName: "heart.circle").frame(width: 44, height: 44) }
                    .accessibilityLabel("连接蓝牙心率带")
            }
            #if os(iOS)
            if !(state.snapshot?.whiteboardImages.isEmpty ?? true) {
                Button { showWhiteboard = true } label: { Image(systemName: "photo").frame(width: 44, height: 44) }
                    .accessibilityLabel("查看白板照片")
            }
            #endif
            Button {
                requestsLandscape = !landscape
                rotatedByRequest = requestsLandscape
                onOrientation(requestsLandscape)
            } label: {
                Image(systemName: "rotate.right").frame(width: 44, height: 44)
            }
            .accessibilityLabel(landscape ? "切回竖屏看板" : "切换横屏看板")
            .accessibilityIdentifier("PhoneKiosk.rotate")
        }
        .padding(.horizontal, 10)
        .background(background)
        .buttonStyle(.plain)
    }

    private var sourceStatus: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(source).font(.caption).foregroundStyle(secondary)
            if let notice {
                Text(notice).font(.caption).foregroundStyle(SlashWODColor.attention.color(for: .dark))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timer(landscape: Bool) -> some View {
        let live = state.liveStageTimer
        let currentSeconds = live?.remainingSeconds ?? live?.elapsed ?? transitionSeconds
        return VStack(alignment: .leading, spacing: 2) {
            if active && !running {
                Label("已暂停", systemImage: "pause.circle.fill")
                    .font(.headline).foregroundStyle(SlashWODColor.attention.color(for: .dark))
            }
            Text(transitioning ? stageTitle : "\(stageTitle) · \(state.liveTimerSpec.workoutLabel)")
                .font(.caption.bold()).foregroundStyle(accent)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(currentSeconds.map(WatchWorkoutPresentation.duration) ?? "—")
                    .font(.system(size: landscape ? 92 : 82, weight: .black, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.42)
                    .layoutPriority(1)
                    .accessibilityLabel(live?.remainingSeconds == nil ? "已用时间" : "剩余时间")
                    .accessibilityValue(currentSeconds.map(WatchWorkoutPresentation.duration) ?? "无数据")
                if landscape {
                    Spacer(minLength: 0)
                    Text("R\(state.currentRoundCount)")
                        .font(.title.weight(.heavy)).monospacedDigit()
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let progress = live?.progress {
                ProgressView(value: progress).tint(accent).accessibilityLabel("赛制进度")
            }
            if let open = state.openSegment, let end = state.reliableThrough,
               let split = LiveLapSplit(rounds: state.rounds, segment: open, through: end, pauses: state.pauses) {
                let delta = split.delta.map { " · \($0 >= 0 ? "+" : "")\(Int($0.rounded()))s" } ?? ""
                Text("上轮 \(WatchWorkoutPresentation.duration(split.seconds))\(delta)")
                    .font(.caption.bold()).foregroundStyle(secondary).monospacedDigit()
            }
        }.padding(12).background(surface, in: RoundedRectangle(cornerRadius: 22))
    }

    private var transitionSeconds: TimeInterval? {
        guard let open = state.openSegment, let date = state.reliableThrough, active else { return nil }
        let end = min(date, state.pauseStartedAt ?? date)
        guard let interval = try? RecordedInterval(start: open.startedAt, end: end) else { return 0 }
        return TimedSegment(part: open.part, interval: interval).totalDuration(excluding: state.pauses)
    }

    private var vitals: some View {
        let bpm = heartRate?.beatsPerMinute
        let zone = LiveHeartRateZone(bpm: bpm, maximum: maximum)
        return AdaptiveRow(spacing: 8) {
            vital(title: "心率", value: bpm.map { $0.formatted(.number.precision(.fractionLength(0))) },
                  unit: zone.map { "bpm · \($0.label)" } ?? "bpm", color: zone?.color ?? .textPrimary)
            vital(title: "活动热量", value: energy?.kilocalories.map(ReviewText.kilocalories), unit: "kcal（估算）", color: .textPrimary)
        }
        .accessibilityElement(children: .contain)
    }

    private func vital(title: String, value: String?, unit: String, color: SlashWODColor) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption.bold()).foregroundStyle(secondary)
            Text(value ?? "—").font(.system(size: 37, weight: .heavy, design: .rounded))
                .monospacedDigit().foregroundStyle(color.color(for: .dark))
                .accessibilityLabel(value ?? "无数据")
            Text(unit).font(.caption2).foregroundStyle(secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(10).background(surface, in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private func roundButtons(landscape: Bool) -> some View {
        if active && !transitioning {
            HStack(spacing: 8) {
                Button { onAction(.countRound) } label: {
                    VStack(spacing: 2) {
                        Text("拍屏幕 +1 轮").font(.system(size: landscape ? 22 : 30, weight: .black)).minimumScaleFactor(0.7)
                        Text("已完成 \(state.currentRoundCount) 轮").font(.caption.bold())
                    }.frame(maxWidth: .infinity, minHeight: landscape ? 66 : 96)
                        .contentShape(Rectangle())
                        .background(accent, in: RoundedRectangle(cornerRadius: 20))
                        .foregroundStyle(background)
                }.buttonStyle(.plain).disabled(!controlsAvailable || !running)
                    .opacity(controlsAvailable && running ? 1 : 0.55)
                    .accessibilityIdentifier("PhoneKiosk.countRound")
                Button { onAction(.undoLastRound) } label: {
                    Text("撤回").font(.subheadline.bold())
                        .frame(width: landscape ? 80 : 72)
                        .frame(minHeight: landscape ? 66 : 96)
                        .background(surface, in: RoundedRectangle(cornerRadius: 20))
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .disabled(!controlsAvailable || !running || !state.canUndoLastRound)
                    .accessibilityIdentifier("PhoneKiosk.undoRound")
            }
        }
    }

    @ViewBuilder private var course: some View {
        if let stage = state.currentStage, !state.isFreeWorkout {
            VStack(alignment: .leading, spacing: 5) {
                Text("当前课表").font(.caption.bold()).foregroundStyle(secondary)
                Text(stage.text).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let part = stage.partRole, let cue = state.snapshot?.recommendations.partTexts?[part] {
                    Text(cue).font(.caption).foregroundStyle(SlashWODColor.attention.color(for: .dark))
                }
                if transitioning, let previous = state.closedSegments.last {
                    let elapsed = previous.totalDuration(excluding: state.pauses)
                    Text("本段锁表 · \(WatchWorkoutPresentation.duration(elapsed))")
                        .font(.caption.bold()).foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
                }
                if let next = state.nextStage {
                    Text("下一段 · \(next.title)").font(.caption).foregroundStyle(secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(11).background(surface, in: RoundedRectangle(cornerRadius: 22))
        }
    }

    @ViewBuilder private var stageControl: some View {
        if active && (!transitioning || state.nextStage != nil) {
            Button(transitioning ? "开始下一阶段" : "本段完赛锁表") {
                onAction(transitioning ? .startNextStage : .finishStage)
            }.buttonStyle(DesignButtonStyle(primary: false, accent: .confirmed))
                .disabled(!controlsAvailable || !running)
        }
    }

    @ViewBuilder private var controls: some View {
        if active {
            HStack(spacing: 8) {
                Button(running ? "暂停" : "继续训练") { onAction(running ? .pause : .resume) }
                    .buttonStyle(DesignButtonStyle(primary: !running, accent: .attention))
                Button("结束训练") { showEnd = true }
                    .buttonStyle(DesignButtonStyle(primary: false))
            }.disabled(!controlsAvailable)
        }
    }
}
