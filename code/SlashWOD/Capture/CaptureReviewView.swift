import SlashWODCore
import SlashWODUI
import SwiftUI

struct CaptureReviewView: View {
    @ObservedObject var model: CaptureCoordinator
    let report: (String) -> Void
    let canUseAI: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var timerStage: WorkoutStage?

    var body: some View {
        let stages = model.editableStages
        if let fallback = model.review?.parseFallback {
            ReviewNotice(fallback.notice(images: model.review?.reviewedUsingLocalOCR == true, code: model.review?.parseDiagnosticCode))
        } else if model.review?.reviewedUsingLocalOCR == true {
            Label("已使用本机 OCR", systemImage: "text.viewfinder").font(.footnote)
        } else if model.review?.reviewedUsingVision == true {
            Label("已识别图片，请核对分段", systemImage: "viewfinder").font(.footnote)
        }
        if model.unsavedStages != nil {
            Button("重试保存分段") { run { try model.retryStageEdits() } }.frame(minHeight: 44)
        }
        ForEach(model.review?.candidates.filter { !$0.dismissedByManualEdit } ?? []) { group in
            ReviewCard {
                Label("识别结果有差异", systemImage: "text.magnifyingglass").font(.headline)
                    .foregroundStyle(SlashWODColor.attention.color(for: scheme))
                ForEach(group.sources, id: \.id) { source in
                    Button {
                        run { try model.resolve(group.id, sourceIDs: [source.id]) }
                    } label: {
                        Label(source.text, systemImage: group.selectedSourceIDs.contains(source.id) ? "checkmark.circle.fill" : "circle")
                    }.frame(minHeight: 44)
                }
                Button("全部保留") {
                    run { try model.resolve(group.id, sourceIDs: Set(group.sources.map(\.id))) }
                }.frame(minHeight: 44)
            }
        }
        if !stages.isEmpty {
            CaptureHeading("\(stages.count) 个分段 · \(stages.filter { !$0.isWarmup }.count) 段计时")
        }
        ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
            stageCard(stage, index: index)
        }
        ReviewCard {
            DesignSectionTitle("添加分段")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(WorkoutStageKind.allCases, id: \.self) { kind in
                    Button { run { try model.addStage(preset: kind) } } label: {
                        Label(kind.title, systemImage: "plus").frame(minHeight: 44)
                    }.buttonStyle(AccessibleButtonStyle(bordered: true))
                }
            }
        }
        if canUseAI && !stages.isEmpty {
            DisclosureGroup("动作关联") {
                Button(model.isAssociatingMovements ? "正在关联动作…" : "识别课表中的动作") {
                    run { try model.associateMovements() }
                }.disabled(model.isAssociatingMovements || model.unsavedStages != nil).frame(minHeight: 44)
            }.font(.footnote).frame(minHeight: 44)
        }
        Color.clear.frame(height: 0)
            .sheet(item: $timerStage) { stage in
                StageTimerEditor(text: stage.text, initial: stage.timer) { timer in
                    run { try model.editStage(stage.id, timer: timer, inferTimer: timer == nil) }
                }
            }
    }

    private func stageCard(_ stage: WorkoutStage, index: Int) -> some View {
        ReviewCard {
            HStack(spacing: 0) {
                Text("分段 \(index + 1)").font(.subheadline.bold())
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                icon("arrow.up", label: "上移") { try model.moveStage(stage.id, by: -1) }.disabled(index == 0)
                icon("arrow.down", label: "下移") { try model.moveStage(stage.id, by: 1) }
                    .disabled(index + 1 == model.editableStages.count)
                icon("trash", label: "删除分段", role: .destructive) { try model.removeStage(stage.id) }
            }
            TextField("分段名称", text: Binding(get: { stage.title }, set: { title in
                run { try model.editStage(stage.id, title: title) }
            }), axis: .vertical).font(.title3.bold()).frame(minHeight: 44).accessibilityLabel("分段名称")
            TextEditor(text: Binding(get: { stage.text }, set: { text in
                run { try model.editStage(stage.id, text: text) }
            })).frame(minHeight: 98).scrollContentBackground(.hidden).padding(4)
                .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityLabel("分段正文")
            Toggle(stage.isWarmup ? "仅作参考 · 不计时" : "计入正式计时", isOn: Binding(get: { !stage.isWarmup }, set: { timed in
                run { try model.editStage(stage.id, isWarmup: !timed) }
            })).font(.subheadline).frame(minHeight: 44)
            if !stage.isWarmup {
                Button { timerStage = stage } label: {
                    Label((stage.timer ?? StageTimerSpec.infer(from: stage.text) ?? .free).todayLabel, systemImage: "timer").font(.subheadline.bold())
                        .frame(minHeight: 44)
                }.buttonStyle(DesignButtonStyle(primary: false)).accessibilityHint("调整计时赛制")
            }
        }
    }

    private func icon(_ name: String, label: String, role: ButtonRole? = nil, action: @escaping () throws -> Void) -> some View {
        Button(role: role) { run(action) } label: {
            Image(systemName: name).frame(width: 44, height: 44)
        }.buttonStyle(.borderless).accessibilityLabel(label)
    }

    private func run(_ action: () throws -> Void) {
        do { try action() } catch { report("分段修改尚未保存，请重试。") }
    }
}

