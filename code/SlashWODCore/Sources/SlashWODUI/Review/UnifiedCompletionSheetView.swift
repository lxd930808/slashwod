import SlashWODCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

public struct UnifiedCompletionSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.strengthLogAI) private var strengthAI
    @Environment(\.completionAbilitiesDidChange) private var abilitiesDidChange
    @State private var record: TrainingRecord
    @State private var prefill: StrengthLogPrefillCoordinator
    @State private var strengthIncluded: Bool
    @State private var strengthNote: String
    @State private var wodNote: String
    @State private var conditioningNote: String
    @State private var score: WODScoreDraft?
    @State private var scoreIncluded: Bool
    @State private var rpe: Int?
    @State private var syncAbilities = false
    @State private var issue: String?
    @State private var celebration: CompletionSaveResult?
    #if os(iOS)
    @State private var bindingCourse = false
    #endif
    private let repository: any TrainingReviewRepository
    private let catalog: MovementCatalog
    private let calendar: Calendar
    private let gateway: (any AIGateway)?
    private let coordinator: UnifiedCompletionCoordinator

    public init(record: TrainingRecord, repository: any TrainingReviewRepository, catalog: MovementCatalog,
                calendar: Calendar, gateway: (any AIGateway)? = nil) {
        self.repository = repository
        self.catalog = catalog
        self.calendar = calendar
        self.gateway = gateway
        coordinator = UnifiedCompletionCoordinator(repository: repository, catalog: catalog, calendar: calendar)
        let prefill = StrengthLogPrefillCoordinator(record: record, profile: repository.snapshot().contents.abilities,
            catalog: catalog, gateway: gateway)
        let score = Self.initialScore(record)
        _record = State(initialValue: record)
        _prefill = State(initialValue: prefill)
        _strengthIncluded = State(initialValue: record.strengthLog != nil)
        _strengthNote = State(initialValue: record.notes.strengthAndSkill ?? "")
        _wodNote = State(initialValue: record.notes.wod ?? "")
        _conditioningNote = State(initialValue: record.notes.conditioning ?? "")
        _score = State(initialValue: score)
        _scoreIncluded = State(initialValue: record.wodScore != nil)
        _rpe = State(initialValue: record.completionRPE ?? record.wodScore?.rpe)
    }

    public var body: some View {
        NavigationStack {
            if let celebration {
                PRCelebrationModalView(highlights: celebration.newHighlights,
                    synced: celebration.updatedAbilities,
                    onSync: {
                        let updated = try coordinator.syncHighlights(for: celebration.record)
                        if updated { abilitiesDidChange?() }
                        return updated
                    }, onDone: { dismiss() })
                    .environment(\.completionAbilitiesDidChange, nil)
            } else {
                ReviewPage {
                    #if os(iOS)
                    if record.isFreeWorkout {
                        Button("补绑课表并对齐分段", systemImage: "link") { bindingCourse = true }
                        .buttonStyle(DesignButtonStyle(primary: false))
                    }
                    #endif
                    if record.hasStrengthAndSkillSegment || record.strengthLog != nil { strengthCard }
                    if score != nil { scoreCard }
                    effortCard
                    notesCard
                    if record.hasStrengthAndSkillSegment {
                        Toggle("同步更新突破动作至个人能力档案", isOn: $syncAbilities)
                            .padding(14).background(color(.card), in: RoundedRectangle(cornerRadius: 16))
                    }
                    if let issue { ReviewNotice(issue) }
                }
                .safeAreaInset(edge: .bottom) {
                    Button("保存复盘", action: save)
                        .buttonStyle(DesignButtonStyle())
                        .padding(.horizontal, 20).padding(.vertical, 8)
                        .background(color(.background))
                }
                .navigationTitle("记录实际完成")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(isPresented: $bindingCourse) {
                    FreeWorkoutBindView(record: record, repository: repository, calendar: calendar, onBound: applyBinding)
                }
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("稍后填写") { dismiss() } }
                    #if os(iOS)
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("收起键盘") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                    }
                    #endif
                }
                .task(id: strengthIncluded) {
                    if strengthIncluded, record.hasStrengthAndSkillSegment, let settings = strengthAI?.settings {
                        prefill.appear(authorized: StrengthLogAIStatus.authorized(settings))
                    }
                }
            }
        }
        .onDisappear { prefill.cancel() }
    }

    private var strengthCard: some View {
        ReviewCard {
            Text("力量核对").font(.headline)
            Toggle("记录组数、次数与重量", isOn: $strengthIncluded)
            if strengthIncluded {
                if let settings = strengthAI?.settings, prefill.eligible || !strengthNote.isEmpty {
                    StrengthLogAIStatus(prefill: prefill, settings: settings, draftNotes: normalized(strengthNote))
                }
                ForEach($prefill.rows) { $row in
                    ReviewCard(background: .fieldBackground) {
                        Picker("动作", selection: $row.movement) {
                            Text("选择动作").tag(MovementID?.none)
                            ForEach(catalog.movements.filter { $0.capability == .strength && !$0.isCustom }, id: \.id) {
                                Text($0.chineseName).tag(Optional($0.id))
                            }
                        }.frame(minHeight: 44)
                        if let source = row.source { Text(source.label).font(.caption).foregroundStyle(.secondary) }
                        HStack(alignment: .top, spacing: 8) {
                            CompletionNumberField("组数", value: $row.sets)
                            CompletionNumberField("次数", value: $row.repetitions)
                            CompletionNumberField("重量", value: $row.amount, decimal: true)
                        }
                        Picker("重量单位", selection: $row.unit) {
                            Text("待确认").tag(WeightUnit?.none)
                            Text("kg").tag(Optional(WeightUnit.kg))
                            Text("lb").tag(Optional(WeightUnit.lb))
                        }.completionPickerStyle()
                        if let notice = row.notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                        Button("移除此组", role: .destructive) { prefill.rows.removeAll { $0.id == row.id } }
                    }
                }
                Button("添加力量组", systemImage: "plus") {
                    prefill.rows.append(.init(unit: record.startSnapshot.content.strengthAndSkill.defaultWeightUnit))
                }
            }
        }
    }

    private var scoreCard: some View {
        ReviewCard {
            Text("WOD 成绩").font(.headline)
            Toggle("记录结构化成绩", isOn: $scoreIncluded)
            if scoreIncluded, let draft = Binding($score) {
                if record.wodStagesForReview.count > 1 {
                    Picker("计分阶段", selection: Binding(get: { draft.wrappedValue.stage.id }, set: { id in
                        if let stage = record.wodStagesForReview.first(where: { $0.id == id }) {
                            score = WODScoreDraft(record: record, stage: stage)
                        }
                    })) {
                        ForEach(record.wodStagesForReview) { Text($0.title).tag($0.id) }
                    }
                }
                CompletionWODScoreForm(draft: draft)
            }
        }
    }

    private var effortCard: some View {
        ReviewCard {
            Text("体感吃力程度 · RPE").font(.headline)
            HStack(spacing: 6) {
                ForEach(7...10, id: \.self) { value in
                    Button { rpe = rpe == value ? nil : value } label: {
                        Text(value.formatted()).font(.body.bold())
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(color(rpe == value ? .background : .textPrimary))
                            .background(color(rpe == value ? .textPrimary : .fieldBackground), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("RPE \(value)")
                    .accessibilityAddTraits(rpe == value ? .isSelected : [])
                }
            }
        }
    }

    private var notesCard: some View {
        ReviewCard {
            Text("训练备注").font(.headline)
            if record.hasStrengthAndSkillSegment || !strengthNote.isEmpty {
                noteField("力量／技巧", text: $strengthNote)
            }
            if !record.wodStagesForReview.isEmpty || !wodNote.isEmpty {
                noteField("WOD", text: $wodNote)
            }
            if record.isFreeWorkout || !conditioningNote.isEmpty
                || record.segments.contains(where: { $0.kind == .active && $0.part == .conditioning })
                || (!record.hasStrengthAndSkillSegment && record.wodStagesForReview.isEmpty) {
                noteField(record.isFreeWorkout ? "自由训练" : "体能／其他", text: $conditioningNote)
            }
        }
    }

    private func noteField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text, axis: .vertical)
            .lineLimit(2...5).padding(10)
            .background(color(.fieldBackground), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(title)
    }

    private func save() {
        let entries: [StrengthLogEntry]
        let wodScore: WODScore?
        do {
            entries = strengthIncluded ? try prefill.rows.map { try $0.entry() } : []
        } catch {
            issue = "请核对每组的动作、组数、次数、重量与单位。"
            return
        }
        do {
            wodScore = if let score { scoreIncluded ? try score.score(rpe: rpe) : nil } else { record.wodScore }
        } catch {
            issue = "请核对 WOD 的 Rx／Scaled 档位与成绩，或关闭本次成绩录入。"
            return
        }
        let notes = TrainingNotes(strengthAndSkill: normalized(strengthNote), wod: normalized(wodNote),
                                  conditioning: normalized(conditioningNote))
        do {
            let result = try coordinator.save(record: record, notes: notes, entries: entries, wodScore: wodScore,
                rpe: rpe, syncAbilities: syncAbilities)
            prefill.cancel()
            if result.updatedAbilities { abilitiesDidChange?() }
            if result.newHighlights.isEmpty { dismiss() }
            else { celebration = result }
        } catch PersistenceError.concurrentModification {
            issue = "本次训练已更新，请重新打开复盘。"
        } catch {
            issue = "复盘未能保存，请重试。"
        }
    }

    private func applyBinding(_ bound: TrainingRecord) {
        prefill.cancel()
        record = bound
        prefill = StrengthLogPrefillCoordinator(record: bound, profile: repository.snapshot().contents.abilities,
            catalog: catalog, gateway: gateway)
        strengthIncluded = bound.strengthLog != nil
        score = Self.initialScore(bound)
        scoreIncluded = bound.wodScore != nil
        issue = nil
    }

    private static func initialScore(_ record: TrainingRecord) -> WODScoreDraft? {
        let firstMeasured = record.wodStagesForReview.first { stage in
            record.segments.contains { $0.kind == .active && $0.stageID == stage.id }
        }
        let stage = record.wodScore.flatMap { record.scoredWODStage(for: $0) } ?? firstMeasured ?? record.wodStagesForReview.first
        return stage.map { WODScoreDraft(record: record, stage: $0) }
    }

    private func normalized(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func color(_ token: SlashWODColor) -> Color { token.color(for: scheme) }
}

private struct CompletionWODScoreForm: View {
    @Binding var draft: WODScoreDraft

    var body: some View {
        if draft.inferredFormat == nil {
            Picker("赛制", selection: $draft.format) {
                ForEach(WODScoreDraft.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.completionPickerStyle()
        } else {
            Text(draft.format.rawValue).font(.subheadline.bold())
        }
        Picker("完成档位", selection: $draft.scaling) {
            Text("选择档位").tag(WorkoutScaling?.none)
            ForEach(WorkoutScaling.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
        }.completionPickerStyle()
        switch draft.format {
        case .amrap:
            HStack(alignment: .top, spacing: 10) {
                CompletionNumberField("完成整轮", value: $draft.rounds, step: true)
                CompletionNumberField("额外次数", value: $draft.extraReps, step: true)
            }
        case .forTime:
            Picker("完赛状态", selection: $draft.capped) {
                Text("按时完赛").tag(false)
                Text("被 Cap 关门").tag(true)
            }.completionPickerStyle()
            if draft.capped { cappedFields }
            else {
                timeFields(minutes: $draft.minutes, seconds: $draft.seconds)
                Text("可参考实测净用时，请核对完赛状态与成绩。").font(.footnote).foregroundStyle(.secondary)
            }
        case .emom:
            if draft.recordedRounds > 0 {
                Text("实测有 \(draft.recordedRounds) 次打点，请填写按时完成的轮数。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 10) {
                CompletionNumberField("按时完成轮数", value: $draft.rounds, step: true)
                if let total = draft.lockedEMOMTotal {
                    LabeledContent("计划轮数", value: total.formatted()).font(.subheadline)
                } else {
                    CompletionNumberField("计划轮数", value: $draft.emomTotal)
                }
            }
            CompletionNumberField("尾轮成功最重负荷（kg，可选）", value: $draft.peakWeight, decimal: true)
        }
    }

    private var cappedFields: some View {
        Group {
            if let seconds = draft.lockedCapSeconds {
                Label("课表关门时间 \(seconds / 60):\(String(format: "%02d", seconds % 60))", systemImage: "lock")
                    .font(.subheadline.bold())
            } else {
                Text("关门时间").font(.subheadline.bold())
                timeFields(minutes: $draft.capMinutes, seconds: $draft.capRemainder)
            }
            Picker("次数填写方式", selection: $draft.capEntry) {
                ForEach(WODScoreDraft.CapEntry.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.completionPickerStyle()
            if draft.capEntry == .completed {
                CompletionNumberField("已完成总次数", value: $draft.completedReps)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    CompletionNumberField("课表总次数", value: $draft.totalReps)
                    CompletionNumberField("离完赛还差几次", value: $draft.remainingReps)
                }
            }
        }
    }

    private func timeFields(minutes: Binding<String>, seconds: Binding<String>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            CompletionNumberField("分钟", value: minutes)
            CompletionNumberField("秒（0–59）", value: seconds)
        }
    }
}

private struct CompletionNumberField: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    @Binding var value: String
    let decimal: Bool
    let step: Bool

    init(_ title: String, value: Binding<String>, decimal: Bool = false, step: Bool = false) {
        self.title = title
        _value = value
        self.decimal = decimal
        self.step = step
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("—", text: $value)
                #if os(iOS)
                .keyboardType(decimal ? .decimalPad : .numberPad)
                #endif
                .font(.title3.bold()).padding(.horizontal, 10).frame(minHeight: 44)
                .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel(title)
            if step {
                Stepper(title, onIncrement: { adjust(1) }, onDecrement: { adjust(-1) })
                    .labelsHidden().accessibilityLabel(title)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func adjust(_ delta: Int) {
        let number = max(0, Int(value) ?? 0)
        let (next, overflow) = number.addingReportingOverflow(delta)
        if !overflow { value = String(max(0, next)) }
    }
}


private extension View {
    @ViewBuilder func completionPickerStyle() -> some View {
        #if os(watchOS)
        self
        #else
        pickerStyle(.segmented)
        #endif
    }
}
