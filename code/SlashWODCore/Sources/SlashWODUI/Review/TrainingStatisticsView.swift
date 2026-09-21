import SlashWODCore
import SwiftUI

public struct TrainingStatisticsView: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme
    private let records: [TrainingRecord]
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onDelete: ((TrainingRecord) async throws -> Void)?
    private let onNotes: (TrainingRecord) -> Void
    private let currentRecord: ((SessionID) -> TrainingRecord?)?
    @State private var displayedMonth: Date

    public init(records: [TrainingRecord], calendar: Calendar, initialDate: Date,
                catalog: MovementCatalog?, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil, onNotes: @escaping (TrainingRecord) -> Void) {
        self.records = records; self.calendar = calendar; self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete; self.currentRecord = currentRecord
        _displayedMonth = State(initialValue: initialDate)
    }
    public var body: some View {
        ReviewPage {
            AdaptiveRow {
                Button { moveMonth(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("上个月")
                Spacer()
                Text(displayedMonth, format: .dateTime.year().month()).font(.title2.bold())
                Spacer()
                Button { moveMonth(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("下个月")
            }
            switch statistics {
            case .success(let value):
                calendarCard(value)
                MonthSummaryCard(MonthlyPresentation(value))
                if value.recordsByDay.isEmpty { Text("本月还没有训练记录。录入内容不会计为训练。") }
            case .failure:
                ReviewNotice("统计暂不可用，未将读取失败显示为 0。请重新打开统计页。")
            }
        }
        .navigationTitle("统计")
    }
    private var statistics: Result<MonthlyStatistics, any Error> {
        Result {
            let parts = calendar.dateComponents([.year, .month], from: displayedMonth)
            let month = try YearMonth(year: parts.year!, month: parts.month!)
            return try TrainingStatistics.monthly(records: records, month: month, calendar: calendar)
        }
    }
    private func moveMonth(_ offset: Int) {
        if let next = calendar.date(byAdding: .month, value: offset, to: displayedMonth) { displayedMonth = next }
    }
    @ViewBuilder private func calendarCard(_ value: MonthlyStatistics) -> some View {
        if let interval = calendar.dateInterval(of: .month, for: displayedMonth),
           let range = calendar.range(of: .day, in: .month, for: displayedMonth) {
            let leading = (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
            ReviewCard {
                if size.isAccessibilitySize {
                    ForEach(Array(range), id: \.self) { number in
                        if let day = try? CalendarDay(year: calendar.component(.year, from: interval.start),
                                                       month: calendar.component(.month, from: interval.start), day: number) {
                            let entries = value.recordsByDay[day] ?? []
                            NavigationLink {
                                TrainingDayListView(day: day, records: entries, calendar: calendar,
                                    catalog: catalog, currentRecord: currentRecord, onDelete: onDelete, onNotes: onNotes)
                            } label: {
                                Text("\(number) 日 · \(entries.isEmpty ? "无训练记录" : "\(entries.count) 次训练")\(entries.contains { $0.conclusion.isInterrupted } ? " · 训练中断" : "")")
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                } else {
                // 横向容器在较窄设备仍提供完整 44 pt 日历命中区域。
                ScrollView(.horizontal) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 0), count: 7), spacing: 4) {
                    ForEach(0..<7, id: \.self) { index in
                        Text(calendar.veryShortWeekdaySymbols[(index + calendar.firstWeekday - 1) % 7]).font(.caption)
                    }
                    ForEach(0..<leading, id: \.self) { _ in Text(" ").frame(minHeight: 44).accessibilityHidden(true) }
                    ForEach(Array(range), id: \.self) { number in
                        if let day = try? CalendarDay(year: calendar.component(.year, from: interval.start),
                                                       month: calendar.component(.month, from: interval.start), day: number) {
                            let entries = value.recordsByDay[day] ?? []
                            NavigationLink {
                                TrainingDayListView(day: day, records: entries, calendar: calendar,
                                                    catalog: catalog, currentRecord: currentRecord, onDelete: onDelete, onNotes: onNotes)
                            } label: {
                                VStack(spacing: 3) {
                                    Text("\(number)").monospacedDigit()
                                    Image(systemName: entries.contains { $0.conclusion.isInterrupted } ? "exclamationmark.circle.fill" : "circle.fill")
                                        .font(.system(size: 8)).opacity(entries.isEmpty ? 0 : 1)
                                }.frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .accessibilityLabel("\(ReviewText.day(day))，\(entries.isEmpty ? "无训练记录" : "有训练记录，查看列表")\(entries.contains { $0.conclusion.isInterrupted } ? "，含中断记录" : "")")
                        }
                    }
                }.frame(minWidth: 308)
                }
                }
                Text("点击日期查看当天各次训练").font(.caption)
                    .foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                AdaptiveRow { Label("有训练", systemImage: "circle.fill"); Label("含中断记录", systemImage: "exclamationmark.circle.fill") }.font(.caption)
            }
        }
    }
}

public struct MonthSummaryCard: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme
    public let presentation: MonthlyPresentation
    public init(_ presentation: MonthlyPresentation) { self.presentation = presentation }
    public var body: some View {
        ReviewCard {
            Text(presentation.heading).font(.headline)
            if let policy = presentation.policyNotice { Text(policy).font(.footnote) }
            LazyVGrid(columns: size.isAccessibilitySize ? [GridItem(.flexible(), alignment: .leading)] : [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 18) {
                VStack(alignment: .leading) { Text("训练天数").font(.caption); Text("\(presentation.totals.trainingDays) 天").font(.title3.bold()).monospacedDigit() }
                VStack(alignment: .leading) { Text("训练次数").font(.caption); Text("\(presentation.totals.trainingCount) 次").font(.title3.bold()).monospacedDigit() }
                VStack(alignment: .leading) { Text("累计时长").font(.caption); DurationSummaryView(presentation.totals.duration, showCompleteness: false) }
                EnergySummaryView(presentation.totals.activeEnergy, showCompleteness: false)
            }
            // 设计裁决 5：单个轻量脚注，不使用警告卡片；辅助字号可自然换行以免丢信息。
            if let footnote = presentation.footnote {
                Text(footnote).font(.caption).foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

public struct TrainingDayListView: View {
    @State private var removed: Set<SessionID> = []
    private var visibleRecords: [TrainingRecord] { records.filter { !removed.contains($0.id) } }
    private let day: CalendarDay
    private let records: [TrainingRecord]
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onDelete: ((TrainingRecord) async throws -> Void)?
    private let onNotes: (TrainingRecord) -> Void
    private let currentRecord: ((SessionID) -> TrainingRecord?)?
    public init(day: CalendarDay, records: [TrainingRecord], calendar: Calendar,
                catalog: MovementCatalog?, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil, onNotes: @escaping (TrainingRecord) -> Void) {
        self.day = day; self.records = records; self.calendar = calendar; self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete; self.currentRecord = currentRecord
    }
    public var body: some View {
        ReviewPage {
            if visibleRecords.isEmpty { Text("当天没有训练记录") }
            if !visibleRecords.isEmpty {
                switch Result(catching: {
                    try TrainingStatistics.monthly(records: visibleRecords, month: YearMonth(year: day.year, month: day.month), calendar: calendar)
                }) {
                case .success(let source):
                    let presentation = MonthlyPresentation(source)
                    ReviewCard {
                        if let notice = presentation.policyNotice {
                            Text("\(notice) · 以下为已明确规则记录小计，非当日总量").font(.footnote)
                        }
                        Text("\(presentation.totals.trainingCount) 次训练 · 合计时长")
                        DurationSummaryView(presentation.totals.duration)
                        if let footnote = presentation.footnote { Text(footnote).font(.caption) }
                    }
                case .failure: ReviewNotice("当日汇总暂不可用")
                }
            }
            ForEach(visibleRecords, id: \.id) { record in
                NavigationLink {
                    TrainingDetailView(record: record, calendar: calendar, catalog: catalog, currentRecord: currentRecord,
                        onDelete: onDelete.map { action in { record in
                            try await action(record)
                            removed.insert(record.id)
                        } }, onNotes: onNotes)
                } label: {
                    ReviewCard {
                        Text(record.startedAt, format: .dateTime.hour().minute()).font(.headline)
                        Text("\(record.conclusion.isInterrupted ? "记录截至" : "结束于") \(record.conclusion.recordedThrough.formatted(date: .omitted, time: .shortened))").font(.caption)
                        if record.conclusion.isInterrupted { ReviewNotice("中断记录 · 数据不完整") }
                        if let review = try? TrainingStatistics.review(for: record, calendar: calendar) {
                            DurationSummaryView(review.duration)
                            EnergySummaryView(review.activeEnergy)
                            switch review.heartRate.summary {
                            case .noData: Text("平均／最高心率").font(.caption); NoDataLabel()
                            case .available(let average, let maximum, let completeness):
                                Text("平均／最高心率：\(average.value, format: .number.precision(.fractionLength(0))) / \(maximum.value, format: .number.precision(.fractionLength(0))) bpm").font(.footnote)
                                if completeness == .incomplete, review.heartRate.completeness != .incomplete { ReviewNotice("心率数据不完整") }
                            }
                            if review.heartRate.completeness == .incomplete { ReviewNotice("心率数据不完整") }
                            if review.countingPolicyRequired { Text("计数规则待确认").font(.footnote) }
                        } else { ReviewNotice("统计暂不可用") }
                        TrainingHealthStatusView(record.conclusion)
                        Text(TrainingPart.allCases.contains { !(ReviewText.notes(record.notes, part: $0) ?? "").isEmpty } ? "已补记实际完成" : "未补记").font(.caption)
                        Text("查看本次训练详情").font(.footnote)
                    }
                }.buttonStyle(.plain)
            }
        }.navigationTitle(ReviewText.day(day))
    }
}
