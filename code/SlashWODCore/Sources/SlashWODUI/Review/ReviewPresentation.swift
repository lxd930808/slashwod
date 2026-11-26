import Foundation
import SlashWODCore

/// 展示转换只处理格式与文案，保留原始带状态的统计结果供组件完整消费。
public enum ReviewText {
    public static func part(_ part: TrainingPart) -> String {
        switch part { case .strengthAndSkill: "力量／技巧"; case .wod: "WOD"; case .conditioning: "素质" }
    }
    public static func day(_ day: CalendarDay) -> String { "\(day.year)年\(day.month)月\(day.day)日" }
    public static func decimal(_ value: Decimal) -> String { NSDecimalNumber(decimal: value).stringValue }
    static func inputDecimal(_ text: String) throws -> Decimal {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: #"^[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else {
            throw ContractError.invalidValue("number")
        }
        return value
    }
    static func inputRepetitions(_ text: String) throws -> RepetitionCount {
        guard let count = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ContractError.invalidValue("repetitions")
        }
        return try RepetitionCount(count)
    }
    static func optionalInputRepetitions(_ text: String) throws -> RepetitionCount? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return try inputRepetitions(text)
    }
    static func inputSeconds(_ text: String) throws -> PositiveDuration {
        try PositiveDuration(NSDecimalNumber(decimal: inputDecimal(text)).doubleValue)
    }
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
    /// 仅显示整分钟，不向上补算尚未完成的分钟；内部秒数保持不变。
    public static func monthDuration(_ summary: RecordedDurationSummary) -> String {
        guard case .available(let seconds, _) = summary else { return "暂无数据" }
        let minutes = Int(max(0, seconds) / 60)
        return minutes < 60 ? "\(minutes) 分" : "\(minutes / 60) 小时 \(minutes % 60) 分"
    }
    public static func dateTitle(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.month, .day, .weekday], from: date)
        let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return "\(parts.month!)月\(parts.day!)日 \(weekdays[parts.weekday! - 1])"
    }
    public static func sortedWODTypes(_ counts: [WODType: Int]) -> [WODType] {
        // 同次数保持内置类型顺序，防止每次刷新跳动。
        let order = Dictionary(uniqueKeysWithValues: WODType.allCases.enumerated().map { ($1, $0) })
        return WODType.allCases.filter { (counts[$0] ?? 0) > 0 }.sorted {
            let (left, right) = (counts[$0] ?? 0, counts[$1] ?? 0)
            return left != right ? left > right : order[$0]! < order[$1]!
        }
    }
    public static func wodProportion(_ type: WODType, counts: [WODType: Int]) -> Double {
        // 设计稿最长条占满，其余相对当月最多次数；不是另一套统计口径。
        let maximum = max(0, counts.values.max() ?? 0)
        return maximum == 0 ? 0 : Double(max(0, counts[type] ?? 0)) / Double(maximum)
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
            (skill.tier.map { "\($0.code) · \($0.title)" } ?? mastery(skill.mastery))
                + (skill.level.map { " · \(level($0))" } ?? "")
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
    /// 空月份的 0 是展示约定；有记录但缺数据／待定时仍保留原统计状态。
    public var durationText: String { source.recordsByDay.isEmpty ? "0 分" : ReviewText.monthDuration(totals.duration) }
    public var isEmptyMonth: Bool { source.recordsByDay.isEmpty }
    public var heading: String { pendingRecordIDs.isEmpty ? "本月汇总" : "已明确规则记录小计（非全月总量）" }
    public var policyNotice: String? { pendingRecordIDs.isEmpty ? nil : "有 \(pendingRecordIDs.count) 次训练暂未计入汇总" }
    /// 同一脚注消费整体、时长、热量与中断状态，不将可靠部分显示成完整总量。
    public var footnote: String? {
        guard !source.recordsByDay.isEmpty else { return nil }
        var messages: [String] = []
        var incomplete = totals.completeness == .incomplete
        if case .available(_, .incomplete) = totals.duration { incomplete = true }
        if totals.activeEnergy.isDataIncomplete { incomplete = true }
        if totals.includesInterruptions { messages.append("含中断记录") }
        if incomplete { messages.append("数据不完整") }
        switch totals.activeEnergy.completeness {
        case .complete: break
        case .missingSamples: messages.append("热量缺失")
        case .cannotSeparateActivePauses: break
        }
        return messages.isEmpty ? nil : messages.joined(separator: " · ")
    }
}

/// 日历路由和可访问文案来自同一份日期记录，空日期不会产生导航入口。
public struct TrainingCalendarDayPresentation {
    public enum Destination: Equatable { case none, detail, list }
    public let day: CalendarDay
    public let count: Int
    public let includesInterruption: Bool
    public let isToday: Bool
    public let isFuture: Bool
    public init(day: CalendarDay, records: [TrainingRecord], calendar: Calendar, now: Date) {
        self.day = day; count = records.count
        includesInterruption = records.contains { $0.conclusion.isInterrupted }
        let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day))!
        isToday = calendar.isDate(date, inSameDayAs: now)
        isFuture = calendar.startOfDay(for: date) > calendar.startOfDay(for: now)
    }
    public var destination: Destination { count == 0 ? .none : count == 1 ? .detail : .list }
    public var accessibilityLabel: String {
        [ReviewText.day(day), isToday ? "今天" : nil, isFuture ? "未来日期" : nil,
         count == 0 ? "无训练记录" : "\(count) 次训练", includesInterruption ? "含中断记录" : nil]
            .compactMap { $0 }.joined(separator: "，")
    }
}

public struct TrainingDayCardPresentation {
    public let metrics: String?
    public let notice: String?
    public init(record: TrainingRecord, review: TrainingReview?) {
        var warnings: [String] = []
        if record.conclusion.isInterrupted { warnings.append("训练中断") }
        if let review {
            let incompleteDuration: Bool
            if case .available(_, .incomplete) = review.duration { incompleteDuration = true }
            else { incompleteDuration = false }
            if record.conclusion.isInterrupted || incompleteDuration || review.heartRate.completeness == .incomplete || review.activeEnergy.isDataIncomplete {
                warnings.append("数据不完整")
            }
            let heart: String
            switch review.heartRate.summary {
            case .noData: heart = "平均心率暂无数据"
            case .available(let average, _, _): heart = "平均 \(average.value.formatted(.number.precision(.fractionLength(0)))) bpm"
            }
            let energy: String
            switch review.activeEnergy {
            case .noData: energy = "活动热量暂无数据"
            case .available(let value): energy = value.kilocalories.map { "\(ReviewText.kilocalories($0)) kcal" } ?? "活动热量暂无数据"
            }
            metrics = "\(heart) · \(energy)"
            if review.countingPolicyRequired { warnings.append("本次训练暂未计入汇总") }
        } else {
            metrics = nil
            warnings.append("统计暂不可用")
        }
        switch record.conclusion {
        case .interrupted: warnings.append("未写入健康")
        case .ended(_, let health):
            switch health {
            case .saved: break
            case .notRequested: warnings.append("尚未保存到健康")
            case .awaitingConfirmation: warnings.append("健康保存结果待确认")
            case .retryPending: warnings.append("健康待补存")
            case .needsAuthorization: warnings.append("健康保存需要授权")
            }
        }
        notice = warnings.isEmpty ? nil : warnings.joined(separator: " · ")
    }
}
