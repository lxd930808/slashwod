import Combine
import Foundation
import SlashWODCore
import SlashWODUI
import SwiftUI
import SlashWODHealthKit
#if canImport(UIKit)
import UIKit

@MainActor private final class BackgroundSessionAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundURLSessionEvents.shared.register(for: identifier, completionHandler: completionHandler)
    }
}
#endif

@main
struct SlashWODApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(BackgroundSessionAppDelegate.self) private var backgroundSessionDelegate
    #endif
    // Watch 的完整记录可能唤起后台启动；接收器不依赖首个页面的 task 才注册。
    private let initialServices = Result { try CaptureServices() }
    var body: some Scene { WindowGroup { RootView(initialServices: initialServices) } }
}

private struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @State private var services: CaptureServices?
    @State private var catalog: MovementCatalog?
    @State private var failure: String?
    @State private var notesRoute: NotesRoute?
    @State private var deletionResult: DeletionResultRoute?
    @AppStorage("T19.welcomeCompleted") private var welcomeCompleted = false
    @State private var adjustmentRequested = false
    @State private var readinessPath = NavigationPath()
    @State private var selectedTab = AppTab.today
    @State private var incomingBoxLink: BoxChannelLinkRoute?
    @State private var currentDay: CalendarDay
    @State private var calendar: Calendar

    private static func makeCalendar() -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .current
        value.locale = Locale(identifier: "zh_CN")
        value.firstWeekday = 2
        return value
    }

    private static func calendarDay(for date: Date, calendar: Calendar) -> CalendarDay {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return try! CalendarDay(year: components.year!, month: components.month!, day: components.day!)
    }

    init(initialServices: Result<CaptureServices, any Error>) {
        let calendar = Self.makeCalendar()
        _calendar = State(initialValue: calendar)
        _currentDay = State(initialValue: Self.calendarDay(for: Date(), calendar: calendar))
        if case .success(let services) = initialServices { _services = State(initialValue: services) }
        if case .failure = initialServices { _failure = State(initialValue: "本机资料未能打开，请重试；不会清空原有资料。") }
    }

    var body: some View {
        Group {
            if let services, let catalog {
                #if DEBUG && targetEnvironment(simulator)
                if let scenario = CaptureServices.visualAuditScenario, (scenario.hasPrefix("strength-") || scenario.hasPrefix("heart-load-")) {
                    strengthAudit(scenario, services: services, catalog: catalog)
                } else if CaptureServices.visualAuditScenario == "readiness-consent" {
                    NavigationStack { AIConsentView(purpose: .recoveryWording, model: services.settings) }
                } else if CaptureServices.visualAuditScenario == "readiness-trend" {
                    NavigationStack {
                        ReadinessAuditTrend(services: services, calendar: calendar,
                            detail: detailActions(services: services, catalog: catalog))
                    }
                } else {
                    mainTabs(services: services, catalog: catalog)
                }
                #else
                mainTabs(services: services, catalog: catalog)
                #endif
            } else {
                ReviewPage {
                    if let failure { ReviewNotice(failure); Button("重试打开") { load() } }
                    else { ProgressView("正在打开本机资料") }
                }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { !welcomeCompleted && CaptureServices.visualAuditScenario == nil }, set: { _ in })) {
            WelcomeView { welcomeCompleted = true }
        }
        .environment(\.whiteboardThumbnails, services?.thumbnails)
        .environment(\.strengthLogAI, services.map { StrengthLogAIServices(gateway: $0.abilityGateway, settings: $0.settings) })
        .environment(\.freeWorkoutBoxChannel, services?.boxChannel)
        .environment(\.completionAbilitiesDidChange, {
            guard let services else { return }
            services.coordinator.advice.abilitiesConfirmed(services.repository.snapshot().contents.abilities)
            services.coordinator.refreshConfirmedEffects()
        })
        .tint(SlashWODColor.accent.color(for: colorScheme))
        .buttonStyle(AccessibleButtonStyle())
        .monospacedDigit()
        .task {
            if catalog == nil { load() }
            #if DEBUG && targetEnvironment(simulator)
            if CaptureServices.visualAuditScenario == "abilities" { selectedTab = .profile }
            if let scenario = CaptureServices.visualAuditScenario, scenario.hasPrefix("readiness-") {
                selectedTab = .readiness
            }
            #endif
            await refreshReadiness()
        }
        .onOpenURL { url in
            if url == WidgetDashboardSnapshot.todayURL {
                selectedTab = .today
                return
            }
            guard let link = services?.boxChannel.parseLink(url) ?? BoxChannelLink(appURL: url) else { return }
            selectedTab = .today
            incomingBoxLink = BoxChannelLinkRoute(link: link)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            services?.workoutSceneDidChange(active: phase == .active)
            if phase == .active && CaptureServices.visualAuditScenario == nil {
                calendar = Self.makeCalendar()
                currentDay = today
                importSharedCourses()
                Task {
                    try? await services?.health.retryRecoverableWrites()
                    await refreshReadiness()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange).receive(on: DispatchQueue.main)) { _ in
            guard CaptureServices.visualAuditScenario == nil else { return }
            calendar = Self.makeCalendar()
            currentDay = today
            if scenePhase == .active { Task { await refreshReadiness() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
            guard CaptureServices.visualAuditScenario == nil else { return }
            currentDay = today
            if scenePhase == .active {
                importSharedCourses()
                Task { await refreshReadiness() }
            }
        }
        .onChange(of: services?.repository.snapshot().contents.preparation.draft?.id) { _, id in
            if id == nil, scenePhase == .active { importSharedCourses() }
        }
        .onChange(of: services?.repository.snapshot().contents.trainings) { _, _ in
            guard let services else { return }
            var date = Date()
            #if DEBUG && targetEnvironment(simulator)
            if let scenario = CaptureServices.visualAuditScenario, ReadinessVisualAudit.scenarios.contains(scenario) {
                date = ReadinessVisualAudit.date
            }
            #endif
            services.readiness.recalculate(records: services.repository.snapshot().contents.trainings, at: date, calendar: calendar)
            services.settings.refreshRecoveryWording()
        }
        .onChange(of: services?.repository.snapshot().contents.abilities.customMovements) { _, movements in
            if let movements, let updated = try? MovementCatalog(customMovements: movements) { catalog = updated }
        }
        .sheet(item: $deletionResult) { result in
            if let services { DeletionResultView(services: services, id: result.id) }
        }
        .sheet(item: $notesRoute) { route in
            TrainingNotesView(record: route.record, repository: route.services.repository, catalog: route.catalog,
                enteredOn: route.enteredOn, gateway: route.services.abilityGateway, settings: route.services.settings) {
                    route.services.coordinator.advice.abilitiesConfirmed(route.services.repository.snapshot().contents.abilities)
                    route.services.coordinator.refreshConfirmedEffects()
                    selectedTab = .profile
                }
        }
    }
    private func detailActions(services: CaptureServices, catalog: MovementCatalog) -> TrainingDetailActions {
        TrainingDetailActions(catalog: catalog, strengthRepository: services.repository,
            currentRecord: { id in services.repository.detailedRecord(id: id) },
            onDelete: { record in
                do { try await services.health.deleteTraining(record.id) }
                catch {
                    // 本地已删但健康状态提交失败时，离开详情，墓碑仍显示待处理。
                    if services.repository.snapshot().contents.trainings.contains(where: { $0.id == record.id }) { throw error }
                }
                deletionResult = DeletionResultRoute(id: record.id)
            }, onRepeat: { record, destination in
                let now = Date()
                let today = try todayCalendarDay(now, calendar: calendar)
                guard let date = calendar.date(byAdding: .day, value: destination == .tomorrow ? 1 : 0, to: now) else {
                    throw CaptureError.invalidMode
                }
                let day = try todayCalendarDay(date, calendar: calendar)
                try services.coordinator.repeatTraining(record, on: day, today: today)
                if destination == .today { selectedTab = .today }
            }, onNotes: { record in
                notesRoute = NotesRoute(record: record, services: services, catalog: catalog, enteredOn: today)
            })
    }

    private func mainTabs(services: CaptureServices, catalog: MovementCatalog) -> some View {
        let detail = detailActions(services: services, catalog: catalog)
        return TabView(selection: $selectedTab) {
            Tab("今日", systemImage: "bolt", value: AppTab.today) {
                NavigationStack {
                    CaptureEntryView(services: services, catalog: catalog, calendar: calendar, currentDay: currentDay,
                        incomingBoxLink: $incomingBoxLink, adjustmentRequested: $adjustmentRequested,
                        canOpenBoxLink: welcomeCompleted || CaptureServices.visualAuditScenario != nil,
                        onReadiness: { selectedTab = .readiness })
                        .safeAreaInset(edge: .bottom) { designTabs }
                }.toolbar(.hidden, for: .tabBar)
            }
            Tab("统计", systemImage: "calendar", value: AppTab.statistics) {
                NavigationStack {
                    TrainingStatisticsView(records: services.repository.snapshot().contents.trainings.filter { $0.localSave == .saved },
                        calendar: calendar, initialDate: Date(), catalog: detail.catalog,
                        strengthRepository: detail.strengthRepository, currentRecord: detail.currentRecord,
                        onDelete: detail.onDelete, onRepeat: detail.onRepeat,
                        onOpenReadinessTrend: {
                            readinessPath = NavigationPath([ReadinessRoute.trend])
                            selectedTab = .readiness
                        }, onNotes: detail.onNotes)
                        .safeAreaInset(edge: .bottom) { designTabs }
                }.toolbar(.hidden, for: .tabBar)
            }
            Tab("我的", systemImage: "person", value: AppTab.profile) {
                NavigationStack {
                    AbilityProfileView(services: services, catalog: catalog, enteredOn: today)
                        .safeAreaInset(edge: .bottom) { designTabs }
                }.toolbar(.hidden, for: .tabBar)
            }
            Tab("准备", systemImage: "waveform.path.ecg", value: AppTab.readiness) {
                NavigationStack(path: $readinessPath) {
                    ReadinessPage(services: services, calendar: calendar, currentDay: currentDay,
                        detail: detail, onOpenToday: { selectedTab = .today }, onAdjust: {
                            adjustmentRequested = true
                            selectedTab = .today
                        })
                        .safeAreaInset(edge: .bottom) { designTabs }
                }.toolbar(.hidden, for: .tabBar)
            }
        }
    }
    #if DEBUG && targetEnvironment(simulator)
    @ViewBuilder private func strengthAudit(_ scenario: String, services: CaptureServices, catalog: MovementCatalog) -> some View {
        let records = services.repository.snapshot().contents.trainings
        if let record = records.first {
            switch scenario {
            case "strength-editor", "strength-ai-loading", "strength-ai-result", "strength-ai-failure":
                StrengthLogEditorView(record: record, repository: services.repository, catalog: catalog,
                    gateway: services.abilityGateway, settings: services.settings)
            case "heart-load-settings":
                NavigationStack {
                    ScrollViewReader { proxy in
                        ProfileInfoView(services: services)
                            .task {
                                try? await Task.sleep(for: .milliseconds(300))
                                proxy.scrollTo("maximum-heart-rate-settings", anchor: .top)
                            }
                    }
                }
            case "heart-load-detail":
                NavigationStack {
                    ScrollViewReader { proxy in
                        TrainingDetailView(record: record, calendar: calendar, catalog: catalog, strengthRepository: services.repository, onNotes: { _ in })
                            .task { proxy.scrollTo("heart-rate-load", anchor: .top) }
                    }
                }
            case "heart-load-statistics":
                NavigationStack {
                    ScrollViewReader { proxy in
                        TrainingStatisticsView(records: records, calendar: calendar, initialDate: Date(), catalog: catalog, strengthRepository: services.repository, onNotes: { _ in })
                            .task { proxy.scrollTo("heart-rate-load-statistics", anchor: .top) }
                    }
                }
            case "strength-detail":
                NavigationStack {
                    ScrollViewReader { proxy in
                        TrainingDetailView(record: record, calendar: calendar, catalog: catalog, strengthRepository: services.repository,
                            currentRecord: { id in services.repository.detailedRecord(id: id) }, onNotes: { _ in })
                            .task { proxy.scrollTo("strength-volume", anchor: .top) }
                    }
                }
            default:
                NavigationStack {
                    ScrollViewReader { proxy in
                        TrainingStatisticsView(records: records, calendar: calendar, initialDate: Date(), catalog: catalog,
                            strengthRepository: services.repository, onNotes: { _ in })
                            .task { proxy.scrollTo("relative-volume-statistics", anchor: .top) }
                    }
                }
            }
        }
    }
    #endif
    private var designTabs: some View {
        HStack(spacing: 0) {
            tab("今日", icon: "bolt", value: .today)
            tab("统计", icon: "calendar", value: .statistics)
            tab("我的", icon: "person", value: .profile)
            tab("准备", icon: "waveform.path.ecg", value: .readiness)
        }
        .padding(6)
        .background(SlashWODColor.card.color(for: colorScheme).opacity(0.94), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(SlashWODColor.textPrimary.color(for: colorScheme).opacity(0.07)) }
        .shadow(color: SlashWODColor.textPrimary.color(for: colorScheme).opacity(0.12), radius: 15, y: 10)
        .padding(.horizontal, 16).padding(.bottom, 8)
    }
    private func tab(_ title: String, icon: String, value: AppTab) -> some View {
        Button { selectedTab = value } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 22, weight: .regular))
                Text(title).font(.system(.caption2, weight: .semibold))
            }.frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle((selectedTab == value ? SlashWODColor.accent : .textSecondary).color(for: colorScheme))
                .background(SlashWODColor.accent.color(for: colorScheme).opacity(selectedTab == value ? 0.09 : 0),
                            in: Capsule())
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityAddTraits(selectedTab == value ? .isSelected : [])
    }
    private var today: CalendarDay { Self.calendarDay(for: Date(), calendar: calendar) }
    private func load() {
        let reopening = services == nil
        do {
            let services = try services ?? CaptureServices()
            let catalog = try MovementCatalog(customMovements: services.repository.snapshot().contents.abilities.customMovements)
            self.catalog = catalog; self.services = services; failure = nil
            if reopening, scenePhase == .active { importSharedCourses() }
        } catch { failure = "本机资料未能打开，请重试；不会清空原有资料。" }
    }
    private func importSharedCourses() {
        guard let services, CaptureServices.visualAuditScenario == nil,
              !services.liveWorkout.isActive, !services.soloWorkout.isActive, !services.soloWorkout.busy else { return }
        do { try services.coordinator.activateScheduledPlanIfNeeded(today: today) }
        catch { services.coordinator.reportPreparationIssue("今日排期暂未生效，下次打开时会重试。") }
        do { try services.coordinator.consume(SharedCourseInbox.systemInboxes(), today: today) }
        catch { services.coordinator.reportShareInboxUnavailable() }
    }

    private func refreshReadiness() async {
        guard let services else { return }
        var date = Date()
        if let scenario = CaptureServices.visualAuditScenario {
            #if DEBUG && targetEnvironment(simulator)
            guard ReadinessVisualAudit.scenarios.contains(scenario) else { return }
            date = ReadinessVisualAudit.date
            #else
            return
            #endif
        }
        await services.readiness.refresh(records: services.repository.snapshot().contents.trainings,
            at: date, calendar: calendar)
        services.readiness.recalculate(records: services.repository.snapshot().contents.trainings, at: date, calendar: calendar)
        services.settings.refreshRecoveryWording()
    }
}

private enum AppTab: Hashable { case today, statistics, profile, readiness }

private struct NotesRoute: Identifiable {
    var id: SessionID { record.id }
    let record: TrainingRecord
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
}

private struct DeletionResultRoute: Identifiable { let id: SessionID }

@MainActor
struct TrainingDetailActions {
    let catalog: MovementCatalog
    let strengthRepository: any TrainingReviewRepository
    let currentRecord: (SessionID) -> TrainingRecord?
    let onDelete: (TrainingRecord) async throws -> Void
    let onRepeat: (TrainingRecord, SharedCourseDestination) throws -> Void
    let onNotes: (TrainingRecord) -> Void
}
