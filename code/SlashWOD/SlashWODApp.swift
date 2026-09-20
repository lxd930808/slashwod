import SlashWODCore
import SlashWODUI
import SwiftUI
import SlashWODHealthKit

@main
struct SlashWODApp: App {
    // Set the handler on EVERY foreground/background launch, before creating scenes.
    private let workoutMirror = PhoneWorkoutMirrorService()
    var body: some Scene { WindowGroup { RootView() } }
}

private struct RootView: View {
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
                                calendar: calendar, initialDate: Date(), catalog: catalog) { record in
                                    notesRoute = NotesRoute(record: record, services: services, catalog: catalog, enteredOn: today)
                                }
                        }
                    }
                    Tab("我的", systemImage: "person", value: AppTab.profile) {
                        NavigationStack { ConfirmedAbilitiesView(profile: services.repository.snapshot().contents.abilities, catalog: catalog) }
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
        .task { if services == nil { load() } }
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
            let services = try CaptureServices()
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
    var body: some View {
        ReviewPage {
            if profile.records.isEmpty { Text("尚未确认能力记录") }
            ForEach(profile.records, id: \.id) { record in
                ReviewCard {
                    Text(catalog.movement(id: record.movement.id)?.chineseName ?? record.movement.id.rawValue).font(.headline)
                    Text(ReviewText.performance(record.performance))
                    Text(profile.selections.contains { $0.current == .selected(record.id) } ? "当前能力" : "历史记录").font(.caption)
                    Text("录入于 \(ReviewText.day(record.enteredOn))").font(.caption)
                    if let day = record.performedOn { Text("完成于 \(ReviewText.day(day))").font(.caption) }
                }
            }
        }.navigationTitle("能力档案")
    }
}
