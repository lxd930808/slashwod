#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

/// 描述与补记共用核对页；只有底部确认按钮调用保存闭包。
public struct AbilityTextReviewView: View {
    private let sources: [AbilityTextSource]
    private let catalog: MovementCatalog
    private let original: AbilityProfile
    private let enteredOn: CalendarDay
    private let fromNotes: Bool
    private let usedAI: Bool
    private let omittedCount: Int
    private let save: (AbilityProfile) throws -> Void
    private let skip: () -> Void
    @State private var drafts: [AbilityTextDraft]
    @State private var editing: DraftRoute?
    @State private var choosing: DraftRoute?
    @State private var failure: String?
    @Environment(\.colorScheme) private var scheme

    public init(sources: [AbilityTextSource], candidates: [AbilityTextCandidate], catalog: MovementCatalog,
                original: AbilityProfile, enteredOn: CalendarDay, fromNotes: Bool = false, usedAI: Bool = false, omittedCount: Int = 0,
                save: @escaping (AbilityProfile) throws -> Void, skip: @escaping () -> Void) {
        self.sources = sources; self.catalog = catalog; self.original = original; self.enteredOn = enteredOn
        self.usedAI = usedAI; self.omittedCount = omittedCount; self.fromNotes = fromNotes; self.save = save; self.skip = skip
        _drafts = State(initialValue: AbilityTextReview.resolvingCurrentConflicts(drafts: candidates.map { candidate in
            var draft = AbilityTextDraft(candidate: candidate)
            draft.selected = !fromNotes || (try? draft.review(catalog: catalog, enteredOn: enteredOn)) != nil
            return draft
        }, catalog: catalog, enteredOn: enteredOn))
    }
    private var selectedCount: Int { drafts.filter(\.selected).count }
    private var incompleteCount: Int {
        drafts.filter { $0.selected && (try? $0.review(catalog: catalog, enteredOn: enteredOn)) == nil }.count
    }
    public var body: some View {
        ReviewPage(topPadding: 6) {
            if fromNotes {
                Text(usedAI ? "补记已保存。以下是DeepSeek AI 提取的候选项目，可能有遗漏或错误，核对确认前不会写入档案。" : "补记已保存。以下是在设备本地从补记提取的候选项目，确认前不会写入档案。").font(.subheadline).foregroundStyle(.secondary)
            }
            ReviewCard {
                Text(fromNotes ? "本次选中的补记原文" : "你输入的描述").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(sources, id: \.id) { Text("「\($0.text)」").font(.subheadline) }
            }
            if omittedCount > 0 { ReviewNotice("另有 \(omittedCount) 项 AI 未能可靠识别，已略去，可在下方手动补充。") }
            if drafts.isEmpty { ReviewNotice("未提取到能力项目。可返回修改描述，或在下方手动补充。") }
            ForEach($drafts) { $draft in
                candidateCard($draft)
            }
            Button {
                let candidate = AbilityTextCandidate(sourceID: "manual", quote: "手动补充", movementIDs: [], fields: .init())
                drafts.append(AbilityTextDraft(candidate: candidate, selected: true))
                choosing = DraftRoute(id: candidate.id)
            } label: { Label("补充能力项目", systemImage: "plus") }.frame(minHeight: 44)
            Text(fromNotes ? "之后修改补记不会再改变能力档案；误录请到能力档案单独更正。" : "请逐项核对动作、单位和日期。普通完成记录不会标记为极限。")
                .font(.caption).foregroundStyle(.secondary)
            if let failure { ReviewNotice(failure) }
        }
        .onChange(of: drafts) { _, value in
            let resolved = AbilityTextReview.resolvingCurrentConflicts(drafts: value, catalog: catalog, enteredOn: enteredOn)
            if resolved != value { drafts = resolved }
        }
        .navigationTitle(fromNotes ? "核对要更新的能力" : "核对识别结果")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button(fromNotes ? "确认更新 \(selectedCount) 项能力" : "确认写入能力档案") { confirm() }
                    .buttonStyle(DesignButtonStyle()).disabled(selectedCount == 0 || incompleteCount > 0)
                if incompleteCount > 0 { Text("还有 \(incompleteCount) 项需要补齐动作或指标").font(.caption).foregroundStyle(.secondary) }
                if fromNotes { Button("暂不更新", action: skip).buttonStyle(DesignButtonStyle(primary: false)) }
            }.padding(.horizontal, 20).padding(.vertical, 10).background(SlashWODColor.background.color(for: scheme))
        }
        .sheet(item: $choosing) { route in
            NavigationStack {
                MovementSelectionView(catalog: catalog) { movement in
                    guard let index = drafts.firstIndex(where: { $0.id == route.id }) else { return }
                    if drafts[index].movementID != movement.id { drafts[index].fields = .init() }
                    drafts[index].movementID = movement.id
                    choosing = nil
                }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { choosing = nil } } }
            }
        }
        .sheet(item: $editing) { route in
            if let index = drafts.firstIndex(where: { $0.id == route.id }),
               let movementID = drafts[index].movementID, let movement = catalog.movement(id: movementID) {
                AbilityCandidateForm(movement: movement, enteredOn: enteredOn, prefill: drafts[index].fields) { performance, date in
                    let review = try AbilityProfileEditor(catalog: catalog).review(movementID: movement.id, performance: performance, performedOn: date, enteredOn: enteredOn)
                    drafts[index].fields = AbilityFormPrefill(record: review.record)
                }
            }
        }
    }
    @ViewBuilder private func candidateCard(_ binding: Binding<AbilityTextDraft>) -> some View {
        let draft = binding.wrappedValue
        let movement = draft.movementID.flatMap { catalog.movement(id: $0) }
        let review = try? draft.review(catalog: catalog, enteredOn: enteredOn)
        ReviewCard {
            HStack(spacing: 8) {
                Button { binding.wrappedValue.selected.toggle() } label: {
                    Image(systemName: draft.selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel("选择\(movement?.chineseName ?? "待确认项目")")
                    .accessibilityValue(draft.selected ? "已选择" : "未选择")
                Text(movement?.chineseName ?? "动作待确认").font(.headline)
                Spacer(minLength: 0)
                if review == nil { Text("待补充").font(.caption.bold()).foregroundStyle(SlashWODColor.accent.color(for: scheme)) }
            }
            if usedAI || fromNotes || movement == nil { Text("「\(draft.quote)」").font(.subheadline).foregroundStyle(.secondary) }
            if let movement {
                AbilityInlineFields(movement: movement, fields: binding.fields).id("\(draft.id)-\(movement.id.rawValue)")
                if let review, fromNotes || draft.makeCurrent {
                    if let current = try? AbilityProfileEditor(profile: original, catalog: catalog).currentRecord(for: review.record.key) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(draft.makeCurrent ? "当前能力将从" : "当前能力（保留不变）").font(.caption.bold()).foregroundStyle(.secondary)
                            Text(draft.makeCurrent ? "\(ReviewText.performance(current.performance)) → \(ReviewText.performance(review.record.performance))" : ReviewText.performance(current.performance)).font(.subheadline)
                            Text("旧值与日期保留在能力历史中。").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(SlashWODColor.background.color(for: scheme), in: RoundedRectangle(cornerRadius: 13))
                    } else { Text(ReviewText.performance(review.record.performance)).font(.subheadline) }
                }
                if let day = draft.fields.performedOn { Text("完成日期：\(ReviewText.day(day))").font(.caption) }
                HStack {
                    Menu(draft.makeCurrent ? "设为当前能力" : "仅保存历史") {
                        Button("仅保存历史，保留当前能力") { binding.wrappedValue.makeCurrent = false }
                        Button("同时设为当前能力") {
                            binding.wrappedValue.makeCurrent = true
                            drafts = AbilityTextReview.resolvingCurrentConflicts(drafts: drafts, catalog: catalog,
                                enteredOn: enteredOn, preferredID: draft.id)
                        }
                        Button("改选动作") { choosing = DraftRoute(id: draft.id) }
                    }
                    Spacer()
                    Button("更多指标与日期") { editing = DraftRoute(id: draft.id) }
                }.font(.footnote).frame(minHeight: 44)
            } else {
                Text("请选择准确的动作变式，再填写指标。").font(.footnote)
                Button("选择动作") { choosing = DraftRoute(id: draft.id) }.frame(minHeight: 44)
            }
        }
    }
    private func confirm() {
        do {
            let profile = try AbilityTextReview.confirmedProfile(drafts: drafts, original: original, catalog: catalog, enteredOn: enteredOn)
            try save(profile)
        } catch { failure = "未能写入。请核对指标。若档案已变化，请返回重新核对。当前输入仍保留。" }
    }
}
private struct DraftRoute: Identifiable { let id: UUID }

