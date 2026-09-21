import SlashWODCore
import SlashWODWorkout
import SwiftUI

/// 七块画板是同一控制器的状态分支；NavigationStack 只管理课表浏览。
public struct WatchWorkoutView: View {
    @State private var showingHealthExplanation = false
    private let presentation: WatchWorkoutPresentation
    private let command: (WatchWorkoutCommand) -> Void
    private let start: () -> Void
    private let checkSync: () -> Void
    private let continueInterrupted: () -> Void
    private let retrySave: () -> Void
    private let deferSave: () -> Void
    private let requestAuthorization: () -> Void

    public init(presentation: WatchWorkoutPresentation, command: @escaping (WatchWorkoutCommand) -> Void,
                start: @escaping () -> Void, checkSync: @escaping () -> Void,
                continueInterrupted: @escaping () -> Void, retrySave: @escaping () -> Void,
                requestAuthorization: @escaping () -> Void, deferSave: @escaping () -> Void = {}) {
        self.presentation = presentation; self.command = command; self.start = start
        self.checkSync = checkSync; self.continueInterrupted = continueInterrupted
        self.deferSave = deferSave
        self.retrySave = retrySave; self.requestAuthorization = requestAuthorization
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch presentation.screen {
            case .blocked: blocked
            case .start: startPage
            case .live, .switched, .paused: livePage
            case .end: endPage
            case .recovering:
                WatchNotice("训练状态待核对", symbol: "arrow.clockwise", color: .attention)
                Text("尚未确认恢复，暂不能操作训练。系统核对后将显示原训练或中断记录。")
            case .interrupted: interruptedPage
            case .finished: finishedPage
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(WatchTrainingButtonStyle())
        .foregroundStyle(SlashWODColor.textPrimary.color(for: .dark))
        .tint(SlashWODColor.accent.color(for: .dark))
        .preferredColorScheme(.dark)
        .monospacedDigit()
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
            Text("SlashWOD").font(.headline)
            WatchNotice("训练内容未同步", symbol: "exclamationmark.circle", color: .attention)
            Text("请在 iPhone 录入并确认训练内容，完成同步后才能开始记录。")
            Button("检查同步", action: checkSync)
        }.accessibilityIdentifier("WBlocked")
    }

