#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

/// 仅 iPhone 的组合根提供入口；Watch 不装配此编辑器。
public struct TrainingNotesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @StateObject private var editor: TrainingNotesEditor
    private let repository: any TrainingReviewRepository
    private let gateway: any AIGateway
    private let settings: SettingsCoordinator
    private let catalog: MovementCatalog
    private let enteredOn: CalendarDay
    private let onAbilitiesConfirmed: () -> Void
    @State private var strength: String
    @State private var wod: String
    @State private var conditioning: String
    @State private var wantsAbilities = false
    @State private var selectedParts = Set(TrainingPart.allCases)
    @State private var failure: String?
    @State private var abilityReview: NotesTextReview?

    public init(record: TrainingRecord, repository: any TrainingReviewRepository, catalog: MovementCatalog,
                enteredOn: CalendarDay, gateway: any AIGateway, settings: SettingsCoordinator, onAbilitiesConfirmed: @escaping () -> Void) {
        _editor = StateObject(wrappedValue: TrainingNotesEditor(record: record, repository: repository, catalog: catalog))
        self.repository = repository
        self.gateway = gateway; self.settings = settings
        self.catalog = catalog; self.enteredOn = enteredOn; self.onAbilitiesConfirmed = onAbilitiesConfirmed
        _strength = State(initialValue: record.notes.strengthAndSkill ?? "")
        _wod = State(initialValue: record.notes.wod ?? "")
        _conditioning = State(initialValue: record.notes.conditioning ?? "")
    }
    public var body: some View {
        NavigationStack {
            ReviewPage {
                ForEach(TrainingPart.allCases, id: \.self) { part in
                    if !editor.record.startSnapshot.content[part].text.isEmpty || !binding(part).wrappedValue.isEmpty {
                        ReviewCard {
                            DesignSectionTitle(ReviewText.part(part))
                            Text("原安排：\(editor.record.startSnapshot.content[part].text)").font(.caption)
                            TextField("实际做了什么（可留空）", text: binding(part), axis: .vertical).lineLimit(3...8)
                                .padding(12).background(SlashWODColor.background.color(for: scheme), in: RoundedRectangle(cornerRadius: 12)).accessibilityLabel("\(ReviewText.part(part))实际完成补记")
                            if wantsAbilities {
                                Toggle("将这部分补记用于能力提取", isOn: Binding(
                                    get: { selectedParts.contains(part) },
                                    set: { if $0 { selectedParts.insert(part) } else { selectedParts.remove(part) } }))
                            }
                        }
                    }
                }
                ReviewCard {
                    Toggle("用于更新能力档案", isOn: $wantsAbilities)
                    Text("核对确认后才会写入档案。").font(.caption)
                }
                if let failure { ReviewNotice(failure) }
            }
            .navigationTitle("训练补记")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(reviewAbilities: wantsAbilities) }
                        .accessibilityHint(wantsAbilities ? "保存补记并核对能力" : "只保存补记")
                }
            }
            .navigationDestination(isPresented: Binding(get: { abilityReview != nil }, set: { if !$0 { abilityReview = nil } })) {
                if let review = abilityReview {
                    AbilityTextParsingView(sources: review.sources, catalog: catalog,
                                          original: review.original, enteredOn: enteredOn, fromNotes: true, gateway: gateway, settings: settings) { profile in
                        try repository.saveConfirmedAbilities(profile, expecting: review.original)
                        onAbilitiesConfirmed(); dismiss()
                    } skip: { dismiss() }
                }
            }
        }
    }
    private func binding(_ part: TrainingPart) -> Binding<String> {
        switch part { case .strengthAndSkill: $strength; case .wod: $wod; case .conditioning: $conditioning }
    }
    private func save(reviewAbilities: Bool) {
        do {
            try editor.saveNotes(TrainingNotes(strengthAndSkill: strength, wod: wod, conditioning: conditioning))
            failure = nil
            if reviewAbilities {
                let sources = TrainingPart.allCases.compactMap { part -> AbilityTextSource? in
                    guard selectedParts.contains(part), let text = ReviewText.notes(editor.record.notes, part: part), !text.isEmpty else { return nil }
                    return AbilityTextSource(id: part.rawValue, text: text)
                }
                abilityReview = NotesTextReview(sources: sources, original: repository.snapshot().contents.abilities)
            } else { dismiss() }
        } catch { failure = "补记未保存，请重试；若记录已在别处修改，请重新打开核对。当前文字仍保留。" }
    }
}

private struct NotesTextReview {
    let sources: [AbilityTextSource]
    let original: AbilityProfile
}
#endif
