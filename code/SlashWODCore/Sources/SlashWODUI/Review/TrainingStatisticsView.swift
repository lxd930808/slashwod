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
    @State private var selectedDay: CalendarDay?

    public init(records: [TrainingRecord], calendar: Calendar, initialDate: Date,
                catalog: MovementCatalog?, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil, onNotes: @escaping (TrainingRecord) -> Void) {
        self.records = records; self.calendar = calendar; self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete; self.currentRecord = currentRecord
        _displayedMonth = State(initialValue: initialDate)
    }
    public var body: some View {
        ReviewPage(topPadding: 4) {
            DesignPageTitle("统计")
            switch statistics {
            case .success(let value):
                calendarCard(value)
                MonthSummaryCard(MonthlyPresentation(value))
                WODTypeCard(counts: value.wodTypeCounts)
                if value.recordsByDay.isEmpty { Text("本月还没有训练记录。录入内容不会计为训练。") }
            case .failure:
                ReviewNotice("统计暂不可用，未将读取失败显示为 0。请重新打开统计页。")
            }
        }
        .navigationTitle("统计")
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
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
            AdaptiveRow {
                Button { moveMonth(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("上个月")
                Spacer()
                Text(displayedMonth, format: .dateTime.year().month()).font(.headline)
                Spacer()
                Button { moveMonth(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("下个月")
            }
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
                                        .foregroundStyle(selectedDay == day ? .white : SlashWODColor.textPrimary.color(for: scheme))
                                        .frame(width: 32, height: 32)
                                        .background(selectedDay == day ? SlashWODColor.accent.color(for: scheme) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                                    Image(systemName: entries.contains { $0.conclusion.isInterrupted } ? "exclamationmark.circle.fill" : "circle.fill")
                                        .font(.system(size: 5)).opacity(entries.isEmpty ? 0 : 1)
                                        .foregroundStyle((entries.contains { $0.conclusion.isInterrupted } ? SlashWODColor.attention : .accent).color(for: scheme))
                                }.frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .simultaneousGesture(TapGesture().onEnded { selectedDay = day })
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

public struct WODTypeCard: View {
    @Environment(\.dynamicTypeSize) private var size
    public let counts: [WODType: Int]
    public init(counts: [WODType: Int]) { self.counts = counts }
    public var body: some View {
        ReviewCard {
            Text("WOD 类型").font(.headline)
            if counts.isEmpty {
                Text("本月暂无有 WOD 内容的训练").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(WODType.allCases.filter { (counts[$0] ?? 0) > 0 }, id: \.self) { type in
                AdaptiveRow {
                    Text(type.rawValue)
                    if !size.isAccessibilitySize { Spacer(minLength: 8) }
                    Text("\(counts[type] ?? 0) 次").monospacedDigit()
                }.accessibilityElement(children: .combine)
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
        VStack(alignment: .leading, spacing: 10) {
            if let policy = presentation.policyNotice { Text(policy).font(.footnote) }
            LazyVGrid(columns: size.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                ReviewCard { Text("训练天数").font(.caption).foregroundStyle(.secondary); Text("\(presentation.totals.trainingDays) 天").font(.title2.bold()) }
                ReviewCard { Text("训练次数").font(.caption).foregroundStyle(.secondary); Text("\(presentation.totals.trainingCount) 次").font(.title2.bold()) }
                ReviewCard { Text("累计时长").font(.caption).foregroundStyle(.secondary); DurationSummaryView(presentation.totals.duration, showCompleteness: false).font(.title2.bold()) }
                ReviewCard { EnergySummaryView(presentation.totals.activeEnergy, showCompleteness: false) }
            }
            if let footnote = presentation.footnote {
                Label(footnote, systemImage: "info.circle").font(.caption).foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityLabel(presentation.heading)
    }
}

public struct TrainingDayListView: View {
    @Environment(\.colorScheme) private var scheme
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
    private var dayTitle: String {
        guard let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)) else { return ReviewText.day(day) }
        return "\(day.month)月\(day.day)日 " + calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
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
                    VStack(alignment: .leading, spacing: 6) {
                        if let notice = presentation.policyNotice {
                            Text("\(notice) · 以下为已明确规则记录小计，非当日总量").font(.footnote)
                        }
                        AdaptiveRow(spacing: 4) {
                            Text("\(presentation.totals.trainingCount) 次训练 · 合计")
                            DurationSummaryView(presentation.totals.duration, showCompleteness: false)
                        }.font(.subheadline).foregroundStyle(.secondary)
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
                        AdaptiveRow(spacing: 8) {
                            Text("\(record.startedAt.formatted(date: .omitted, time: .shortened)) – \(record.conclusion.isInterrupted ? "记录截至 " : "")\(record.conclusion.recordedThrough.formatted(date: .omitted, time: .shortened))")
                                .font(.caption.bold()).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        if record.conclusion.isInterrupted { ReviewNotice("训练中断 · 数据不完整") }
                        if let review = try? TrainingStatistics.review(for: record, calendar: calendar) {
                            AdaptiveRow(spacing: 8) {
                                DurationSummaryView(review.duration, showCompleteness: false).font(.title.bold())
                                Text(record.segments.map { ReviewText.part($0.part) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            AdaptiveRow(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("平均／最高心率").font(.caption).foregroundStyle(.secondary)
                                    switch review.heartRate.summary {
                                    case .noData: NoDataLabel()
                                    case .available(let average, let maximum, _):
                                        Text("\(average.value, format: .number.precision(.fractionLength(0))) / \(maximum.value, format: .number.precision(.fractionLength(0))) bpm").font(.subheadline.bold())
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                    .background(SlashWODColor.background.color(for: scheme), in: RoundedRectangle(cornerRadius: 11))
                                EnergySummaryView(review.activeEnergy, showCompleteness: false)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                    .background(SlashWODColor.background.color(for: scheme), in: RoundedRectangle(cornerRadius: 11))
                            }
                            if review.heartRate.completeness == .incomplete { ReviewNotice("心率数据不完整") }
                            if let message = ReviewText.energyCompleteness(review.activeEnergy.completeness) { ReviewNotice(message) }
                            if review.countingPolicyRequired { Text("计数规则待确认").font(.footnote) }
                        } else { ReviewNotice("统计暂不可用") }
                        TrainingHealthStatusView(record.conclusion).font(.caption)
                        Label(TrainingPart.allCases.contains { !(ReviewText.notes(record.notes, part: $0) ?? "").isEmpty } ? "已补记实际完成" : "未补记", systemImage: "square.and.pencil")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
        }.navigationTitle(dayTitle)
        #if os(iOS)
        .toolbar(.hidden, for: .tabBar)
        #endif
    }
}
