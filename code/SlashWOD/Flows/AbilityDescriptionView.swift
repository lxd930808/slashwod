import SlashWODCore
import SlashWODUI
import SwiftUI

struct AbilityDescriptionView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var text = ""
    @State private var review: DescriptionReview?
    var body: some View {
        ReviewPage {
            ReviewCard {
                DesignSectionTitle("用一段话描述你的能力")
                Text("例如：前蹲 70 kg 做 5 次，严格引体能做 8 个。缺少单位或动作不明确时，需要在下一页补充。").font(.subheadline).foregroundStyle(.secondary)
                TextField("描述你的力量、技巧或有氧能力", text: $text, axis: .vertical)
                    .lineLimit(6...12).padding(12)
                    .background(SlashWODColor.background.color(for: scheme), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("ability-description-input")
                Text("\(text.count) / 2000 字").font(.caption).foregroundStyle(.secondary)
            }
            Text("百炼 AI 解析需单独同意发送本次文字。结果需你核对确认后才写入档案，也可选择仅在本机提取。").font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if ["abilities", "abilities-ai"].contains(CaptureServices.visualAuditScenario ?? ""), text.isEmpty {
                text = "前蹲 70 做 5 次，严格引体能做 8 个，严格单杠双力臂还不会"
            }
            #endif
        }
        .navigationTitle("描述能力").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        .toolbar(.visible, for: .navigationBar).toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            Button("AI 解析并核对") {
                let sources = [AbilityTextSource(id: "description", text: text)]
                review = DescriptionReview(sources: sources, original: services.repository.snapshot().contents.abilities)
            }.buttonStyle(DesignButtonStyle())
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 2000)
                .padding(.horizontal, 20).padding(.vertical, 10).background(SlashWODColor.background.color(for: scheme))
        }
        .navigationDestination(isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } })) {
            if let review {
                AbilityTextParsingView(sources: review.sources, catalog: catalog, original: review.original, enteredOn: enteredOn, gateway: services.abilityGateway, settings: services.settings) { profile in
                    try services.repository.saveConfirmedAbilities(profile, expecting: review.original)
                    services.coordinator.advice.abilitiesConfirmed(profile)
                    services.coordinator.refreshConfirmedEffects()
                    dismiss()
                } skip: { dismiss() }
            }
        }
    }
}
private struct DescriptionReview {
    let sources: [AbilityTextSource]
    let original: AbilityProfile
}
