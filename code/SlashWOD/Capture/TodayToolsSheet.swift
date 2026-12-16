import Foundation
import SlashWODCore
import SlashWODUI
import SwiftUI

struct TodayToolRoute: Identifiable {
    enum Tool { case plates, scaling }
    let id = UUID()
    let tool: Tool
    var stage: WorkoutStage? = nil
    var limitation: ScalingAssistant.Limitation? = nil
}

struct TodayToolsSheet: View {
    let route: TodayToolRoute
    let plan: ConfirmedPlan
    @ObservedObject var coordinator: CaptureCoordinator
    let abilities: AbilityProfile
    let catalog: MovementCatalog
    let preferences: DisplayPreferences
    let applyPlates: (([StagePlates]) throws -> Void)?
    let applyScaling: (([TrainingPart: String]) throws -> Void)?
    @Environment(\.dismiss) private var dismiss

    private var courseStage: WorkoutStage? {
        route.stage ?? plan.content.effectiveStages.first { stage in
            plan.coursePlates?.contains { $0.stageID == stage.id } == true
        } ?? plan.content.effectiveStages.first(where: StagePlates.offersAssistant)
    }

    var body: some View {
        NavigationStack {
            Group {
                if route.tool == .scaling {
                    scaling
                } else if let stage = courseStage, let applyPlates {
                    CoursePlateEditor(coordinator: coordinator, plan: plan, selected: stage,
                                      abilities: abilities, catalog: catalog, save: applyPlates)
                        .safeAreaInset(edge: .top) {
                            if route.stage == nil { toolLinks(includeIndependent: true) }
                        }
                } else {
                    independent.safeAreaInset(edge: .top) { toolLinks(includeIndependent: false) }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }

    private func toolLinks(includeIndependent: Bool) -> some View {
        AdaptiveRow {
            if includeIndependent {
                NavigationLink { independent } label: { Label("自由配重", systemImage: "dumbbell") }
                Spacer()
            }
            NavigationLink { scaling } label: { Label("临场 Scaling", systemImage: "arrow.left.arrow.right") }
        }
        .font(.subheadline.bold()).frame(minHeight: 44).padding(.horizontal).background(.bar)
    }

    private var independent: some View {
        PlateCalculatorView(profile: abilities, catalog: catalog, preferences: preferences)
            .navigationTitle("配重助手").navigationBarTitleDisplayMode(.inline)
    }

    private var scaling: some View {
        TodayScalingView(plan: plan, applyScaling: applyScaling, limitation: route.limitation)
            .navigationTitle("临场 Scaling").navigationBarTitleDisplayMode(.inline)
    }
}

private struct TodayScalingView: View {
    let plan: ConfirmedPlan
    let applyScaling: (([TrainingPart: String]) throws -> Void)?
    @State var limitation: ScalingAssistant.Limitation?
    @State private var origin: ScalingAssistant.Equipment = .row
    @State private var cardioUnit = CardioUnit.calories
    @State private var cardioAmount = ""
    @State private var replacement: ScalingAssistant.Equivalent?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    private enum CardioUnit: String, CaseIterable, Identifiable {
        case calories = "Cal", distance = "米"
        var id: Self { self }
    }

    var body: some View {
        ReviewPage {
            if let failure { ReviewNotice(failure) }
            scalingTool
        }.onAppear(perform: seedInputs)
    }

    private var stages: [WorkoutStage] { plan.content.effectiveStages.filter { !$0.isWarmup } }

    private var workoutText: String { stages.map(\.text).joined(separator: "\n") }

    private var substitutions: [ScalingAssistant.Substitution] {
        limitation.map { ScalingAssistant.substitutions(for: $0, courseText: workoutText) } ?? []
    }

    private var equivalents: [ScalingAssistant.Equivalent] {
        guard let value = Self.number(cardioAmount) else { return [] }
        let number = NSDecimalNumber(decimal: value).doubleValue
        let effort: ScalingAssistant.Effort = cardioUnit == .distance ? .metres(number) : .calories(number)
        return ScalingAssistant.equivalents(from: origin, effort: effort).filter { $0.equipment != origin }
    }

    private var scalingTool: some View {
        Group {
            ReviewCard {
                Text("临场动作保护").font(.title3.bold())
                Picker("保护部位", selection: $limitation) {
                    Text("选择部位").tag(nil as ScalingAssistant.Limitation?)
                    ForEach(ScalingAssistant.Limitation.allCases) { Text($0.rawValue).tag(Optional($0)) }
                }.frame(minHeight: 44)
                if substitutions.isEmpty {
                    Text(limitation == nil ? "选择今日需要保护的部位，查看课表中的替代动作。"
                         : "课表中未识别到可自动替换的对应动作。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(substitutions) { suggestion in
                    Text(suggestion.movement).font(.subheadline.bold())
                    Text(suggestion.alternative).font(.subheadline)
                }
            }
            ReviewCard {
                Text("有氧器械等效换算").font(.title3.bold())
                AdaptiveRow {
                    Picker("原定动作", selection: $origin) {
                        ForEach(ScalingAssistant.Equipment.allCases) { Text($0.rawValue).tag($0) }
                    }.frame(minHeight: 44)
                    Picker("输入单位", selection: $cardioUnit) {
                        Text("距离 m").tag(CardioUnit.distance)
                        if origin != .run { Text("卡路里 Cal").tag(CardioUnit.calories) }
                    }.frame(minHeight: 44)
                }
                TextField("输入\(cardioUnit.rawValue)", text: $cardioAmount).keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder).frame(minHeight: 44)
                ForEach(equivalents) { option in
                    Button {
                        replacement = replacement?.id == option.id ? nil : option
                    } label: {
                        HStack {
                            Text(option.equipment.rawValue)
                            Spacer()
                            Text(equivalentLabel(option)).monospacedDigit()
                            Image(systemName: replacement?.id == option.id ? "checkmark.circle.fill" : "circle")
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(replacement?.id == option.id ? [.isSelected] : [])
                }
                Text("按接近用时估算。选择与你的训练配速相近的替代方案。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let applyScaling {
                Button("应用本次临时替换 · Scaled") {
                    save { try applyScaling(scalingCues) }
                }.buttonStyle(DesignButtonStyle()).disabled(scalingCues.isEmpty)
                if plan.sessionScaling == .scaled {
                    Button("清除本次临时替换") { save { try applyScaling([:]) } }
                        .frame(minHeight: 44)
                }
            }
        }
        .onChange(of: origin) { if origin == .run { cardioUnit = .distance }; replacement = nil }
        .onChange(of: cardioUnit) { replacement = nil }
        .onChange(of: cardioAmount) { replacement = nil }
    }

    private var scalingCues: [TrainingPart: String] {
        var cues: [TrainingPart: [String]] = [:]
        for stage in stages {
            if let limitation {
                let movements = ScalingAssistant.substitutions(for: limitation, courseText: stage.text)
                let lines = movements.map { "\($0.movement) · \($0.alternative)" }
                if !lines.isEmpty { cues[stage.partRole ?? .wod, default: []] += lines }
            }
        }
        if let replacement {
            let sourceStage = stages.first { ScalingAssistant.cardioPrescription(in: $0.text)?.equipment == origin }
            let part = sourceStage?.partRole ?? stages.first(where: { $0.partRole == .wod })?.partRole ?? stages.first?.partRole ?? .wod
            cues[part, default: []].append("\(origin.rawValue) → \(replacement.equipment.rawValue) \(equivalentLabel(replacement))")
        }
        return cues.mapValues { "临场 Scaled · " + $0.joined(separator: "\n") }
    }

    private func equivalentLabel(_ result: ScalingAssistant.Equivalent) -> String {
        let metres = "\(result.metres.formatted(.number.precision(.fractionLength(0)))) m"
        guard cardioUnit == .calories, let calories = result.calories else { return metres }
        return "\(calories.formatted(.number.precision(.fractionLength(0...1)))) Cal · \(metres)"
    }

    private func seedInputs() {
        if let cardio = ScalingAssistant.cardioPrescription(in: workoutText) {
            origin = cardio.equipment
            switch cardio.effort {
            case .metres(let value): cardioUnit = .distance; cardioAmount = value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
            case .calories(let value): cardioUnit = .calories; cardioAmount = value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
            }
        }
    }

    private static func number(_ text: String) -> Decimal? {
        try? Decimal(text, format: .number)
    }

    private func save(_ action: () throws -> Void) {
        do { try action(); dismiss() }
        catch { failure = "本次提示未能保存，待练课表可能已变化。" }
    }
}
