#if os(iOS) || os(macOS)
import SlashWODCore
import SwiftUI

/// 全部输入是待核对值：缺单位不默认填，普通连续完成不自动变为极限。
public struct AbilityCandidateForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let movement: CatalogMovement
    let enteredOn: CalendarDay
    let initial: AbilityRecord?
    let prefill: AbilityFormPrefill?
    let initialSkill: SkillPerformance?
    let requireSkillTier: Bool
    let submitTitle: String
    let chooseMovement: (() -> Void)?
    let add: (AbilityPerformance, CalendarDay?) throws -> Void
    @State private var amount = ""
    @State private var repetitions = ""
    @State private var weightUnit: WeightUnit?
    @State private var distanceUnit: DistanceUnit?
    @State private var seconds = ""
    @State private var mastery = SkillMastery.unknown
    @State private var skillTier: SkillMasteryTier?
    @State private var includeLevel = false
    @State private var oneRepMax = false
    @State private var machineCalories = false
    @State private var machineModel = ""
    @State private var includeDate = false
    @State private var performedDate = Date()
    @State private var failure: String?
    @State private var loadedInitial = false
    public init(movement: CatalogMovement, enteredOn: CalendarDay, initial: AbilityRecord? = nil,
                prefill: AbilityFormPrefill? = nil, initialSkill: SkillPerformance? = nil,
                requireSkillTier: Bool = false, submitTitle: String = "加入核对", chooseMovement: (() -> Void)? = nil,
                add: @escaping (AbilityPerformance, CalendarDay?) throws -> Void) {
        self.movement = movement; self.enteredOn = enteredOn; self.initial = initial
        self.prefill = prefill; self.initialSkill = initialSkill; self.requireSkillTier = requireSkillTier
        self.submitTitle = submitTitle; self.chooseMovement = chooseMovement; self.add = add
    }
    public var body: some View {
        NavigationStack {
            ReviewPage {
                MovementIdentityView(movement)
                if let chooseMovement { Button("纠正动作选择", action: chooseMovement) }
                ReviewCard {
                    switch movement.capability {
                    case .strength:
                        TextField("重量", text: $amount).textFieldStyle(.roundedBorder)
                        Picker("重量单位（必选）", selection: $weightUnit) {
                            Text("请选择单位").tag(Optional<WeightUnit>.none)
                            ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                        .tint((weightUnit == nil ? SlashWODColor.attention : .accent).color(for: scheme))
                        if weightUnit == nil {
                            Text("请选择单位").font(.caption).foregroundStyle(SlashWODColor.attention.color(for: scheme))
                        }
                        TextField("连续完成次数", text: $repetitions).textFieldStyle(.roundedBorder)
                        if Int(repetitions.trimmingCharacters(in: .whitespacesAndNewlines)) == 1 {
                            Toggle("单次最大", isOn: $oneRepMax)
                        }
                    case .skill(preset: .continuousRepetitions):
                        if !requireSkillTier && skillTier == nil {
                            Text("原掌握情况 · \(ReviewText.mastery(mastery))").font(.caption).foregroundStyle(.secondary)
                        }
                        SkillTierEditorView(tier: $skillTier, repetitions: $repetitions)
                    case .skill(let preset):
                        Picker("掌握情况", selection: $mastery) {
                            ForEach(SkillMastery.allCases, id: \.self) { Text(ReviewText.mastery($0)).tag($0) }
                        }
                        if let preset {
                            Toggle("补充可选水平", isOn: $includeLevel)
                            if includeLevel { skillFields(preset) }
                        }
                    case .aerobic(let machine):
                        if machine != nil && machine != .other { Toggle("记录器械 cal 目标", isOn: $machineCalories) }
                        TextField(recordsCalories ? "器械 cal（不是活动热量）" : "距离", text: $amount).textFieldStyle(.roundedBorder)
                        if !recordsCalories { distancePicker }
                        TextField("完成用时（秒）", text: $seconds).textFieldStyle(.roundedBorder)
                        if machine != nil { TextField("器械型号备注（可留空）", text: $machineModel).textFieldStyle(.roundedBorder) }
                    }
                    Toggle("填写完成日期（可选）", isOn: $includeDate)
                    if includeDate { DatePicker("完成日期", selection: $performedDate, displayedComponents: .date) }
                    Text("录入日期：\(ReviewText.day(enteredOn))").font(.caption)
                }
                if let failure { ReviewNotice(failure) }
                Button(submitTitle) { submit() }.buttonStyle(AccessibleButtonStyle(bordered: true)).frame(minHeight: 44)
                    .disabled(missingWeightUnit || (requireSkillTier && movement.capability == .skill(preset: .continuousRepetitions)
                        && skillTier == nil))
            }.navigationTitle("填写能力指标")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .onAppear { if !loadedInitial { loadInitial(); loadedInitial = true } }
        .onChange(of: repetitions) { _, value in
            if Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) != 1 { oneRepMax = false }
        }
    }
    private var missingWeightUnit: Bool {
        if case .strength = movement.capability { return weightUnit == nil }
        return false
    }
    private var recordsCalories: Bool {
        guard case .aerobic(let machine) = movement.capability else { return false }
        return machine == .other || (machine != nil && machineCalories)
    }
    private func loadInitial() {
        guard let initial else {
            if let initialSkill {
                mastery = initialSkill.mastery
                skillTier = initialSkill.tier
                repetitions = initialSkill.maxUnbroken.map { String($0.value) } ?? ""
            } else if let prefill {
                amount = prefill.amount.map(ReviewText.decimal) ?? ""
                repetitions = prefill.repetitions.map(String.init) ?? (prefill.oneRepMax == true ? "1" : "")
                weightUnit = prefill.weightUnit; distanceUnit = prefill.distanceUnit
                seconds = prefill.seconds.map { String($0) } ?? ""
                mastery = prefill.mastery ?? .unknown; oneRepMax = prefill.oneRepMax == true
                machineCalories = prefill.machineCalories == true; machineModel = prefill.machineModel ?? ""
                includeLevel = prefill.amount != nil || prefill.repetitions != nil || prefill.seconds != nil
                if let day = prefill.performedOn,
                   let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: day.year, month: day.month, day: day.day)) {
                    includeDate = true; performedDate = date
                }
            }
            return
        }
        if let day = initial.performedOn,
           let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: day.year, month: day.month, day: day.day)) {
            includeDate = true; performedDate = date
        }
        switch initial.performance {
        case .strength(.repetitions(let weight, let count)):
            amount = ReviewText.decimal(weight.value); weightUnit = weight.unit; repetitions = String(count.value)
        case .strength(.oneRepMax(let weight)):
            amount = ReviewText.decimal(weight.value); weightUnit = weight.unit; repetitions = "1"; oneRepMax = true
        case .skill(let value):
            mastery = value.mastery; skillTier = value.tier; includeLevel = value.level != nil
            if let level = value.level {
                switch level {
                case .continuousRepetitions(let count): repetitions = String(count.value)
                case .continuousDistance(let distance): amount = ReviewText.decimal(distance.value); distanceUnit = distance.unit
                case .duration(let time): seconds = String(time.value)
                case .repetitionsInTime(let count, _): repetitions = String(count.value)
                }
            }
        case .aerobic(.distance(let distance, let time, let model)):
            amount = ReviewText.decimal(distance.value); distanceUnit = distance.unit; seconds = String(time.value); machineModel = model ?? ""
        case .aerobic(.machineCalories(let calories, let time, let model)):
            amount = ReviewText.decimal(calories.value); seconds = String(time.value); machineModel = model ?? ""; machineCalories = true
        }
    }
    private var distancePicker: some View {
        Picker("距离单位（必选）", selection: $distanceUnit) {
            Text("请选择").tag(Optional<DistanceUnit>.none)
            ForEach(DistanceUnit.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }
    }
    @ViewBuilder private func skillFields(_ metric: SkillMetric) -> some View {
        switch metric {
        case .continuousRepetitions: TextField("连续次数", text: $repetitions).textFieldStyle(.roundedBorder)
        case .continuousDistance:
            TextField("连续距离", text: $amount).textFieldStyle(.roundedBorder)
            distancePicker
        case .duration: TextField("持续时长（秒）", text: $seconds).textFieldStyle(.roundedBorder)
        case .repetitionsInTime(let duration):
            TextField("\(ReviewText.duration(duration.value)) 内次数", text: $repetitions).textFieldStyle(.roundedBorder)
        }
    }
    private func count() throws -> RepetitionCount { try ReviewText.inputRepetitions(repetitions) }
    private func time() throws -> PositiveDuration { try ReviewText.inputSeconds(seconds) }
    private func distance() throws -> Distance {
        guard let distanceUnit else { throw ContractError.invalidValue("distance unit") }
        return try Distance(value: ReviewText.inputDecimal(amount), unit: distanceUnit)
    }
    private func submit() {
        do {
            let performance: AbilityPerformance
            switch movement.capability {
            case .strength:
                guard let weightUnit else { throw ContractError.invalidValue("weight unit") }
                let weight = try Weight(value: ReviewText.inputDecimal(amount), unit: weightUnit)
                let repetitions = try count()
                guard !oneRepMax || repetitions.value == 1 else { throw ContractError.invalidValue("one rep max") }
                performance = .strength(oneRepMax ? .oneRepMax(weight: weight) : .repetitions(weight: weight, count: repetitions))
            case .skill(preset: .continuousRepetitions):
                if requireSkillTier, skillTier == nil { throw ContractError.invalidValue("choose skill tier") }
                let level = try ReviewText.optionalInputRepetitions(repetitions).map(SkillLevel.continuousRepetitions)
                performance = .skill(SkillPerformance(mastery: skillTier?.legacyMastery ?? mastery, level: level, tier: skillTier))
            case .skill(let preset):
                let level: SkillLevel?
                if includeLevel, let preset {
                    switch preset {
                    case .continuousRepetitions: level = try .continuousRepetitions(count())
                    case .continuousDistance: level = try .continuousDistance(distance())
                    case .duration: level = try .duration(seconds: time())
                    case .repetitionsInTime(let duration): level = try .repetitionsInTime(count: count(), seconds: duration)
                    }
                } else { level = nil }
                var tier: SkillMasteryTier?
                if let initial, initial.movement.id == movement.id,
                   case .skill(let original) = initial.performance, original.mastery == mastery {
                    tier = original.tier
                }
                performance = .skill(SkillPerformance(mastery: mastery, level: level, tier: tier))
            case .aerobic:
                let model = machineModel.isEmpty ? nil : machineModel
                if recordsCalories {
                    performance = try .aerobic(.machineCalories(MachineCalories(value: ReviewText.inputDecimal(amount)), elapsed: time(), machineModel: model))
                } else { performance = try .aerobic(.distance(distance(), elapsed: time(), machineModel: model)) }
            }
            var day: CalendarDay?
            if includeDate {
                let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: performedDate)
                day = try CalendarDay(year: components.year!, month: components.month!, day: components.day!)
            }
            do {
                try add(performance, day)
                dismiss()
            } catch { failure = "能力未能登记，请核对当前档案后重试。" }
        } catch { failure = "请核对数值、单位与次数，单次最大只能填写 1 次。" }
    }
}

#endif
