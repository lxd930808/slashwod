import SlashWODCore
import SlashWODUI
import SlashWODWorkout
import SwiftUI

/// Main / HomeEmpty / AdviceFailed 共用入口；仓储由根页面持有，不另开库。
struct CaptureEntryView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let calendar: Calendar
    let onReadiness: () -> Void
    @ObservedObject private var coordinator: CaptureCoordinator
    @ObservedObject private var parseController: CaptureParseController
    @ObservedObject private var liveWorkout: PhoneLiveWorkout
    @ObservedObject private var readiness: ReadinessCoordinator
    @Environment(\.colorScheme) private var scheme
    @State private var failure: String?
    @State private var route: CaptureRoute?

    init(services: CaptureServices, catalog: MovementCatalog, calendar: Calendar, onReadiness: @escaping () -> Void = {}) {
        self.services = services; self.catalog = catalog; self.calendar = calendar
        self.onReadiness = onReadiness
        _coordinator = ObservedObject(wrappedValue: services.coordinator)
        _parseController = ObservedObject(wrappedValue: services.parseController)
        _liveWorkout = ObservedObject(wrappedValue: services.liveWorkout)
        _readiness = ObservedObject(wrappedValue: services.readiness)
    }
    var body: some View {
        ReviewPage(topPadding: 4) {
            DesignPageTitle("今日训练内容", subtitle: Date().formatted(.dateTime.month().day().weekday(.wide))) {
                NavigationLink { SettingsView(services: services) } label: {
                    Image(systemName: "gearshape").font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel("设置")
            }
            Button(action: onReadiness) {
                VStack(alignment: .leading, spacing: 6) {
                    ReadinessSummaryCard(result: readiness.result, wording: readiness.wording)
                    Label("查看准备状态", systemImage: "chevron.right").font(.caption).padding(.horizontal, 16)
                }
            }.buttonStyle(.plain).accessibilityHint("打开准备标签页")
            if liveWorkout.state != nil {
                NavigationLink(liveWorkout.isActive ? "正在训练 · 查看与控制" : "本次训练已结束 · 查看状态") {
                    PhoneLiveWorkoutView(model: liveWorkout)
                }.accessibilityIdentifier("PhoneLive.entry")
            }
            if parseController.isParsing {
                Button("正在解析训练内容 · 查看进度") { route = CaptureRoute() }
                    .buttonStyle(DesignButtonStyle())
            }
            if let plan = coordinator.pendingPlan {
                AdaptiveRow(spacing: 8) {
                    syncStatus(plan)
                    Text("\(ReviewText.day(plan.enteredOn))录入").font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(SlashWODColor.unknown.color(for: scheme).opacity(0.12), in: Capsule())
                }
                if coordinator.advice.needsSubjectReview {
                    ReviewNotice("关联动作后，建议可参考对应的个人能力；未关联时只根据课表给一般说明。")
                    Button("去关联动作") { open(editing: true) }.frame(minHeight: 44)
                }
                CourseAdviceView(content: plan.content, recommendations: plan.recommendations, catalog: catalog, frozen: false)
                if case .failed = plan.recommendations.generation, coordinator.advice.offersManualRetry {
                    Button("重试个人建议") {
                        coordinator.advice.retry(); coordinator.refreshConfirmedEffects()
                    }.frame(minHeight: 44)
                }
                if case .acknowledged = plan.watchSync {
                    Text("内容已同步，请在 Watch 选择起始部分并开始训练。").font(.footnote)
                } else {
                    ReviewNotice("内容尚未同步到 Watch，不能开始训练")
                    Button("重试同步") {
                        do { try coordinator.retrySync() } catch { failure = "同步未能完成，请重试。" }
                    }.disabled(coordinator.sync == nil).frame(minHeight: 44)
                    if coordinator.sync == nil { ReviewNotice("同步连接尚未恢复") }
                }
                Button { open(supplementing: true) } label: { Label("补拍补充", systemImage: "camera") }
                    .buttonStyle(DesignButtonStyle())
                AdaptiveRow {
                    Button("编辑训练内容") { open(editing: true) }
                        .buttonStyle(DesignButtonStyle(primary: false))
                    Button("重新录入") { open(editing: false) }
                        .buttonStyle(DesignButtonStyle(primary: false)).accessibilityLabel("重新录入训练")
                }
                DisclosureGroup("同步、建议与健康权限") {
                    RecommendationSyncView(model: coordinator)
                    ConsentChoiceLink(purpose: .abilityRecommendations, model: services.settings)
                    NavigationLink("开练前的健康权限") { HealthPermissionHelpView() }
                }.font(.footnote)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "camera").font(.system(size: 34, weight: .regular))
                        .foregroundStyle(SlashWODColor.unknown.color(for: scheme))
                        .frame(width: 84, height: 84)
                        .background(SlashWODColor.unknown.color(for: scheme).opacity(0.12), in: RoundedRectangle(cornerRadius: 28))
                    Text("还没有待练内容").font(.title3.bold())
                    Text("拍下场馆白板，或从相册选择课程图片，AI 解析后由你核对确认，再同步到 Watch。")
                        .font(.subheadline).foregroundStyle(.secondary).lineSpacing(4)
                        .multilineTextAlignment(.center).frame(maxWidth: 300)
                    Button { open(editing: false) } label: { Label("录入训练", systemImage: "plus") }
                        .buttonStyle(DesignButtonStyle()).padding(.top, 6)
                    Button("手动填写训练内容") { open(editing: false, manual: true) }
                        .buttonStyle(DesignButtonStyle(primary: false))
                }.frame(maxWidth: .infinity).padding(.top, 56)
                ReviewCard {
                    Label("已完成的训练可在「统计」中查看", systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary).lineSpacing(4)
                }.padding(.top, 58)
            }
            if coordinator.draft != nil && !parseController.isParsing {
                Button("继续未完成的录入") { resume() }.frame(minHeight: 44)
            }
            ForEach(services.repository.pendingTrainings(), id: \.id) { record in
                ReviewCard {
                    ReviewNotice("训练在 App 中尚未保存完成")
                    Text(record.startedAt, format: .dateTime.month().day().hour().minute())
                    NavigationLink("查看并重试保存") {
                        PendingTrainingSaveView(record: record) { try services.repository.retry(id: record.id) }
                    }

                }
            }
            if let notice = services.configurationNotice { Text(notice).font(.footnote) }
            if let message = coordinator.failure { ReviewNotice(message) }
            if let failure { ReviewNotice(failure) }
        }
        .navigationTitle("今日").toolbar(.hidden, for: .navigationBar)
        .sheet(item: $route) { route in
            CaptureFlowView(model: coordinator, parseController: parseController, route: route, settings: services.settings,
                weightUnit: services.repository.snapshot().contents.displayPreferences.weightUnit)
        }
    }
    @ViewBuilder private func syncStatus(_ plan: ConfirmedPlan) -> some View {
        switch plan.watchSync {
        case .acknowledged: StatusBadge(state: .success(.synced))
        case .notRequested: StatusBadge(state: .unconfirmed); Text("尚未同步到 Watch").font(.footnote)
        case .backgroundPending: StatusBadge(state: .unconfirmed); Text("已发出，打开手表即可查看").font(.footnote)
        case .awaitingAcknowledgement: StatusBadge(state: .unconfirmed); Text("等待 Watch 确认同步").font(.footnote)
        case .failed(let reason): StatusBadge(state: .failure); Text("同步失败：\(ReviewText.failure(reason))").font(.footnote)
        }
    }
    private func open(editing: Bool = false, supplementing: Bool = false, manual: Bool = false) {
        if parseController.isParsing { route = CaptureRoute(); return }
        do {
            let existing = coordinator.draft != nil
            if !existing {
                let components = calendar.dateComponents([.year, .month, .day], from: Date())
                try coordinator.begin(on: CalendarDay(year: components.year!, month: components.month!, day: components.day!),
                    editing: editing, supplementing: supplementing)
            }
            if manual && !existing { coordinator.useManualEntry() }
            route = CaptureRoute(hasExistingDraft: existing, editing: editing, supplementing: supplementing, manual: manual)
        } catch { failure = "草稿未能保存，请重试。" }
    }

    private func resume() {
        do {
            if !parseController.showingProgress { try coordinator.resume() }
            route = CaptureRoute()
        } catch { failure = "草稿核对资料未能读取，可重新录入或稍后重试。" }
    }
}
struct CaptureRoute: Identifiable {
    let id = UUID()
    var hasExistingDraft = false
    var editing = false
    var supplementing = false
    var manual = false
}


