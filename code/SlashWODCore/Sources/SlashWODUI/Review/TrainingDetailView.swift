import SlashWODCore
import SwiftUI

public struct TrainingDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var deletionIssue: String?
    private let onDelete: ((TrainingRecord) async throws -> Void)?
    private let initialRecord: TrainingRecord
    private let currentRecord: ((SessionID) -> TrainingRecord?)?
    private var record: TrainingRecord { currentRecord?(initialRecord.id) ?? initialRecord }
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onNotes: (TrainingRecord) -> Void
    public init(record: TrainingRecord, calendar: Calendar, catalog: MovementCatalog?, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil, onNotes: @escaping (TrainingRecord) -> Void) {
        self.initialRecord = record; self.currentRecord = currentRecord; self.calendar = calendar; self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete
    }
    public var body: some View {
        ReviewPage {
            Text(record.startedAt, format: .dateTime.year().month().day().hour().minute()).font(.headline)
            TrainingRecordStatusView(record)
            switch Result(catching: { try TrainingStatistics.review(for: record, calendar: calendar) }) {
            case .success(let review):
                AdaptiveRow(spacing: 10) {
                    ReviewCard {
                        Text("训练时长").font(.caption).foregroundStyle(.secondary)
                        DurationSummaryView(review.duration).font(.title.bold())
                    }
                    ReviewCard { EnergySummaryView(review.activeEnergy) }
                }
                if review.countingPolicyRequired { ReviewNotice("计数规则待确认") }
                HeartRateReviewView(review.heartRate)
                ReviewCard {
                    Text("实际阶段").font(.headline)
                    ForEach(Array(review.segments.enumerated()), id: \.offset) { _, segment in
                        AdaptiveRow {
                            DesignSectionTitle(ReviewText.part(segment.segment.part))
                            Spacer()
                            DurationSummaryView(segment.duration).font(.headline)
                        }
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
                AdaptiveRow {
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
            if onDelete != nil {
                Button("删除训练记录", role: .destructive) { confirmingDelete = true }.disabled(deleting)
                if let deletionIssue { ReviewNotice(deletionIssue) }
            }
        }.navigationTitle("训练详情")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        #endif
        .confirmationDialog("删除这次训练？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("删除训练", role: .destructive) {
                deleting = true
                Task {
                    do { try await onDelete?(record); dismiss() }
                    catch { deletionIssue = "App 记录尚未删除，请重试。" }
                    deleting = false
                }
            }
        } message: {
            Text(TrainingDeletionText.confirmation)
        }
    }
}
