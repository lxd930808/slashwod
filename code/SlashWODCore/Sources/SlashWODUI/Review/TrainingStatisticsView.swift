import SlashWODCore
import SwiftUI

public struct TrainingStatisticsView: View {
    @Environment(\.colorScheme) private var scheme
    private let sourceRecords: [TrainingRecord]
    @State private var removed: Set<SessionID> = []
    private var records: [TrainingRecord] {
        removed.isEmpty ? sourceRecords : sourceRecords.filter { !removed.contains($0.id) }
    }
    private let onOpenReadinessTrend: (() -> Void)?
    @State private var selectedDay: CalendarDay?
    private let strengthRepository: (any TrainingReviewRepository)?
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onDelete: ((TrainingRecord) async throws -> Void)?
    private let onNotes: (TrainingRecord) -> Void
    private let onRepeat: ((TrainingRecord, SharedCourseDestination) throws -> Void)?
    private let currentRecord: ((SessionID) -> TrainingRecord?)?
    @State private var displayedMonth: Date
    @State private var query = ""
    @State private var wodType: WODType?
    @State private var scaling: WorkoutScaling?
    @State private var prOnly = false
    @State private var movementID: MovementID?
    @State private var selectingMovement = false
    @State private var resultLimit = 20
    @FocusState private var searchFocused: Bool

