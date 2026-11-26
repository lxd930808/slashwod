import SlashWODCore
import SlashWODUI
import SlashWODWorkout
import SwiftUI

struct TodayPhoneTimer: View {
    @ObservedObject var controller: PhoneSoloWorkoutController
    let plan: ConfirmedPlan?
    let watch: PhoneLiveWorkout
    let startImmediately: Bool
    let maximum: HeartRateValue?
    @AppStorage("phoneWorkout.minuteCues") private var cues = false
    @Environment(\.dismiss) private var dismiss
    @State private var stageID: String?
    @State private var sensors = false
    @State private var startedHere = false
    @State private var startFailure: String?

    private var needsUnsavedCompletionRecovery: Bool {
        controller.state?.phase == .finished && controller.lastCompleted == nil
    }

    private var showsCompletion: Bool {
        controller.state?.phase == .finished && (startedHere || needsUnsavedCompletionRecovery)
    }

    var body: some View {
        Group {
            if let state = controller.state, controller.isActive {
                PhoneFloorKiosk(state: state, heartRate: controller.heartRate, energy: controller.activeEnergy, maximum: maximum,
                    source: sensorLabel, controlsAvailable: !controller.busy,
                    notice: controller.notice ?? controller.ble.notice,
                    onAction: perform, onClose: { dismiss() }, onSensors: { sensors = true },
                    onAwake: PhoneKioskSystem.setAwake, onOrientation: PhoneKioskSystem.orient)
            } else {
                NavigationStack {
                    ReviewPage {
                        if showsCompletion { completion }
                        else { setup }
                    }
                    .navigationTitle(showsCompletion ? "本次训练" : "手机独立训练")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("返回今日") { dismiss() } }
                    }
                }
            }
        }
        .sheet(isPresented: $sensors) {
            PhoneHeartRateSheet(controller: controller)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            if controller.isActive { startedHere = true }
        }
        .onChange(of: controller.isActive) { wasActive, nowActive in
            if wasActive && !nowActive { startedHere = true }
        }
        .task {
            controller.cuesEnabled = cues
            if controller.isActive { startedHere = true }
            else if startImmediately && !startedHere && !needsUnsavedCompletionRecovery { await start() }
        }
        .onChange(of: cues) { _, enabled in controller.cuesEnabled = enabled }
    }

    private var setup: some View {
        Group {
            if let plan {
                let stages = TrainingSessionState(plan: plan).availableStages
                if stages.count > 1 {
                    Picker("起始阶段", selection: $stageID) {
                        Text("从第一阶段开始").tag(String?.none)
                        ForEach(stages) { stage in Text(stage.title).tag(Optional(stage.id)) }
                    }.frame(minHeight: 44)
                }
                TodayWorkoutCards(content: plan.content, recommendations: plan.recommendations, track: .standard)
                WhiteboardPhotosView(ids: plan.whiteboardImages)
            }
            Button { sensors = true } label: { Label(sensorLabel, systemImage: "heart.circle") }
                .buttonStyle(DesignButtonStyle(primary: false))
            Toggle("每分钟最后 3 秒提示音", isOn: $cues)
                .frame(minHeight: 44)
            Button("授权 Apple 健康训练会话") {
                Task { await controller.requestSystemAuthorization() }
            }.frame(minHeight: 44).disabled(controller.busy)
            if let notice = startFailure ?? controller.notice { ReviewNotice(notice) }
            Button("开练并进入常亮看板") { Task { await start() } }
                .buttonStyle(DesignButtonStyle()).disabled(controller.busy)
        }
    }

    private var completion: some View {
        Group {
            if let record = controller.lastCompleted {
                ReviewCard {
                    Label("已保存到训练记录", systemImage: "checkmark.circle.fill")
                    Text("用时 \(WatchWorkoutPresentation.duration(record.activeWorkoutDuration)) · \(record.rounds?.count ?? 0) 轮")
                }
            } else {
                ReviewNotice(controller.notice ?? "训练已结束，记录待保存。")
                Button("重试保存") { controller.retrySave() }.buttonStyle(DesignButtonStyle())
            }
            Button("返回今日") { dismiss() }.buttonStyle(DesignButtonStyle(primary: false))
        }
    }

    private var sensorLabel: String {
        if let device = controller.ble.connected {
            return device.name + (controller.ble.batteryPercent.map { " · 电量 \($0)%" } ?? "")
        }
        return controller.ble.status == .connecting ? "正在连接蓝牙心率带" : "无心率设备 · 纯计时模式"
    }

    private func start() async {
        guard !needsUnsavedCompletionRecovery else { return }
        if watch.isActive {
            startFailure = "Watch 正在训练，请打开联动看板。"
            return
        }
        do {
            let course: ConfirmedPlan
            if let plan { course = plan }
            else { course = try .freeWorkout(on: CalendarDay(date: .now, calendar: .current)) }
            startedHere = true
            await controller.start(plan: course, stageID: stageID)
        } catch { startFailure = "未能准备自由训练，请重试。" }
    }

    private func perform(_ action: PhoneFloorKiosk.Action) {
        let control: PhoneSoloWorkoutController.Control = switch action {
        case .countRound: .countRound
        case .undoLastRound: .undoLastRound
        case .pause: .pause
        case .resume: .resume
        case .finishStage: .finishStage
        case .startNextStage: .startNextStage
        case .end: .end
        }
        startedHere = true
        Task { await controller.perform(control) }
    }
}

