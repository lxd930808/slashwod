import SlashWODCore
import SlashWODUI
import SwiftUI

struct BenchmarkQuickStartView: View {
    @ObservedObject var coordinator: CaptureCoordinator
    @ObservedObject var parseController: CaptureParseController
    @ObservedObject var settings: SettingsCoordinator
    let records: [TrainingRecord]
    let calendar: Calendar
    let locked: Bool
    let onUsed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    private var inlinePreview: Bool { typeSize.isAccessibilitySize || verticalSize == .compact }

    @State private var search = ""
    @State private var category: BenchmarkWOD.Category?
    @State private var selection: BenchmarkWOD?
    @State private var scaling = WorkoutScaling.rx
    @State private var action: Action?
    @State private var showingConflict = false
    @State private var editor = false
    @State private var failure: String?
    private enum Action { case direct, edit }

    private var results: [BenchmarkWOD] { BenchmarkWODCatalog.search(search, category: category) }
    private var selected: BenchmarkWOD? {
        guard let selection, results.contains(where: { $0.id == selection.id }) else { return results.first }
        return selection
    }

    var body: some View {
        NavigationStack {
            ReviewPage {
                let chosenID = selected?.id
                CaptureSearchField(prompt: "搜索课表或动作", query: $search)
                if typeSize.isAccessibilitySize {
                    categoryPicker.pickerStyle(.menu)
                } else {
                    categoryPicker.pickerStyle(.segmented)
                }
                if let failure { ReviewNotice(failure) }
                if results.isEmpty { ContentUnavailableView.search(text: search) }
                ForEach(results) { item in
                    let isSelected = chosenID == item.id
                    Button { selection = item } label: {
                        ReviewCard {
                            AdaptiveRow(spacing: 6) {
                                Text(item.name).font(.title3.bold())
                                Text(item.category.rawValue).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Text(item.timer.todayLabel).font(.caption.bold())
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(SlashWODColor.accent.color(for: scheme)).accessibilityHidden(true)
                                }
                            }
                            Text(scaling == .rx ? item.rxText : item.scaledText).font(.footnote).lineLimit(2)
                            if let best = BenchmarkWODCatalog.history(for: item, in: records).bestSummary {
                                Label("个人最佳 · \(best)", systemImage: "trophy.fill").font(.caption.bold())
                                    .foregroundStyle(SlashWODColor.attention.color(for: scheme))
                            }
                        }
                    }.buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 22).strokeBorder(SlashWODColor.accent.color(for: scheme), lineWidth: 2)
                            }
                        }
                    if inlinePreview && isSelected { preview(item) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !inlinePreview, let selected {
                    preview(selected).padding(.horizontal, 16).padding(.vertical, 6).background(.bar)
                }
            }
            .navigationTitle("经典 Benchmark").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回") { dismiss() } } }
        }
        .confirmationDialog("今日已有待练课表", isPresented: $showingConflict, titleVisibility: .visible) {
            Button("追加到今日课表末尾") { use(resolution: .appendStages) }
            Button("替换今日课表", role: .destructive) { use(resolution: .replace) }
            Button("取消", role: .cancel) { action = nil }
        } message: {
            if let selected { Text("载入「\(selected.name)」时，追加会保留已有分段，替换会移除原课表。") }
        }
        .sheet(isPresented: $editor, onDismiss: {
            if coordinator.screen == .completed, action == .edit {
                onUsed()
                dismiss()
            }
        }) {
            CaptureFlowView(model: coordinator, parseController: parseController, settings: settings, calendar: calendar, locked: locked)
        }
    }

    private var categoryPicker: some View {
        Picker("经典课表分类", selection: $category) {
            Text("全部").tag(nil as BenchmarkWOD.Category?)
            ForEach(BenchmarkWOD.Category.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }.frame(minHeight: 44)
    }

    private func preview(_ item: BenchmarkWOD) -> some View {
        V3HeroCard {
            AdaptiveRow {
                CaptureHeading(item.name)
                Picker("课表档位", selection: $scaling) {
                    Text("Rx").tag(WorkoutScaling.rx)
                    Text("Scaled").tag(WorkoutScaling.scaled)
                }.pickerStyle(.segmented).frame(minHeight: 44)
            }
            let details = Text(scaling == .rx ? item.rxText : item.scaledText)
                .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            if inlinePreview {
                details
            } else {
                ScrollView { details }.frame(height: 85).id(item.id)
            }
            AdaptiveRow {
                Button("加入编辑器微调") { request(.edit) }.buttonStyle(DesignButtonStyle(primary: false))
                Button("直接使用") { request(.direct) }.buttonStyle(DesignButtonStyle())
            }.disabled(locked)
        }.environment(\.colorScheme, .dark)
    }

    private func request(_ action: Action) {
        self.action = action
        if let today = try? todayCalendarDay(.now, calendar: calendar), coordinator.pendingPlan?.effectiveScheduledDay == today {
            showingConflict = true
        } else { use(resolution: .replace) }
    }

    private func use(resolution: PlanImportResolution) {
        guard !locked, let selected, let action else { return }
        do {
            let today = try todayCalendarDay(.now, calendar: calendar)
            let plan = try selected.plan(enteredOn: today, scheduledDay: today, scaling: scaling)
            try coordinator.discardDraftIfEmpty()
            switch action {
            case .direct:
                try coordinator.importPlan(plan, on: today, today: today, resolution: resolution)
                onUsed()
                dismiss()
            case .edit:
                try coordinator.beginBenchmark(plan, today: today, resolution: resolution)
                editor = true
            }
        } catch CaptureError.existingDraft {
            failure = "请先完成或放弃今日页中的录入草稿。"
        } catch { failure = "经典课表暂未载入，请重试。" }
    }
}
