import Charts
import SlashWODCore
import SwiftUI

struct WODProgressionCard: View {
    @Environment(\.colorScheme) private var scheme
    @State private var selectedDate: Date?
    let series: WODProgressionSeries

    var body: some View {
        ReviewCard {
            AdaptiveRow(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    V3SectionTitle("同名 WOD · \(series.name)")
                    Text("\(series.scaling.label) · \(series.points.count) 次 · \(metricLabel)")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text(series.improvementText).font(.headline.monospacedDigit())
                    .foregroundStyle(deltaColor)
                    .accessibilityLabel("首次至最近变化 \(series.improvementText)")
            }
            Chart(series.points) { point in
                LineMark(x: .value("日期", point.date), y: .value(metricLabel, point.chartValue))
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                PointMark(x: .value("日期", point.date), y: .value(metricLabel, point.chartValue))
                    .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                    .symbolSize(selectedPoint?.id == point.id ? 70 : 32)
                    .accessibilityLabel(point.date.formatted(date: .abbreviated, time: .omitted))
                    .accessibilityValue(point.score.formattedText)
            }
            .chartXSelection(value: $selectedDate)
            .chartYScale(domain: domain)
            .chartYAxis {
                if series.metric == .seconds {
                    AxisMarks(position: .leading) { axis in
                        AxisGridLine()
                        if let seconds = axis.as(Double.self) { AxisValueLabel { Text(ReviewText.duration(seconds)) } }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month().day())
                }
            }
            .frame(height: 155)
            if let point = selectedPoint {
                Text("\(point.date.formatted(date: .abbreviated, time: .omitted)) · \(point.score.formattedText)")
                    .font(.caption.bold())
            } else if let first = series.points.first, let last = series.points.last {
                Text("首次 \(first.score.formattedText) → 最近 \(last.score.formattedText)")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var selectedPoint: WODProgressionSeries.Point? {
        guard let selectedDate else { return nil }
        return series.points.min {
            abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate))
        }
    }

    private var metricLabel: String {
        switch series.metric {
        case .seconds: "完赛用时"
        case .amrap: "轮次成绩排序"
        case .capped: "关门完成次数"
        case .emom: "EMOM 成绩排序"
        }
    }

    private var deltaColor: Color {
        let token: SlashWODColor = switch series.improved {
        case true?: .confirmed
        case false?: .attention
        case nil: .textSecondary
        }
        return token.color(for: scheme)
    }

    private var domain: ClosedRange<Double> {
        let values = series.points.map(\.chartValue)
        let low = values.min() ?? 0, high = values.max() ?? 1
        let padding = max(0.5, (high - low) * 0.16)
        return max(0, low - padding)...(high + padding)
    }
}

struct TrainingSearchResultCard: View {
    let record: TrainingRecord
    let calendar: Calendar

    var body: some View {
        ReviewCard {
            AdaptiveRow(spacing: 8) {
                Text(record.startedAt, format: .dateTime.year().month().day())
                    .font(.subheadline.bold())
                if let highlight = record.prHighlights.first { TrainingPRBadge(highlight: highlight) }
            }
            if let name = TrainingHistorySearch.wodName(in: record) {
                Text(name).font(.headline).lineLimit(2)
            }
            if let score = record.wodScore {
                Text(score.formattedText + (score.value.isCapped ? " · \(score.scaling.label)" : ""))
                    .font(.subheadline.monospacedDigit())
            } else if let text = record.startSnapshot.content.effectiveStages.first?.text {
                Text(text).font(.subheadline).lineLimit(2)
            }
            let review = try? TrainingStatistics.review(for: record, calendar: calendar)
            let presentation = TrainingDayCardPresentation(record: record, review: review)
            if let notice = presentation.notice { ReviewNotice(notice) }
            if let metrics = presentation.metrics {
                Text(metrics).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

extension MonthlyStatistics {
    func selection(_ selected: CalendarDay?, fallback: CalendarDay?) -> CalendarDay? {
        selected ?? recordsByDay.keys.max(by: { $0.day < $1.day }) ?? fallback
    }

    func chronologicalRecords(on day: CalendarDay) -> [TrainingRecord] {
        (recordsByDay[day] ?? []).sorted {
            if $0.startedAt != $1.startedAt { return $0.startedAt < $1.startedAt }
            return $0.id.rawValue.uuidString < $1.id.rawValue.uuidString
        }
    }

    var personalRecordCount: Int {
        recordsByDay.values.joined().reduce(0) { count, record in
            count + (record.segments.isEmpty ? 0 : record.prHighlights.count)
        }
    }
}

struct TrainingSessionCard: View {
    let record: TrainingRecord

    var body: some View {
        let session = ReadinessTrendLookup.Session(record)
        ReviewCard {
            AdaptiveRow {
                V3SectionTitle(session.title)
                Spacer(minLength: 0)
                Text(session.startedAt, format: .dateTime.hour().minute())
                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let score = session.score {
                Text(score).font(.title2.bold())
            } else if let seconds = session.activeSeconds {
                Text("有效时长 \(ReviewText.duration(seconds))").font(.title2.bold())
            } else {
                Text("有效时长暂无数据")
            }
            if record.conclusion.isInterrupted { ReviewNotice("训练中断") }
            if let highlight = record.prHighlights.first { TrainingPRBadge(highlight: highlight) }
            AdaptiveRow {
                if let rpe = session.rpe { Text("练后 RPE \(rpe)/10") }
                Spacer(minLength: 0)
                HStack { Text("详情"); Image(systemName: "chevron.right") }
                    .foregroundStyle(.secondary)
            }.font(.subheadline.bold())
        }
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
    }
}
