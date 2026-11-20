import SlashWODCore
import SlashWODWorkout
import SwiftUI

/// 七块画板是同一控制器的状态分支；NavigationStack 只管理课表浏览。
public struct WatchWorkoutView: View, Equatable {
    /// 闭包无法比较且由组合根稳定提供；以显示数据判断是否需要重绘。
    nonisolated public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.presentation == rhs.presentation && lhs.showsUnsyncedHome == rhs.showsUnsyncedHome
            && lhs.completionDisposition == rhs.completionDisposition && lhs.finishedReview == rhs.finishedReview
    }

    @State private var showingHealthExplanation = false
    @State private var dismissedSwitchAt: Date?
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize: CGFloat = 42
    @ScaledMetric(relativeTo: .headline) private var compactTimerSize: CGFloat = 17
    @ScaledMetric(relativeTo: .title3) private var metricValueSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var metricMinimumHeight: CGFloat = 76
    private let presentation: WatchWorkoutPresentation
    private let command: (WatchWorkoutCommand) -> Void
    private let start: () -> Void
    private let checkSync: () -> Void
    private let continueInterrupted: () -> Void
    private let retrySave: () -> Void
    private let deferSave: () -> Void
    private let requestAuthorization: () -> Void
    private let done: (() -> Void)?
    private let showsUnsyncedHome: Bool
    private let completionDisposition: WatchCompletionDisposition
    private let finishedReview: TrainingReview?

    public init(presentation: WatchWorkoutPresentation, command: @escaping (WatchWorkoutCommand) -> Void,
                start: @escaping () -> Void, checkSync: @escaping () -> Void,
                continueInterrupted: @escaping () -> Void, retrySave: @escaping () -> Void,
                requestAuthorization: @escaping () -> Void, deferSave: @escaping () -> Void = {}, done: (() -> Void)? = nil,
                showsUnsyncedHome: Bool = false, completionDisposition: WatchCompletionDisposition = .unresolved,
                finishedReview: TrainingReview? = nil) {
        self.presentation = presentation; self.command = command; self.start = start
        self.checkSync = checkSync; self.continueInterrupted = continueInterrupted
        self.deferSave = deferSave
        self.retrySave = retrySave; self.requestAuthorization = requestAuthorization; self.done = done
        self.showsUnsyncedHome = showsUnsyncedHome
        self.completionDisposition = completionDisposition
        self.finishedReview = finishedReview
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch showsUnsyncedHome ? .blocked : presentation.screen {
            case .blocked: blocked
            case .syncing:
                WatchNotice("正在同步最新训练内容…", symbol: "arrow.triangle.2.circlepath", color: .attention)
                Text("同步完成后可选择起始部分并开始。")
                    .accessibilityIdentifier("WSyncing")
                Button("检查同步", action: checkSync).disabled(presentation.isSynchronizing)
            case .start: startPage
            case .live, .paused: livePage
            case .switched:
                if dismissedSwitchAt == presentation.state.openSegment?.startedAt { livePage }
                else { switchPage }
            case .end: endPage
            case .recovering:
                WatchNotice("训练状态待核对", symbol: "arrow.clockwise", color: .attention)
                Text("尚未确认恢复，暂不能操作训练。系统核对后将显示原训练或中断记录。")
            case .interrupted: interruptedPage
            case .finished: finishedPage
            }
        }
        .disabled(presentation.isProcessing)
        .overlay {
            if presentation.isProcessing {
                ProgressView(presentation.operationLabel)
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
        .onChange(of: presentation.state.id) { _, _ in dismissedSwitchAt = nil }
        .sheet(isPresented: $showingHealthExplanation) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if presentation.controller?.authorization == .workoutWriteNotDetermined {
                        Text("记录前，允许访问健康").font(.headline)
                        Text("保存本次训练，读取心率与活动能量。接下来由系统分别列出权限项目。")
                        Button("继续到系统授权", action: requestAuthorization)
                    } else if presentation.controller?.authorization == .available {
                        Text("已获得体能训练写入授权，请返回待练内容后手动开始。")
                    } else {
                        Text("暂时不能开始").font(.headline)
                        Text(presentation.controller?.authorization.guidance ?? "此设备暂不能使用健康训练会话。")
                        Text("iPhone 系统设置 → 健康 → 数据访问与设备 → SlashWOD；也请检查 Watch 健康权限。入口以系统版本为准。")
                    }
                    Button("返回待练内容") { showingHealthExplanation = false }
                }.padding()
            }.buttonStyle(WatchTrainingButtonStyle()).preferredColorScheme(.dark)
        }
    }

    private var blocked: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("SlashWOD").font(.headline).foregroundStyle(SlashWODColor.accent.color(for: .dark))
            Image(systemName: "iphone.and.arrow.forward").font(.system(size: 36)).frame(maxWidth: .infinity).padding(.vertical, 12)
            WatchNotice("训练内容未同步", symbol: "exclamationmark.circle", color: .attention)
            Text("请在 iPhone 录入并确认训练内容，完成同步后才能开始记录。")
            Button("检查同步", action: checkSync)
        }.accessibilityIdentifier("WBlocked")
    }

    private var startPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("从哪部分开始").font(.headline).foregroundStyle(SlashWODColor.accent.color(for: .dark))
                Spacer(minLength: 2)
                Label("已同步", systemImage: "checkmark").font(.caption2).foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
            }
            if let date = presentation.state.plan?.enteredOn {
                Text("录入日期：\(ReviewText.day(date))").font(.caption)
            }
            ForEach(presentation.state.availableParts, id: \.self) { part in
                Button { command(.selectStart(part)) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(WatchWorkoutPresentation.title(part), systemImage:
                            presentation.state.selectedStart == part ? "checkmark.circle.fill" : "circle")
                            .font(.headline)
                        if let content = presentation.state.plan?.content {
                            Text(content[part].text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            if let unitNote = content[part].weightUnitNote { Text(unitNote).font(.caption2) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(presentation.state.selectedStart == part ? SlashWODColor.accent.color(for: .dark) : .clear, lineWidth: 2))
                .accessibilityLabel("\(WatchWorkoutPresentation.title(part))，\(presentation.state.selectedStart == part ? "已选中" : "选择为起始部分")")
            }
            if let authorization = presentation.controller?.authorization, authorization != .available {
                Text(authorization.guidance ?? "").font(.footnote)
            }
            Button(presentation.isProcessing ? "正在开始…" : "开始") {
                if presentation.controller?.authorization == .available { start() }
                else { showingHealthExplanation = true }
            }
                .buttonStyle(WatchTrainingButtonStyle(primary: true))
                .accessibilityHint("从所选部分开始记录训练")
            if presentation.preparationFailed { Button("检查同步", action: checkSync) }
        }.accessibilityIdentifier("WStart")
    }

    private var livePage: some View {
        let currentHeartRate = presentation.heartRate
        let currentEnergy = presentation.activeEnergy
        return VStack(alignment: .leading, spacing: 10) {
            if presentation.didRecover { recoveredBanner }
            liveHeader
            roundCounter
            if presentation.screen == .paused {
                VStack(alignment: .leading, spacing: 5) {
                    WatchDuration(title: "已扣除暂停", value: presentation.pauseDuration)
                    Text("这段时间不计入时长、心率汇总和活动热量。")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(SlashWODColor.attention.color(for: .dark).opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityIdentifier("WPaused")
            }
            if presentation.canUndo {
                if presentation.screen == .paused { switchedPanel }
                else { Button("查看最近切换／撤销") { dismissedSwitchAt = nil }.font(.caption) }
            }
            metrics(heartRate: currentHeartRate, activeEnergy: currentEnergy)
            if let sample = currentHeartRate {
                Text("最近读数 \(sample.timestamp, format: .dateTime.hour().minute().second())").font(.caption2).foregroundStyle(.secondary)
            }
            if let message = currentEnergy.flatMap({ ReviewText.energyCompleteness($0.completeness) }) { ReviewNotice(message) }
            undoRoundButton
            if let part = presentation.state.currentPart {
                currentPartCard(part, heartRate: currentHeartRate, activeEnergy: currentEnergy)
            }
            if let next = presentation.nextPart {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "arrow.right.circle.fill")
                        .foregroundStyle(SlashWODColor.accent.color(for: .dark))
                    Text("Action 按钮切换到 \(WatchWorkoutPresentation.title(next))")
                        .foregroundStyle(.secondary)
                }.font(.caption2)
                    .accessibilityLabel("按已配置的 Action 按钮切换到 \(WatchWorkoutPresentation.title(next))")
            }
            if presentation.state.timing == .paused {
                Button { command(.resume) } label: { Label("继续", systemImage: "play.fill") }
                    .buttonStyle(WatchTrainingButtonStyle(primary: true, paused: true))
                Button("结束训练") { command(.requestEnd) }
            } else {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 6))
                layout {
                    Button { command(.pause) } label: { Image(systemName: "pause.fill") }.accessibilityLabel("暂停")
                    if let next = presentation.nextPart {
                        Button { command(.switchPart) } label: {
                            VStack(spacing: 2) {
                                Image(systemName: "arrow.right").font(.caption.bold())
                                Text(presentation.isProcessing ? "切换中…" : WatchWorkoutPresentation.title(next))
                                    .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(WatchTrainingButtonStyle(primary: true))
                        .accessibilityLabel("切换到 \(WatchWorkoutPresentation.title(next))")
                    }
                    Button { command(.requestEnd) } label: { Image(systemName: "stop.fill") }.accessibilityLabel("结束训练")
                }
            }
            NavigationLink {
                LazyDestination {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("仅浏览，不切换阶段").font(.headline)
                            WatchDuration(title: "本次时长", value: presentation.totalDuration)
                            ForEach(presentation.state.availableParts, id: \.self) { part in
                                ReviewCard(background: .watchCard) { Text(WatchWorkoutPresentation.title(part)).font(.headline); section(part) }
                            }
                        }.padding()
                    }.preferredColorScheme(.dark)
                }
            } label: { Text("浏览全部部分").font(.caption) }
            if presentation.laterParts.count > 1 {
                NavigationLink("跳过到后续部分") {
                    LazyDestination {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("选择实际开始的部分；跳过的部分不生成分段。")
                                ForEach(Array(presentation.laterParts.dropFirst()), id: \.self) { part in
                                    SkipPartButton(part: part, command: command)
                                }
                            }.padding()
                        }
                    }
                }
            }
        }.accessibilityIdentifier("WLive")
    }
    private var roundCounter: some View {
        VStack(spacing: 6) {
            Text("第 \(presentation.state.currentRoundCount) 轮")
                .font(.title3.bold()).monospacedDigit()
                .accessibilityIdentifier("Watch.roundCount")
            Button { command(.countRound) } label: {
                Text("+1 轮").font(.title2.bold())
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
                .buttonStyle(.borderedProminent)
                .disabled(!presentation.canCountRound)
                #if os(watchOS)
                .handGestureShortcut(.primaryAction, isEnabled: presentation.canCountRound)
                #endif
                .accessibilityIdentifier("Watch.countRound")
        }
    }

    /// 训练中页放在心率与热量下方，远离 +1 按钮，减少误触（049 用户调整）。
    @ViewBuilder private var undoRoundButton: some View {
        if presentation.state.canUndoLastRound {
            Button("撤销上一轮") { command(.undoLastRound) }
                .buttonStyle(.bordered)
                .font(.caption)
                .disabled(!presentation.canUndoRound)
        }
    }

    private var liveHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            if presentation.state.timing == .paused {
                Label("已暂停", systemImage: "pause.circle.fill")
                    .font(.caption.bold()).foregroundStyle(SlashWODColor.attention.color(for: .dark))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    partTitle
                    compactTimer
                    Spacer(minLength: 0)
                    partIndex
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) { partTitle; Spacer(minLength: 0); partIndex }
                    compactTimer
                }
            }
        }.accessibilityIdentifier("WLive.header")
    }
    private var partTitle: some View {
        HStack(spacing: 5) {
            Circle().fill((presentation.state.timing == .paused ? SlashWODColor.attention : .accent).color(for: .dark))
                .frame(width: 5, height: 5)
            Text(presentation.state.currentPart.map(WatchWorkoutPresentation.title) ?? "")
                .font(.headline)
                .foregroundStyle((presentation.state.timing == .paused ? SlashWODColor.attention : .accent).color(for: .dark))
                .fixedSize(horizontal: true, vertical: false)
        }
    }
    private var compactTimer: some View {
        timer(presentation.stageDuration, paused: presentation.state.timing == .paused, compact: true)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("当前阶段 \(presentation.stageDuration.map(WatchWorkoutPresentation.duration) ?? "暂无数据")")
    }
    private var partIndex: some View {
        Group {
            if let part = presentation.state.currentPart,
               let index = presentation.state.availableParts.firstIndex(of: part) {
                Text("\(index + 1) / \(presentation.state.availableParts.count)")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
    private func timer(_ value: TimeInterval?, paused: Bool = false, compact: Bool = false) -> some View {
        Text(value.map(WatchWorkoutPresentation.duration) ?? "暂无数据")
            .font(.system(size: compact ? compactTimerSize : timerSize, weight: .bold, design: .rounded)).monospacedDigit()
            .minimumScaleFactor(0.7).lineLimit(1)
            .foregroundStyle((paused ? SlashWODColor.attention : .accent).color(for: .dark))
    }

    private func currentPartCard(_ part: TrainingPart, heartRate: HeartRateSample?, activeEnergy: EstimatedActiveEnergy?) -> some View {
        NavigationLink {
            LazyDestination {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(WatchWorkoutPresentation.title(part)).font(.headline)
                            Spacer()
                            Text(presentation.stageDuration.map(WatchWorkoutPresentation.duration) ?? "暂无数据")
                                .monospacedDigit().foregroundStyle(SlashWODColor.accent.color(for: .dark))
                        }
                        HStack(spacing: 12) {
                            Label(heartRate.map { String(Int($0.beatsPerMinute)) } ?? "暂无数据", systemImage: "heart.fill")
                            Label(activeEnergy?.kilocalories.map(ReviewText.kilocalories) ?? "暂无数据", systemImage: "flame.fill")
                        }.font(.caption)
                        Text("训练内容").font(.caption).foregroundStyle(.secondary)
                        Text(presentation.state.snapshot?.content[part].text ?? "").font(.body)
                        if let unitNote = presentation.state.snapshot?.content[part].weightUnitNote {
                            ReviewNotice(unitNote)
                        }
                        adviceSection(part, detailed: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding()
                }.preferredColorScheme(.dark)
            }
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(presentation.state.snapshot?.content[part].text ?? "").font(.callout).lineLimit(2)
                    if let item = WatchPartAdvice(presentation.state.snapshot?.recommendations, part: part).items.first {
                        Text(item.text).font(.caption2).foregroundStyle(SlashWODColor.accent.color(for: .dark)).lineLimit(1)
                    }
                    if let unitNote = presentation.state.snapshot?.content[part].weightUnitNote { Text(unitNote).font(.caption2) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(SlashWODColor.watchCard.color(for: .dark), in: RoundedRectangle(cornerRadius: 18))
        }.accessibilityLabel("查看\(WatchWorkoutPresentation.title(part))完整内容与建议")
            .fixedSize(horizontal: false, vertical: true)
    }

    private var switchPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let part = presentation.state.currentPart {
                    Text(WatchWorkoutPresentation.title(part)).font(.headline).foregroundStyle(SlashWODColor.accent.color(for: .dark))
                    Spacer(minLength: 0)
                    if let index = presentation.state.availableParts.firstIndex(of: part) {
                        Text("\(index + 1) / \(presentation.state.availableParts.count)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            timer(presentation.stageDuration)
            roundCounter
            undoRoundButton
            VStack(alignment: .leading, spacing: 8) {
                if let part = presentation.state.currentPart {
                    Label("已切换到 \(WatchWorkoutPresentation.title(part))", systemImage: "checkmark").font(.subheadline.bold())
                }
                if let previous = presentation.state.closedSegments.last {
                    Text("\(WatchWorkoutPresentation.title(previous.part))阶段总时长 \(WatchWorkoutPresentation.duration(previous.totalDuration(excluding: (try? presentation.state.recordedPauses()) ?? [])))，含休息与准备，扣除主动暂停。")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(SlashWODColor.confirmed.color(for: .dark))
                .background(SlashWODColor.confirmed.color(for: .dark).opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
            Button { command(.undo) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label("撤销这次切换", systemImage: "arrow.uturn.backward").font(.subheadline.bold())
                    Text("时间归回前一阶段，不留误切分段").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Text("仅撤销最近一次切换，不限时；返回训练后仍可撤销。").font(.caption2).foregroundStyle(.secondary)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                Button { command(.pause) } label: { Image(systemName: "pause.fill") }.accessibilityLabel("暂停")
                Button("返回训练") { dismissedSwitchAt = presentation.state.openSegment?.startedAt }.font(.caption)
                Button { command(.requestEnd) } label: { Image(systemName: "stop.fill") }.accessibilityLabel("结束训练")
            }
        }.accessibilityIdentifier("WSwitch.page")
    }

    private var switchedPanel: some View {
        ReviewCard(background: .watchCard) {
            if let part = presentation.state.currentPart {
                WatchNotice("已切换到\(WatchWorkoutPresentation.title(part))", symbol: "checkmark.circle", color: .confirmed)
            }
            if let previous = presentation.state.closedSegments.last {
                Text("\(WatchWorkoutPresentation.title(previous.part))阶段总时长 \(WatchWorkoutPresentation.duration(previous.totalDuration(excluding: (try? presentation.state.recordedPauses()) ?? [])))，含休息与准备，扣除主动暂停。")
                    .font(.footnote)
            }
            Button("撤销这次切换") { command(.undo) }
            Text("仅撤销最近一次切换，不限时；时间归回前一阶段，不保留误切分段。")
                .font(.footnote)
        }.accessibilityIdentifier("WSwitch")
    }

    private func metrics(heartRate: HeartRateSample?, activeEnergy: EstimatedActiveEnergy?) -> some View {
        AdaptiveRow(spacing: 8) {
            metric("心率", icon: "heart.fill", value: heartRate.map { String(Int($0.beatsPerMinute)) }, unit: "bpm")
            metric("活动热量（估算）", icon: "flame.fill", value: activeEnergy?.kilocalories.map(ReviewText.kilocalories), unit: "kcal")
        }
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

    private var endPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("确认结束训练？").font(.title3.bold())
            Text(presentation.endExplanation).font(.footnote)
            ReviewCard(background: .watchCard) {
                WatchDuration(title: "本次时长", value: presentation.totalDuration)
                Text("阶段：\(recordedPartTitles)")
                WatchDuration(title: "已扣除暂停", value: presentation.pauseDuration)
            }
            Text("文字补记请稍后在 iPhone 填写。").font(.footnote)
            Button("确认结束") { command(.confirmEnd) }.buttonStyle(WatchTrainingButtonStyle(primary: true))
            Button("继续训练") { command(.cancelEnd) }
                .accessibilityHint(presentation.state.timing == .paused ? "取消结束，仍保持暂停" : "取消结束，继续记录")
        }.accessibilityIdentifier("WEnd")
    }
    private var recordedPartTitles: String {
        let parts = presentation.state.closedSegments.map(\.part) + (presentation.state.currentPart.map { [$0] } ?? [])
        return parts.map(WatchWorkoutPresentation.title).joined(separator: " · ")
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
            Button("沿用课表，接着练", action: continueInterrupted)
                .buttonStyle(WatchTrainingButtonStyle(primary: true))
                .accessibilityHint("保留中断记录，核对同步并选择起始部分，确认后开始新的独立记录")
            Text("将形成一条新的独立记录，仍须核对课表同步。").font(.footnote)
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
    @ViewBuilder private func section(_ part: TrainingPart) -> some View {
        if let content = presentation.state.snapshot?.content ?? presentation.state.plan?.content {
            Text(content[part].text).font(.body)
            if let unitNote = content[part].weightUnitNote { Text(unitNote).font(.caption) }
        }
        adviceSection(part, detailed: false)
    }
    @ViewBuilder private func adviceSection(_ part: TrainingPart, detailed: Bool) -> some View {
        let advice = WatchPartAdvice(presentation.state.snapshot?.recommendations ?? presentation.state.plan?.recommendations, part: part)
        if advice.hasContent {
            Text(detailed ? "建议" : "个人建议").font(.caption).foregroundStyle(.secondary)
            if let introduction = advice.introduction {
                Text(introduction).font(detailed ? .body : .footnote)
                    .foregroundStyle(SlashWODColor.accent.color(for: .dark))
            }
            ForEach(Array(advice.items.enumerated()), id: \.offset) { _, item in
                Text(item.text).font(detailed ? .body : .footnote)
                    .foregroundStyle(SlashWODColor.accent.color(for: .dark))
            }
            if advice.isOutdated { Text("建议依据未更新").font(.caption) }
            Text("建议仅供参考").font(.caption)
        }
    }
}

private struct LazyDestination<Content: View>: View {
    let build: () -> Content
    var body: some View { build() }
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

/// label 内扩展命中区域，宽高至少 52 pt；动态字体通过多行和滚动容纳。
public struct WatchTrainingButtonStyle: ButtonStyle {
    public let primary: Bool
    private let paused: Bool
    public init(primary: Bool = false, paused: Bool = false) { self.primary = primary; self.paused = paused }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minWidth: 52, maxWidth: .infinity, minHeight: 52, alignment: .center)
            .foregroundStyle((primary ? SlashWODColor.watchBackground : .watchText).color(for: .dark))
            .background((primary ? (paused ? SlashWODColor.attention : .accent) : .watchCard).color(for: .dark), in: RoundedRectangle(cornerRadius: 20))
            .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private struct SkipPartButton: View {
    @Environment(\.dismiss) private var dismiss
    let part: TrainingPart
    let command: (WatchWorkoutCommand) -> Void
    var body: some View {
        Button("直接进入\(WatchWorkoutPresentation.title(part))") {
            command(.advanceTo(part)); dismiss()
        }.accessibilityIdentifier("Watch.skip.\(part)")
    }
}
