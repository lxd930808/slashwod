import SlashWODCore
import SlashWODWorkout
import SwiftUI

/// 首屏、实练分页与确认页均由同一控制器驱动。
public struct WatchWorkoutView: View, Equatable {
    /// 闭包无法比较且由组合根稳定提供；以显示数据判断是否需要重绘。
    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.presentation == rhs.presentation && lhs.showsUnsyncedHome == rhs.showsUnsyncedHome
            && lhs.completionDisposition == rhs.completionDisposition && lhs.finishedReview == rhs.finishedReview
            && lhs.liveNotices == rhs.liveNotices
    }

    @State private var showingPlates = false
    @State private var showingHealthExplanation = false
    @State private var livePageSelection: WatchWorkoutPresentation.LivePage = .focus
    @AppStorage("watchWorkoutStartCountdown") private var usesStartCountdown = true
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize: CGFloat = 42
    @ScaledMetric(relativeTo: .title3) private var metricValueSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var metricMinimumHeight: CGFloat = 76
    private let presentation: WatchWorkoutPresentation
    private let command: (WatchWorkoutCommand) -> Void
    private let start: () -> Void
    private let startWithCountdown: ((Bool) -> Void)?
    private let startFree: (() -> Void)?
    private let checkSync: () -> Void
    private let continueInterrupted: () -> Void
    private let retrySave: () -> Void
    private let deferSave: () -> Void
    private let requestAuthorization: () -> Void
    private let done: (() -> Void)?
    private let showsUnsyncedHome: Bool
    private let completionDisposition: WatchCompletionDisposition
    private let finishedReview: TrainingReview?
    private let liveNotices: [String]

    public init(presentation: WatchWorkoutPresentation, command: @escaping (WatchWorkoutCommand) -> Void,
                start: @escaping () -> Void, checkSync: @escaping () -> Void,
                continueInterrupted: @escaping () -> Void, retrySave: @escaping () -> Void,
                requestAuthorization: @escaping () -> Void, deferSave: @escaping () -> Void = {}, done: (() -> Void)? = nil,
                showsUnsyncedHome: Bool = false, completionDisposition: WatchCompletionDisposition = .unresolved,
                finishedReview: TrainingReview? = nil, startWithCountdown: ((Bool) -> Void)? = nil,
                startFree: (() -> Void)? = nil, liveNotices: [String] = []) {
        self.presentation = presentation; self.command = command; self.start = start
        self.checkSync = checkSync; self.continueInterrupted = continueInterrupted
        self.deferSave = deferSave
        self.retrySave = retrySave; self.requestAuthorization = requestAuthorization; self.done = done
        self.showsUnsyncedHome = showsUnsyncedHome
        self.completionDisposition = completionDisposition
        self.finishedReview = finishedReview
        self.startWithCountdown = startWithCountdown
        self.startFree = startFree
        self.liveNotices = liveNotices
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch showsUnsyncedHome ? (presentation.isSynchronizing ? .syncing : .blocked) : presentation.screen {
            case .blocked: blocked
            case .syncing:
                WatchNotice("正在同步最新训练内容…", symbol: "arrow.triangle.2.circlepath", color: .attention)
                Text("同步完成后可选择起始部分并开始。")
                    .accessibilityIdentifier("WSyncing")
                Button("检查同步", action: checkSync).disabled(presentation.isSynchronizing)
            case .start: startPage
            case .live, .paused, .switched: livePages
            case .transition: transitionPage
            case .end: endPage
            case .recovering:
                WatchNotice("训练状态待核对", symbol: "arrow.clockwise", color: .attention)
                Text("尚未确认恢复，暂不能操作训练。系统核对后将显示原训练或中断记录。")
            case .interrupted: interruptedPage
            case .finished: finishedPage
            }
        }
        .disabled(presentation.isProcessing)
        .sheet(isPresented: $showingPlates) {
            if let guide = presentation.state.plateGuide {
                WatchPlates(guide: guide, command: command)
                    .disabled(presentation.isProcessing || presentation.state.timing == .paused)
            } else { Button("返回") { showingPlates = false } }
        }
        .overlay {
            if presentation.isProcessing {
                Group {
                    if let remaining = presentation.startCountdown {
                        VStack(spacing: 4) {
                            Text("准备开练").font(.caption)
                            Text("\(remaining)").font(.largeTitle.weight(.black))
                                .foregroundStyle(SlashWODColor.heroAccent.color(for: .dark))
                        }.accessibilityElement(children: .combine)
                    } else {
                        ProgressView(presentation.operationLabel)
                    }
                }
                    .padding(12)
                    .background(SlashWODColor.watchCard.color(for: .dark), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SlashWODColor.watchText.color(for: .dark).opacity(0.25)))
                    .accessibilityIdentifier("Watch.operationProgress")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(WatchTrainingButtonStyle())
        .foregroundStyle(SlashWODColor.watchText.color(for: .dark))
        .tint(SlashWODColor.accent.color(for: .dark))
        .preferredColorScheme(.dark)
        .monospacedDigit()
        .onChange(of: presentation.state.openSegment?.startedAt) { _, _ in livePageSelection = .focus }
        .sheet(isPresented: $showingHealthExplanation) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if presentation.authorization == .workoutWriteNotDetermined {
                        Text("记录前，允许访问健康").font(.headline)
                        Text("保存本次训练，读取心率与活动能量。接下来由系统分别列出权限项目。")
                        Button("继续到系统授权", action: requestAuthorization)
                    } else if presentation.authorization == .available {
                        Text("已获得体能训练写入授权，请返回待练内容后手动开始。")
                    } else {
                        Text("暂时不能开始").font(.headline)
                        Text(presentation.authorization?.guidance ?? "此设备暂不能使用健康训练会话。")
                        Text("iPhone 系统设置 → 健康 → 数据访问与设备 → SlashWOD；也请检查 Watch 健康权限。入口以系统版本为准。")
                    }
                    Button("返回待练内容") { showingHealthExplanation = false }
                }.padding()
            }.buttonStyle(WatchTrainingButtonStyle()).preferredColorScheme(.dark)
        }
    }

    private var blocked: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                SlashBrandMark()
                Text("SlashWOD").font(.headline.weight(.heavy))
            }.foregroundStyle(SlashWODColor.heroAccent.color(for: .dark))
            freeButton(primary: true)
            WatchNotice("训练内容未同步", symbol: "exclamationmark.circle", color: .attention)
            Text("要按课表训练，请在 iPhone 确认课表后检查同步。").font(.footnote)
            Button("检查同步", action: checkSync)
        }.accessibilityIdentifier("WBlocked")
    }

    private func freeButton(primary: Bool) -> some View {
        Button {
            if presentation.authorization == .available { startFree?() }
            else { showingHealthExplanation = true }
        } label: {
            Label("无课表自由开练", systemImage: "play.fill").font(.headline)
        }
        .buttonStyle(WatchTrainingButtonStyle(primary: primary))
        .disabled(!presentation.canStartFree)
        .accessibilityIdentifier("Watch.startFree")
    }

    private var startPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            AdaptiveRow(spacing: 4) {
                Text("从哪部分开始").font(.headline).foregroundStyle(SlashWODColor.accent.color(for: .dark))
                Spacer(minLength: 2)
                Label("已同步", systemImage: "checkmark").font(.caption2).foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
            }
            if let date = presentation.state.plan?.enteredOn {
                Text("录入日期：\(ReviewText.day(date))").font(.caption)
            }
            ForEach(presentation.state.availableStages) { stage in
                let selected = presentation.selectedStageID == stage.id
                Button {
                    if presentation.state.plan?.content.stages?.isEmpty == false {
                        command(.selectStartStage(stage.id))
                    } else if let part = stage.partRole { command(.selectStart(part)) }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(stage.title, systemImage: selected ? "checkmark.circle.fill" : "circle").font(.headline)
                        if let timer = stage.timer { WatchTimerBadge(timer: timer) }
                        Text(stage.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if let part = stage.partRole, let note = presentation.state.plan?.content[part].weightUnitNote {
                            Text(note).font(.caption2)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(selected ? SlashWODColor.accent.color(for: .dark) : .clear, lineWidth: 2))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Toggle("3-2-1 倒数", isOn: $usesStartCountdown).font(.footnote)
            if let authorization = presentation.authorization, authorization != .available {
                Text(authorization.guidance ?? "").font(.footnote)
            }
            Button("开始训练") {
                if presentation.authorization == .available {
                    if let startWithCountdown { startWithCountdown(usesStartCountdown) }
                    else { start() }
                }
                else { showingHealthExplanation = true }
            }
                .buttonStyle(WatchTrainingButtonStyle(primary: true))
                .accessibilityHint("从所选部分开始记录训练")
            if presentation.preparationFailed { Button("检查同步", action: checkSync) }
            freeButton(primary: false)
        }.accessibilityIdentifier("WStart")
    }

    private var livePages: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                if livePageSelection == .focus {
                    Text(presentation.focusStageBadge).font(.caption2.bold())
                        .minimumScaleFactor(0.75).lineLimit(1)
                        .foregroundStyle(SlashWODColor.accent.color(for: .dark))
                        .padding(.horizontal, 5).padding(.vertical, 3)
                        .background(SlashWODColor.accent.color(for: .dark).opacity(0.16), in: Capsule())
                        .layoutPriority(1)
                    if let index = presentation.focusStageIndex, presentation.focusMode != .free {
                        Text("\(index + 1)/\(presentation.state.availableStages.count)")
                            .font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
                            .foregroundStyle(SlashWODColor.watchSecondary.color(for: .dark))
                    }
                }
                Spacer(minLength: 0)
                ForEach(WatchWorkoutPresentation.LivePage.allCases, id: \.self) { page in
                    Button {
                        livePageSelection = page
                    } label: {
                        Circle()
                            .fill((livePageSelection == page ? SlashWODColor.accent : .watchText)
                                .color(for: .dark).opacity(livePageSelection == page ? 1 : 0.35))
                            .frame(width: 6, height: 6)
                            .frame(width: livePageSelection == .focus ? 22 : 44, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(pageLabel(page))
                    .accessibilityAddTraits(livePageSelection == page ? .isSelected : [])
                }
            }.padding(.horizontal, 8)
                .accessibilityIdentifier("WLive.header")
            #if os(macOS)
            livePageContent(livePageSelection)
            #else
            TabView(selection: $livePageSelection) {
                ForEach(WatchWorkoutPresentation.LivePage.allCases, id: \.self) { page in
                    ScrollView {
                        livePageContent(page)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.bottom, 8)
                    }.tag(page)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
            #endif
        }
    }

    private func pageLabel(_ page: WatchWorkoutPresentation.LivePage) -> String {
        switch page {
        case .controls: "控制"
        case .focus: "训练"
        case .course: "课表"
        }
    }

    @ViewBuilder
    func livePageContent(_ page: WatchWorkoutPresentation.LivePage) -> some View {
        switch page {
        case .controls: controlsPage
        case .focus: focusPage
        case .course: coursePage
        }
    }

    private var controlsPage: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("控制 · \(presentation.currentTitle ?? "")").font(.headline)
            let paused = presentation.state.timing == .paused
            AdaptiveRow(spacing: 6) {
                Button { command(paused ? .resume : .pause) } label: {
                    Label(paused ? "继续" : "暂停", systemImage: paused ? "play.fill" : "pause.fill")
                }
                if presentation.canFinishStage {
                    Button { command(.finishCurrentStageAndEnterTransition) } label: {
                        Label(presentation.state.isFreeWorkout ? "分段拍表" : "WOD 完赛拍表", systemImage: "flag.checkered")
                    }.foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
                }
            }
            if !paused, let next = presentation.nextStage {
                Button {
                    command(.switchPart)
                } label: {
                    Label(presentation.state.isFreeWorkout ? "开始 \(next.title)" : "切到 \(next.title)", systemImage: "arrow.right")
                }.buttonStyle(WatchTrainingButtonStyle(primary: true))
            }
            if !paused, presentation.laterStages.count > 1 {
                NavigationLink("跳过到后续阶段") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(presentation.laterStages.dropFirst()) { stage in
                                SkipStageButton(stage: stage, explicit: presentation.state.openSegment?.stageID != nil, command: command)
                            }
                        }.padding()
                    }
                }.font(.caption)
            }
            if presentation.canUndo { switchedPanel }
            restTimerControls
            Button(role: .destructive) { command(.requestEnd) } label: {
                Label("结束训练", systemImage: "stop.fill")
            }
            sessionNotices
        }.accessibilityIdentifier("Watch.controlsPage")
    }

    private var restTimerControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("组间休息 · 到时震动").font(.caption.bold())
            if let end = presentation.restTimerEndAt {
                Text(timerInterval: end.addingTimeInterval(-120)...end, countsDown: true, showsHours: false)
                    .font(.headline).monospacedDigit().foregroundStyle(SlashWODColor.accent.color(for: .dark))
                    .accessibilityIdentifier("Watch.restRemaining")
                Button("取消倒计时") { command(.cancelRestTimer) }.font(.caption)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { restTimerPresets }
                VStack(spacing: 4) { restTimerPresets }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SlashWODColor.watchCard.color(for: .dark), in: RoundedRectangle(cornerRadius: 16))
    }

    private var restTimerPresets: some View {
        ForEach(WorkoutRestPreset.allCases, id: \.self) { preset in
            Button {
                command(.startRestTimer(preset))
            } label: {
                Text("\(preset.rawValue)s").font(.caption.bold()).fixedSize()
            }
            .buttonStyle(WatchTrainingButtonStyle(compact: true))
            .accessibilityLabel("休息 \(preset.rawValue) 秒")
        }
    }

    private var focusPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            if presentation.state.timing == .paused {
                Label("已暂停", systemImage: "pause.circle.fill")
                    .font(.caption.bold()).foregroundStyle(SlashWODColor.attention.color(for: .dark))
            }
            plateEntry
            WatchLiveFocusView(presentation: presentation, command: command)
            sessionNotices
            if presentation.didRecover { recoveredBanner }
            if presentation.screen == .paused {
                VStack(alignment: .leading, spacing: 5) {
                    WatchDuration(title: "已扣除暂停", value: presentation.pauseDuration)
                    Text("这段时间不计入时长、心率汇总和活动热量。").font(.caption)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(SlashWODColor.attention.color(for: .dark).opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityIdentifier("WPaused")
            }
            if presentation.focusMode == .wod,
               let message = presentation.activeEnergy.flatMap({ ReviewText.energyCompleteness($0.completeness) }) {
                ReviewNotice(message)
            }
            if presentation.canUndo { switchedPanel }
            if let next = presentation.nextStage, presentation.state.timing == .running {
                Label("Action 按钮可切到 \(next.title)", systemImage: "arrow.right.circle.fill")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.accessibilityIdentifier("WLive")
    }

    private var sessionNotices: some View {
        ForEach(Array(liveNotices.enumerated()), id: \.offset) { _, notice in ReviewNotice(notice) }
    }

    private var coursePage: some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            Text("训练课表").font(.headline)
            if presentation.state.isFreeWorkout {
                Text("本次自由训练").font(.footnote).foregroundStyle(.secondary)
            } else {
                let current = presentation.state.availableStages.first { $0.id == presentation.currentStageID }
                ForEach([current].compactMap { $0 } + presentation.laterStages) { stage in
                    let part = stage.partRole
                    WatchCourseStageCard(
                        stage: stage,
                        isCurrent: stage.id == current?.id,
                        unitNote: part.flatMap { presentation.state.snapshot?.content[$0].weightUnitNote },
                        advice: part.map { WatchPartAdvice(presentation.state.snapshot?.recommendations, part: $0) }
                    )
                }
            }
            closedStageSummary
        }.accessibilityIdentifier("Watch.coursePage")
    }

    private func timer(_ value: TimeInterval?, paused: Bool = false) -> some View {
        Text(value.map(WatchWorkoutPresentation.duration) ?? "暂无数据")
            .font(.system(size: timerSize, weight: .bold, design: .rounded)).monospacedDigit()
            .minimumScaleFactor(0.4).lineLimit(1)
            .foregroundStyle((paused ? SlashWODColor.attention : .accent).color(for: .dark))
    }

    private var switchedPanel: some View {
        ReviewCard(background: .watchCard) {
            if let title = presentation.currentTitle {
                WatchNotice("已切换到 \(title)", symbol: "checkmark.circle", color: .confirmed)
            }
            if let previous = presentation.state.closedSegments.last {
                Text("\(presentation.title(previous.part, stageID: previous.stageID)) · \(WatchWorkoutPresentation.duration(presentation.duration(of: previous)))")
                    .font(.footnote)
            }
            Button("撤销这次切换") { command(.undo) }
            Text("仅撤销最近一次切换，不限时；时间归回前一阶段，不保留误切分段。")
                .font(.footnote)
        }.accessibilityIdentifier("WSwitch")
    }

    private func metric(_ title: String, icon: String, value: String?, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                if title == "活动热量（估算）" { Text("热量") }
                else { Text(title) }
            }.font(.caption2).foregroundStyle(.secondary)
            if let value {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(value).font(.system(size: metricValueSize, weight: .bold, design: .rounded)).minimumScaleFactor(0.7)
                }
            } else { NoDataLabel().font(.caption) }
        }.padding(10).frame(maxWidth: .infinity, minHeight: metricMinimumHeight, alignment: .leading)
            .background(SlashWODColor.watchCard.color(for: .dark), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title)，\(value.map { "\($0) \(unit)" } ?? "暂无数据")")
    }

    @ViewBuilder private var plateEntry: some View {
        if let guide = presentation.state.plateGuide {
            Button("\(guide.title) · \(guide.change.after.totalKg.formatted()) kg ›") { showingPlates = true }
                .font(.footnote.bold())
                .buttonStyle(WatchTrainingButtonStyle(primary: !guide.ready, compact: true))
                .disabled(presentation.state.timing == .paused)
        }
    }

    private var transitionPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            plateEntry
            if let locked = presentation.lockedStage {
                ReviewCard(background: .watchCard) {
                    WatchNotice("\(presentation.title(locked.part, stageID: locked.stageID)) 已拍表",
                        symbol: "flag.checkered", color: .confirmed)
                    stageResult(locked)
                }
            }
            ReviewCard(background: .watchCard) {
                Text(presentation.state.timing == .paused ? "过渡已暂停" : "阶段间过渡休息")
                    .font(.headline).foregroundStyle(SlashWODColor.attention.color(for: .dark))
                timer(presentation.transitionDuration, paused: true)
                Text("独立计时 · 正式段用时已锁定")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("心率回落").font(.caption.bold())
                Text("\(heartRateText(presentation.lockedHeartRate)) → \(heartRateText(presentation.recoveryHeartRate)) bpm")
                    .font(.headline).foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
                if let sample = presentation.recoveryHeartRate {
                    Text("最近读数 \(sample.timestamp, format: .dateTime.hour().minute().second())")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let next = presentation.nextStage {
                ReviewCard(background: .watchCard) {
                    Text("下一阶段 · \(next.title)").font(.caption.bold())
                    if let timer = next.timer { WatchTimerBadge(timer: timer) }
                    if !next.text.isEmpty { Text(next.text).font(.footnote) }
                }
                Button("开始 \(next.title)") { command(.startNextActiveSegment) }
                    .buttonStyle(WatchTrainingButtonStyle(primary: true))
                    .disabled(presentation.state.timing == .paused)
            }
            if presentation.state.timing == .paused {
                Button("继续过渡计时") { command(.resume) }
            }
            Button(presentation.nextStage == nil ? "结束训练" : "提前收工") { command(.requestEnd) }
        }.accessibilityIdentifier("Watch.transitionPage")
    }

    private func heartRateText(_ sample: HeartRateSample?) -> String {
        sample.map { String(Int($0.beatsPerMinute)) } ?? "—"
    }

    private var endPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("确认结束整场训练？").font(.title3.bold())
            Text(presentation.endExplanation).font(.footnote)
            ReviewCard(background: .watchCard) {
                WatchDuration(title: "有效训练", value: presentation.activeDuration)
                closedStageSummary
                if presentation.state.openSegment?.kind == .active, let title = presentation.currentTitle {
                    Text("\(title) · \(WatchWorkoutPresentation.duration(presentation.stageDuration ?? 0))")
                        .font(.caption)
                }
                if let energy = presentation.activeEnergy?.kilocalories {
                    Text("活动热量约 \(ReviewText.kilocalories(energy)) kcal").font(.caption)
                }
            }
            WatchNotice("本机检查点已保存", symbol: "checkmark.shield", color: .confirmed)
            Text("确认后保存到手表，连接恢复后同步到 iPhone。").font(.footnote)
            Button("确认结束并同步") { command(.confirmEnd) }.buttonStyle(WatchTrainingButtonStyle(primary: true))
            Button(presentation.state.openSegment?.kind == .transition ? "返回过渡休息" : "返回训练") { command(.cancelEnd) }
        }.accessibilityIdentifier("WEnd")
    }

    private var closedStageSummary: some View {
        ForEach(presentation.state.closedSegments, id: \.interval.start) { segment in
            if segment.kind == .active {
                VStack(alignment: .leading, spacing: 3) {
                    Text("已完成 · \(presentation.title(segment.part, stageID: segment.stageID))").font(.caption.bold())
                    stageResult(segment)
                }
            } else {
                Text("过渡休息 · \(WatchWorkoutPresentation.duration(presentation.duration(of: segment)))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func stageResult(_ segment: TimedSegment) -> some View {
        let rounds = presentation.roundCount(in: segment)
        return AdaptiveRow(spacing: 6) {
            Text(WatchWorkoutPresentation.duration(presentation.duration(of: segment))).font(.headline)
            if rounds > 0 || segment.part == .wod {
                Text("\(rounds) 轮").font(.caption.bold())
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(SlashWODColor.confirmed.color(for: .dark).opacity(0.16), in: Capsule())
            }
        }
    }

    private var recoveredBanner: some View {
        ReviewCard(background: .watchCard) {
            WatchNotice("已恢复训练", symbol: "checkmark.circle", color: .confirmed)
            Text("原训练、原阶段已恢复；\(presentation.state.timing == .paused ? "保持暂停" : "继续记录")，未新建记录。")
                .font(.footnote)
        }.accessibilityIdentifier("WRecovered.success")
    }
    private var interruptedPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            WatchNotice("训练中断 · 数据不完整", symbol: "exclamationmark.circle", color: .attention)
            if let cutoff = presentation.state.completion?.conclusion.recordedThrough {
                Text("记录截至 \(cutoff, format: .dateTime.month().day().hour().minute().second())")
            }
            Text("之后无法确认的时间不补算，中断记录不写入 Apple「健康」。").font(.footnote)
            completionStatus
            if presentation.state.isFreeWorkout {
                freeButton(primary: true)
                Button("检查同步", action: checkSync)
            } else {
                Button("沿用课表，接着练", action: continueInterrupted)
                    .buttonStyle(WatchTrainingButtonStyle(primary: true))
                    .accessibilityHint("保留中断记录，核对同步并选择起始部分，确认后开始新的独立记录")
                Text("将形成一条新的独立记录，仍须核对课表同步。").font(.footnote)
            }
        }.accessibilityIdentifier("WRecovered.interrupted")
    }
    private var finishedPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            WatchNotice("训练完成", symbol: "checkmark", color: .confirmed)
            timer(presentation.totalDuration)
            Text("总时长 · 已扣除暂停 \(presentation.pauseDuration.map(WatchWorkoutPresentation.duration) ?? "暂无数据")")
                .font(.caption2).foregroundStyle(.secondary)
            if let review = finishedReview {
                AdaptiveRow(spacing: 8) {
                    switch review.heartRate.summary {
                    case .noData: metric("平均心率", icon: "heart.fill", value: nil, unit: "bpm")
                    case .available(let average, _, _): metric("平均心率", icon: "heart.fill", value: String(Int(average.value)), unit: "bpm")
                    }
                    metric("活动热量（估算）", icon: "flame.fill", value: presentation.activeEnergy?.kilocalories.map(ReviewText.kilocalories), unit: "kcal")
                }
                if case .available(_, let maximum, _) = review.heartRate.summary {
                    Text("最高心率 \(Int(maximum.value)) bpm · \(review.segments.count) 个阶段").font(.caption2).foregroundStyle(.secondary)
                }
                if review.record.isDataIncomplete { ReviewNotice("数据不完整") }
            }
            ReviewCard(background: .watchCard) { completionStatus }
            Text("复盘与文字补记请在 iPhone 查看").font(.caption).foregroundStyle(.secondary)
            if let done, completionDisposition != .unresolved {
                Button("完成", action: done).buttonStyle(WatchTrainingButtonStyle(primary: true))
            }
        }.accessibilityIdentifier("WFinished")
    }
    @ViewBuilder private var completionStatus: some View {
        if case .deferred = presentation.controller?.completionSaveStatus {
            ReviewNotice("本次保存已移入待处理；可从待处理保存入口继续。训练已停止。")
        } else if completionDisposition == .deleted {
            Text("App 记录已删除")
        } else if completionDisposition == .saved {
            Text("App 记录已保留")
            if let conclusion = presentation.state.completion?.conclusion {
                TrainingHealthStatusView(conclusion)
            }
        } else {
            ReviewNotice("本地保存尚未完成，训练已停止，不能确认记录已保存。")
            Button("重试本地保存", action: retrySave)
            Button("稍后处理", action: deferSave)
            Text("稍后处理会保留待处理入口，训练不会重新计时。").font(.caption)
        }
    }
}

