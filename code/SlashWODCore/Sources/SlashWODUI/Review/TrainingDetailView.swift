import SlashWODCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

public struct TrainingDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strengthLogAI) private var strengthAI
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var scheme
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var editingStrength = false
    @State private var clearingStrength = false
    @State private var strengthIssue: String?
    private let strengthRepository: (any TrainingReviewRepository)?
    @State private var deletionIssue: String?
    #if os(iOS)
    @State private var shareImage: DetailShareImage?
    @State private var shareFailure = false
    #endif
    private let onDelete: ((TrainingRecord) async throws -> Void)?
    private let initialRecord: TrainingRecord
    private let currentRecord: ((SessionID) -> TrainingRecord?)?
    private var record: TrainingRecord {
        currentRecord?(initialRecord.id)
            ?? strengthRepository?.snapshot().contents.trainings.first { $0.id == initialRecord.id }
            ?? initialRecord
    }
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onNotes: (TrainingRecord) -> Void

    public init(record: TrainingRecord, calendar: Calendar, catalog: MovementCatalog?, strengthRepository: (any TrainingReviewRepository)? = nil, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil, onNotes: @escaping (TrainingRecord) -> Void) {
        self.initialRecord = record; self.currentRecord = currentRecord; self.calendar = calendar
        self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete
        self.strengthRepository = strengthRepository
    }

    public var body: some View {
        ReviewPage(topPadding: 12) { detailContent(for: record, exporting: false) }
            .navigationTitle(ReviewText.dateTitle(record.startedAt, calendar: calendar))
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
            .sheet(isPresented: $editingStrength) {
                if let strengthRepository, let catalog {
                    StrengthLogEditorView(record: record, repository: strengthRepository, catalog: catalog,
                        gateway: strengthAI?.gateway, settings: strengthAI?.settings)
                }
            }
            .confirmationDialog("清除实际完成核对？", isPresented: $clearingStrength, titleVisibility: .visible) {
                Button("清除核对", role: .destructive) {
                    do { _ = try strengthRepository?.saveStrengthLog(nil, for: record.id, expecting: record.strengthLog) }
                    catch { strengthIssue = "清除失败，请重新打开详情后重试。" }
                }
            } message: { Text("清除后，这次训练不再计入相对容量。") }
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
            if exporting { Text(ReviewText.dateTitle(record.startedAt, calendar: calendar)).font(.title2.bold()) }
            switch result {
            case .success(let review):
                VStack(alignment: .leading, spacing: 7) {
                    Text("\(record.startedAt.formatted(date: .omitted, time: .shortened)) – \(record.conclusion.recordedThrough.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline.bold()).foregroundStyle(.secondary)
                    AdaptiveRow(spacing: 8) {
                        DurationSummaryView(review.duration, showCompleteness: false)
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                        if !record.pauses.isEmpty {
                            Text("已扣除主动暂停").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    TrainingRecordStatusView(record)
                }
                metrics(review)
                if review.countingPolicyRequired { ReviewNotice("本次训练暂未计入汇总") }
                if let message = ReviewText.energyCompleteness(review.activeEnergy.completeness) {
                    ReviewNotice(message)
                }
                HeartRateReviewView(
                    review.heartRate, showSummary: false,
                    recordedInterval: record.startedAt...record.conclusion.recordedThrough, rounds: record.rounds,
                    selectionEnabled: !exporting
                )
            case .failure:
                Text("\(record.startedAt.formatted(date: .omitted, time: .shortened)) – \(record.conclusion.recordedThrough.formatted(date: .omitted, time: .shortened))").font(.headline)
                TrainingRecordStatusView(record)
                ReviewNotice("统计暂不可用，原始记录仍保留。未用 0 替代缺失结果。")
            }
            HeartRateLoadCard(snapshot: record.heartRateLoad).id("heart-rate-load")
            if !exporting, record.localSave == .saved,
               record.hasStrengthAndSkillSegment {
                ReviewCard {
                    Text("力量／技巧 · 相对容量").font(.headline)
                    if let log = record.strengthLog {
                        StrengthVolumeSummary(log: log, catalog: catalog)
                        if strengthRepository != nil {
                            Button("编辑核对") { editingStrength = true }
                            Button("清除核对", role: .destructive) { clearingStrength = true }
                        }
                    } else if strengthRepository != nil {
                        Button("核对实际完成") { editingStrength = true }
                    }
                    if let strengthIssue { ReviewNotice(strengthIssue) }
                }.id("strength-volume")
            }
            partReviews(record, review: try? result.get(), exporting: exporting)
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
                EnergySummaryView(review.activeEnergy, showCompleteness: false, showsUnit: true)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            }
        }
    }

    private func metricCard(_ title: String, _ value: String) -> some View {
        ReviewCard {
            VStack(alignment: .leading, spacing: 6) {
                // 与活动热量标题行的说明按钮同高，三张卡数值对齐。
                Text(title).font(.caption).foregroundStyle(.secondary).frame(minHeight: 24)
                // 数字大、单位小，标准字号下同一行显示；无数据时不加单位。
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value).font(.title3.bold())
                    if value != "暂无数据" { Text("bpm").font(.caption.bold()).foregroundStyle(.secondary) }
                }
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.7)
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

    @ViewBuilder private func partReviews(_ record: TrainingRecord, review: TrainingReview?, exporting: Bool) -> some View {
        let snapshot = record.startSnapshot
        ReviewAlignedRow(alignment: .firstTextBaseline) {
            Text("分部分复盘").font(.title3.bold())
        } trailing: {
            Text("按开练时的课表和建议").font(.caption).foregroundStyle(.secondary)
        }
        AdviceStatusView(recommendations: snapshot.recommendations, frozen: true)
        if let text = snapshot.recommendations.introduction {
            ReviewCard {
                Text("本次个人建议 · 仅供参考（旧版整体建议）").font(.caption.bold())
                    .foregroundStyle(SlashWODColor.accent.color(for: exporting ? .light : scheme))
                Text(text).lineSpacing(5)
            }
        }
        ForEach(TrainingPart.allCases, id: \.self) { part in
            if !snapshot.content[part].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let segments = review?.segments.filter { $0.segment.part == part } ?? []
                let roundCount = record.rounds?.filter { $0.part == part }.count ?? 0
                let skipped = !record.segments.contains { $0.part == part } && roundCount == 0
                let note = ReviewText.notes(record.notes, part: part)
                    .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                ReviewCard {
                    HStack(alignment: .center, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill((skipped ? SlashWODColor.unknown : .accent).color(for: exporting ? .light : scheme))
                            .frame(width: 4, height: 34)
                        ReviewAlignedRow(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ReviewText.part(part)).font(.headline)
                                    .foregroundStyle(skipped ? .secondary : .primary)
                                if skipped {
                                    Text("已跳过，未生成分段").font(.caption).foregroundStyle(.secondary)
                                } else if segments.isEmpty {
                                    ReviewNotice("分段统计暂不可用")
                                } else {
                                    ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                                        Text("\(segment.segment.interval.start.formatted(date: .omitted, time: .shortened)) – \(segment.segment.interval.end.formatted(date: .omitted, time: .shortened))\(index == 0 ? " · 含休息与准备" : "")")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } trailing: {
                            if skipped {
                                Text("—").font(.title3.bold()).foregroundStyle(.secondary)
                            } else {
                                VStack(alignment: .trailing, spacing: 4) {
                                    if roundCount > 0 { Text("\(roundCount) 轮").font(.subheadline.bold()) }
                                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                                        DurationSummaryView(segment.duration, showCompleteness: false)
                                            .font(.title3.bold()).monospacedDigit()
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center) {
                            Text("实际完成").font(.caption.bold()).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            if !exporting {
                                Button { onNotes(record) } label: {
                                    Text(note == nil ? "补记" : "编辑")
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(SlashWODColor.accent.color(for: scheme))
                                // 保留 44pt 命中区，仅压缩参与排版的上下留白。
                                .padding(.vertical, -12)
                            }
                        }
                        Text(note ?? "未补记")
                            .foregroundStyle(note == nil ? .secondary : .primary)
                    }
                    Divider()
                    Text("原始要求").font(.caption.bold()).foregroundStyle(.secondary)
                    Text(snapshot.content[part].text).lineSpacing(5)
                    if let unitNote = snapshot.content[part].weightUnitNote { ReviewNotice(unitNote) }
                    PartAdviceView(recommendations: snapshot.recommendations, part: part, catalog: catalog)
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