private struct AbilityInlineFields: View {
    let movement: CatalogMovement
    @Environment(\.colorScheme) private var scheme
    @Binding var fields: AbilityFormPrefill
    @State private var amount: String
    @State private var repetitions: String
    init(movement: CatalogMovement, fields: Binding<AbilityFormPrefill>) {
        self.movement = movement; _fields = fields
        _amount = State(initialValue: fields.wrappedValue.amount.map(ReviewText.decimal) ?? "")
        _repetitions = State(initialValue: fields.wrappedValue.repetitions.map(String.init) ?? "")
    }
    var body: some View {
        Group {
            switch movement.capability {
            case .strength:
                AdaptiveRow(spacing: 10) {
                    field("重量", text: $amount)
                    field("连续次数", text: $repetitions)
                }
                Text("单位（必选）").font(.caption.bold()).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(WeightUnit.allCases, id: \.self) { unit in
                        Button { fields.weightUnit = unit } label: {
                            Text(unit.rawValue).font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 12))
                                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder((fields.weightUnit == unit ? SlashWODColor.accent : fields.weightUnit == nil ? .attention : .border).color(for: scheme), lineWidth: fields.weightUnit == unit ? 2 : 1) }
                        }.buttonStyle(.plain).accessibilityValue(fields.weightUnit == unit ? "已选择" : "未选择")
                    }
                }
                if fields.weightUnit == nil { Text("请选择单位").font(.caption).foregroundStyle(SlashWODColor.attention.color(for: scheme)) }
            case .skill(let preset):
                Picker("掌握情况", selection: Binding(get: { fields.mastery ?? .unknown }, set: { fields.mastery = $0 == .unknown ? nil : $0 })) {
                    Text("未知").tag(SkillMastery.unknown)
                    Text("不会").tag(SkillMastery.cannot); Text("会").tag(SkillMastery.can)
                }.pickerStyle(.segmented).frame(minHeight: 44)
                if preset == .continuousRepetitions { field("连续次数（可留空）", text: $repetitions) }
            case .aerobic:
                Text("通过“更多指标与日期”核对距离、用时或器械 cal。").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: amount) { _, value in fields.amount = validDecimal(value) }
        .onChange(of: repetitions) { _, value in fields.repetitions = Int(value) }
        .onChange(of: fields.amount) { _, value in if validDecimal(amount) != value { amount = value.map(ReviewText.decimal) ?? "" } }
        .onChange(of: fields.repetitions) { _, value in if Int(repetitions) != value { repetitions = value.map(String.init) ?? "" } }
    }
    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextField(title, text: text).textFieldStyle(.plain).font(.body.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 44)
                .background(SlashWODColor.fieldBackground.color(for: scheme), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(SlashWODColor.border.color(for: scheme)) }.accessibilityLabel(title)
        }.frame(maxWidth: .infinity)
    }
    private func validDecimal(_ value: String) -> Decimal? {
        guard value.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }
}
#endif