private struct WatchTimerBadge: View {
    let timer: StageTimerSpec
    var body: some View {
        Text(timer.todayLabel).font(.caption2.bold())
            .foregroundStyle(SlashWODColor.accent.color(for: .dark))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(SlashWODColor.accent.color(for: .dark).opacity(0.16), in: Capsule())
    }
}

private struct WatchCourseStageCard: View {
    let stage: WorkoutStage
    let isCurrent: Bool
    let unitNote: String?
    let advice: WatchPartAdvice?

    var body: some View {
        ReviewCard(background: .watchCard) {
            Text(isCurrent ? "进行中 · \(stage.title)" : stage.title).font(.headline)
                .foregroundStyle((isCurrent ? SlashWODColor.accent : .watchText).color(for: .dark))
            if let timer = stage.timer { WatchTimerBadge(timer: timer) }
            Text(stage.text).font(.footnote).fixedSize(horizontal: false, vertical: true)
            if let unitNote { Text(unitNote).font(.caption) }
            if let advice, advice.hasContent {
                Divider()
                Text("个人与调降建议").font(.caption.bold())
                if let introduction = advice.introduction {
                    Text(introduction).font(.footnote)
                }
                ForEach(Array(advice.items.enumerated()), id: \.offset) { _, item in
                    Text(item.text).font(.footnote)
                }
                if advice.isOutdated { Text("建议依据未更新").font(.caption2).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct WatchNotice: View {
    let text: String
    let symbol: String
    let color: SlashWODColor
    init(_ text: String, symbol: String, color: SlashWODColor) { self.text = text; self.symbol = symbol; self.color = color }
    var body: some View {
        Label(text, systemImage: symbol).font(.headline)
            .foregroundStyle(color.color(for: .dark))
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: text))
    }
}

private struct WatchDuration: View {
    let title: String
    let value: TimeInterval?
    var prominent = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption)
            if let value {
                Text(WatchWorkoutPresentation.duration(value))
                    .font(prominent ? .largeTitle.bold() : .headline).monospacedDigit()
                    .foregroundStyle(SlashWODColor.accent.color(for: .dark))
            } else { NoDataLabel() }
        }.accessibilityElement(children: .combine)
    }
}

