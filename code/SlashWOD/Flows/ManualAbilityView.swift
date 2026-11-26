import SwiftUI
import SlashWODCore
import SlashWODUI

/// 复用既有指标核对及原子档案保存，不需要 AI 同意或训练记录。
struct ManualAbilityView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    @State private var movement: AbilityMovementRoute?
    @State private var review: AbilityReview?
    @State private var original: AbilityProfile?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ReviewPage {
            Text("选择动作并填写成绩，核对后保存。")
            NavigationLink("选择动作") {
                MovementSelectionView(catalog: catalog) { movement = AbilityMovementRoute(movement: $0) }
            }
            if let review, let selected = catalog.movement(id: review.record.movement.id) {
                ReviewCard {
                    MovementIdentityView(selected)
                    Text(ReviewText.performance(review.record.performance))
                    Text("确认后设为该项目当前能力，原记录保留在历史中。")
                    Button("确认保存能力") { save(review) }.buttonStyle(CapturePrimaryButton())
                }
            }
            if let failure { ReviewNotice(failure) }
        }.navigationTitle("填写能力")
        .sheet(item: $movement) { item in
            AbilityCandidateForm(movement: item.movement, enteredOn: enteredOn, requireSkillTier: true) { performance, date in
                let profile = services.repository.snapshot().contents.abilities
                let editor = try AbilityProfileEditor(profile: profile, catalog: catalog)
                review = try editor.review(movementID: item.movement.id, performance: performance, performedOn: date, enteredOn: enteredOn)
                original = profile
            }
        }
    }
    private func save(_ review: AbilityReview) {
        do {
            guard let original else { return }
            var editor = try AbilityProfileEditor(profile: original, catalog: catalog)
            try editor.confirm(review, makeCurrent: true)
            try services.repository.saveConfirmedAbilities(editor.profile, expecting: original)
            services.coordinator.advice.abilitiesConfirmed(editor.profile)
            services.coordinator.refreshConfirmedEffects()
            dismiss()
        } catch { failure = "能力未能保存，或档案已变化，请重新选择并核对；原记录仍保留。" }
    }
}
private struct AbilityMovementRoute: Identifiable {
    var id: MovementID { movement.id }
    let movement: CatalogMovement
}
