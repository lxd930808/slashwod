import SlashWODCore
import SwiftUI

public struct TrainingDetailView: View {
    private let record: TrainingRecord
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onNotes: (TrainingRecord) -> Void
    public init(record: TrainingRecord, calendar: Calendar, catalog: MovementCatalog?, onNotes: @escaping (TrainingRecord) -> Void) {
        self.record = record; self.calendar = calendar; self.catalog = catalog; self.onNotes = onNotes
    }
    public var body: some View {
        ReviewPage {
            Text(record.startedAt, format: .dateTime.year().month().day().hour().minute()).font(.headline)
            if record.conclusion.isInterrupted { ReviewNotice("中断记录 · 数据不完整，仅保留至最后可靠时点") }
            switch Result(catching: { try TrainingStatistics.review(for: record, calendar: calendar) }) {
            case .success(let review):
                ReviewCard {
                    Text("训练时长").font(.caption)
                    DurationSummaryView(review.duration)
                    EnergySummaryView(review.activeEnergy)
                    if review.countingPolicyRequired { ReviewNotice("计数规则待确认") }
                }
                HeartRateReviewView(review.heartRate)
                ReviewCard {
                    Text("实际阶段").font(.headline)
                    ForEach(Array(review.segments.enumerated()), id: \.offset) { _, segment in
                        Text(ReviewText.part(segment.segment.part)).font(.headline)
                        DurationSummaryView(segment.duration)
                        Text("含正常休息与准备，已扣除主动暂停").font(.caption)
                    }
                    ForEach(TrainingPart.allCases, id: \.self) { part in
                        if !record.startSnapshot.content[part].text.isEmpty && !review.segments.contains(where: { $0.segment.part == part }) {
                            Text("\(ReviewText.part(part)) · 未生成分段").font(.footnote)
                        }
                    }
                }
            case .failure:
                ReviewNotice("统计暂不可用，原始记录仍保留。未用 0 替代缺失结果。")
            }
            ReviewCard {
                HStack {
                    Text("实际完成补记").font(.headline)
                    Spacer()
                    Button("编辑") { onNotes(record) }.frame(minHeight: 44)
                }
                ForEach(TrainingPart.allCases, id: \.self) { part in
                    if !record.startSnapshot.content[part].text.isEmpty || ReviewText.notes(record.notes, part: part) != nil {
                        Text(ReviewText.part(part)).font(.caption.bold())
                        Text(ReviewText.notes(record.notes, part: part).flatMap { $0.isEmpty ? nil : $0 } ?? "未补记")
                    }
                }
            }
            Text("开练时的原课表与建议").font(.headline)
            Text("保留开练时版本。之后修改能力或补记不会改写这里。").font(.footnote)
            CourseAdviceView(content: record.startSnapshot.content, recommendations: record.startSnapshot.recommendations,
                             catalog: catalog, frozen: true)
            ReviewCard { TrainingHealthStatusView(record.conclusion) }
        }.navigationTitle("训练详情")
    }
}