/// 保持 52 pt 高度。组间快捷按钮可缩窄以便并排显示。
public struct WatchTrainingButtonStyle: ButtonStyle {
    public let primary: Bool
    private let paused: Bool
    private let compact: Bool
    public init(primary: Bool = false, paused: Bool = false, compact: Bool = false) {
        self.primary = primary; self.paused = paused; self.compact = compact
    }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, compact ? 6 : 12).padding(.vertical, 6)
            .frame(minWidth: compact ? 44 : 52, maxWidth: .infinity, minHeight: 52, alignment: .center)
            .foregroundStyle((primary ? SlashWODColor.watchBackground : .watchText).color(for: .dark))
            .background((primary ? (paused ? SlashWODColor.attention : .accent) : .watchCard).color(for: .dark), in: RoundedRectangle(cornerRadius: 20))
            .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private struct SkipStageButton: View {
    @Environment(\.dismiss) private var dismiss
    let stage: WorkoutStage
    let explicit: Bool
    let command: (WatchWorkoutCommand) -> Void

    var body: some View {
        Button("直接进入 \(stage.title)") {
            if explicit { command(.advanceStage(stage.id)) }
            else if let part = stage.partRole { command(.advanceTo(part)) }
            dismiss()
        }.accessibilityIdentifier("Watch.skip.\(stage.id)")
    }
}
