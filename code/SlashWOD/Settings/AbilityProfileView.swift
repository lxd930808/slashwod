import SlashWODCore
import SlashWODUI
import SwiftUI

struct AbilityProfileView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    @Environment(\.colorScheme) private var scheme
    @State private var category = "力量"
    @State private var failure: String?
    @State private var showingDescription = false
    @State private var showingCustomMovement = false
    @State private var editingSkill: SkillRoute?
    private var contents: LocalData { services.repository.snapshot().contents }
    private var movements: [CatalogMovement] {
        let profile = contents.abilities
        let ids = Set(profile.records.map { $0.movement.id } + profile.selections.map { $0.key.movement }
            + profile.customMovements.map(\.id))
        return catalog.movements.filter { ids.contains($0.id) }
    }
    private var gymnasticMovements: [CatalogMovement] {
        let featured = ["CF-065", "CF-071", "CF-105"].compactMap { catalog.movement(sourceNumber: $0) }
        return featured + movements.filter {
            $0.capability == .skill(preset: .continuousRepetitions) && $0.recordingRestriction == nil
                && !featured.contains($0)
        }
    }
    var body: some View {
        ReviewPage(topPadding: 4) {
            DesignPageTitle("我的", subtitle: "个人资料与训练能力") {
                NavigationLink { SettingsView(services: services) } label: {
                    Image(systemName: "gearshape")
                }.buttonStyle(V3CircleHeaderButton()).accessibilityLabel("设置")
            }
            athleteCard
            abilityArchive
            Button { showingDescription = true } label: {
                ReviewCard {
                    HStack(spacing: 11) {
                        Image(systemName: "sparkles").font(.title3).foregroundStyle(SlashWODColor.accent.color(for: scheme))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("用一句话描述你的能力").font(.system(.body, weight: .semibold))
                            Text("识别结果需你核对确认后才写入档案").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.buttonStyle(.plain)
            AdaptiveRow {
                Text("重量显示单位").font(.subheadline.weight(.semibold))
                Spacer()
                Picker("重量显示单位", selection: Binding(get: { contents.displayPreferences.weightUnit }, set: {
                    do { try services.settings.setWeightUnit($0); failure = nil }
                    catch { failure = "显示单位未能保存，请重试。" }
                })) { Text("kg").tag(WeightUnit.kg); Text("lb").tag(WeightUnit.lb) }
                    .pickerStyle(.segmented).frame(width: 116)
            }
            PlateCalculatorView(profile: contents.abilities, catalog: catalog, preferences: contents.displayPreferences)
            ReviewCard {
                V3SectionTitle("体操技巧 · 四档掌握度")
                ForEach(gymnasticMovements, id: \.id) { movement in
                    skillRow(movement)
                }
            }
            if let failure { ReviewNotice(failure) }
        }.navigationTitle("我的").toolbar(.hidden, for: .navigationBar)
            .fullScreenCover(isPresented: $showingDescription) {
                NavigationStack { AbilityDescriptionView(services: services, catalog: catalog, enteredOn: enteredOn) }
            }
            .sheet(isPresented: $showingCustomMovement) {
                CustomMovementFormSheet(weightUnit: contents.displayPreferences.weightUnit) { chinese, english, aliases, capability, best in
                    try saveAbilities(expecting: contents.abilities) {
                        try $0.createCustomMovement(chineseName: chinese, englishName: english, aliases: aliases,
                            capability: capability, initialBest: best, enteredOn: enteredOn)
                    }
                }
            }
            .sheet(item: $editingSkill) { route in
                AbilityCandidateForm(movement: route.movement, enteredOn: enteredOn, initialSkill: route.current,
                    requireSkillTier: true, submitTitle: "保存掌握度") { performance, date in
                    if date == nil, let current = route.current, performance == .skill(current) { return }
                    try saveAbilities(expecting: route.original) { editor in
                        let review = try editor.review(movementID: route.movement.id, performance: performance,
                            performedOn: date, enteredOn: enteredOn)
                        try editor.confirm(review, makeCurrent: true)
                    }
                }
            }
    }
    private var athleteCard: some View {
        let count = contents.abilities.selections.filter {
            if case .selected = $0.current { return true }
            return false
        }.count
        return NavigationLink { ProfileInfoView(services: services) } label: {
            V3HeroCard {
                HStack {
                    Text(">> ATHLETE").font(.subheadline.bold().monospaced()).tracking(1)
                    Spacer()
                    SlashBrandMark()
                }.foregroundStyle(SlashWODColor.heroAccent.color(for: scheme))
                Text(contents.personalProfile.nickname ?? "训练伙伴")
                    .font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
                Text(profileSummary).font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Text("\(count) 项能力 · 编辑资料")
                    Image(systemName: "chevron.right")
                }.font(.subheadline.bold()).foregroundStyle(SlashWODColor.heroAccent.color(for: scheme))
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { _ in Rectangle().frame(width: 9, height: 92) }
                }
                .rotationEffect(.degrees(21)).offset(x: -8, y: 24)
                .foregroundStyle(SlashWODColor.heroAccent.color(for: scheme).opacity(0.12))
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .multilineTextAlignment(.leading)
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var abilityArchive: some View {
        AdaptiveRow {
            V3SectionTitle("能力档案")
            Spacer(minLength: 0)
            Button { showingCustomMovement = true } label: {
                HStack { Text("自建动作"); Image(systemName: "chevron.right") }.font(.subheadline.bold())
            }
        }
        Picker("能力分类", selection: $category) {
            ForEach(["力量", "体操", "有氧"], id: \.self) { Text($0).tag($0) }
        }.pickerStyle(.segmented)
        let items = movements.filter { categoryName($0) == category }
        ReviewCard {
            if items.isEmpty {
                Text("还没有\(category)记录").font(.headline)
                Text("添加能力记录后，可在这里查看当前值和历史成绩。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(items, id: \.id) { movement in
                if movement.id != items.first?.id { Divider() }
                abilityRow(movement)
            }
        }
        NavigationLink {
            ManualAbilityView(services: services, catalog: catalog, enteredOn: enteredOn)
        } label: {
            Label("添加能力记录", systemImage: "plus").font(.body.bold())
                .padding(12).frame(maxWidth: .infinity, minHeight: 54)
                .foregroundStyle(SlashWODColor.heroTextPrimary.color(for: scheme))
                .background(SlashWODColor.heroSurface.color(for: scheme), in: RoundedRectangle(cornerRadius: 17))
        }.buttonStyle(.plain)
    }

    private func abilityRow(_ movement: CatalogMovement) -> some View {
        let history = contents.abilities.records.filter { $0.movement.id == movement.id }
        let targets = history.map(\.key.target).reduce(into: [AbilityTarget]()) {
            if !$0.contains($1) { $0.append($1) }
        }
        let metrics = targets.map { $0.profileLabel }.joined(separator: " / ")
        return NavigationLink {
            AbilityMaintenanceView(services: services, catalog: catalog, enteredOn: enteredOn, movementID: movement.id)
        } label: {
            AdaptiveRow(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(movement.chineseName).font(.body.bold())
                    Text([movement.isCustom ? "自建动作" : "", metrics, "\(history.count) 条记录"]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                HStack {
                    Text(summary(movement)).font(.subheadline.bold())
                        .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(minHeight: 44).multilineTextAlignment(.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func skillRow(_ movement: CatalogMovement) -> some View {
        let original = contents.abilities
        let current = currentSkill(for: movement.id, in: original)
        return HStack(spacing: 8) {
            Button {
                editingSkill = SkillRoute(movement: movement, original: original, current: current)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(movement.chineseName).font(.subheadline.bold())
                        .foregroundStyle(SlashWODColor.textPrimary.color(for: scheme))
                    Text(current.map { ReviewText.performance(.skill($0)) } ?? "未设置掌握度")
                        .font(.footnote)
                        .foregroundStyle((current?.tier == nil ? SlashWODColor.textSecondary : .accent).color(for: scheme))
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("编辑体操掌握度")
            NavigationLink {
                AbilityMaintenanceView(services: services, catalog: catalog, enteredOn: enteredOn, movementID: movement.id)
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(movement.chineseName)能力历史")
        }
    }
    private func currentSkill(for movement: MovementID, in profile: AbilityProfile) -> SkillPerformance? {
        let key = AbilityKey(movement: movement, target: .skill)
        guard case .selected(let id) = profile.selections.first(where: { $0.key == key })?.current,
              case .skill(let performance) = profile.records.first(where: { $0.id == id })?.performance else { return nil }
        return performance
    }
    private func saveAbilities(expecting original: AbilityProfile, edit: (inout AbilityProfileEditor) throws -> Void) throws {
        let updated = try AbilityMaintenance(repository: services.repository, catalog: catalog).save(expecting: original, edit: edit)
        services.coordinator.advice.abilitiesConfirmed(updated)
        services.coordinator.refreshConfirmedEffects()
    }
    private var profileSummary: String {
        let p = contents.personalProfile
        var values: [String] = []
        if let sex = p.sex { values.append(sex == .male ? "男" : "女") }
        if let birth = p.birthMonth { values.append(String(format: "%d.%02d", birth.year, birth.month)) }
        if let height = p.height { values.append("\(ReviewText.decimal(height.centimetres)) cm") }
        if let weight = p.bodyWeight, let display = try? WeightDisplay.display(weight, preferences: contents.displayPreferences) {
            values.append("\(ReviewText.decimal(display.value)) \(display.unit.rawValue)")
        }
        return values.isEmpty ? "个人资料 · 可选填写" : values.joined(separator: " · ")
    }
    private func categoryName(_ movement: CatalogMovement) -> String {
        switch movement.capability { case .strength: "力量"; case .skill: "体操"; case .aerobic: "有氧" }
    }
    private func summary(_ movement: CatalogMovement) -> String {
        let ids = contents.abilities.selections.compactMap { selection -> AbilityRecordID? in
            guard selection.key.movement == movement.id, case .selected(let id) = selection.current else { return nil }
            return id
        }
        let records = contents.abilities.records.filter { ids.contains($0.id) }
        if records.isEmpty { return "未设置" }
        return records.map { record in
            guard case .strength(let strength) = record.performance else { return ReviewText.performance(record.performance) }
            let weight: Weight
            let suffix: String
            switch strength {
            case .oneRepMax(let value): weight = value; suffix = " 单次"
            case .repetitions(let value, let count): weight = value; suffix = " × \(count.value)"
            }
            guard let shown = try? WeightDisplay.display(weight, preferences: contents.displayPreferences) else { return "暂无数据" }
            return "\(ReviewText.decimal(shown.value)) \(shown.unit.rawValue)\(suffix)"
        }.joined(separator: " · ")
    }
    private struct SkillRoute: Identifiable {
        var id: MovementID { movement.id }
        let movement: CatalogMovement
        let original: AbilityProfile
        let current: SkillPerformance?
    }
}
