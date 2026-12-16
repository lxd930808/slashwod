import SlashWODCore
import SlashWODUI
import SwiftUI

struct AbilityProfileView: View {
    let services: CaptureServices
    let catalog: MovementCatalog
    let enteredOn: CalendarDay
    @Environment(\.colorScheme) private var scheme
    @State private var category = MovementBrowseCategory.strength
    @State private var failure: String?
    @State private var showingDescription = false
    @State private var showingCustomMovement = false
    @State private var adding = false
    @State private var query = ""
    private var contents: LocalData { services.repository.snapshot().contents }
    private var movements: [CatalogMovement] {
        let profile = contents.abilities
        let ids = Set(profile.records.map { $0.movement.id } + profile.selections.map { $0.key.movement }
            + profile.customMovements.map(\.id))
        let featured = ["CF-065", "CF-071", "CF-105"].compactMap { catalog.movement(sourceNumber: $0)?.id }
        return catalog.search(query).filter {
            category.includes($0) && (ids.contains($0.id) || (featured.contains($0.id) && $0.recordingRestriction == nil))
        }
    }
    private var categoryTitle: String { category == .skill ? "体操" : category.rawValue }
    var body: some View {
        ReviewPage(topPadding: 4) {
            DesignPageTitle("我的") {
                NavigationLink { SettingsView(services: services) } label: {
                    Image(systemName: "gearshape")
                }.buttonStyle(V3CircleHeaderButton()).accessibilityLabel("设置")
            }
            athleteCard
            abilityArchive
            V3SectionTitle("训练工具")
            ReviewCard {
                if category == .strength {
                    NavigationLink {
                        PlateCalculatorView(profile: contents.abilities, catalog: catalog, preferences: contents.displayPreferences)
                            .navigationTitle("配重助手").navigationBarTitleDisplayMode(.inline)
                            .toolbar(.hidden, for: .tabBar)
                    } label: {
                        HStack {
                            Label("配重助手", systemImage: "dumbbell")
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }.frame(minHeight: 44).contentShape(Rectangle())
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
                    Divider()
                }
                DisclosureGroup("自定义动作管理") {
                    ForEach(catalog.movements.filter(\.isCustom), id: \.id) { movement in
                        abilityRow(movement)
                    }
                    Button("创建自定义动作") { showingCustomMovement = true }
                }.frame(minHeight: 44)
            }
            if let failure { ReviewNotice(failure) }
        }.navigationTitle("我的").toolbar(.hidden, for: .navigationBar)
            .fullScreenCover(isPresented: $showingDescription) {
                NavigationStack { AbilityDescriptionView(services: services, catalog: catalog, enteredOn: enteredOn) }
            }
            .sheet(isPresented: $showingCustomMovement) {
                CustomMovementFormSheet(weightUnit: contents.displayPreferences.weightUnit, category: category) { chinese, english, aliases, capability, best in
                    try saveAbilities(expecting: contents.abilities) {
                        try $0.createCustomMovement(chineseName: chinese, englishName: english, aliases: aliases,
                            capability: capability, initialBest: best, enteredOn: enteredOn)
                    }
                }
            }
            .sheet(isPresented: $adding) {
                ManualAbilityView(services: services, catalog: catalog, enteredOn: enteredOn, category: category)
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
                    Text("› ATHLETE").font(.caption.bold().monospaced()).tracking(1)
                    Spacer()
                    Label("编辑资料", systemImage: "pencil").font(.footnote.bold())
                }.foregroundStyle(SlashWODColor.heroAccent.color(for: scheme))
                Text(contents.personalProfile.nickname ?? "训练伙伴")
                    .font(.title.bold()).fixedSize(horizontal: false, vertical: true)
                Text("\(profileSummary)  ·  \(count) 项能力").font(.footnote).foregroundStyle(SlashWODColor.heroTextSecondary.color(for: scheme))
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
            Menu {
                Button("记录新成绩", systemImage: "plus") { adding = true }
                Button("AI 快速录入", systemImage: "sparkles") { showingDescription = true }
                Button("创建自定义动作", systemImage: "square.and.pencil") { showingCustomMovement = true }
            } label: {
                Label("新增", systemImage: "plus").font(.subheadline.bold())
                    .padding(.horizontal, 16).frame(minHeight: 40)
                    .foregroundStyle(SlashWODColor.heroSurface.color(for: scheme))
                    .background(SlashWODColor.heroAccent.color(for: scheme), in: Capsule())
            }.buttonStyle(.plain)
        }
        Picker("能力分类", selection: $category) {
            Text("力量").tag(MovementBrowseCategory.strength)
            Text("体操").tag(MovementBrowseCategory.skill)
            Text("有氧").tag(MovementBrowseCategory.aerobic)
        }.pickerStyle(.segmented).onChange(of: category) { query = "" }
        AdaptiveRow {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索\(categoryTitle)动作", text: $query).autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("清空搜索").buttonStyle(.plain)
                }
            }.padding(.horizontal, 12).frame(minHeight: 44).background(.background, in: RoundedRectangle(cornerRadius: 14))
            Button { showingDescription = true } label: {
                Label("AI 录入", systemImage: "sparkles").font(.subheadline.bold()).fixedSize()
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    .padding(.horizontal, 12).frame(minHeight: 44).background(.background, in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain)
        }
        let items = movements
        ReviewCard {
            if items.isEmpty {
                Text(query.isEmpty ? "还没有\(categoryTitle)记录" : "档案中没有匹配动作").font(.headline)
                Button("从动作库记录新成绩") { adding = true }
            }
            ForEach(items, id: \.id) { movement in
                if movement.id != items.first?.id { Divider() }
                abilityRow(movement)
            }
        }
    }

    private func abilityRow(_ movement: CatalogMovement) -> some View {
        let history = contents.abilities.records.filter { $0.movement.id == movement.id }
        let targets = history.map(\.key.target).reduce(into: [AbilityTarget]()) {
            if !$0.contains($1) { $0.append($1) }
        }
        let metrics = targets.count == 1 ? targets.first?.profileLabel ?? "" : ""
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
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(minHeight: 44).multilineTextAlignment(.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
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
    private func summary(_ movement: CatalogMovement) -> String {
        let ids = contents.abilities.selections.compactMap { selection -> AbilityRecordID? in
            guard selection.key.movement == movement.id, case .selected(let id) = selection.current else { return nil }
            return id
        }
        let records = contents.abilities.records.filter { ids.contains($0.id) }
        if records.isEmpty { return "未设置" }
        return records.map { record in
            if case .skill(let skill) = record.performance, let tier = skill.tier {
                return tier.code + (skill.maxUnbroken.map { " · \($0.value) 次" } ?? "")
            }
            guard case .strength(let strength) = record.performance else { return ReviewText.performance(record.performance) }
            let weight: Weight
            let suffix: String
            switch strength {
            case .oneRepMax(let value): weight = value; suffix = " 1RM"
            case .repetitions(let value, let count): weight = value; suffix = " × \(count.value)"
            }
            guard let shown = try? WeightDisplay.display(weight, preferences: contents.displayPreferences) else { return "暂无数据" }
            return "\(ReviewText.decimal(shown.value))\u{00A0}\(shown.unit.rawValue)\(suffix)"
        }.joined(separator: "\n")
    }
}
