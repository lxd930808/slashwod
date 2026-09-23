import Foundation
import SlashWODCore

/// 展示转换只处理格式与文案，保留原始带状态的统计结果供组件完整消费。
public enum ReviewText {
    public static func part(_ part: TrainingPart) -> String {
        switch part { case .strengthAndSkill: "力量／技巧"; case .wod: "WOD"; case .conditioning: "素质" }
    }
    public static func day(_ day: CalendarDay) -> String { "\(day.year)年\(day.month)月\(day.day)日" }
    public static func decimal(_ value: Decimal) -> String { NSDecimalNumber(decimal: value).stringValue }
    /// 活动热量仅在展示边界向下取整；不把底层样本或月度累加提前截断。
    public static func kilocalories(_ value: Decimal) -> String {
        var source = value, rounded = Decimal()
        NSDecimalRound(&rounded, &source, 0, .down)
        return NSDecimalNumber(decimal: rounded).stringValue
    }
    public static func duration(_ seconds: TimeInterval) -> String {
        // 仅格式化 T04 已计算秒数，不从时间戳推导训练时长。
        Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
    }
    public static func energyCompleteness(_ status: EnergyCompleteness) -> String? {
        switch status {
        case .complete: nil
        case .missingSamples: "数据不完整 · 部分活动热量缺失"
        case .cannotSeparateActivePauses: nil
        }
    }
    public static func failure(_ failure: OperationFailure) -> String {
        switch failure { case .unknown: "原因尚不明确"; case .explained(let text): text }
    }
    public static func notes(_ notes: TrainingNotes, part: TrainingPart) -> String? {
        switch part { case .strengthAndSkill: notes.strengthAndSkill; case .wod: notes.wod; case .conditioning: notes.conditioning }
    }
    public static func performance(_ performance: AbilityPerformance) -> String {
        switch performance {
        case .strength(.repetitions(let weight, let count)): "\(weightText(weight)) × \(count.value) 次（连续完成）"
        case .strength(.oneRepMax(let weight)): "\(weightText(weight))（单次最大）"
        case .skill(let skill):
            mastery(skill.mastery) + (skill.level.map { " · \(level($0))" } ?? "")
        case .aerobic(.distance(let distance, let elapsed, let model)):
            "\(decimal(distance.value)) \(distance.unit.rawValue) · \(duration(elapsed.value))\(model.map { " · \($0)" } ?? "")"
        case .aerobic(.machineCalories(let calories, let elapsed, let model)):
            "器械 \(decimal(calories.value)) cal · \(duration(elapsed.value))\(model.map { " · \($0)" } ?? "")"
        }
    }
    public static func mastery(_ mastery: SkillMastery) -> String {
        switch mastery { case .unknown: "未知"; case .cannot: "不会"; case .can: "会" }
    }
    public static func level(_ level: SkillLevel) -> String {
        switch level {
        case .continuousRepetitions(let count): "连续 \(count.value) 次"
        case .continuousDistance(let distance): "连续 \(decimal(distance.value)) \(distance.unit.rawValue)"
        case .duration(let seconds): "持续 \(duration(seconds.value))"
        case .repetitionsInTime(let count, let seconds): "\(duration(seconds.value)) 内 \(count.value) 次"
        }
    }
    public static func weightText(_ weight: Weight) -> String { "\(decimal(weight.value)) \(weight.unit.rawValue)" }
    public static func basis(_ basis: RecommendationBasis, catalog: MovementCatalog?) -> String {
        basis.usedMaterials.map { material in
            switch material {
            case .course(_, let part, let section): "\(self.part(part))原要求：\(section.text)"
            case .ability(let record): "\(catalog?.movement(id: record.movement.id)?.chineseName ?? record.movement.id.rawValue)：\(performance(record.performance))"
            case .birthMonth(let month): "出生年月 \(month.year)年\(month.month)月"
            case .sex(let sex): "性别 \(sex == .female ? "女" : "男")"
            case .height(let height): "身高 \(decimal(height.centimetres)) cm"
            case .bodyWeight(let weight): "体重 \(weightText(weight))"
            }
        }.joined(separator: "；")
    }
}

public struct MonthlyPresentation {
    public let source: MonthlyStatistics
    public let totals: MonthlyTotals
    public let pendingRecordIDs: [SessionID]
    public init(_ source: MonthlyStatistics) {
        self.source = source
        switch source.summary {
        case .available(let totals): self.totals = totals; pendingRecordIDs = []
        case .countingPolicyRequired(let ids, let subtotal): totals = subtotal; pendingRecordIDs = ids
        }
    }
    public var heading: String { pendingRecordIDs.isEmpty ? "本月汇总" : "已明确规则记录小计（非全月总量）" }
    public var policyNotice: String? { pendingRecordIDs.isEmpty ? nil : "计数规则待确认" }
    /// 同一脚注消费整体、时长、热量与中断状态，不将可靠部分显示成完整总量。
    public var footnote: String? {
        var messages: [String] = []
        var incomplete = totals.completeness == .incomplete
        if case .available(_, .incomplete) = totals.duration { incomplete = true }
        if totals.activeEnergy.isDataIncomplete { incomplete = true }
        if incomplete { messages.append("数据不完整") }
        if totals.includesInterruptions { messages.append("含中断记录") }
        switch totals.activeEnergy.completeness {
        case .complete: break
        case .missingSamples: messages.append("热量缺失")
        case .cannotSeparateActivePauses: break
        }
        return messages.isEmpty ? nil : messages.joined(separator: " · ")
    }
}