    public init(records: [TrainingRecord], calendar: Calendar, initialDate: Date,
                catalog: MovementCatalog?, strengthRepository: (any TrainingReviewRepository)? = nil, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil,
                onRepeat: ((TrainingRecord, SharedCourseDestination) throws -> Void)? = nil, onOpenReadinessTrend: (() -> Void)? = nil,
                onNotes: @escaping (TrainingRecord) -> Void) {
        self.onOpenReadinessTrend = onOpenReadinessTrend
        self.sourceRecords = records; self.calendar = calendar; self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete; self.currentRecord = currentRecord
        self.strengthRepository = strengthRepository
        self.onRepeat = onRepeat
        _displayedMonth = State(initialValue: initialDate)
    }
    public var body: some View {
        ScrollViewReader { proxy in
            ReviewPage(topPadding: 4) {
                DesignPageTitle("训练统计", subtitle: "\(calendar.component(.year, from: displayedMonth)) 年 / 训练档案") {
                    HStack(spacing: 8) {
                        Button {
                            searchFocused = false
                            withAnimation { proxy.scrollTo("heart-rate-load-statistics", anchor: .top) }
                        } label: { Image(systemName: "chart.xyaxis.line") }
                        .accessibilityLabel("查看近 6 个月趋势")
                        Button { searchFocused = true } label: { Image(systemName: "magnifyingglass") }
                            .accessibilityLabel("搜索训练")
                    }.buttonStyle(V3CircleHeaderButton())
                }
                historySearchControls
                if searching { historyResults }
                switch statistics {
                case .success(let value):
                    monthContent(value) {
                        withAnimation { proxy.scrollTo("selected-training-day", anchor: .top) }
                    }
                    WODTypeCard(counts: value.wodTypeCounts)
                    if let month = try? YearMonth(year: calendar.component(.year, from: displayedMonth),
                                                  month: calendar.component(.month, from: displayedMonth)) {
                        HeartRateLoadStatisticsCard(records: records, month: month, calendar: calendar)
                            .id("heart-rate-load-statistics")
                        RelativeVolumeStatisticsCard(records: records, month: month, calendar: calendar, catalog: catalog)
                            .id("relative-volume-statistics")
                    }
                case .failure:
                    ReviewNotice("统计暂不可用，未将读取失败显示为 0。请重新打开统计页。")
                }
            }
        }
        .navigationTitle("统计")
        #if os(iOS) || os(macOS)
        .sheet(isPresented: $selectingMovement) {
            if let catalog {
                NavigationStack {
                    MovementSelectionView(catalog: catalog, forAbility: false) { movement in
                        movementID = movement.id
                        resultLimit = 20
                    }
                }
            }
        }
        #endif
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    @ViewBuilder func monthContent(_ value: MonthlyStatistics, reveal: @escaping () -> Void = {}) -> some View {
        let presentation = MonthlyPresentation(value)
        let day = value.selection(selectedDay, fallback: try? CalendarDay(date: displayedMonth, calendar: calendar))
        ReviewCard {
            monthNavigation
            MonthSummaryCard(presentation, embedded: true)
            Label("个人纪录 · \(value.personalRecordCount) 项 PR", systemImage: "trophy.fill")
                .font(.subheadline.bold()).foregroundStyle(SlashWODColor.accent.color(for: scheme))
            if let notice = presentation.policyNotice,
               let firstID = presentation.pendingRecordIDs.first,
               let record = records.first(where: { $0.id == firstID }) {
                NavigationLink { detail(record) } label: {
                    ReviewAlignedRow(alignment: .center) {
                        Text(notice).font(.footnote)
                    } trailing: { Image(systemName: "chevron.right") }
                }
                .accessibilityHint(presentation.pendingRecordIDs.count > 1 ? "查看第一条未计入汇总的训练；其余可从日历查看" : "查看未计入汇总的训练")
            }
            Divider()
            TrainingMonthCalendar(calendar: calendar, displayedMonth: displayedMonth, value: value, selection: day) { date, list in
                selectedDay = date
                searchFocused = false
                if list { reveal() }
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { gesture in
            if abs(gesture.translation.width) > abs(gesture.translation.height) * 1.5 {
                moveMonth(gesture.translation.width < 0 ? 1 : -1)
            }
        })
        if let day {
            AdaptiveRow {
                Text("\(day.month) 月 \(day.day) 日").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let onOpenReadinessTrend {
                    Button(action: onOpenReadinessTrend) {
                        HStack { Text("7 天负荷"); Image(systemName: "chevron.right") }.font(.subheadline.bold())
                    }
                }
            }.id("selected-training-day")
            let entries = value.chronologicalRecords(on: day)
            if entries.isEmpty {
                Text(value.recordsByDay.isEmpty ? "本月还没有训练" : "当天没有训练记录")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(entries, id: \.id) { record in
                NavigationLink { detail(record, day: day) } label: {
                    TrainingSessionCard(record: record)
                }.buttonStyle(.plain)
            }
        }
    }

    private var hasFilters: Bool { wodType != nil || scaling != nil || prOnly || movementID != nil }
    private var searching: Bool {
        searchFocused || hasFilters || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var historySearchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField("搜索动作、WOD 名称或备注", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { searchFocused = false }
                if !query.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                }
            }
            .padding(.horizontal, 12).frame(minHeight: 48)
            .background(SlashWODColor.card.color(for: scheme), in: RoundedRectangle(cornerRadius: 14))
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    filterChip("全部", selected: !hasFilters) {
                        wodType = nil
                        scaling = nil
                        prOnly = false
                        movementID = nil
                    }
                    filterChip("新 PR", selected: prOnly) { prOnly.toggle() }
                    ForEach(WorkoutScaling.allCases, id: \.self) { option in
                        filterChip(option.label, selected: scaling == option) { scaling = scaling == option ? nil : option }
                    }
                    ForEach(WODType.allCases, id: \.self) { option in
                        filterChip(option.rawValue, selected: wodType == option) { wodType = wodType == option ? nil : option }
                    }
                    #if os(iOS) || os(macOS)
                    if let catalog {
                        let name = movementID.flatMap { catalog.movement(id: $0)?.chineseName }
                        filterChip(name ?? "动作", selected: movementID != nil) {
                            searchFocused = false
                            selectingMovement = true
                        }
                        if movementID != nil {
                            Button("清除动作筛选", systemImage: "xmark.circle") {
                                movementID = nil
                                resultLimit = 20
                            }.labelStyle(.iconOnly)
                        }
                    }
                    #endif
                }
            }.scrollIndicators(.hidden)
        }.onChange(of: query) { _, _ in resultLimit = 20 }
    }

    private func filterChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            resultLimit = 20
        } label: {
            Text(title).font(.subheadline.bold()).fixedSize()
                .padding(.horizontal, 11).frame(minHeight: 44)
                .foregroundStyle((selected ? SlashWODColor.background : .textPrimary).color(for: scheme))
                .background((selected ? SlashWODColor.textPrimary : .card).color(for: scheme), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var historyResults: some View {
        let matches = TrainingHistorySearch.filter(records: records, query: query, wodType: wodType, scaling: scaling,
            prOnly: prOnly, movementID: movementID, catalog: catalog)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(WODProgressionSeries.aggregate(records: records, matching: Set(matches.map(\.id)))) { series in
                WODProgressionCard(series: series)
            }
            V3SectionTitle("匹配到的训练记录 · \(matches.count)")
            if matches.isEmpty {
                Text("暂无匹配的训练").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(matches.prefix(resultLimit), id: \.id) { record in
                NavigationLink { detail(record) } label: {
                    TrainingSearchResultCard(record: record, calendar: calendar)
                }.buttonStyle(.plain)
            }
            if matches.count > resultLimit {
                Button("查看更多历史训练") { resultLimit += 20 }
                    .buttonStyle(DesignButtonStyle(primary: false))
            }
        }
    }

    private var statistics: Result<MonthlyStatistics, any Error> {
        Result {
            let parts = calendar.dateComponents([.year, .month], from: displayedMonth)
            let month = try YearMonth(year: parts.year!, month: parts.month!)
            return try TrainingStatistics.monthly(records: records, month: month, calendar: calendar)
        }
    }
    private var monthNavigation: some View {
        AdaptiveRow {
            HStack(spacing: 8) {
                Button { moveMonth(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("上个月")
                Text(displayedMonth, format: .dateTime.year().month()).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                Button { moveMonth(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("下个月")
            }
            if !calendar.isDate(displayedMonth, equalTo: Date(), toGranularity: .month) {
                Button("回到本月") { displayedMonth = Date(); selectedDay = nil }
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
            }
        }
    }
    private func moveMonth(_ offset: Int) {
        if let start = calendar.dateInterval(of: .month, for: displayedMonth)?.start,
           let next = calendar.date(byAdding: .month, value: offset, to: start) { displayedMonth = next; selectedDay = nil }
    }
    private func detail(_ record: TrainingRecord, day: CalendarDay? = nil) -> some View {
        TrainingDetailView(record: record, calendar: calendar, catalog: catalog, strengthRepository: strengthRepository,
                           currentRecord: currentRecord, onDelete: onDelete.map { action in { deleted in
                               try await action(deleted)
                               if let day { selectedDay = day }
                               removed.insert(deleted.id)
                           } }, onRepeat: onRepeat, onNotes: onNotes)
    }
}

private struct TrainingMonthCalendar: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme
    let calendar: Calendar
    let displayedMonth: Date
    let value: MonthlyStatistics
    let selection: CalendarDay?
    let select: (CalendarDay, Bool) -> Void

    var body: some View {
        if let interval = calendar.dateInterval(of: .month, for: displayedMonth),
           let range = calendar.range(of: .day, in: .month, for: displayedMonth) {
            let leading = (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
            VStack(alignment: .leading, spacing: 8) {
                if size.isAccessibilitySize {
                    ForEach(Array(range), id: \.self) { number in
                        calendarDay(number, monthStart: interval.start)
                    }
                } else {
                    // ViewThatFits 避免窄屏横向滚动与切月手势争抢；普通设备仍为七列日历。
                    ViewThatFits(in: .horizontal) {
                        calendarGrid(range, leading: leading, monthStart: interval.start)
                            .frame(minWidth: 308)
                        VStack(alignment: .leading) {
                            ForEach(Array(range), id: \.self) { number in
                                calendarDay(number, monthStart: interval.start, list: true)
                            }
                        }
                    }
                }
                if value.recordsByDay.values.joined().contains(where: { $0.conclusion.isInterrupted }) {
                    AdaptiveRow {
                        Label("有训练", systemImage: "circle.fill").foregroundStyle(SlashWODColor.accent.color(for: scheme))
                        Label("含中断记录", systemImage: "minus").foregroundStyle(SlashWODColor.attention.color(for: scheme))
                    }.font(.caption)
                }
            }
        }
    }
    private func calendarGrid(_ range: Range<Int>, leading: Int, monthStart: Date) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 0), count: 7), spacing: 4) {
            ForEach(0..<7, id: \.self) { index in
                Text(calendar.veryShortWeekdaySymbols[(index + calendar.firstWeekday - 1) % 7]).font(.caption)
            }
            ForEach(0..<leading, id: \.self) { _ in Text(" ").frame(minHeight: 44).accessibilityHidden(true) }
            ForEach(Array(range), id: \.self) { number in
                calendarDay(number, monthStart: monthStart)
            }
        }
    }
    @ViewBuilder private func calendarDay(_ number: Int, monthStart: Date, list: Bool = false) -> some View {
        if let day = try? CalendarDay(year: calendar.component(.year, from: monthStart),
                                     month: calendar.component(.month, from: monthStart), day: number) {
            let entries = value.recordsByDay[day] ?? []
            let presentation = TrainingCalendarDayPresentation(day: day, records: entries, calendar: calendar, now: Date())
            Button {
                select(day, list || size.isAccessibilitySize)
            } label: {
                dayLabel(presentation, list: list, selected: selection == day)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(presentation.accessibilityLabel)
            .accessibilityAddTraits(selection == day ? .isSelected : [])
            .accessibilityHint("在月历下方查看当天记录")
        }
    }
    @ViewBuilder private func dayLabel(_ value: TrainingCalendarDayPresentation, list: Bool, selected: Bool) -> some View {
        let fill = (value.includesInterruption ? SlashWODColor.attention : .accent).color(for: scheme)
        if size.isAccessibilitySize || list {
            HStack(alignment: .top) {
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(fill) }
                else if value.count > 0 { Image(systemName: "circle.fill").foregroundStyle(fill).accessibilityHidden(true) }
                Text("\(value.day.day) 日 · \(value.count == 0 ? "无训练记录" : "\(value.count) 次训练")\(value.isToday ? " · 今天" : "")\(value.includesInterruption ? " · 含中断记录" : "")")
                    .foregroundStyle(value.isFuture ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        } else {
            let accent = SlashWODColor.accent.color(for: scheme)
            let selectedInk: SlashWODColor = scheme == .dark ? .background : .card
            let ink: SlashWODColor = selected ? selectedInk : (value.isFuture ? .disabledText : .textPrimary)
            Text("\(value.day.day)").font(.subheadline.bold()).monospacedDigit()
                .foregroundStyle(ink.color(for: scheme))
                .lineLimit(1).minimumScaleFactor(0.7).frame(width: 34, height: 34)
                .background(selected ? accent : accent.opacity(value.count > 0 ? 0.13 : 0), in: Circle())
                .padding(2)
                .overlay { if value.isToday { Circle().strokeBorder(accent, lineWidth: 1.5) } }
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay(alignment: .bottom) {
                    HStack(spacing: 2) {
                        if value.count > 1 {
                            ForEach(0..<2, id: \.self) { _ in Circle().fill(accent).frame(width: 4, height: 4) }
                        }
                        if value.includesInterruption {
                            Capsule().fill(fill).frame(width: 10, height: 4)
                        }
                    }
                }
                .contentShape(Rectangle())
        }
    }
}

public struct WODTypeCard: View {
    @Environment(\.dynamicTypeSize) private var size
    public let counts: [WODType: Int]
    public init(counts: [WODType: Int]) { self.counts = counts }
    public var body: some View {
        ReviewCard {
            V3SectionTitle("WOD 类型")
            if ReviewText.sortedWODTypes(counts).isEmpty {
                Text("本月暂无 WOD 记录").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(ReviewText.sortedWODTypes(counts), id: \.self) { type in
                AdaptiveRow(spacing: 8) {
                    Text(type.rawValue)
                        .frame(width: size.isAccessibilitySize ? nil : 88, alignment: .leading)
                    ProgressView(value: ReviewText.wodProportion(type, counts: counts))
                        .progressViewStyle(WODProportionStyle())
                        .frame(maxWidth: .infinity).accessibilityHidden(true)
                    Text("\(counts[type] ?? 0) 次").monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
            }
        }
    }
}


/// 保留原生 ProgressView 的数值语义，用 SwiftUI 图形保证分享／离屏渲染也显示比例条。
private struct WODProportionStyle: ProgressViewStyle {
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(SlashWODColor.accent.color(for: scheme).opacity(0.12))
                Capsule().fill(SlashWODColor.accent.color(for: scheme))
                    .frame(width: geometry.size.width * (configuration.fractionCompleted ?? 0))
            }
        }.frame(height: 6)
    }
}

public struct MonthSummaryCard: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorScheme) private var scheme
    public let presentation: MonthlyPresentation
    private let embedded: Bool
    public init(_ presentation: MonthlyPresentation) { self.init(presentation, embedded: false) }
    init(_ presentation: MonthlyPresentation, embedded: Bool) {
        self.presentation = presentation
        self.embedded = embedded
    }
    public var body: some View {
        Group {
            if embedded { metrics } else { ReviewCard { metrics } }
        }
            .accessibilityElement(children: .contain).accessibilityLabel(presentation.heading)
    }
    @ViewBuilder private var metrics: some View {
        ViewThatFits(in: .horizontal) {
            if !size.isAccessibilitySize {
                HStack(alignment: .top, spacing: 10) {
                    monthlyMetrics
                }.fixedSize(horizontal: true, vertical: false)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8),
                                     count: size.isAccessibilitySize ? 1 : 2),
                      alignment: .leading, spacing: 12) {
                monthlyMetrics
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if let footnote = presentation.footnote {
            Text(footnote).font(.caption).foregroundStyle(SlashWODColor.textSecondary.color(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder private var monthlyMetrics: some View {
        metric("训练天数", "\(presentation.totals.trainingDays) 天")
        metric("训练次数", "\(presentation.totals.trainingCount) 次")
        metric("累计时长", presentation.durationText)
        EnergySummaryView(presentation.totals.activeEnergy, showCompleteness: false, showsUnit: true,
                          valueFont: .subheadline.bold(), emptyMonth: presentation.isEmptyMonth)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // 与活动热量标题行的说明按钮同高，四列数值保持同一基线。
            Text(title).font(.caption).foregroundStyle(.secondary).frame(minHeight: 24)
            Text(value).font(.subheadline.bold())
                .lineLimit(size.isAccessibilitySize ? nil : 1).minimumScaleFactor(size.isAccessibilitySize ? 1 : 0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}

public struct TrainingDayListView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var removed: Set<SessionID> = []
    private var visibleRecords: [TrainingRecord] { records.filter { !removed.contains($0.id) } }
    private let day: CalendarDay
    private let records: [TrainingRecord]
    private let strengthRepository: (any TrainingReviewRepository)?
    private let calendar: Calendar
    private let catalog: MovementCatalog?
    private let onDelete: ((TrainingRecord) async throws -> Void)?
    private let onNotes: (TrainingRecord) -> Void
    private let onRepeat: ((TrainingRecord, SharedCourseDestination) throws -> Void)?
    private let currentRecord: ((SessionID) -> TrainingRecord?)?
    public init(day: CalendarDay, records: [TrainingRecord], calendar: Calendar,
                catalog: MovementCatalog?, strengthRepository: (any TrainingReviewRepository)? = nil, currentRecord: ((SessionID) -> TrainingRecord?)? = nil, onDelete: ((TrainingRecord) async throws -> Void)? = nil,
                onRepeat: ((TrainingRecord, SharedCourseDestination) throws -> Void)? = nil, onNotes: @escaping (TrainingRecord) -> Void) {
        self.day = day; self.records = records; self.calendar = calendar; self.catalog = catalog; self.onNotes = onNotes; self.onDelete = onDelete; self.currentRecord = currentRecord
        self.strengthRepository = strengthRepository
        self.onRepeat = onRepeat
    }
    private var dayTitle: String {
        guard let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)) else { return ReviewText.day(day) }
        return ReviewText.dateTitle(date, calendar: calendar)
    }
    public var body: some View {
        ReviewPage {
            if visibleRecords.isEmpty { Text("当天没有训练记录") }
            if visibleRecords.count >= 2 {
                switch Result(catching: {
                    try TrainingStatistics.monthly(records: visibleRecords, month: YearMonth(year: day.year, month: day.month), calendar: calendar)
                }) {
                case .success(let source):
                    let presentation = MonthlyPresentation(source)
                    VStack(alignment: .leading, spacing: 6) {
                        if let notice = presentation.policyNotice {
                            Text(notice).font(.footnote)
                        }
                        AdaptiveRow(spacing: 4) {
                            Text("\(presentation.totals.trainingCount) 次训练 · \(presentation.pendingRecordIDs.isEmpty ? "合计" : "已计入小计")")
                            DurationSummaryView(presentation.totals.duration, showCompleteness: false)
                        }.font(.subheadline).foregroundStyle(.secondary)
                        if let footnote = presentation.footnote { Text(footnote).font(.caption) }
                    }
                case .failure: ReviewNotice("当日汇总暂不可用")
                }
            }
            ForEach(visibleRecords, id: \.id) { record in
                NavigationLink {
                    TrainingDetailView(record: record, calendar: calendar, catalog: catalog, strengthRepository: strengthRepository, currentRecord: currentRecord,
                        onDelete: onDelete.map { action in { record in
                            try await action(record)
                            removed.insert(record.id)
                        } }, onRepeat: onRepeat, onNotes: onNotes)
                } label: {
                    ReviewCard {
                        AdaptiveRow(spacing: 8) {
                            Text("\(record.startedAt.formatted(date: .omitted, time: .shortened)) – \(record.conclusion.isInterrupted ? "记录截至 " : "")\(record.conclusion.recordedThrough.formatted(date: .omitted, time: .shortened))")
                                .font(.caption.bold()).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        let review = try? TrainingStatistics.review(for: record, calendar: calendar)
                        let presentation = TrainingDayCardPresentation(record: record, review: review)
                        if let notice = presentation.notice { ReviewNotice(notice) }
                        if let review {
                            AdaptiveRow(spacing: 8) {
                                DurationSummaryView(review.duration, showCompleteness: false).font(.title.bold())
                                Text(record.segments.map { ReviewText.part($0.part) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let metrics = presentation.metrics {
                            Text(metrics).font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityHint("活动热量为估算值，不含暂停期间")
                        }
                    }
                }.buttonStyle(.plain)
            }
        }.navigationTitle(dayTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        #endif
    }
}
