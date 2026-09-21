import SlashWODCore
import SlashWODUI
import SwiftUI
import SlashWODHealthKit

@main
struct SlashWODApp: App {
    // Set the handler on EVERY foreground/background launch, before creating scenes.
    private let workoutMirror = PhoneWorkoutMirrorService()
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
    @State private var selectedTab = AppTab.today
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .current
        value.locale = Locale(identifier: "zh_CN")
        return value
    }()

    init(initialServices: Result<CaptureServices, any Error>) {
        if case .success(let services) = initialServices { _services = State(initialValue: services) }
        if case .failure = initialServices { _failure = State(initialValue: "本机资料未能打开，请重试；不会清空原有资料。") }
    }

    var body: some View {
        Group {
            if let services, let catalog {
                TabView(selection: $selectedTab) {
                    Tab("今日", systemImage: "sun.max", value: AppTab.today) {
                        NavigationStack { CaptureEntryView(services: services, catalog: catalog, calendar: calendar) }
                    }
                    Tab("统计", systemImage: "chart.bar", value: AppTab.statistics) {
                        NavigationStack {
                            TrainingStatisticsView(records: services.repository.snapshot().contents.trainings.filter { $0.localSave == .saved },
                                calendar: calendar, initialDate: Date(), catalog: catalog,
                                onDelete: { record in
                                    do { try await services.health.deleteTraining(record.id) }
                                    catch {
                                        // 本地已删但健康状态提交失败时，离开详情，墓碑仍显示待处理。
                                        if services.repository.snapshot().contents.trainings.contains(where: { $0.id == record.id }) { throw error }
                                    }
                                }) { record in
                                    notesRoute = NotesRoute(record: record, services: services, catalog: catalog, enteredOn: today)
                                }
                            .safeAreaInset(edge: .bottom) {
                                if !services.health.pendingDeletions.isEmpty {
                                    NavigationLink {
                                        HealthDeletionQueueView(services: services)
                                    } label: {
                                        Text("健康尚未确认删除（\(services.health.pendingDeletions.count) 项）· 查看并重试")
                                            .font(.callout).padding()
                                    }.background(SlashWODColor.background.color(for: colorScheme))
                                }
                            }
                        }
                    }
                    Tab("我的", systemImage: "person", value: AppTab.profile) {
                        NavigationStack {
                            ReviewPage {
                                ReviewCard {
                                    Text(services.repository.snapshot().contents.personalProfile.nickname ?? "未填写").font(.title2.bold())
                                    NavigationLink("个人资料") { ProfileInfoView(services: services) }
                                    NavigationLink("设置 · AI 与备份") { SettingsView(services: services) }
                                }
                                NavigationLink("我的记录 · 能力档案") {
                                    ConfirmedAbilitiesView(profile: services.repository.snapshot().contents.abilities,
                                        catalog: catalog, preferences: services.repository.snapshot().contents.displayPreferences)
                                }
                            }.navigationTitle("我的")
                        }
                    }
                }
            } else {
                ReviewPage {
                    if let failure { ReviewNotice(failure); Button("重试打开") { load() } }
                    else { ProgressView("正在打开本机资料") }
                }
            }
        }
        .tint(SlashWODColor.accent.color(for: colorScheme))
        .buttonStyle(AccessibleButtonStyle())
        .monospacedDigit()
        .task { if catalog == nil { load() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { try? await services?.health.retryRecoverableWrites() } }
        }
        .sheet(item: $notesRoute) { route in
            TrainingNotesView(record: route.record, repository: route.services.repository, catalog: route.catalog,
                enteredOn: route.enteredOn) {
                    route.services.coordinator.advice.abilitiesConfirmed(route.services.repository.snapshot().contents.abilities)
                    route.services.coordinator.refreshConfirmedEffects()
                    selectedTab = .profile
                }
        }
    }
    private var today: CalendarDay {
        let components = calendar.dateComponents([.year, .month, .day], from: Date())
        return try! CalendarDay(year: components.year!, month: components.month!, day: components.day!)
    }
    private func load() {
        do {
            let catalog = try MovementCatalog()
            let services = try services ?? CaptureServices()
            self.catalog = catalog; self.services = services; failure = nil
        } catch { failure = "本机资料未能打开，请重试；不会清空原有资料。" }
    }
}

private enum AppTab: Hashable { case today, statistics, profile }

private struct NotesRoute: Identifiable {
    var id: SessionID { record.id }
    let record: TrainingRecord
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
}

private struct ConfirmedAbilitiesView: View {
    let profile: AbilityProfile
    let catalog: MovementCatalog
    let preferences: DisplayPreferences
    var body: some View {
        ReviewPage {
            if profile.records.isEmpty { Text("尚未确认能力记录") }
            ForEach(profile.records, id: \.id) { record in
                ReviewCard {
                    Text(catalog.movement(id: record.movement.id)?.chineseName ?? record.movement.id.rawValue).font(.headline)
                    if case .strength(let strength) = record.performance,
                       let displayed = try? WeightDisplay.display(originalWeight(strength), preferences: preferences) {
                        Text("\(ReviewText.decimal(displayed.value)) \(displayed.unit.rawValue)\(displayed.isConverted ? "（换算）" : "")")
                        Text("原始记录：\(ReviewText.performance(record.performance))").font(.footnote)
                    } else { Text(ReviewText.performance(record.performance)) }
                    Text(profile.selections.contains { $0.current == .selected(record.id) } ? "当前能力" : "历史记录").font(.caption)
                    Text("录入于 \(ReviewText.day(record.enteredOn))").font(.caption)
                    if let day = record.performedOn { Text("完成于 \(ReviewText.day(day))").font(.caption) }
                }
            }
        }.navigationTitle("能力档案")
    }
}

private func originalWeight(_ strength: StrengthPerformance) -> Weight {
    switch strength {
    case .repetitions(let weight, _), .oneRepMax(let weight): weight
    }
}

private struct HealthDeletionQueueView: View {
    let services: CaptureServices
    @State private var issue: String?
    @State private var retrying: Set<SessionID> = []
    var body: some View {
        ReviewPage {
            Text("App 记录已删除并排除统计；以下健康删除尚未完成。")
            Text("请连接原记录手表后重试。若权限被拒，请到系统设置 → 健康 → 数据访问与设备开启权限。").font(.footnote)
            ForEach(services.health.pendingDeletions, id: \.id) { deleted in
                ReviewCard {
                    Text("删除任务 · \(deleted.id.rawValue.uuidString.prefix(8))").font(.caption)
                    if case .retryPending(_, let failure) = deleted.healthDeletion { Text(ReviewText.failure(failure)) }
                    else { Text("健康条目的关联或删除结果仍待确认") }
                    Button("重试健康删除") {
                        retrying.insert(deleted.id)
                        Task {
                            do { try await services.health.retryDeletion(deleted.id); issue = nil }
                            catch { issue = "删除结果仍未确认，请稍后重试。" }
                            retrying.remove(deleted.id)
                        }
                    }.disabled(retrying.contains(deleted.id))
                }
            }
            if services.health.pendingDeletions.isEmpty { Text("没有待处理的健康删除") }
            if let issue { ReviewNotice(issue) }
        }.navigationTitle("健康删除待处理")
    }
}
