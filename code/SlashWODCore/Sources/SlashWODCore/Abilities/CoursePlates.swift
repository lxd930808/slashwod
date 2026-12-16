import Foundation

public struct StagePlates: Codable, Equatable, Sendable {
    public let stageID: String
    public let bar: PlateCalculator.Bar
    public let targetKg: Decimal
    public let warmups: Int
    public let compact: Bool

    public init?(stage: WorkoutStage, bar: PlateCalculator.Bar, targetKg: Decimal, warmups: Int, compact: Bool = false) {
        guard let load = PlateCalculator.calculate(targetKg: targetKg, bar: bar),
              targetKg >= Decimal(bar.rawValue), (0...5).contains(warmups) else { return nil }
        self.compact = compact && stage.partRole == .strengthAndSkill
        self.stageID = stage.id
        self.bar = bar
        self.targetKg = load.totalKg
        self.warmups = stage.partRole == .wod ? 0 : PlateCalculator.Plan(bar: bar, startKg: Decimal(bar.rawValue),
            targetKg: load.totalKg, warmups: warmups)?.warmups ?? 0
        guard matches(stage) else { return nil }
    }

    func matches(_ stage: WorkoutStage) -> Bool {
        guard !stage.isWarmup, stage.id == stageID, stage.partRole == .strengthAndSkill || stage.partRole == .wod,
              PlateCalculator.calculate(targetKg: targetKg, bar: bar)?.totalKg == targetKg,
              (0...5).contains(warmups) else { return false }
        return warmups == 0 || (stage.partRole == .strengthAndSkill && steps.count == warmups + 2)
    }

    public var steps: [PlateCalculator.Change] {
        if let plan = PlateCalculator.Plan(bar: bar, startKg: Decimal(bar.rawValue), targetKg: targetKg, warmups: warmups, strategy: compact ? .compact : .preserve) {
            return plan.steps
        }
        return [PlateCalculator.change(from: PlateCalculator.loaded(bar: bar, plates: []), targetKg: targetKg)].compactMap { $0 }
    }

