import SlashWODCore
import SlashWODUI
import SlashWODWorkout
import SwiftUI

struct CaptureEntryView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let calendar: Calendar
    let onReadiness: () -> Void
    let canOpenBoxLink: Bool
    @Binding var incomingBoxLink: BoxChannelLinkRoute?
    @ObservedObject private var coordinator: CaptureCoordinator
    @ObservedObject private var parseController: CaptureParseController
    @ObservedObject private var liveWorkout: PhoneLiveWorkout
    @ObservedObject private var soloWorkout: PhoneSoloWorkoutController
    @State private var soloRoute: SoloRoute?
    @ObservedObject private var readiness: ReadinessCoordinator
    @ObservedObject private var settings: SettingsCoordinator
    @Environment(\.colorScheme) private var scheme
    @State private var failure: String?
    @State private var sheet: Sheet?
    @State private var previewID: PlanID?
    @State private var trackChoice: ScalingAssistant.ReadinessTrack?
    @State private var showWatchInstructions = false
    @State private var requestingWatchStart = false

    private struct SoloRoute: Identifiable {
        let id = UUID()
        let plan: ConfirmedPlan?
        let startImmediately: Bool
    }

    private enum Sheet: Identifiable {
        case capture(CaptureRoute), onboarding, paste, box(ConfirmedPlan?), schedule
        case tools(TodayToolRoute, ConfirmedPlan, ScalingAssistant.ReadinessTrack, Bool)

        var id: String {
            switch self {
            case .capture(let route): "capture-\(route.id)"
            case .onboarding: "onboarding"
            case .paste: "paste"
            case .box: "box"
            case .schedule: "schedule"
            case .tools(let route, _, _, _): "tools-\(route.id)"
            }
        }
    }

    init(services: CaptureServices, catalog: MovementCatalog, calendar: Calendar,
         incomingBoxLink: Binding<BoxChannelLinkRoute?>, canOpenBoxLink: Bool, onReadiness: @escaping () -> Void) {
        self.services = services
        self.catalog = catalog
        self.calendar = calendar
        self.onReadiness = onReadiness
        self.canOpenBoxLink = canOpenBoxLink
        _incomingBoxLink = incomingBoxLink
        _coordinator = ObservedObject(wrappedValue: services.coordinator)
        _parseController = ObservedObject(wrappedValue: services.parseController)
        _liveWorkout = ObservedObject(wrappedValue: services.liveWorkout)
        _soloWorkout = ObservedObject(wrappedValue: services.soloWorkout)
        _readiness = ObservedObject(wrappedValue: services.readiness)
        _settings = ObservedObject(wrappedValue: services.settings)
    }

    private var preview: ConfirmedPlan? { previewID.flatMap { coordinator.queuedPlan(id: $0) } }
    private var selectedPlan: ConfirmedPlan? { preview ?? coordinator.pendingPlan }
    private var track: ScalingAssistant.ReadinessTrack {
        guard preview == nil, ScalingAssistant.offersAdjustment(for: readiness.result) else { return .standard }
        return trackChoice ?? ScalingAssistant.defaultTrack(for: readiness.result)
    }

    var body: some View {
        ReviewPage(topPadding: 4) {
            header
            if coordinator.pendingPlan != nil || !coordinator.queuedPlans.isEmpty { scheduleBar }
            TodayReadinessCard(result: readiness.result, track: coordinator.pendingPlan != nil && preview == nil ? track : nil,
                onTrack: { trackChoice = $0 }, onDetails: onReadiness)
            if soloWorkout.isActive {
                Button("手机训练进行中 · 返回常亮看板") {
                    soloRoute = SoloRoute(plan: nil, startImmediately: false)
                }.buttonStyle(DesignButtonStyle())
            }
            if liveWorkout.state != nil {
                NavigationLink(liveWorkout.isActive ? "正在训练 · 查看与控制" : "本次训练已结束 · 查看状态") {
                    PhoneLiveWorkoutView(model: liveWorkout, maximum: services.maximumHeartRate,
                        onAwake: PhoneKioskSystem.setAwake, onOrientation: PhoneKioskSystem.orient)
                }
                .frame(minHeight: 44).accessibilityIdentifier("PhoneLive.entry")
            }
            if parseController.isParsing {
                Button("正在解析训练内容 · 查看进度") { sheet = .capture(CaptureRoute()) }
                    .buttonStyle(DesignButtonStyle())
            }
            if let plan = selectedPlan { pendingContent(plan) }
            else { emptyContent }
            if coordinator.draft != nil && !parseController.isParsing {
                Button("继续未完成的录入", action: resume).frame(minHeight: 44)
            }
            ForEach(services.repository.pendingTrainings(), id: \.id) { record in
                ReviewCard {
                    ReviewNotice("训练在 App 中尚未保存完成")
                    Text(record.startedAt, format: .dateTime.month().day().hour().minute())
                    NavigationLink("查看并重试保存") {
                        PendingTrainingSaveView(record: record) { try services.repository.retry(id: record.id) }
                    }.frame(minHeight: 44)
                }
            }
            if let notice = services.configurationNotice { Text(notice).font(.footnote) }
            if let message = coordinator.shareImportWarning { ReviewNotice(message) }
            if let message = coordinator.failure { ReviewNotice(message) }
            if let failure { ReviewNotice(failure) }
        }
        .navigationTitle("今日")
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $sheet, onDismiss: showIncomingBoxLink, content: presentedSheet)
        .fullScreenCover(item: $soloRoute, onDismiss: showIncomingBoxLink) { route in
            TodayPhoneTimer(controller: soloWorkout, plan: route.plan, watch: liveWorkout,
                startImmediately: route.startImmediately, maximum: services.maximumHeartRate)
        }
        .onChange(of: incomingBoxLink, initial: true) { _, _ in showIncomingBoxLink() }
        .onChange(of: canOpenBoxLink) { _, _ in showIncomingBoxLink() }
        .alert("请核对 Watch 训练状态", isPresented: $showWatchInstructions) {
            Button("好", role: .cancel) {}
        } message: {
            Text("手机尚未收到开练确认。打开手表上的 SlashWOD 查看状态，也可在手表上开练。")
        }
    }

    private var header: some View {
        DesignPageTitle("今日训练", subtitle: Date().formatted(.dateTime.month().day().weekday(.wide))) {
            HStack(spacing: 6) {
                if selectedPlan == nil && settings.needsQuickOnboarding {
                    Button("开启 AI") { sheet = .onboarding }
                        .font(.footnote.bold()).tint(SlashWODColor.accent.color(for: scheme))
                        .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
                }
                if let plan = selectedPlan {
                    Menu {
                        Button { sheet = .box(plan) } label: { Label("同馆频道与口令", systemImage: "qrcode") }
                        ShareLink(item: plan.content.effectiveStages.map(\.text).joined(separator: "\n\n")) {
                            Label("分享课表文字", systemImage: "text.alignleft")
                        }
                    } label: { headerIcon("square.and.arrow.up") }
                        .accessibilityLabel("分享课表")
                    Button { open() } label: { headerIcon("plus") }.accessibilityLabel("录入训练")
                }
                NavigationLink { SettingsView(services: services) } label: { headerIcon("gearshape") }
                    .accessibilityLabel("设置")
            }.buttonStyle(.plain)
        }
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name).font(.body.weight(.semibold)).frame(width: 44, height: 44)
            .background(SlashWODColor.card.color(for: scheme), in: RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
    }

    private var scheduleBar: some View {
        AdaptiveRow(spacing: 7) {
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    chip(coordinator.pendingPlan.map { "今日 · \(todayPlanTitle($0))" } ?? "今日",
                         selected: preview == nil) { previewID = nil }
                    ForEach(coordinator.queuedPlans, id: \.id) { plan in
                        chip("\(ReviewText.day(plan.effectiveScheduledDay)) · \(todayPlanTitle(plan))", selected: previewID == plan.id) {
                            previewID = plan.id
                        }
                    }
                }
            }.scrollIndicators(.hidden)
            Button("排期 / 经典库 ›") { sheet = .schedule }
                .font(.caption.bold()).padding(.horizontal, 8).frame(minHeight: 44)
                .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                .background(SlashWODColor.card.color(for: scheme), in: RoundedRectangle(cornerRadius: 11))
        }
    }

    private func chip(_ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.bold()).lineLimit(1).padding(.horizontal, 11).frame(minHeight: 44)
                .foregroundStyle(selected ? SlashWODColor.card.color(for: scheme) : SlashWODColor.textPrimary.color(for: scheme))
                .background((selected ? SlashWODColor.textPrimary : .card).color(for: scheme), in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var emptyContent: some View {
        Group {
            TodayEmptyActions(onCamera: { open(camera: true) }, onPaste: { sheet = .paste },
                onBox: { sheet = .box(nil) }, onLibrary: { sheet = .schedule })
            AdaptiveRow(spacing: 8) {
                Button("无课表直接开练") { soloRoute = SoloRoute(plan: nil, startImmediately: true) }.buttonStyle(DesignButtonStyle())
                Button("手机独立训练") { soloRoute = SoloRoute(plan: nil, startImmediately: false) }.buttonStyle(DesignButtonStyle(primary: false))
            }
            Button("手动填写训练内容") { open(manual: true) }.frame(minHeight: 44)
        }
    }

    private func pendingContent(_ plan: ConfirmedPlan) -> some View {
        Group {
            if preview != nil {
                ReviewNotice("正在预览 \(ReviewText.day(plan.effectiveScheduledDay)) 的待练课表。")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    chip("手腕受限换动作") { showTools(.init(tool: .scaling, limitation: .wrist), plan: plan) }
                    chip("器械等效替换") { showTools(.init(tool: .scaling), plan: plan) }
                    chip("Scaled 策略") { showTools(.init(tool: .scaling), plan: plan) }
                }
            }.scrollIndicators(.hidden)
            if let source = plan.boxReference {
                ReviewCard {
                    Text("\(source.boxName) · \(source.trackName) · v\(source.versionNumber)")
                        .font(.subheadline.bold())
                    if let note = source.revisionNote { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            if let fallback = plan.parseFallback {
                ReviewNotice(fallback.notice(images: !plan.whiteboardImages.isEmpty))
            }
            TodayWorkoutCards(content: plan.content, recommendations: ScalingAssistant.recommendations(for: track, plan: plan),
                track: track, onPlate: { showTools(.init(tool: .plates, stage: $0), plan: plan) })
                .id(plan.version)
            if preview == nil {
                let guidance = coordinator.advice.localSkillGuidance(for: plan)
                if !guidance.isEmpty {
                    ReviewCard {
                        Text("本机体操建议").font(.subheadline.bold())
                        ForEach(Array(guidance.enumerated()), id: \.offset) { _, text in
                            Text(text).font(.footnote)
                        }
                    }
                }
            }
            WhiteboardPhotosView(ids: plan.whiteboardImages)
            ForEach(TrainingPart.allCases, id: \.self) { part in
                if let cue = plan.sessionCue(for: part) { ReviewNotice(cue) }
            }
            if preview != nil {
                Button("设为今日待练") { activate(plan) }.buttonStyle(DesignButtonStyle())
            } else {
                AdaptiveRow(spacing: 8) {
                    Button { startWithWatch(plan) } label: {
                        Label(requestingWatchStart ? "等待 Watch 确认" : "联动 Watch 开练", systemImage: "play.fill")
                    }.buttonStyle(DesignButtonStyle()).disabled(requestingWatchStart || soloWorkout.isActive || liveWorkout.isActive)
                    Button("手机独立训练") { soloRoute = SoloRoute(plan: plan, startImmediately: false) }
                        .buttonStyle(DesignButtonStyle(primary: false)).disabled(requestingWatchStart || liveWorkout.isActive)
                }
                pendingActions(plan)
            }
        }
    }

    private func pendingActions(_ plan: ConfirmedPlan) -> some View {
        Group {
            AdaptiveRow(spacing: 8) {
                syncStatus(plan)
                if plan.watchSync != .acknowledged(version: plan.version) {
                    Button("重试同步", action: retrySync).frame(minHeight: 44)
                }
            }
            if coordinator.sync == nil {
                ReviewNotice("同步连接尚未恢复，可点击重试同步重新连接。")
            }
            if coordinator.advice.needsSubjectReview {
                ReviewNotice("关联动作后，建议可参考对应的个人能力。")
                Button("去关联动作") { open(editing: true) }.frame(minHeight: 44)
            }
            if case .failed = plan.recommendations.generation, coordinator.advice.offersManualRetry {
                Button("重试个人建议") {
                    coordinator.advice.retry()
                    coordinator.refreshConfirmedEffects()
                }.frame(minHeight: 44)
            }
            AdaptiveRow(spacing: 8) {
                Button { open(supplementing: true) } label: { Label("补拍补充", systemImage: "camera") }
                    .buttonStyle(DesignButtonStyle(primary: false))
                Button("编辑训练内容") { open(editing: true) }.buttonStyle(DesignButtonStyle(primary: false))
            }
            Button { sheet = .box(plan) } label: { Label("同馆频道与课表秒传", systemImage: "person.2") }
                .buttonStyle(DesignButtonStyle(primary: false))
            Button("重新录入") { open() }.frame(minHeight: 44).accessibilityLabel("重新录入训练")
            DisclosureGroup("同步、建议与健康权限") {
                RecommendationSyncView(model: coordinator)
                ConsentChoiceLink(purpose: .abilityRecommendations, model: settings)
                NavigationLink("开练前的健康权限") { HealthPermissionHelpView() }.frame(minHeight: 44)
            }.font(.footnote).frame(minHeight: 44)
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

    @ViewBuilder private func presentedSheet(_ item: Sheet) -> some View {
        switch item {
        case .capture(let route):
            CaptureFlowView(model: coordinator, parseController: parseController, route: route, settings: settings, calendar: calendar,
                weightUnit: services.repository.snapshot().contents.displayPreferences.weightUnit, catalog: catalog)
        case .onboarding: QuickAIOnboardingSheet(settings: settings)
        case .paste: TodayPasteSheet(onReview: importText)
        case .box(let plan):
            BoxChannelSheetView(gateway: services.boxChannel, confirmedPlan: plan, incomingLink: $incomingBoxLink,
                calendar: calendar) { version in
                    try coordinator.importBoxWorkout(version, today: todayCalendarDay(Date(), calendar: calendar))
                    previewID = nil
                }
        case .schedule:
            TodayScheduleView(coordinator: coordinator, records: services.repository.snapshot().contents.trainings,
                calendar: calendar, onNewPlan: { sheet = .capture($0) }, onActivated: { previewID = nil })
        case .tools(let route, let plan, let track, let canApply):
            TodayToolsSheet(route: route, plan: plan, track: track,
                abilities: services.repository.snapshot().contents.abilities, catalog: catalog,
                applyPlate: canApply ? { try coordinator.setSessionCue($0, for: .strengthAndSkill, version: plan.version) } : nil,
                applyScaling: canApply ? { try coordinator.setSessionScaling($0, version: plan.version) } : nil)
        }
    }

    private func showIncomingBoxLink() {
        if canOpenBoxLink, incomingBoxLink != nil, sheet == nil, soloRoute == nil { sheet = .box(selectedPlan) }
    }

    private func showTools(_ route: TodayToolRoute, plan: ConfirmedPlan) {
        sheet = .tools(route, plan, track, preview == nil)
    }

    private func activate(_ plan: ConfirmedPlan) {
        do {
            let today = try todayCalendarDay(Date(), calendar: calendar)
            try coordinator.activateQueuedPlan(id: plan.id, today: today)
            previewID = nil
            failure = nil
        } catch { failure = "未能设为今日待练，原排期仍保留。" }
    }

    private func startWithWatch(_ plan: ConfirmedPlan) {
        guard plan.watchSync == .acknowledged(version: plan.version) else { retrySync(); return }
        requestingWatchStart = true
        Task {
            defer { requestingWatchStart = false }
            if await services.startWorkoutOnWatch(plan) { failure = nil }
            else if !liveWorkout.isActive { showWatchInstructions = true }
        }
    }

    private func retrySync() {
        do {
            if coordinator.sync == nil { try coordinator.restorePendingConnection() }
            try coordinator.retrySync()
            failure = nil
        } catch { failure = "同步未能完成，请重试。" }
    }

    private func open(editing: Bool = false, supplementing: Bool = false, manual: Bool = false, camera: Bool = false) {
        if parseController.isParsing { sheet = .capture(CaptureRoute()); return }
        do {
            let existing = coordinator.draft != nil
            if !existing {
                try coordinator.begin(on: todayCalendarDay(Date(), calendar: calendar), editing: editing, supplementing: supplementing)
                if manual { coordinator.useManualEntry() }
            }
            sheet = .capture(CaptureRoute(hasExistingDraft: existing, editing: editing, supplementing: supplementing,
                manual: manual, camera: camera))
        } catch { failure = "草稿未能保存，请重试。" }
    }

    private func importText(_ text: String) throws {
        if coordinator.draft == nil { try coordinator.begin(on: todayCalendarDay(Date(), calendar: calendar)) }
        guard coordinator.review?.editing == false, coordinator.review?.supplementing == false,
              coordinator.draft?.content.effectiveStages.isEmpty == true,
              coordinator.draft?.images.references.isEmpty == true else { throw CaptureError.existingDraft }
        try parseController.startTextParsing(text, useAI: settings.isEnabled && settings.consent.courseParsing)
        sheet = .capture(CaptureRoute())
    }

    private func resume() {
        do {
            if !parseController.showingProgress { try coordinator.resume() }
            sheet = .capture(CaptureRoute())
        } catch { failure = "草稿核对资料未能读取，可重新录入或稍后重试。" }
    }
}

struct CaptureRoute: Identifiable {
    let id = UUID()
    var hasExistingDraft = false
    var editing = false
    var supplementing = false
    var manual = false
    var camera = false
    var scheduledDay: CalendarDay?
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
                    do {
                        if model.sync == nil { try model.restorePendingConnection() }
                        try model.retrySync()
                        failure = nil
                    }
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
