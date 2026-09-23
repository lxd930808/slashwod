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
                Text("按部分写下实际做了什么，可以跳过或之后再补。补记与场馆内容、个人建议分开保存。").font(.footnote)
                ForEach(TrainingPart.allCases, id: \.self) { part in
                    if !editor.record.startSnapshot.content[part].text.isEmpty || !binding(part).wrappedValue.isEmpty {
                        ReviewCard {
                            DesignSectionTitle(ReviewText.part(part))
                            Text("原安排：\(editor.record.startSnapshot.content[part].text)").font(.caption)
                            TextField("可留空", text: binding(part), axis: .vertical).lineLimit(3...8)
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
                    Text("下一步仅解析选中部分的补记文字。AI 解析需另行同意，也可本地提取；核对确认后才写入档案。只保存补记不会改变能力。").font(.caption)
                }
                if let failure { ReviewNotice(failure) }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button(wantsAbilities ? "保存补记并核对能力" : "只保存补记") { save(reviewAbilities: wantsAbilities) }
                        .buttonStyle(DesignButtonStyle())
                    if wantsAbilities { Button("只保存补记") { save(reviewAbilities: false) }.frame(minHeight: 44) }
                }.padding(.horizontal, 20).padding(.vertical, 10)
                    .background(SlashWODColor.background.color(for: scheme))
            }
            .navigationTitle("补记实际完成")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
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
