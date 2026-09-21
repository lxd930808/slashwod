import SlashWODCore
import SlashWODUI
import SlashWODWorkout
import SwiftUI

/// Main / HomeEmpty / AdviceFailed 共用入口；仓储由根页面持有，不另开库。
struct CaptureEntryView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let calendar: Calendar
    @ObservedObject private var coordinator: CaptureCoordinator
    @ObservedObject private var liveWorkout: PhoneLiveWorkout
    @State private var failure: String?
    @State private var route: CaptureRoute?

    init(services: CaptureServices, catalog: MovementCatalog, calendar: Calendar) {
        self.services = services; self.catalog = catalog; self.calendar = calendar
        _coordinator = ObservedObject(wrappedValue: services.coordinator)
        _liveWorkout = ObservedObject(wrappedValue: services.liveWorkout)
    }
    var body: some View {
        ReviewPage {
            Text(Date(), format: .dateTime.month().day().weekday()).font(.footnote)
            if liveWorkout.state != nil {
                NavigationLink(liveWorkout.isActive ? "正在训练 · 查看与控制" : "本次训练已结束 · 查看状态") {
                    PhoneLiveWorkoutView(model: liveWorkout)
                }.accessibilityIdentifier("PhoneLive.entry")
            }
            if let plan = coordinator.pendingPlan {
                ReviewCard {
                    Text("待练内容").font(.title2.bold())
                    Text("录入于 \(ReviewText.day(plan.enteredOn))").font(.footnote)
                    syncStatus(plan)
                    RecommendationSyncView(model: coordinator)
                    Button("编辑待练课表") { open(editing: true) }.frame(minHeight: 44)
                }
                if coordinator.advice.needsSubjectReview {
                    ReviewNotice("课表缺少已核对的动作关联，旧建议仍保留。如需生成新建议，请编辑课表并核对动作关联。")
                }
                ConsentChoiceLink(purpose: .abilityRecommendations, model: services.settings)
                NavigationLink("开练前的健康权限") { HealthPermissionHelpView() }
                CourseAdviceView(content: plan.content, recommendations: plan.recommendations, catalog: catalog, frozen: false)
                if case .failed = plan.recommendations.generation {
                    Button("重试个人建议") {
                        coordinator.advice.retry(); coordinator.refreshConfirmedEffects()
                    }.disabled(!coordinator.advice.offersManualRetry).frame(minHeight: 44)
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
                Button("重新录入训练") { open(editing: false) }.frame(minHeight: 44)
            } else {
                ReviewCard {
                    Image(systemName: "figure.cross.training").font(.largeTitle)
                    Text("准备好下一次训练").font(.title2.bold())
                    Text("还没有待练内容。拍摄课表、从相册选择，或手动录入后核对。")
                    Button("录入训练") { open(editing: false) }.buttonStyle(CapturePrimaryButton())
                    Button("手动填写训练内容") { open(editing: false, manual: true) }.frame(minHeight: 44)
                    Text("已完成的训练保存在「统计」中，每次只准备一份待练内容。").font(.footnote)
                }
            }
            if coordinator.draft != nil {
                Button("继续未完成的录入") { open(editing: false) }.frame(minHeight: 44)
            }
            ForEach(services.repository.pendingTrainings(), id: \.id) { record in
                ReviewCard {
                    ReviewNotice("训练在 App 中尚未保存完成")
                    Text(record.startedAt, format: .dateTime.month().day().hour().minute())
                    Button("重试保存训练") {
                        do { try services.repository.retry(id: record.id) }
                        catch { failure = "训练仍未保存成功，待处理入口保留。" }
                    }.frame(minHeight: 44)
                }
            }
            if let notice = services.configurationNotice { Text(notice).font(.footnote) }
            if let message = coordinator.failure { ReviewNotice(message) }
            if let failure { ReviewNotice(failure) }
        }
        .navigationTitle("今日")
        .sheet(item: $route) { route in CaptureFlowView(model: coordinator, hasExistingDraft: route.hasExistingDraft, settings: services.settings) }
    }
    @ViewBuilder private func syncStatus(_ plan: ConfirmedPlan) -> some View {
        switch plan.watchSync {
        case .acknowledged: Text("课表内容已同步到 Watch").font(.footnote)
        case .notRequested: StatusBadge(state: .unconfirmed); Text("尚未同步到 Watch").font(.footnote)
        case .awaitingAcknowledgement: StatusBadge(state: .unconfirmed); Text("等待 Watch 确认同步").font(.footnote)
        case .failed(let reason): StatusBadge(state: .failure); Text("同步失败：\(ReviewText.failure(reason))").font(.footnote)
        }
    }
    private func open(editing: Bool, manual: Bool = false) {
        do {
            let existing = coordinator.draft != nil
            if !existing {
                let components = calendar.dateComponents([.year, .month, .day], from: Date())
                try coordinator.begin(on: CalendarDay(year: components.year!, month: components.month!, day: components.day!), editing: editing)
            } else { coordinator.showCapture() }
            if manual && !existing { coordinator.useManualEntry() }
            route = CaptureRoute(hasExistingDraft: existing)
        } catch { failure = "草稿未能保存，请重试。" }
    }
}
private struct CaptureRoute: Identifiable {
    let id = UUID()
    let hasExistingDraft: Bool
}


struct RecommendationSyncView: View {
    @ObservedObject var model: CaptureCoordinator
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