private struct StageTimerEditor: View {
    let save: (StageTimerSpec?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: StageTimerKind
    @State private var minutes = 12
    @State private var cap = 0
    @State private var interval = 60
    @State private var rounds = 8
    @State private var work = 20
    @State private var rest = 10
    @State private var countdown = 90

    init(text: String, initial: StageTimerSpec?, save: @escaping (StageTimerSpec?) -> Void) {
        self.save = save
        let timer = initial ?? StageTimerSpec.infer(from: text) ?? .free
        _kind = State(initialValue: timer.kind)
        switch timer {
        case .amrap(let value): _minutes = State(initialValue: value)
        case .forTime(let value): _cap = State(initialValue: value ?? 0)
        case .emom(let seconds, let count):
            _interval = State(initialValue: seconds); _rounds = State(initialValue: count)
        case .tabata(let seconds, let rest, let count):
            _work = State(initialValue: seconds); _rest = State(initialValue: rest); _rounds = State(initialValue: count)
        case .restCountdown(let seconds): _countdown = State(initialValue: seconds)
        case .free: break
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("赛制", selection: $kind) {
                    Text("自由计时").tag(StageTimerKind.free)
                    Text("AMRAP").tag(StageTimerKind.amrap)
                    Text("For Time").tag(StageTimerKind.forTime)
                    Text("EMOM").tag(StageTimerKind.emom)
                    Text("Tabata").tag(StageTimerKind.tabata)
                    Text("休息倒计时").tag(StageTimerKind.restCountdown)
                }
                switch kind {
                case .amrap: Stepper("时长 \(minutes) 分钟", value: $minutes, in: 1...max(180, minutes))
                case .forTime: Stepper(cap == 0 ? "无关门时间" : "关门时间 \(cap) 分钟", value: $cap, in: 0...max(180, cap))
                case .emom: Stepper("间隔 \(interval) 秒", value: $interval, in: 1...max(900, interval))
                case .tabata:
                    Stepper("训练 \(work) 秒", value: $work, in: 1...max(300, work))
                    Stepper("休息 \(rest) 秒", value: $rest, in: 1...max(300, rest))
                case .restCountdown: Stepper("休息 \(countdown) 秒", value: $countdown, in: 1...max(900, countdown))
                case .free: EmptyView()
                }
                if kind == .emom || kind == .tabata {
                    Stepper("轮数 \(rounds)", value: $rounds, in: 1...max(100, rounds))
                }
                Button("根据正文自动识别") { finish(nil) }
            }
            .navigationTitle("计时赛制").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { finish(timer) } }
            }
        }.presentationDetents([.medium, .large])
    }

    private var timer: StageTimerSpec? {
        switch kind {
        case .free: .free
        case .amrap: .amrap(minutes: minutes)
        case .forTime: .forTime(capMinutes: cap == 0 ? nil : cap)
        case .emom: .emom(everySeconds: interval, rounds: rounds)
        case .tabata: .tabata(workSeconds: work, restSeconds: rest, rounds: rounds)
        case .restCountdown: .restCountdown(seconds: countdown)
        }
    }

    private func finish(_ timer: StageTimerSpec?) {
        save(timer)
        dismiss()
    }
}
