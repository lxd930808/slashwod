import SlashWODCore
import SlashWODUI
import SwiftUI
import WidgetKit

struct DashboardEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetDashboardSnapshot?
}

struct DashboardTimeline: TimelineProvider {
    func placeholder(in context: Context) -> DashboardEntry { DashboardEntry(date: .now, snapshot: nil) }
    func getSnapshot(in context: Context, completion: @escaping (DashboardEntry) -> Void) {
        completion(entry(at: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DashboardEntry>) -> Void) {
        let now = Date.now
        let nextDay = Calendar.current.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(3600)
        completion(Timeline(entries: [entry(at: now), entry(at: nextDay)], policy: .after(nextDay)))
    }

    private func entry(at date: Date) -> DashboardEntry {
        DashboardEntry(date: date, snapshot: WidgetSnapshotStore.shared()?.load()?.displayed(at: date, calendar: .current))
    }
}

struct HomeDashboardWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SlashWOD.dashboard", provider: DashboardTimeline()) { entry in
            HomeDashboardEntry(entry: entry)
        }
        .configurationDisplayName("今日训练")
        .description("查看准备状态、待练课表和近期训练热力。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct HomeDashboardEntry: View {
    let entry: DashboardEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        WidgetDashboardView(snapshot: entry.snapshot, layout: family == .systemMedium ? .medium : .small)
            .containerBackground(SlashWODColor.card.color(for: scheme), for: .widget)
            .widgetURL(WidgetDashboardSnapshot.todayURL)
    }
}

struct LockReadinessWidget: Widget {
    var body: some WidgetConfiguration { lockConfiguration(for: .readiness) }
}

struct LockMonthWidget: Widget {
    var body: some WidgetConfiguration { lockConfiguration(for: .month) }
}

struct LockCourseWidget: Widget {
    var body: some WidgetConfiguration { lockConfiguration(for: .course) }
}

private enum LockMetric: String {
    case readiness, month, course

    var title: String {
        switch self {
        case .readiness: "训练准备度"
        case .month: "本月训练"
        case .course: "今日待练"
        }
    }

    var description: String {
        switch self {
        case .readiness: "查看今日准备状态。"
        case .month: "查看本月已保存的训练次数。"
        case .course: "扫一眼今日课表，点按进入训练。"
        }
    }
}

@MainActor
private func lockConfiguration(for metric: LockMetric) -> some WidgetConfiguration {
    StaticConfiguration(kind: "SlashWOD.lock.\(metric.rawValue)", provider: DashboardTimeline()) { entry in
        LockDashboardEntry(entry: entry, metric: metric)
    }
    .configurationDisplayName(metric.title)
    .description(metric.description)
    .supportedFamilies(metric == .course ? [.accessoryInline, .accessoryRectangular] : [.accessoryCircular])
}

private struct LockDashboardEntry: View {
    let entry: DashboardEntry
    let metric: LockMetric
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let layout: WidgetDashboardView.Layout = switch metric {
        case .readiness: .readiness
        case .month: .month
        case .course: family == .accessoryInline ? .inline : .course
        }
        WidgetDashboardView(snapshot: entry.snapshot, layout: layout)
            .containerBackground(for: .widget) { Color.clear }
            .widgetURL(WidgetDashboardSnapshot.todayURL)
    }
}
