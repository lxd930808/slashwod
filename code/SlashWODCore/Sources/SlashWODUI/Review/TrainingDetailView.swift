import SlashWODCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

public struct TrainingDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var scheme
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var deletionIssue: String?
    #if os(iOS)
    @State private var shareImage: DetailShareImage?
    @State private var shareFailure = false
    #endif
    private let onDelete: ((TrainingRecord) async throws -> Void)?
    private let initialRecord: TrainingRecord
    private let currentRecord: ((SessionID) -> TrainingRecord?)?
    private var record: TrainingRecord { currentRecord?(initialRecord.id) ?? initialRecord }
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onNotes: (TrainingRecord) -> Void

    public init(record: TrainingRecord, calendar: Calendar, catalog: MovementCatalog?, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil, onNotes: @escaping (TrainingRecord) -> Void) {
        self.initialRecord = record; self.currentRecord = currentRecord; self.calendar = calendar
        self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete
    }

    public var body: some View {
        ReviewPage(topPadding: 12) { detailContent(for: record, exporting: false) }
            .navigationTitle("训练详情")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: shareWholePage) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 20, weight: .medium))
                            .frame(width: 44, height: 44, alignment: .center)
                            .contentShape(Rectangle())
                    }
                        .accessibilityLabel("分享训练详情图片")
                }
            }
            .sheet(item: $shareImage) { DetailActivitySheet(image: $0.image) }
            .alert("图片生成失败", isPresented: $shareFailure) {
                Button("知道了", role: .cancel) {}
            } message: { Text("请稍后重试。训练记录没有改变。") }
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
            } message: { Text(TrainingDeletionText.confirmation) }
    }

    @ViewBuilder func detailContent(for record: TrainingRecord, exporting: Bool) -> some View {
        let result = Result { try TrainingStatistics.review(for: record, calendar: calendar) }
        VStack(alignment: .leading, spacing: 16) {
            if exporting { Text("训练详情").font(.title2.bold()) }
            switch result {
            case .success(let review):
                VStack(alignment: .leading, spacing: 7) {
                    Text("\(record.startedAt.formatted(date: .omitted, time: .shortened)) – \(record.conclusion.recordedThrough.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline.bold()).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        DurationSummaryView(review.duration, showCompleteness: false)
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                        if !record.pauses.isEmpty {
                            Text("已扣除主动暂停").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(record.startedAt, format: .dateTime.year().month().day())
                        .font(.caption).foregroundStyle(.secondary)
                    TrainingRecordStatusView(record)
                }
                metrics(review)
                if review.countingPolicyRequired { ReviewNotice("计数规则待确认") }
                if let message = ReviewText.energyCompleteness(review.activeEnergy.completeness) {
                    ReviewNotice(message)
                }
                HeartRateReviewView(
                    review.heartRate, showSummary: false,
                    recordedInterval: record.startedAt...record.conclusion.recordedThrough
                )
                segmentCard(review, record: record, exporting: exporting)
            case .failure:
                Text(record.startedAt, format: .dateTime.year().month().day().hour().minute()).font(.headline)
                TrainingRecordStatusView(record)
                ReviewNotice("统计暂不可用，原始记录仍保留。未用 0 替代缺失结果。")
            }
            notesCard(record, exporting: exporting)
            CourseAdviceView(content: record.startSnapshot.content,
                             recommendations: record.startSnapshot.recommendations,
                             catalog: catalog, frozen: true, grouped: true)
            ReviewCard { TrainingHealthStatusView(record.conclusion) }
            if !exporting, onDelete != nil {
                Button("删除训练记录", role: .destructive) { confirmingDelete = true }
                    .disabled(deleting)
                if let deletionIssue { ReviewNotice(deletionIssue) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func metrics(_ review: TrainingReview) -> some View {
        let columns = dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
            metricCard("平均心率", heartValue(review.heartRate.summary, maximum: false))
            metricCard("最高心率", heartValue(review.heartRate.summary, maximum: true))
            ReviewCard {
                EnergySummaryView(review.activeEnergy, showCompleteness: false)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            }
        }
    }

    private func metricCard(_ title: String, _ value: String) -> some View {
        ReviewCard {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title3.bold()).minimumScaleFactor(0.75).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        }
    }

    private func heartValue(_ summary: HeartRateSummary, maximum: Bool) -> String {
        switch summary {
        case .noData: "暂无数据"
        case .available(let average, let peak, _):
            (maximum ? peak.value : average.value).formatted(.number.precision(.fractionLength(0)))
        }
    }

    private func segmentCard(_ review: TrainingReview, record: TrainingRecord, exporting: Bool) -> some View {
        ReviewCard {
            ForEach(Array(review.segments.enumerated()), id: \.offset) { index, segment in
                if index > 0 { Divider() }
                HStack(alignment: .center, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2).fill(SlashWODColor.accent.color(for: exporting ? .light : scheme))
                        .frame(width: 4, height: 27)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ReviewText.part(segment.segment.part)).font(.subheadline.bold())
                        Text("\(segment.segment.interval.start.formatted(date: .omitted, time: .shortened)) – \(segment.segment.interval.end.formatted(date: .omitted, time: .shortened)) · 含休息与准备")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    DurationSummaryView(segment.duration, showCompleteness: false).font(.subheadline.bold())
                }
            }
            ForEach(TrainingPart.allCases, id: \.self) { part in
                if !record.startSnapshot.content[part].text.isEmpty &&
                    !review.segments.contains(where: { $0.segment.part == part }) {
                    Divider()
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 2).fill(.gray.opacity(0.45)).frame(width: 4, height: 27)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ReviewText.part(part)).font(.subheadline.bold())
                            Text("已跳过，未生成分段").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func notesCard(_ record: TrainingRecord, exporting: Bool) -> some View {
        ReviewCard {
            HStack {
                Text("实际完成补记").font(.headline)
                Spacer()
                if !exporting { Button("编辑") { onNotes(record) }.frame(minHeight: 44) }
            }
            ForEach(TrainingPart.allCases, id: \.self) { part in
                if !record.startSnapshot.content[part].text.isEmpty ||
                    ReviewText.notes(record.notes, part: part) != nil {
                    Text(ReviewText.part(part)).font(.caption.bold()).foregroundStyle(.secondary)
                    Text(ReviewText.notes(record.notes, part: part).flatMap { $0.isEmpty ? nil : $0 } ?? "未补记")
                }
            }
        }
    }

    #if os(iOS)
    private func shareWholePage() {
        // 渲染非 ScrollView 内容；图片高度由完整内容决定，包含屏幕外卡片。
        let content = detailContent(for: record, exporting: true)
            .padding(20)
            .frame(width: 393)
            .background(SlashWODColor.background.color(for: .light))
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: 393, height: nil)
        renderer.scale = min(displayScale, 2)
        if let image = renderer.uiImage { shareImage = DetailShareImage(image: image) }
        else { shareFailure = true }
    }
    #endif
}

#if os(iOS)
private struct DetailShareImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct DetailActivitySheet: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
