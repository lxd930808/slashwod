import SlashWODCore
import SlashWODUI
import SwiftUI
import SlashWODHealthKit

@main
struct SlashWODApp: App {
    // Set the handler on EVERY foreground/background launch, before creating scenes.
    private let workoutMirror = PhoneWorkoutMirrorService()
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

private struct RootView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TabView {
            Tab("今日", systemImage: "sun.max") {
                PlaceholderView(title: "今日")
            }
            Tab("统计", systemImage: "chart.bar") {
                PlaceholderView(title: "统计")
            }
            Tab("我的", systemImage: "person") {
                PlaceholderView(title: "我的")
            }
        }
        .tint(SlashWODColor.accent.color(for: colorScheme))
    }
}

private struct PlaceholderView: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String

    var body: some View {
        NavigationStack {
            ZStack {
                SlashWODColor.background.color(for: colorScheme)
                    .ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("功能准备中")
                            .font(.title2)
                        EstimatedTitleLabel("活动热量")
                        NoDataLabel()
                        StatusBadge(state: .unconfirmed)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                }
            }
            .foregroundStyle(SlashWODColor.textPrimary.color(for: colorScheme))
            .containerBackground(SlashWODColor.background.color(for: colorScheme), for: .navigation)
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationTitle(title)
        }
    }
}
