import SlashWODCore
import SlashWODUI
import SlashWODWorkout
import SwiftUI

struct CaptureEntryView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let calendar: Calendar
    let currentDay: CalendarDay
    let onReadiness: () -> Void
    let canOpenBoxLink: Bool
    @Binding var adjustmentRequested: Bool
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
    @State private var showDevices = false
    @State private var freeStart = false
    @State private var followUp: FollowUp?
    private enum FollowUp {
        case adjustment(PlanVersionID), edit(PlanVersionID), tools(PlanVersionID)
    }
    @State private var showDraftConflict = false
    @State private var deletingQueuedPlan: ConfirmedPlan?
    @State private var todayBox: BoxDailySchedule?

    private var isTraining: Bool { liveWorkout.isActive || soloWorkout.isActive }
    private var planLocked: Bool { isTraining || requestingWatchStart }
    private var activeContent: TrainingContent? {
        guard isTraining else { return nil }
        return (soloWorkout.isActive ? soloWorkout.state : liveWorkout.state)?.plan?.content
    }

    private struct SoloRoute: Identifiable {
        let id = UUID()
        let plan: ConfirmedPlan?
        let startImmediately: Bool
    }

    private enum Sheet: Identifiable {
        case checkIn, adjustment(ConfirmedPlan), advice
        case capture(CaptureRoute), box(ConfirmedPlan?), schedule, benchmark
        case tools(TodayToolRoute, ConfirmedPlan, Bool)

        var id: String {
            switch self {
            case .checkIn: "checkIn"
            case .adjustment: "adjustment"
            case .advice: "advice"
            case .capture(let route): "capture-\(route.id)"
            case .benchmark: "benchmark"
            case .box: "box"
            case .schedule: "schedule"
            case .tools(let route, _, _): "tools-\(route.id)"
            }
        }
    }

    init(services: CaptureServices, catalog: MovementCatalog, calendar: Calendar, currentDay: CalendarDay,
         incomingBoxLink: Binding<BoxChannelLinkRoute?>, adjustmentRequested: Binding<Bool>,
         canOpenBoxLink: Bool, onReadiness: @escaping () -> Void) {
        self.services = services
        self.catalog = catalog
        self.calendar = calendar
        self.currentDay = currentDay
        self.onReadiness = onReadiness
        self.canOpenBoxLink = canOpenBoxLink
        _incomingBoxLink = incomingBoxLink
        _adjustmentRequested = adjustmentRequested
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
        guard preview == nil else { return .standard }
        return trackChoice ?? ScalingAssistant.defaultTrack(for: readiness.result)
    }

    private var summary: ReadinessCheckInSummary {
        ReadinessCheckInSummary(result: readiness.result, checkIn: PreWorkoutCheckIn.latest(
            in: services.repository.snapshot().contents.preWorkoutCheckIns, on: currentDay, through: .now))
    }

    var body: some View {
        ReviewPage(topPadding: 4) {
            header
            TodayReadinessCard(summary: summary, onCheckIn: { sheet = .checkIn }, onDetails: onReadiness)
            if !coordinator.queuedPlans.isEmpty { scheduleBar }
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
            if planLocked {
                ReviewNotice(isTraining ? "已正式开练 · 课表计划已锁定。训练结束后可记录实际成绩。" : "正在等待 Watch 确认开练。")
                if let activeContent {
                    TodayWorkoutCards(content: activeContent, recommendations: nil, track: .standard)
                }
            } else if let plan = selectedPlan { pendingContent(plan) }
            else { emptyContent }
            if !planLocked { scheduleEntry }
            if coordinator.draft != nil && !parseController.isParsing && !planLocked {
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
        .sheet(item: $sheet, onDismiss: sheetClosed, content: presentedSheet)
        .fullScreenCover(item: $soloRoute, onDismiss: showIncomingBoxLink) { route in
            TodayPhoneTimer(controller: soloWorkout, plan: route.plan, watch: liveWorkout,
                startImmediately: route.startImmediately, maximum: services.maximumHeartRate)
        }
        .onChange(of: incomingBoxLink, initial: true) { _, _ in showIncomingBoxLink() }
        .onChange(of: canOpenBoxLink) { _, _ in showIncomingBoxLink() }
        .onChange(of: currentDay) { _, _ in previewID = nil; trackChoice = nil; followUp = nil }
        .onChange(of: coordinator.pendingPlan?.version) { _, _ in trackChoice = nil }
        .onChange(of: adjustmentRequested, initial: true) { _, requested in
            guard requested else { return }
            adjustmentRequested = false
            previewID = nil
            if !planLocked, let plan = coordinator.pendingPlan { sheet = .adjustment(plan) }
        }
        .task(id: "\(sheet == nil)-\(currentDay.isoDateString)-\(services.boxChannel.currentBox?.id ?? "")") {
            guard sheet == nil, let box = services.boxChannel.currentBox else { todayBox = nil; return }
            todayBox = try? await services.boxChannel.daily(boxID: box.id, day: currentDay).value
        }
        .confirmationDialog(freeStart ? "无课表开练 · 选择设备" : "开始训练 · 选择设备",
                            isPresented: $showDevices, titleVisibility: .visible) {
            Button("联动 Watch 开练") {
                guard !planLocked else { return }
                if freeStart { startFreeWithWatch() }
                else if preview == nil, let plan = coordinator.pendingPlan { startWithWatch(plan) }
            }
            Button("手机独立计时") {
                guard !planLocked, freeStart || (preview == nil && coordinator.pendingPlan != nil) else { return }
                soloRoute = SoloRoute(plan: freeStart ? nil : coordinator.pendingPlan, startImmediately: freeStart)
            }
        }
        .confirmationDialog("有一份未完成的录入", isPresented: $showDraftConflict, titleVisibility: .visible) {
            Button("继续已有草稿", action: resume)
            Button("放弃草稿，编辑今日课表", role: .destructive) {
                do { try coordinator.abandon(); open(editing: true) }
                catch { failure = "草稿未能清理，请重试。" }
            }
        }
        .confirmationDialog(
            deletingQueuedPlan.map { "删除 \(ReviewText.day($0.effectiveScheduledDay)) 的排期课表？" } ?? "删除这条排期课表？",
            isPresented: Binding(get: { deletingQueuedPlan != nil }, set: { if !$0 { deletingQueuedPlan = nil } }),
            titleVisibility: .visible
        ) {
            if let plan = deletingQueuedPlan {
                Button("删除排期", role: .destructive) {
                    deletingQueuedPlan = nil
                    deleteQueuedPlan(plan)
                }
            }
        }
        .alert("请核对 Watch 训练状态", isPresented: $showWatchInstructions) {
            Button("好", role: .cancel) {}
        } message: {
            Text("手机尚未收到开练确认。打开手表上的 SlashWOD 查看状态，也可在手表上开练。")
        }
    }

    private var headerDate: Date {
        calendar.date(from: DateComponents(year: currentDay.year, month: currentDay.month, day: currentDay.day)) ?? Date()
    }

    private var header: some View {
        DesignPageTitle("今日训练", subtitle: headerDate.formatted(.dateTime.month().day().weekday(.wide))) {
            HStack(spacing: 6) {
                if let plan = selectedPlan {
                    Menu {
                        Button { sheet = .box(plan) } label: { Label("同馆频道与口令", systemImage: "qrcode") }
                        ShareLink(item: plan.content.effectiveStages.map(\.text).joined(separator: "\n\n")) {
                            Label("分享课表文字", systemImage: "text.alignleft")
                        }
                    } label: { headerIcon("square.and.arrow.up") }
                        .accessibilityLabel("分享课表")

                }
                if selectedPlan == nil && coordinator.queuedPlans.isEmpty && !planLocked {
                    Button { sheet = .schedule } label: { headerIcon("calendar") }.accessibilityLabel("排期")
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
        let chips = HStack(spacing: 7) {
            chip(coordinator.pendingPlan.map { "今日 · \(todayPlanTitle($0))" } ?? "今日",
                 selected: preview == nil) { previewID = nil }
                .fixedSize(horizontal: coordinator.pendingPlan == nil, vertical: false)
            ForEach(coordinator.queuedPlans, id: \.id) { plan in
                let day = plan.effectiveScheduledDay
                let date = day.year == currentDay.year ? "\(day.month)/\(day.day)" : ReviewText.day(day)
                chip("\(date) · \(todayPlanTitle(plan))", selected: previewID == plan.id) {
                    previewID = plan.id
                }
            }
        }
        return AdaptiveRow(spacing: 7) {
            if coordinator.pendingPlan == nil && coordinator.queuedPlans.count == 1 {
                chips.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal) { chips }.scrollIndicators(.hidden)
            }
            Menu {
                Button("个人排期") { sheet = .schedule }
                Button("使用馆里的计划") { sheet = .box(selectedPlan) }
                Button("经典 Benchmark") { sheet = .benchmark }
            } label: {
                Text("排期 / 馆课").font(.caption.bold()).padding(.horizontal, 8).frame(minHeight: 44)
            }.disabled(planLocked)
        }
    }

    private func chip(_ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.bold()).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: 164).padding(.horizontal, 11).frame(minHeight: 44)
                .foregroundStyle(selected ? SlashWODColor.card.color(for: scheme) : SlashWODColor.textPrimary.color(for: scheme))
                .background((selected ? SlashWODColor.textPrimary : .card).color(for: scheme), in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var emptyContent: some View {
        Group {
            TodayEmptyActions(onRecord: { open() }, onBox: { sheet = .box(nil) },
                onLibrary: { sheet = .benchmark }, onFree: { freeStart = true; showDevices = true })
            if let todayBox, todayBox.tracks.contains(where: { $0.latest != nil }) {
                Button { sheet = .box(nil) } label: {
                    Label("\(todayBox.box.name) · 今日馆课已发布", systemImage: "building.2")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.buttonStyle(DesignButtonStyle(primary: false))
            }
        }
    }

    private var scheduleEntry: some View {
        ReviewCard {
            Button { sheet = .schedule } label: {
                HStack {
                    Label("排期与馆课", systemImage: "calendar").font(.headline)
                    Spacer()
                    Text("\(coordinator.queuedPlans.count) 份排期 ›").font(.caption)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(todayBox?.box.name ?? "进入馆里计划") { sheet = .box(selectedPlan) }
        }
    }

    private func pendingContent(_ plan: ConfirmedPlan) -> some View {
        let stages = plan.content.effectiveStages.filter { !$0.isWarmup }
        let title = plan.boxReference?.trackName ?? (stages.count > 1
            ? stages.map(\.title).joined(separator: " · ") : stages.first?.title ?? "今日训练")
        return Group {
            if preview != nil {
                ReviewNotice("正在预览 \(ReviewText.day(plan.effectiveScheduledDay)) 的待练课表。")
            }
            TodayHeroWorkoutCard(title: title, content: plan.content, track: track,
                recommendations: ScalingAssistant.recommendations(for: track, plan: plan), preview: preview != nil,
                plate: { showTools(.init(tool: .plates, stage: $0), plan: plan) },
                advice: { sheet = .advice }, adjust: { sheet = .adjustment(plan) },
                start: {
                    if preview != nil { activate(plan) }
                    else { freeStart = false; showDevices = true }
                }, delete: { deletingQueuedPlan = plan }) {
                    heroExtras(plan)
                } management: {
                    Menu {
                        Button("编辑课表") { open(editing: true) }
                        ShareLink(item: plan.content.effectiveStages.map(\.text).joined(separator: "\n\n")) { Text("分享课表文字") }
                        Button("同馆频道与口令") { sheet = .box(plan) }
                        Button("个人排期") { sheet = .schedule }
                    } label: {
                        Text("课表管理 ›").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }
                }
                .id(plan.version)
            if preview == nil { pendingActions(plan) }
            TodayEmptyActions(onRecord: { open() }, onBox: { sheet = .box(plan) },
                onLibrary: { sheet = .benchmark }, onFree: { freeStart = true; showDevices = true },
                allTools: { showTools(.init(tool: .plates), plan: plan) })
        }
    }

    @ViewBuilder private func heroExtras(_ plan: ConfirmedPlan) -> some View {
        ForEach(plan.coursePlates ?? [], id: \.stageID) { item in
            if let stage = plan.content.effectiveStages.first(where: { $0.id == item.stageID }) {
                Label("\(stage.title) · \(item.targetKg.formatted()) kg · \(item.bar.rawValue) kg 杆", systemImage: "dumbbell")
                    .font(.footnote.bold())
            }
        }
        if let source = plan.boxReference {
            Text("\(source.boxName) · \(source.trackName) · v\(source.versionNumber)").font(.subheadline.bold())
            if let note = source.revisionNote { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
        if let fallback = plan.parseFallback {
            Text(fallback.notice(images: !plan.whiteboardImages.isEmpty)).font(.footnote)
        }
        if preview == nil {
            let guidance = coordinator.advice.localSkillGuidance(for: plan)
            if !guidance.isEmpty {
                Text("本机体操建议").font(.subheadline.bold())
                ForEach(Array(guidance.enumerated()), id: \.offset) { _, text in Text(text).font(.footnote) }
            }
        }
        WhiteboardPhotosView(ids: plan.whiteboardImages).environment(\.colorScheme, .dark)
        ForEach(TrainingPart.allCases, id: \.self) { part in
            if let cue = plan.sessionCue(for: part) {
                Text(cue).font(.subheadline.bold()).foregroundStyle(SlashWODColor.heroAccent.color(for: scheme))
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
            if case .failed = plan.recommendations.generation, coordinator.advice.offersManualRetry {
                Button("重试个人建议") {
                    coordinator.advice.retry()
                    coordinator.refreshConfirmedEffects()
                }.frame(minHeight: 44)
            }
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
        case .checkIn:
            PreWorkoutCheckInSheet(summary: summary) { feeling in
                try services.repository.savePreWorkoutCheckIn(feeling, calendar: calendar)
                if feeling == .tired, !planLocked, let plan = coordinator.pendingPlan {
                    followUp = .adjustment(plan.version)
                }
            }.id(currentDay)
        case .adjustment(let plan):
            TodayAdjustmentSheet(content: plan.content, apply: { choice in
                guard !planLocked, coordinator.pendingPlan?.version == plan.version else { throw CaptureError.pendingPlanChanged }
                if choice == .lighter { trackChoice = .adjusted }
                else { try coordinator.setSessionScaling(choice.cues(for: plan.content), version: plan.version) }
            }, edit: { followUp = .edit(plan.version) }, tools: { followUp = .tools(plan.version) },
               standard: { if coordinator.pendingPlan?.version == plan.version { trackChoice = .standard } })
        case .advice:
            adviceSheet
        case .capture:
            CaptureFlowView(model: coordinator, parseController: parseController, settings: settings, calendar: calendar, locked: planLocked)
        case .box(let plan):
            BoxChannelSheetView(gateway: services.boxChannel, confirmedPlan: plan, incomingLink: $incomingBoxLink,
                calendar: calendar, services: services) { version, day, resolution in
                    guard !planLocked else { throw CaptureError.invalidMode }
                    try coordinator.discardDraftIfEmpty()
                    try coordinator.importBoxWorkout(version, today: todayCalendarDay(Date(), calendar: calendar),
                        on: day, resolution: resolution)
                    previewID = nil
                }
        case .schedule:
            TodayScheduleView(coordinator: coordinator, calendar: calendar, onNewPlan: { sheet = .capture($0) },
                onActivated: { previewID = nil }, onDeleted: { if previewID == $0 { previewID = nil } })
        case .benchmark:
            BenchmarkQuickStartView(coordinator: coordinator, parseController: parseController, settings: settings,
                records: services.repository.snapshot().contents.trainings, calendar: calendar, locked: planLocked,
                onUsed: { previewID = nil })
        case .tools(let route, let plan, let canApply):
            let contents = services.repository.snapshot().contents
            TodayToolsSheet(route: route, plan: plan, coordinator: coordinator,
                abilities: contents.abilities, catalog: catalog, preferences: contents.displayPreferences,
                applyPlates: canApply ? { items in
                    guard !planLocked else { throw CaptureError.workoutActive }
                    try coordinator.setCoursePlates(items, version: plan.version)
                } : nil,
                applyScaling: canApply ? { try coordinator.setSessionScaling($0, version: plan.version) } : nil)
        }
    }

    private var adviceSheet: some View {
        NavigationStack {
            ReviewPage {
                if let plan = coordinator.pendingPlan {
                    let advice = ScalingAssistant.recommendations(for: track, plan: plan)
                    if advice?.hasAdvice != true {
                        if case .generating = plan.recommendations.generation {
                            ProgressView("正在生成个人建议")
                        } else {
                            Text("当前档位暂无个人建议，请检查能力资料与授权。")
                        }
                    }
                    TodayWorkoutCards(content: plan.content, recommendations: advice, track: track)
                    pendingActions(plan)
                } else { Text("今日待练已变化") }
            }.navigationTitle("个人建议")
        }
    }

    private func sheetClosed() {
        guard let action = followUp else { showIncomingBoxLink(); return }
        followUp = nil
        guard !planLocked, let plan = coordinator.pendingPlan else { return }
        switch action {
        case .adjustment(let version) where plan.version == version:
            previewID = nil
            sheet = .adjustment(plan)
        case .edit(let version) where plan.version == version: open(editing: true)
        case .tools(let version) where plan.version == version: showTools(.init(tool: .scaling), plan: plan)
        default: failure = "待练课表已变化，请重新核对。"
        }
    }

    private func showIncomingBoxLink() {
        if canOpenBoxLink, !planLocked, incomingBoxLink != nil, sheet == nil, soloRoute == nil { sheet = .box(selectedPlan) }
    }

    private func showTools(_ route: TodayToolRoute, plan: ConfirmedPlan) {
        sheet = .tools(route, plan, preview == nil)
    }

    private func activate(_ plan: ConfirmedPlan) {
        do {
            let today = try todayCalendarDay(Date(), calendar: calendar)
            try coordinator.activateQueuedPlan(id: plan.id, today: today)
            previewID = nil
            failure = nil
        } catch { failure = "未能设为今日待练，原排期仍保留。" }
    }

    private func deleteQueuedPlan(_ plan: ConfirmedPlan) {
        do {
            try coordinator.removeQueuedPlan(id: plan.id)
            if previewID == plan.id { previewID = nil }
            failure = nil
        } catch CaptureError.workoutActive {
            failure = "训练进行中，暂时不能删除排期。"
        } catch CaptureError.unavailablePlan {
            if previewID == plan.id { previewID = nil }
            failure = "该排期已不在列表中。"
        } catch {
            failure = "排期未能删除，原排期仍保留。"
        }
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

    private func open(editing: Bool = false) {
        guard !planLocked else { return }
        do {
            try coordinator.discardDraftIfEmpty()
            if editing, coordinator.draft != nil,
               coordinator.review?.editing != true || coordinator.review?.basePlan?.version != coordinator.pendingPlan?.version {
                showDraftConflict = true
                return
            }
            if coordinator.draft == nil {
                let today = try todayCalendarDay(.now, calendar: calendar)
                try coordinator.begin(on: today, editing: editing)
                try coordinator.setScheduledDay(nil, today: today)
            }
            sheet = .capture(CaptureRoute())
        } catch { failure = "草稿未能保存，请重试。" }
    }

    private func startFreeWithWatch() {
        requestingWatchStart = true
        Task {
            defer { requestingWatchStart = false }
            guard let today = try? todayCalendarDay(.now, calendar: calendar) else { return }
            if await services.startFreeWorkoutOnWatch(today: today) {
                failure = nil
            } else if !liveWorkout.isActive { showWatchInstructions = true }
        }
    }

    private func resume() {
        guard !planLocked else { return }
        do {
            if !parseController.showingProgress { try coordinator.resume() }
            sheet = .capture(CaptureRoute())
        } catch { failure = "草稿核对资料未能读取，可重新录入或稍后重试。" }
    }
}

struct CaptureRoute: Identifiable {
    let id = UUID()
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
