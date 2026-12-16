import Foundation

public enum ScalingAssistant {
    public enum Limitation: String, CaseIterable, Identifiable, Sendable {
        case wrist = "手腕"
        case shoulder = "肩关节"
        case lowerBack = "下背部"
        case anteriorKnee = "膝前侧"
        public var id: Self { self }
    }

    public struct Substitution: Identifiable, Equatable, Sendable {
        public let movement: String
        public let alternative: String
        public var id: String { movement }
    }

    public static func substitutions(for limitation: Limitation, courseText: String) -> [Substitution] {
        let rules: [(pattern: String, movement: String, alternative: String)]
        switch limitation {
        case .wrist:
            rules = [
                (#"\bfront squat\b|前蹲"#, "前蹲", "用能保持手腕中立的交叉抱杠前蹲，或轻重量双哑铃前蹲。"),
                (#"\b(?:clean|thrusters?)\b|翻站|高翻|火箭推"#, "翻杠／火箭推", "改轻重量中立握哑铃，动作仍不适时拆成箱式深蹲和分开的推举。"),
                (#"\bpush[ -]?ups?\b|俯卧撑|倒立"#, "撑地推", "用固定把手保持手腕中立，或改墙面上斜俯卧撑。")
            ]
        case .shoulder:
            rules = [
                (#"\b(?:jerks?|snatch|thrusters?|overhead)\b|挺举|挺杠|抓举|火箭推|过头"#, "过头负重", "改不抬过肩的动作，如轻哑铃地板推；火箭推可拆为轻抱铃深蹲加地板推。"),
                (#"\b(?:pull[ -]?ups?|toes[ -]to[ -]bar|muscle[ -]?ups?)\b|引体|脚触杠|双力臂"#, "悬垂拉", "改双脚着地的低角度吊环划船，或用死虫替代脚触杠。")
            ]
        case .lowerBack:
            rules = [
                (#"\b(?:deadlifts?|swings?|cleans?|snatch)\b|硬拉|壶铃摆动|高翻|抓举"#, "髋铰链负重", "减轻负重并缩短动作幅度，或改徒手臀桥。"),
                (#"\b(?:ghd|sit[ -]?ups?)\b|仰卧起坐|山羊挺身"#, "躯干屈伸", "改死虫或鸟狗，使用可稳定控制的幅度。"),
                (#"\b(?:row|rowing)\b|划船"#, "划船", "改低阻力单车，以相近用时替换。")
            ]
        case .anteriorKnee:
            rules = [
                (#"\b(?:squats?|lunges?|thrusters?|wall[ -]balls?)\b|深蹲|前蹲|弓步|火箭推|砸墙"#, "屈膝负重", "改轻重量高箱坐站，缩短至无不适的动作幅度。"),
                (#"\b(?:runs?|running|jumps?|double[ -]?unders?)\b|跑步|折返跑|跳箱|跳绳"#, "跑跳冲击", "改低阻力单车，按接近原计划的用时完成。")
            ]
        }
        return rules.compactMap { rule in
            guard courseText.range(of: rule.pattern, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
            return Substitution(movement: rule.movement, alternative: rule.alternative)
        }
    }

    public enum Equipment: String, CaseIterable, Identifiable, Sendable {
        case row = "Concept2 划船机"
        case echoBike = "Echo 风阻车"
        case skiErg = "SkiErg 滑雪机"
        case run = "跑步"
        public var id: Self { self }

        fileprivate var reference: (metres: Double, calories: Double?) {
            switch self {
            case .row, .skiErg: (250, 12)
            case .echoBike: (400, 9)
            case .run: (200, nil)
            }
        }
    }

    public enum Effort: Equatable, Sendable {
        case metres(Double)
        case calories(Double)
    }

    public struct Equivalent: Equatable, Identifiable, Sendable {
        public let equipment: Equipment
        public let metres: Double
        public let calories: Double?
        public var id: Equipment { equipment }
    }

    /// 这些比例用于接近同一用时的临场替换，跑步没有对应器械表显卡路里。
    public static func equivalents(from equipment: Equipment, effort: Effort) -> [Equivalent] {
        let factor: Double
        switch effort {
        case .metres(let metres): factor = metres / equipment.reference.metres
        case .calories(let calories):
            guard let reference = equipment.reference.calories else { return [] }
            factor = calories / reference
        }
        guard factor.isFinite, factor > 0, (factor * 400).isFinite else { return [] }
        return Equipment.allCases.map {
            Equivalent(equipment: $0, metres: $0.reference.metres * factor,
                calories: $0.reference.calories.map { $0 * factor })
        }
    }

    public struct CardioPrescription: Equatable, Sendable {
        public let equipment: Equipment
        public let effort: Effort
    }

    public static func cardioPrescription(in text: String) -> CardioPrescription? {
        let gear = #"(?:ski\s*erg|echo(?:\s*(?:air)?\s*bike)?|air\s*bike|rowing|row(?:er)?|run(?:ning)?|划船(?:机)?|风阻车|滑雪机|跑步|跑)"#
        let quantity = #"([0-9]+(?:\.[0-9]+)?)\s*(cal(?:ories)?|千卡|卡|km|m|米|公里)"#
        for (pattern, gearIndex, valueIndex) in [
            (#"(?<![\w.])"# + quantity + #"\s*("# + gear + #")(?![a-z])"#, 3, 1),
            (#"(?<![a-z])("# + gear + #")\s*[:：]?\s*"# + quantity + #"(?![a-z])"#, 1, 2)
        ] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let gearRange = Range(match.range(at: gearIndex), in: text),
                  let valueRange = Range(match.range(at: valueIndex), in: text),
                  let unitRange = Range(match.range(at: valueIndex + 1), in: text),
                  let value = Double(text[valueRange]), value.isFinite, value > 0 else { continue }
            let name = text[gearRange].lowercased()
            let equipment: Equipment
            if name.hasPrefix("ski") || name == "滑雪机" { equipment = .skiErg }
            else if name.hasPrefix("echo") || name.hasPrefix("air") || name == "风阻车" { equipment = .echoBike }
            else if name.hasPrefix("row") || name.hasPrefix("划船") { equipment = .row }
            else { equipment = .run }
            let unit = text[unitRange].lowercased()
            return CardioPrescription(equipment: equipment,
                effort: unit.hasPrefix("cal") || unit.contains("卡") ? .calories(value) :
                    .metres(unit == "km" || unit == "公里" ? value * 1_000 : value))
        }
        return nil
    }

    public enum ReadinessTrack: String, CaseIterable, Sendable {
        case adjusted, standard
    }

    public static func offersAdjustment(for result: ReadinessResult?) -> Bool {
        result.map { $0.level == .reduced || $0.hasShortSleep } ?? false
    }

    public static func defaultTrack(for result: ReadinessResult?) -> ReadinessTrack {
        offersAdjustment(for: result) ? .adjusted : .standard
    }

    public static func recommendations(for track: ReadinessTrack, plan: ConfirmedPlan) -> RecommendationSet? {
        switch track {
        case .standard: plan.recommendations
        case .adjusted:
            if let adjusted = plan.adjustedRecommendations, adjusted.freshness == .current, adjusted.hasAdvice { adjusted } else { nil }
        }
    }

    public static func targetLoad(standardKg: Decimal, track: ReadinessTrack, bar: PlateCalculator.Bar = .men) -> PlateCalculator.Load? {
        PlateCalculator.calculate(targetKg: track == .adjusted ? standardKg * 0.90 : standardKg, bar: bar)
    }

    public static let adjustmentDescription = "计划重量先降约 10%，就近按可挂片重量取整。控制在 RPE 7 左右，缩短组次或放慢配速。"
}

public extension ScalingAssistant {
    enum Adjustment: Equatable, Sendable {
        case lighter
        case protect(Limitation)
        case replace(Equipment)

        public func preview(for stage: WorkoutStage) -> String? {
            guard !stage.isWarmup else { return nil }
            switch self {
            case .lighter:
                guard stage.partRole == .strengthAndSkill,
                      let target = PlateCalculator.prescribedTargetKg(in: stage.text),
                      let load = ScalingAssistant.targetLoad(standardKg: target, track: .adjusted),
                      load.totalKg < target else { return nil }
                return "\(target) kg → \(load.totalKg) kg（20 kg 杆）"
            case .protect(let limitation):
                let options = ScalingAssistant.substitutions(for: limitation, courseText: stage.text)
                return options.isEmpty ? nil : options.map { "\($0.movement) → \($0.alternative)" }.joined(separator: "\n")
            case .replace(let equipment):
                guard let source = ScalingAssistant.cardioPrescription(in: stage.text), source.equipment != equipment,
                      let option = ScalingAssistant.equivalents(from: source.equipment, effort: source.effort)
                        .first(where: { $0.equipment == equipment }) else { return nil }
                let metres = option.metres.formatted(.number.precision(.fractionLength(0...1)))
                let calories = option.calories.map { " / \($0.formatted(.number.precision(.fractionLength(0...1)))) Cal" } ?? ""
                return "\(source.equipment.rawValue) → \(equipment.rawValue) 约 \(metres) m\(calories)"
            }
        }

        public func cues(for content: TrainingContent) -> [TrainingPart: String] {
            var lines: [TrainingPart: [String]] = [:]
            for stage in content.effectiveStages {
                guard let part = stage.partRole, let text = preview(for: stage) else { continue }
                lines[part, default: []].append("\(stage.title) · \(text)")
            }
            return lines.mapValues { $0.joined(separator: "\n") }
        }
    }
}
