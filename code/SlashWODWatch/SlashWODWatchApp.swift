import SlashWODCore
import SlashWODUI
import SwiftUI

@main
struct SlashWODWatchApp: App {
    var body: some Scene {
        WindowGroup {
            ZStack {
                SlashWODColor.background.color(for: .dark)
                    .ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("SlashWOD")
                            .font(.headline)
                        Text("功能准备中")
                        EstimatedTitleLabel("活动热量")
                        NoDataLabel()
                        StatusBadge(state: .unconfirmed)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            }
            .foregroundStyle(SlashWODColor.textPrimary.color(for: .dark))
            .preferredColorScheme(.dark)
        }
    }
}