struct RecommendationSyncView: View {
    @ObservedObject var model: CaptureCoordinator
    @Environment(\.colorScheme) private var scheme
    @State private var failure: String?
    var body: some View {
        if let plan = model.pendingPlan, plan.watchSync == .acknowledged(version: plan.version) {
            switch model.recommendationsSync {
            case .acknowledged: Text("本次建议状态已同步到 Watch").font(.footnote)
            default:
                Text("建议更新尚未收到 Watch 确认；可按手表已有内容开练。").font(.footnote)
                Button("重试同步建议") {
                    do { try model.retrySync(); failure = nil }
                    catch { failure = "建议同步未能完成，请重试。" }
                }.frame(minHeight: 44)
                if let failure { Text(failure).font(.footnote) }
            }
        }
    }
}

private struct PendingTrainingSaveView: View {
    let record: TrainingRecord
    let retry: () throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var failure: String?
    var body: some View {
        ReviewPage {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 42))
                .foregroundStyle(SlashWODColor.attention.color(for: scheme)).frame(maxWidth: .infinity).padding(.top, 36)
            Text("训练已结束，但未能保存").font(.title2.bold()).frame(maxWidth: .infinity)
            Text("本次训练已经结束，本机记录尚未写入成功。已取得的数据仍在，等待重试。")
                .font(.subheadline).foregroundStyle(.secondary)
            ReviewCard {
                HStack { Label("训练已结束", systemImage: "checkmark.circle"); Spacer(); Text(record.recordedThrough, format: .dateTime.hour().minute()) }
                Divider()
                HStack { Text("写入本机记录"); Spacer(); ReviewNotice("尚未完成") }
                Divider()
                TrainingHealthStatusView(record.conclusion)
            }
            Text("重试不会重新计时或重复创建训练。选择「稍后处理」不代表放弃，首页会保留待处理入口。")
                .font(.footnote).foregroundStyle(.secondary)
            if let failure { ReviewNotice(failure) }
            Button("重试保存") {
                do { try retry(); dismiss() }
                catch { failure = "记录仍未保存成功，请重试；已取得的数据继续保留。" }
            }.buttonStyle(DesignButtonStyle())
            Button("稍后处理") { dismiss() }.buttonStyle(DesignButtonStyle(primary: false))
        }.navigationTitle("保存训练").navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
    }
}
