import SwiftUI
import SlashWODCore
import SlashWODUI
import SlashWODWorkout

enum ReadinessRoute: Hashable { case trend }

struct ReadinessPage: View {
    let services: CaptureServices
    let calendar: Calendar
    let currentDay: CalendarDay
    let detail: TrainingDetailActions
    let onOpenToday: () -> Void
    let onAdjust: () -> Void
    @State private var checkingIn = false
    private var canAdjust: Bool {
        services.coordinator.pendingPlan != nil && !services.liveWorkout.isActive && !services.soloWorkout.isActive
    }
    private var summary: ReadinessCheckInSummary {
        ReadinessCheckInSummary(result: model.result, checkIn: PreWorkoutCheckIn.latest(
            in: services.repository.snapshot().contents.preWorkoutCheckIns, on: currentDay, through: .now))
    }
    @ObservedObject private var model: ReadinessCoordinator
    @ObservedObject private var settings: SettingsCoordinator
    init(services: CaptureServices, calendar: Calendar, currentDay: CalendarDay,
         detail: TrainingDetailActions, onOpenToday: @escaping () -> Void, onAdjust: @escaping () -> Void) {
        self.onAdjust = onAdjust
        self.currentDay = currentDay
        self.detail = detail
        self.onOpenToday = onOpenToday
        self.services = services; self.calendar = calendar
        _model = ObservedObject(wrappedValue: services.readiness)
        _settings = ObservedObject(wrappedValue: services.settings)
    }
    var body: some View {
        ReviewPage(topPadding: 4) {
            let updated = model.result.calculatedAt.formatted(.dateTime.month().day().hour().minute())
            DesignPageTitle("准备状态", subtitle: model.isReading ? "正在读取恢复数据" : "\(updated) 更新") {
                NavigationLink { SettingsView(services: services) } label: {
                    Image(systemName: "gearshape")
                }.buttonStyle(V3CircleHeaderButton()).accessibilityLabel("设置")
            }
            ReadinessGaugeCard(result: model.result, wording: model.wording)
            PreWorkoutCheckInCard(summary: summary, edit: { checkingIn = true }, today: onOpenToday,
                adjust: canAdjust ? onAdjust : nil)
            NavigationLink(value: ReadinessRoute.trend) {
                ReadinessTrendPreview(result: model.result)
            }.buttonStyle(.plain)
            if model.result.availability != .complete {
                ReviewCard {
                    Text(model.result.remainingNights > 0 ? "正在建立基线" : "可用分项已建立基线").font(.headline)
                    Text("已记录 \(model.result.baselineNights)/7 晚").font(.subheadline)
                    ProgressView(value: Double(model.result.baselineNights), total: 7)
                        .accessibilityLabel("建立个人基线")
                        .accessibilityValue("已记录 \(model.result.baselineNights) 晚，还需 \(model.result.remainingNights) 晚")
                    Text("按可读取分项中最少晚数计。已有基线的分项先行参考。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("暂无数据可能因未佩戴手表就寝，或系统未允许读取。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("读取睡眠与恢复数据") { Task { await refresh(requestAccess: true) } }
                        .frame(minHeight: 44).disabled(model.isReading)
                    NavigationLink("检查健康读取设置") { RecoveryPermissionHelpView() }
                        .frame(minHeight: 44)
                }
            }
            if let failure = model.readFailure { ReviewNotice(failure) }
            ConsentChoiceLink(purpose: .recoveryWording, model: settings)
            if let failure = model.wordingFailure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
                Button("重试 AI 文案") { settings.refreshRecoveryWording(force: true) }.frame(minHeight: 44)
            } else if model.usesAIWording {
                Text("AI 调整措辞 · 档位由本地规则确定").font(.caption).foregroundStyle(.secondary)
            }
            Text("训练决策参考，不做医疗判断。结论由本地规则计算。")
                .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
        .navigationDestination(for: ReadinessRoute.self) { _ in
            ReadinessTrendPage(services: services, model: model, calendar: calendar,
                currentDay: currentDay, detail: detail, onOpenToday: onOpenToday)
        }
        .navigationTitle("准备").toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $checkingIn) {
            PreWorkoutCheckInSheet(summary: summary) { feeling in
                try services.repository.savePreWorkoutCheckIn(feeling, calendar: calendar)
            }.id(currentDay)
        }
        .task { await refresh() }
        .refreshable { await refresh() }
    }
    private func refresh(requestAccess: Bool = false) async {
        var date = Date()
        #if DEBUG && targetEnvironment(simulator)
        if let scenario = CaptureServices.visualAuditScenario, ReadinessVisualAudit.scenarios.contains(scenario) {
            date = ReadinessVisualAudit.date
        }
        #endif
        await model.refresh(records: services.repository.snapshot().contents.trainings,
            at: date, calendar: calendar, requestAccess: requestAccess)
        model.recalculate(records: services.repository.snapshot().contents.trainings, at: date, calendar: calendar)
        settings.refreshRecoveryWording()
    }
}

private struct ReadinessTrendPage: View {
    let services: CaptureServices
    @ObservedObject var model: ReadinessCoordinator
    let calendar: Calendar
    let currentDay: CalendarDay?
    let detail: TrainingDetailActions
    let onOpenToday: (() -> Void)?
    @State private var sessionID: SessionID? = nil

    var body: some View {
        let records = services.repository.snapshot().contents.trainings
        ReviewPage {
            if let lookup = try? ReadinessTrendLookup(records: records, calendar: calendar) {
                ReadinessTrendView(result: model.result, calendar: calendar, lookup: lookup,
                    currentDay: currentDay, onOpenToday: onOpenToday, onOpenSession: { sessionID = $0 })
            } else {
                ReviewNotice("无法按当前日历整理训练记录。")
            }
        }
        .navigationTitle("7 天恢复与负荷").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $sessionID) { id in
            if let record = detail.currentRecord(id) {
                TrainingDetailView(record: record, calendar: calendar, catalog: detail.catalog,
                    strengthRepository: detail.strengthRepository, currentRecord: detail.currentRecord,
                    onDelete: detail.onDelete, onRepeat: detail.onRepeat, onNotes: detail.onNotes)
            } else {
                ReviewNotice("这次训练已删除。")
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
struct ReadinessAuditTrend: View {
    let services: CaptureServices
    let calendar: Calendar
    let detail: TrainingDetailActions
    var body: some View {
        ReadinessTrendPage(services: services, model: services.readiness, calendar: calendar,
            currentDay: nil, detail: detail, onOpenToday: nil)
    }
}
#endif

private struct RecoveryPermissionHelpView: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        ReviewPage {
            Text("暂无数据可能因未佩戴手表就寝，或系统未允许读取。")
            Text("在系统「设置」→「健康」→「数据访问权限与设备」→「SlashWOD」检查睡眠、心率变异性、静息心率和睡眠腕温；同时检查 Watch 的睡眠追踪设置。")
                .font(.subheadline)
            Button("打开系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }.buttonStyle(DesignButtonStyle())
        }.navigationTitle("恢复数据读取").navigationBarTitleDisplayMode(.inline)
    }
}
