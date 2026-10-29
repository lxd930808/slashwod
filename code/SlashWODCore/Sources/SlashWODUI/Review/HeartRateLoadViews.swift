import SwiftUI
import Charts
import SlashWODCore

public struct HeartRateLoadCard: View {
    public let snapshot: HeartRateLoadSnapshot?
    public init(snapshot: HeartRateLoadSnapshot?) { self.snapshot = snapshot }
    public var body: some View {
        ReviewCard {
            Text("心率负荷 · 估算").font(.headline)
            if let snapshot {
                if let reference = snapshot.hrMaxUsed, let result = snapshot.result {
                    Text(result.total.map { "\(number($0)) AU" } ?? "暂无心率数据")
                        .font(.title2.bold())
                    Text("已记录部分 · 心率覆盖率 \(number(result.coverage * 100))%")
                        .font(.subheadline)
                    Text("有效 \(minutes(result.coveredSeconds)) · 缺失 \(minutes(result.missingSeconds)) · 暂停 \(minutes(result.pausedSeconds))")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(0..<6, id: \.self) { index in
                        AdaptiveRow {
                            Text(index == 0 ? "低于 50%" : ["", "50–60%", "60–70%", "70–80%", "80–90%", "90–100%（含超限）"][index])
                            Spacer(minLength: 4)
                            Text(minutes(result.zoneSeconds[index])).monospacedDigit()
                        }.font(.subheadline)
                    }
                    if result.aboveMaximumSeconds > 0 {
                        ReviewNotice("超过本次最大心率 \(minutes(result.aboveMaximumSeconds))，最大心率可能需要核对。")
                    }
                    Text("本次最大心率 \(reference.value.value.formatted(.number.precision(.fractionLength(0...1)))) bpm · \(reference.source.label)").font(.caption)
                    Text("Edwards TRIMP · \(snapshot.algorithmVersion)").font(.caption).foregroundStyle(.secondary)
                    Text("缺失不补算，主动暂停不计；AU 不代表疲劳度或热量。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("本次未计算：缺少最大心率依据。请在设置的个人资料中补全出生年月或手动填写最大心率，用于后续训练。")
                        .font(.subheadline)
                }
            } else {
                Text("这条训练早于心率负荷功能，未计算。")
                    .font(.subheadline)
            }
        }
    }
    private func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }
    private func minutes(_ seconds: Double) -> String { "\(number(seconds / 60)) 分钟" }
}

struct HeartRateLoadStatisticsCard: View {
    @Environment(\.colorScheme) private var scheme
    let records: [TrainingRecord]
    let month: YearMonth
    let calendar: Calendar
    var body: some View {
        ReviewCard {
            Text("心率负荷 · 估算").font(.headline)
            if let trend = try? TrainingStatistics.heartRateLoadTrend(records: records, through: month, calendar: calendar),
               let current = trend.last {
                Text(current.total.map { "\(number($0)) AU" } ?? "本月暂无可计算的心率负荷").font(.title2.bold())
                Text("已计入 \(current.calculatedCount)/\(current.trainingCount) 次训练 · 已计算训练的心率覆盖率 \(number(current.coverage * 100))%")
                    .font(.footnote)
                Text("近 6 个月").font(.subheadline.bold())
                Chart(Array(trend.enumerated()), id: \.offset) { index, item in
                    if let total = item.total {
                        BarMark(x: .value("月份", "\(item.month.month)月"), y: .value("心率负荷 AU", total))
                            .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    }
                }
                .chartXScale(domain: trend.map { "\($0.month.month)月" })
                .frame(height: 140)
                .accessibilityLabel("近六个月心率负荷，详细数值见下方")
                ForEach(trend, id: \.month) { item in
                    AdaptiveRow {
                        Text("\(String(item.month.year)) 年 \(item.month.month) 月")
                        Spacer(minLength: 4)
                        Text(item.total.map { "\(number($0)) AU" } ?? "未计算").monospacedDigit()
                    }.font(.subheadline)
                }
                Text("仅累计已记录部分，不按覆盖率放大；历史无计算依据的训练不计入。最大心率依据不同会影响比较。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ReviewNotice("心率负荷统计暂不可用，请重新打开统计页。")
            }
        }
    }
    private func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }
}
