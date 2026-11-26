import ActivityKit
import SlashWODCore
import SlashWODUI
import SlashWODWorkout
import SwiftUI
import WidgetKit

struct WorkoutLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SlashWODWorkoutAttributes.self) { context in
            let state = context.state
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.stageTitle).font(.headline).lineLimit(1)
                    Text(status(for: state)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    HStack {
                        rounds(state)
                        heartRate(state)
                    }.font(.caption.bold())
                }
                Spacer(minLength: 0)
                WorkoutActivityClock(clock: state.clock).font(.title.bold()).frame(maxWidth: 126, alignment: .trailing)
            }
            .padding()
            .activityBackgroundTint(SlashWODColor.watchCard.color(for: .dark))
            .activitySystemActionForegroundColor(SlashWODColor.watchText.color(for: .dark))
            .foregroundStyle(SlashWODColor.watchText.color(for: .dark))
            .widgetURL(WidgetDashboardSnapshot.todayURL)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(state.stageTitle).font(.caption.bold()).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) { heartRate(state).font(.subheadline.bold()) }
                DynamicIslandExpandedRegion(.center) {
                    WorkoutActivityClock(clock: state.clock).font(.title2.bold()).frame(maxWidth: 110)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(status(for: state)).lineLimit(1)
                        Spacer()
                        rounds(state)
                    }.font(.caption).padding(.horizontal, 6)
                }
            } compactLeading: {
                if let bpm = state.bpm, state.synchronized {
                    Text("♥\(bpm)").font(.caption.bold()).monospacedDigit().privacySensitive()
                } else { Image(systemName: state.paused ? "pause.fill" : "figure.strengthtraining.traditional") }
            } compactTrailing: {
                WorkoutActivityClock(clock: state.clock).font(.caption.bold()).frame(width: 43)
            } minimal: {
                Image(systemName: state.paused ? "pause.fill" : "stopwatch.fill")
            }
            .widgetURL(WidgetDashboardSnapshot.todayURL)
            .keylineTint(SlashWODColor.accent.color(for: .dark))
        }
    }

    private func status(for state: PhoneWorkoutActivitySnapshot) -> String {
        if !state.synchronized { return "等待手表同步" }
        return state.paused ? "已暂停" : state.format
    }

    private func rounds(_ state: PhoneWorkoutActivitySnapshot) -> some View {
        Text("\(state.rounds) 轮").monospacedDigit()
    }

    private func heartRate(_ state: PhoneWorkoutActivitySnapshot) -> some View {
        Label(state.bpm.flatMap { state.synchronized ? "\($0) bpm" : nil } ?? "—", systemImage: "heart.fill")
            .foregroundStyle(SlashWODColor.heartRatePeak.color(for: .dark)).monospacedDigit().privacySensitive()
    }
}

private struct WorkoutActivityClock: View {
    let clock: PhoneWorkoutActivitySnapshot.Clock

    var body: some View {
        Group {
            switch clock {
            case .countUp(let start): Text(start, style: .timer)
            case .countDown(let start, let end):
                Text(timerInterval: start...max(start, end), countsDown: true, showsHours: false)
            case .frozen(let seconds):
                Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))))
            }
        }.lineLimit(1).minimumScaleFactor(0.7).monospacedDigit().multilineTextAlignment(.trailing)
    }
}