    public static func percentageTarget(stage: WorkoutStage, plan: ConfirmedPlan, abilities: AbilityProfile,
                                        catalog: MovementCatalog) -> (source: String, kg: Decimal)? {
        guard stage.partRole == .strengthAndSkill,
              stage.text.filter({ $0 == "%" || $0 == "％" }).count == 1,
              let range = stage.text.range(of: #"(?<![\d.\-–/])\d{1,3}(?:\.\d+)?(?=\s*[%％])"#, options: .regularExpression),
              let percent = Decimal(string: String(stage.text[range])), percent > 0, percent <= 100,
              stage.text.range(of: #"(?i)(?:[2-9]|\d{2,})\s*RM|RPE|心率|[–/-]\s*\d+\s*[%％]"#, options: .regularExpression) == nil else { return nil }
        let linked = Set(plan.subjects.filter { $0.part == stage.partRole && stage.text.contains($0.original) }.map(\.movement))
        let ids = linked.isEmpty ? Set(catalog.movements.filter { $0.capability == .strength }.map(\.id)) : linked
        guard linked.count <= 1,
              let id = linked.first ?? catalog.knownMovement(in: stage.text, among: ids)?.id,
              let movement = catalog.movement(id: id),
              let editor = try? AbilityProfileEditor(profile: abilities, catalog: catalog),
              let record = editor.currentRecord(for: AbilityKey(movement: id, target: .oneRepMax)),
              case .strength(.oneRepMax(let weight)) = record.performance,
              let kg = try? WeightDisplay.convertedValue(weight, to: .kg) else { return nil }
        return ("\(movement.chineseName) 1RM \(kg) kg × \(percent)%", kg * percent / 100)
    }

    public static func offersAssistant(_ stage: WorkoutStage) -> Bool {
        if stage.isWarmup { return false }
        if stage.partRole == .strengthAndSkill { return true }
        guard stage.partRole == .wod else { return false }
        return !choices(in: stage.text).isEmpty || stage.text.range(
            of: #"杠铃|抓举|挺举|高翻|硬拉|前蹲|后蹲|\bbarbell\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func choices(in text: String) -> [Decimal] {
        if text.range(of: #"哑铃|壶铃|药球|墙球|dumbbell|kettlebell|wall\s*ball|\b(db|kb)\b"#,
                      options: [.regularExpression, .caseInsensitive]) != nil { return [] }
        if let weight = PlateCalculator.prescribedTargetKg(in: text) { return [weight] }
        let pattern = #"(?i)(\d+(?:\.\d+)?)\s*[/／]\s*(\d+(?:\.\d+)?)\s*(kgs?|lbs?|磅|公斤|千克)(?![a-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard matches.count == 1, let match = matches.first, let unit = Range(match.range(at: 3), in: text) else { return [] }
        return [1,2].compactMap { index in
            guard let range = Range(match.range(at: index), in: text) else { return nil }
            return PlateCalculator.prescribedTargetKg(in: String(text[range]) + String(text[unit]))
        }
    }
}

public struct PlateCommand: Codable, Equatable, Sendable {
    public enum Action: Codable, Equatable, Sendable { case next, back, skip, stack([PlateCalculator.Plate]) }
    let stageID: String
    let revision: Int
    let transition: Bool
    let action: Action
}

public struct PlateGuide: Equatable, Sendable {
    public let stage: WorkoutStage
    public let transition: Bool
    public let steps: [PlateCalculator.Change]
    public let index: Int
    let revision: Int
    public var ready: Bool { index == steps.count }
    public var change: PlateCalculator.Change { steps[min(index, steps.count - 1)] }
    public var isFinal: Bool { index >= steps.count - 1 }
    public var title: String {
        if ready { return stage.partRole == .wod ? "WOD 已装好" : "正式组" }
        if transition { return "转场配重" }
        if isFinal { return "目标配重" }
        return index == 0 ? "空杆热身" : "热身 \(index) / \(steps.count - 2)"
    }
    public func command(_ action: PlateCommand.Action) -> PlateCommand {
        PlateCommand(stageID: stage.id, revision: revision, transition: transition, action: action)
    }
}

extension TrainingSessionState {
    private func strengthSteps(_ item: StagePlates) -> [PlateCalculator.Change] {
        var steps = item.steps
        if let index = skippedAt[item.stageID],
           let final = PlateCalculator.change(from: steps[index].before, targetKg: item.targetKg, strategy: item.compact ? .compact : .preserve) {
            steps[steps.count - 1] = final
        }
        return steps
    }

    public var plateGuide: PlateGuide? {
        let transition = openSegment?.kind == .transition
        guard let items = plan?.coursePlates, let stage = transition ? nextStage : currentStage,
              let item = items.first(where: { $0.stageID == stage.id }),
              !transition || stage.partRole == .wod else { return nil }
        var steps = strengthSteps(item)
        if stage.partRole == .wod {
            var start = PlateCalculator.loaded(bar: item.bar, plates: [])
            if let plates = checkedStacks[stage.id] {
                start = PlateCalculator.loaded(bar: item.bar, plates: plates)
            } else if
               let index = availableStages.firstIndex(where: { $0.id == stage.id }), index > 0,
               let previous = items.first(where: { $0.stageID == availableStages[index - 1].id }),
               availableStages[index - 1].partRole == .strengthAndSkill,
               previous.bar == item.bar, plateProgress[previous.stageID] == previous.steps.count,
               let load = strengthSteps(previous).last?.after { start = load }
            guard let swap = PlateCalculator.change(from: start, targetKg: item.targetKg) else { return nil }
            steps = [swap]
        }
        guard !steps.isEmpty else { return nil }
        return PlateGuide(stage: stage, transition: transition, steps: steps,
                          index: plateProgress[stage.id] ?? 0, revision: plateRevision)
    }
}