    private var startPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("从哪部分开始").font(.headline)
            StatusBadge(state: .success(.synced))
            if let date = presentation.state.plan?.enteredOn {
                Text("录入日期：\(date.year)年\(date.month)月\(date.day)日").font(.caption)
            }
            ForEach(presentation.state.availableParts, id: \.self) { part in
                Button { command(.selectStart(part)) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(WatchWorkoutPresentation.title(part), systemImage:
                            presentation.state.selectedStart == part ? "checkmark.circle.fill" : "circle")
                            .font(.headline)
                        section(part)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel("\(WatchWorkoutPresentation.title(part))，\(presentation.state.selectedStart == part ? "已选中" : "选择为起始部分")")
            }
            if let authorization = presentation.controller?.authorization, authorization != .available {
                Text(authorization.guidance ?? "").font(.footnote)
            }
            Button("开始") {
                if presentation.controller?.authorization == .available { start() }
                else { showingHealthExplanation = true }
            }
                .buttonStyle(WatchTrainingButtonStyle(primary: true))
                .accessibilityHint("从所选部分开始记录训练")
        }.accessibilityIdentifier("WStart")
    }

    private var livePage: some View {
        VStack(alignment: .leading, spacing: 12) {
            if presentation.didRecover { recoveredBanner }
            if let part = presentation.state.currentPart {
                WatchNotice(presentation.state.timing == .paused
                    ? "已暂停 · \(WatchWorkoutPresentation.title(part))" : WatchWorkoutPresentation.title(part),
                    symbol: presentation.state.timing == .paused ? "pause.circle" : "figure.cross.training",
                    color: presentation.state.timing == .paused ? .attention : .accent)
            }
            WatchDuration(title: "当前阶段", value: presentation.stageDuration, prominent: true)
            WatchDuration(title: "本次时长", value: presentation.totalDuration)
            if presentation.screen == .paused {
                ReviewCard {
                    WatchDuration(title: "已扣除暂停", value: presentation.pauseDuration)
                    Text("暂停不计入时长、心率汇总和活动热量。").font(.footnote)
                }.accessibilityIdentifier("WPaused")
            }
            if presentation.canUndo { switchedPanel }
            metrics
            if let part = presentation.state.currentPart { ReviewCard { section(part) } }
            NavigationLink {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("仅浏览，不切换阶段").font(.headline)
                        ForEach(presentation.state.availableParts, id: \.self) { part in
                            ReviewCard { Text(WatchWorkoutPresentation.title(part)).font(.headline); section(part) }
                        }
                    }.padding()
                }
                .preferredColorScheme(.dark)
                .background(SlashWODColor.background.color(for: .dark))
            } label: { Text("浏览训练内容") }
            if let next = presentation.nextPart {
                Text("也可按已配置的 Action 按钮切换到\(WatchWorkoutPresentation.title(next))。")
                    .font(.footnote).foregroundStyle(SlashWODColor.textSecondary.color(for: .dark))
                Button("切换到\(WatchWorkoutPresentation.title(next))") { command(.switchPart) }
                    .buttonStyle(WatchTrainingButtonStyle(primary: true))
            }
            if presentation.laterParts.count > 1 {
                NavigationLink("跳过到后续部分") {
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
            if presentation.state.timing == .paused {
                Button("继续") { command(.resume) }.buttonStyle(WatchTrainingButtonStyle(primary: true))
            } else { Button("暂停") { command(.pause) } }
            Button("结束训练") { command(.requestEnd) }
        }.accessibilityIdentifier("WLive")
    }

    private var switchedPanel: some View {
        ReviewCard {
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

    private var metrics: some View {
        VStack(alignment: .leading, spacing: 10) {
            ReviewCard {
                Label("心率", systemImage: "heart.fill").font(.caption)
                if let sample = presentation.heartRate {
                    Text("\(sample.beatsPerMinute, format: .number.precision(.fractionLength(0))) bpm")
                        .font(.title2.bold())
                    Text("最近读数 \(sample.timestamp, format: .dateTime.hour().minute().second())")
                        .font(.caption).foregroundStyle(SlashWODColor.textSecondary.color(for: .dark))
                } else { NoDataLabel().accessibilityLabel("心率，暂无数据") }
            }
            ReviewCard {
                EstimatedTitleLabel("活动热量").font(.caption)
                if let energy = presentation.activeEnergy, let value = energy.kilocalories {
                    Text("\(ReviewText.decimal(value)) kcal").font(.title2.bold())
                    if let message = ReviewText.energyCompleteness(energy.completeness) { ReviewNotice(message) }
                } else { NoDataLabel().accessibilityLabel("活动热量（估算），暂无数据") }
            }
        }
    }

    private var endPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("确认结束训练？").font(.title3.bold())
            Text(presentation.endExplanation).font(.footnote)
            ReviewCard {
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
        ReviewCard {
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
        VStack(alignment: .leading, spacing: 12) {
            Text("训练已结束").font(.headline)
            WatchDuration(title: "本次时长", value: presentation.totalDuration)
            completionStatus
            Text("请在 iPhone 查看复盘或准备下一次训练。").font(.footnote)
        }
    }
    @ViewBuilder private var completionStatus: some View {
        if case .deferred = presentation.controller?.completionSaveStatus {
            ReviewNotice("本次保存已移入待处理；可从待处理保存入口继续。训练已停止。")
        } else if let record = try? presentation.controller?.completedRecord(), record.localSave == .saved {
            Text("App 记录已保留")
            TrainingHealthStatusView(record.conclusion)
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
            if content[part].unitStatus == .unspecified { Text("单位未明确").font(.caption) }
        }
        if let advice = presentation.state.snapshot?.recommendations ?? presentation.state.plan?.recommendations {
            ForEach(Array(advice.items.filter { $0.part == part }.enumerated()), id: \.offset) { _, item in
                Text("建议：\(item.text)").font(.footnote).foregroundStyle(SlashWODColor.accent.color(for: .dark))
            }
            if advice.freshness == .outdated { Text("建议依据未更新").font(.caption) }
            if !advice.items.isEmpty { Text("建议仅供参考").font(.caption) }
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

/// label 内扩展命中区域，宽高至少 52 pt；动态字体通过多行和滚动容纳。
public struct WatchTrainingButtonStyle: ButtonStyle {
    public let primary: Bool
    public init(primary: Bool = false) { self.primary = primary }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minWidth: 52, maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .foregroundStyle((primary ? SlashWODColor.background : .textPrimary).color(for: .dark))
            .background((primary ? SlashWODColor.accent : .card).color(for: .dark), in: RoundedRectangle(cornerRadius: 20))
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