private struct PhoneHeartRateSheet: View {
    @ObservedObject var controller: PhoneSoloWorkoutController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ReviewPage {
            HStack {
                DesignSectionTitle("蓝牙心率带")
                Spacer()
                Button("完成") { dismiss() }.frame(minHeight: 44)
            }
            if let device = controller.ble.connected {
                ReviewCard {
                    Label(device.name, systemImage: "checkmark.circle.fill").font(.headline)
                    let state = controller.ble
                    Text("信号 \(signal(device.rssi)) · 电量 \(state.batteryPercent.map { "\($0)%" } ?? "—")")
                    Text(state.poorContact ? "请将电极片沾水贴肤" : (state.latestBPM.map { "\($0) bpm" } ?? "等待有效心率"))
                    Button("断开心率带") { controller.strap.disconnect() }.frame(minHeight: 44)
                }
            }
            ForEach(controller.ble.discovered.filter { $0.id != controller.ble.connected?.id }) { device in
                Button { controller.strap.connect(device.id) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(device.name).font(.subheadline.bold())
                            Text("信号 \(signal(device.rssi))").font(.caption)
                        }
                        Spacer()
                        Text("连接").font(.caption.bold())
                    }.frame(minHeight: 48)
                }.buttonStyle(DesignButtonStyle(primary: false)).disabled(controller.ble.status == .connecting)
            }
            if let notice = controller.ble.notice { ReviewNotice(notice) }
            if controller.ble.status == .scanning { Label("正在扫描附近的心率带", systemImage: "antenna.radiowaves.left.and.right").font(.footnote) }
            if controller.ble.status == .connecting { ProgressView("正在连接…").font(.footnote) }
            Button("扫描附近设备") { controller.strap.scan() }
                .buttonStyle(DesignButtonStyle(primary: false))
                .disabled(controller.ble.status == .scanning || controller.ble.status == .connecting)
            Button("无心率设备 · 纯计时模式") {
                controller.strap.useTimerOnly()
                dismiss()
            }.buttonStyle(DesignButtonStyle(primary: controller.ble.status == .timerOnly))
            Text("未搜到设备？请确认电极片已沾水贴肤，且未被划船机或手表独占连接。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear { controller.strap.scan() }
        .onDisappear { controller.strap.stopScan() }
    }

    private func signal(_ rssi: Int?) -> String { rssi.map { "\($0) dBm" } ?? "—" }
}
