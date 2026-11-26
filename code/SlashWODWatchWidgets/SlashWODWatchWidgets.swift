import SlashWODCore
import SwiftUI
import WidgetKit

private struct WorkoutEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetDashboardSnapshot?
}

private struct WorkoutTimeline: TimelineProvider {
    func placeholder(in context: Context) -> WorkoutEntry { WorkoutEntry(date: .now, snapshot: nil) }

    func getSnapshot(in context: Context, completion: @escaping (WorkoutEntry) -> Void) {
        completion(entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WorkoutEntry>) -> Void) {
        completion(Timeline(entries: [entry()], policy: .never))
    }

    private func entry() -> WorkoutEntry {
        WorkoutEntry(date: .now, snapshot: WidgetSnapshotStore.shared()?.load())
    }
}

@main
struct SlashWODWatchWidgets: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SlashWOD.watch.start", provider: WorkoutTimeline()) { entry in
            WorkoutComplication(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(WidgetDashboardSnapshot.watchStartURL)
        }
        .configurationDisplayName("SlashWOD 开练")
        .description("查看待练课表，点按进入 Apple Watch 开练页。")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryCorner])
    }
}

private struct WorkoutComplication: View {
    let entry: WorkoutEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        switch family {
        case .accessoryCorner:
            mark.widgetLabel { Text(stages.isEmpty ? "开练" : "待练 \(stages.count) 段") }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(stages.isEmpty ? "SlashWOD · 开练" : "SlashWOD · 待练 \(stages.count) 段",
                    systemImage: "figure.strengthtraining.traditional").font(.caption.bold()).widgetAccentable()
                if let stage = stages.first {
                    Text(stage.summary.isEmpty ? stage.title : "\(stage.title) · \(stage.summary)")
                        .font(.caption2).lineLimit(1)
                } else { Text("点按进入训练").font(.caption2) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        default:
            ZStack {
                Circle().strokeBorder(.primary.opacity(0.4), lineWidth: 2)
                VStack(spacing: 1) {
                    mark.frame(width: 19, height: 19)
                    Text(stages.isEmpty ? "开练" : "待练").font(.caption2.bold())
                }
            }.widgetAccentable()
        }
    }

    private var stages: [WidgetDashboardSnapshot.Stage] { entry.snapshot?.stages ?? [] }

    @ViewBuilder private var mark: some View {
        if renderingMode == .fullColor {
            Image("ComplicationMark").resizable().scaledToFit().clipShape(Circle()).accessibilityHidden(true)
        } else {
            Image(systemName: "figure.strengthtraining.traditional").resizable().scaledToFit().accessibilityHidden(true)
        }
    }
}
