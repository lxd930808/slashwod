import SwiftUI
import SlashWODCore
import SlashWODUI

struct ReadinessPage: View {
    let services: CaptureServices
    let calendar: Calendar
    @ObservedObject private var model: ReadinessCoordinator
    @ObservedObject private var settings: SettingsCoordinator
    init(services: CaptureServices, calendar: Calendar) {
        self.services = services; self.calendar = calendar
        _model = ObservedObject(wrappedValue: services.readiness)
        _settings = ObservedObject(wrappedValue: services.settings)
    }
    var body: some View {
        ReviewPage(topPadding: 4) {
            DesignPageTitle("准备状态", subtitle: model.result.calculatedAt.formatted(.dateTime.month().day().weekday(.wide))) {
                NavigationLink { SettingsView(services: services) } label: {
                    Image(systemName: "gearshape").font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel("设置")
            }
            Text(model.isReading ? "正在读取恢复数据" : "更新于 \(model.result.calculatedAt.formatted(.dateTime.hour().minute()))")
                .font(.caption).foregroundStyle(.secondary)
            ReadinessSummaryCard(result: model.result, wording: model.wording)
            if model.result.availability != .complete {
                ReviewCard {
                    if model.result.availability == .buildingBaseline {
                        Text("正在建立基线").font(.headline)
                        Text("已记录 \(model.result.baselineNights)/7 晚（还需 \(model.result.remainingNights) 晚）").font(.subheadline)
                        ProgressView(value: Double(model.result.baselineNights), total: 7)
                            .accessibilityLabel("建立个人基线")
                            .accessibilityValue("已记录 \(model.result.baselineNights) 晚，还需 \(model.result.remainingNights) 晚")
                        Text("按可读取分项中最少晚数计；已有基线的分项先行参考。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("暂无数据可能因未佩戴手表就寝，或系统未允许读取。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("读取睡眠与恢复数据") { Task { await refresh(requestAccess: true) } }
                        .frame(minHeight: 44).disabled(model.isReading)
                    NavigationLink("检查健康读取设置") { RecoveryPermissionHelpView() }
                        .frame(minHeight: 44)
                }
            }
            if let failure = model.readFailure { ReviewNotice(failure) }
            ReadinessDetailsView(result: model.result)
            NavigationLink {
                ReviewPage { ReadinessTrendView(result: model.result) }
                    .navigationTitle("7 天恢复与负荷趋势").navigationBarTitleDisplayMode(.inline)
            } label: { Label("查看趋势详情", systemImage: "chart.xyaxis.line").frame(minHeight: 44) }
            ReadinessTrendView(result: model.result)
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
        .navigationTitle("准备").toolbar(.hidden, for: .navigationBar)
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

#if DEBUG && targetEnvironment(simulator)
struct ReadinessAuditTrend: View {
    @ObservedObject var model: ReadinessCoordinator
    var body: some View {
        ReviewPage { ReadinessTrendView(result: model.result) }
            .navigationTitle("7 天恢复与负荷趋势").navigationBarTitleDisplayMode(.inline)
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
