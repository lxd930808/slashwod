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
    @State private var reviewRoute: ReviewRoute?
    private let strengthRepository: (any TrainingReviewRepository)?
    @State private var deletionIssue: String?
    @State private var choosingRepeatDay = false
    @State private var repeatMessage: String?
    #if os(iOS)
    @State private var shareImage: DetailShareImage?
    @State private var shareFailure = false
    @State private var showingShareStudio = false
    #endif
    private let onDelete: ((TrainingRecord) async throws -> Void)?
    private let initialRecord: TrainingRecord
    private let currentRecord: ((SessionID) -> TrainingRecord?)?
    private var record: TrainingRecord {
        currentRecord?(initialRecord.id)
            ?? strengthRepository?.detailedRecord(id: initialRecord.id)
            ?? initialRecord
    }
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onNotes: (TrainingRecord) -> Void
    private let onRepeat: ((TrainingRecord, SharedCourseDestination) throws -> Void)?

    public init(record: TrainingRecord, calendar: Calendar, catalog: MovementCatalog?, strengthRepository: (any TrainingReviewRepository)? = nil, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil,
                onRepeat: ((TrainingRecord, SharedCourseDestination) throws -> Void)? = nil, onNotes: @escaping (TrainingRecord) -> Void) {
        self.initialRecord = record; self.currentRecord = currentRecord; self.calendar = calendar
        self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete
        self.strengthRepository = strengthRepository
        self.onRepeat = onRepeat
    }

    public var body: some View {
        let record = self.record
        ReviewPage(topPadding: 12) { detailContent(for: record, exporting: false) }
            .navigationTitle(ReviewText.dateTitle(record.startedAt, calendar: calendar))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("海报／贴纸", systemImage: "photo.on.rectangle") { showingShareStudio = true }
                        Button("完整复盘长图", systemImage: "doc.richtext", action: shareWholePage)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 20, weight: .medium))
                            .frame(width: 44, height: 44, alignment: .center)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("分享训练")
                }
            }
            .sheet(isPresented: $showingShareStudio) {
                NavigationStack { SocialShareStudioView(record: record) }
            }
            .sheet(item: $shareImage) { DetailActivitySheet(image: $0.image) }
            .alert("图片生成失败", isPresented: $shareFailure) {
                Button("知道了", role: .cancel) {}
            } message: { Text("请稍后重试。训练记录没有改变。") }
            #endif
            .sheet(item: $reviewRoute) { route in
                if let strengthRepository, let catalog {
                    switch route {
                    case .completion(let record):
                        UnifiedCompletionSheetView(record: record, repository: strengthRepository, catalog: catalog,
                            calendar: calendar, gateway: strengthAI?.gateway)
                    case .binding(let record):
                        #if os(iOS)
                        NavigationStack {
                            FreeWorkoutBindView(record: record, repository: strengthRepository, calendar: calendar)
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) { Button("取消") { reviewRoute = nil } }
                                }
                        }
                        #endif
                    case .highlights(let record):
                        let coordinator = UnifiedCompletionCoordinator(repository: strengthRepository, catalog: catalog, calendar: calendar)
                        PRCelebrationModalView(highlights: record.prHighlights, synced: false,
                            onSync: { try coordinator.syncHighlights(for: record) }, onDone: { reviewRoute = nil })
                    }
                }
            }
            .confirmationDialog("将原课表排到哪一天？", isPresented: $choosingRepeatDay, titleVisibility: .visible) {
                ForEach(SharedCourseDestination.allCases, id: \.self) { destination in
                    Button(destination.title) {
                        do {
                            try onRepeat?(record, destination)
                            repeatMessage = destination == .today ? "已设为今日待练" : "已加入明日排期"
                        } catch {
                            repeatMessage = "课表未能加入排期，请重试。"
                        }
                    }
                }
            }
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
            if record.wodScore != nil || !record.prHighlights.isEmpty {
                TrainingScoreCard(record: record)
            }
            TrainingEffortSummary(record: record)
            switch result {
            case .success(let review):
                ReviewCard {
                    V3SectionTitle("训练概览")
                    Text("\(record.startedAt.formatted(date: .omitted, time: .shortened)) – \(record.conclusion.recordedThrough.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline.bold()).foregroundStyle(.secondary)
                    if let venue = record.startSnapshot.boxReference?.boxName {
                        Text(venue).font(.caption).foregroundStyle(.secondary)
                    }
                    AdaptiveRow(spacing: 8) {
                        DurationSummaryView(review.duration, showCompleteness: false)
                            .font(.system(size: 40, weight: .bold, design: .rounded))
                        VStack(alignment: .leading, spacing: 3) {
                            if record.segments.contains(where: { $0.kind == .transition }) {
                                Text("有效正式运动时长")
                                Text("阶段过渡喘息时长 · \(ReviewText.duration(record.transitionDuration))")
                            }
                            if !record.pauses.isEmpty { Text("已扣除主动暂停") }
                        }.font(.caption).foregroundStyle(.secondary)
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
                if record.heartRate.isSharded { ReviewNotice("原始心率曲线暂不可用") }
            case .failure:
                V3SectionTitle("\(record.startedAt.formatted(date: .omitted, time: .shortened)) – \(record.conclusion.recordedThrough.formatted(date: .omitted, time: .shortened))")
                TrainingRecordStatusView(record)
                ReviewNotice("统计暂不可用，原始记录仍保留。未用 0 替代缺失结果。")
            }
            if !record.heartRate.gaps.isEmpty {
                ReviewNotice("检测到传感器断档，曲线在断档处留空。均值仅按有效实测样本计算，未填 0。")
            }
            let laps = LapSplitAnalyzer.analyze(record: record)
            if !laps.isEmpty || record.rounds?.isEmpty == false {
                LapSplitCard(analyses: laps, record: record)
            }
            #if os(iOS)
            if !exporting { WhiteboardPhotosView(ids: record.whiteboardImages) }
            #endif
            HeartRateLoadCard(snapshot: record.heartRateLoad).id("heart-rate-load")
            if record.localSave == .saved {
                completionSummary(record, exporting: exporting)
            }
            let unassigned = record.segments.filter { $0.kind == .active && FreeWorkoutBinder.isUnmapped($0.stageID) }
            if !unassigned.isEmpty {
                ReviewCard {
                    V3SectionTitle("未匹配的实测分段")
                    ForEach(Array(unassigned.enumerated()), id: \.offset) { _, segment in
                        DurationSummaryView(.available(seconds: segment.totalDuration(excluding: record.pauses),
                            completeness: record.conclusion.isInterrupted ? .incomplete : .complete), showCompleteness: false)
                    }
                }
            }
            if !record.segments.filter({ $0.kind == .transition }).isEmpty {
                ReviewCard {
                    V3SectionTitle("阶段过渡")
                    ForEach(Array(record.segments.filter { $0.kind == .transition }.enumerated()), id: \.offset) { _, segment in
                        DurationSummaryView(.available(seconds: segment.totalDuration(excluding: record.pauses),
                            completeness: record.conclusion.isInterrupted ? .incomplete : .complete), showCompleteness: false)
                    }
                }
            }
            if !exporting, let log = record.strengthLog, record.hasStrengthAndSkillSegment {
                ReviewCard {
                    V3SectionTitle("力量／技巧 · 相对容量")
                    StrengthVolumeSummary(log: log, catalog: catalog)
                }.id("strength-volume")
            }
            partReviews(record, review: try? result.get(), exporting: exporting)
            ReviewCard { TrainingHealthStatusView(record.conclusion) }
            if !exporting, onRepeat != nil, record.localSave == .saved,
               record.startSnapshot.content.effectiveStages.contains(where: {
                   !$0.isWarmup && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
               }) {
                Button("用此课表再练一次", systemImage: "arrow.clockwise") { choosingRepeatDay = true }
                    .buttonStyle(DesignButtonStyle(primary: false))
                if let repeatMessage { Text(repeatMessage).font(.footnote).foregroundStyle(.secondary) }
            }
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
            V3SectionTitle("分部分复盘")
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
                let segments = review?.segments.filter {
                    $0.segment.kind == .active && $0.segment.part == part && !FreeWorkoutBinder.isUnmapped($0.segment.stageID)
                } ?? []
                let roundCount = record.rounds?.filter { $0.part == part && !FreeWorkoutBinder.isUnmapped($0.stageID) }.count ?? 0
                let skipped = !record.segments.contains {
                    $0.kind == .active && $0.part == part && !FreeWorkoutBinder.isUnmapped($0.stageID)
                } && roundCount == 0
                let note = ReviewText.notes(record.notes, part: part)
                    .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                ReviewCard {
                    HStack(alignment: .center, spacing: 10) {
                        SlashBrandMark()
                            .foregroundStyle((skipped ? SlashWODColor.unknown : .accent).color(for: exporting ? .light : scheme))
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
                        Text("实际完成").font(.caption.bold()).foregroundStyle(.secondary)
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

    private func completionSummary(_ record: TrainingRecord, exporting: Bool) -> some View {
        ReviewCard {
            V3SectionTitle("练后复盘")
            if !record.prHighlights.isEmpty, !exporting, strengthRepository != nil, catalog != nil {
                Button("查看 PR 高光") { reviewRoute = .highlights(record) }
            }
            if !exporting {
                Button("记录实际完成") {
                    if strengthRepository != nil, catalog != nil { reviewRoute = .completion(record) }
                    else { onNotes(record) }
                }.buttonStyle(DesignButtonStyle())
                #if os(iOS)
                if record.isFreeWorkout, strengthRepository != nil, catalog != nil {
                    Button("补绑课表") { reviewRoute = .binding(record) }
                        .buttonStyle(DesignButtonStyle(primary: false))
                }
                #endif
            }
        }
    }

    private enum ReviewRoute: Identifiable {
        case completion(TrainingRecord), binding(TrainingRecord), highlights(TrainingRecord)

        var id: String {
            switch self {
            case .completion: "completion"
            case .binding: "binding"
            case .highlights: "highlights"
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

struct TrainingEffortSummary: View {
    let checkIn: PreWorkoutCheckIn?
    let rpe: Int?

    init(record: TrainingRecord) {
        checkIn = record.startSnapshot.preWorkoutCheckIn
        rpe = record.completionRPE ?? record.wodScore?.rpe
    }

    var body: some View {
        if checkIn != nil || rpe != nil {
            ReviewCard {
                AdaptiveRow(spacing: 16) {
                    if let checkIn {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("开练前自评").font(.subheadline.bold())
                            Text(checkIn.feeling.label).font(.title2.bold())
                            Text("开练前记录 · \(checkIn.recordedAt.formatted(.dateTime.hour().minute()))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                    if let rpe {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("练后 RPE").font(.subheadline.bold())
                            Text("\(rpe)/10").font(.title2.bold())
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}
