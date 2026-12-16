import Foundation
import SlashWODCore
@testable import SlashWODUI
import SwiftUI
import Testing

enum ReviewFixture {
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value
    }
    static let start = calendar.date(from: DateComponents(year: 2026, month: 9, day: 20, hour: 9))!
    static let day = try! CalendarDay(year: 2026, month: 9, day: 20)
    static let month = try! YearMonth(year: 2026, month: 9)
    static let content = TrainingContent(strengthAndSkill: TrainingSection(text: "前蹲 5 × 5，60 kg", unitStatus: .explicitInText),
        wod: TrainingSection(text: "划船 500 m", unitStatus: .explicitInText), conditioning: TrainingSection(text: "", unitStatus: .notApplicable))
    static func record(interrupted: Bool = false, empty: Bool = false, noHeart: Bool = false,
                       energy: Decimal? = 100, completeness: EnergyCompleteness = .complete,
                       start: Date = start, checkIn: PreWorkoutCheckIn? = nil, rpe: Int? = nil,
                       content: TrainingContent = content, rounds: [TrainingRound]? = nil,
                       recommendations: RecommendationSet = RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested)) throws -> TrainingRecord {
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        let end = empty ? start : at(240)
        return try TrainingRecord(id: SessionID(UUID()), startedAt: start,
            conclusion: interrupted ? .interrupted(recordedThrough: end) : .ended(at: end, health: .notRequested),
            segments: empty ? [] : [TimedSegment(part: .strengthAndSkill, interval: RecordedInterval(start: at(0), end: at(120))),
                TimedSegment(part: .wod, interval: RecordedInterval(start: at(120), end: end))],
            pauses: empty ? [] : [ActivePause(interval: RecordedInterval(start: at(80), end: at(100)))],
            heartRate: HeartRateSeries(samples: noHeart || empty ? [] : [
                HeartRateSample(timestamp: at(0), beatsPerMinute: 100), HeartRateSample(timestamp: at(20), beatsPerMinute: 120),
                HeartRateSample(timestamp: at(70), beatsPerMinute: 130), HeartRateSample(timestamp: at(90), beatsPerMinute: 220),
                HeartRateSample(timestamp: at(110), beatsPerMinute: 140), HeartRateSample(timestamp: at(230), beatsPerMinute: 160)],
                gaps: empty ? [] : [HeartRateGap(interval: RecordedInterval(start: at(30), end: at(60)))]),
            activeEnergy: EstimatedActiveEnergy(kilocalories: energy, completeness: completeness),
            startSnapshot: TrainingStartSnapshot(planID: PlanID(UUID()), planVersion: PlanVersionID(UUID()), enteredOn: day,
                content: content, recommendations: recommendations, preWorkoutCheckIn: checkIn),
            notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil), localSave: .saved, phoneSync: .acknowledged, rounds: rounds, completionRPE: rpe)
    }
}

@Suite("T14 展示保留统计口径和状态") @MainActor
struct TrainingReviewTests {
    @Test("049 心率轮次每部分从 R1 编号，旧记录无标记，时间刻度保持不变")
    func roundMarkersRestartPerPart() throws {
        let review = try TrainingStatistics.heartRate(for: ReviewFixture.record(noHeart: true))
        let rounds = [TrainingRound(part: .strengthAndSkill, timestamp: ReviewFixture.start.addingTimeInterval(10)),
                      TrainingRound(part: .strengthAndSkill, timestamp: ReviewFixture.start.addingTimeInterval(20)),
                      TrainingRound(part: .wod, timestamp: ReviewFixture.start.addingTimeInterval(150))]
        let chart = HeartRateReviewView(review, rounds: rounds)
        #expect(chart.roundMarkers.map(\.label) == ["R1", "R2", "R1"])
        #expect(chart.roundMarkers.map(\.timestamp) == rounds.map(\.timestamp))
        #expect(chart.timeTicks == HeartRateReviewView(review).timeTicks)
        #expect(HeartRateReviewView(review).roundMarkers.isEmpty)
    }

    @Test("详情直接消费 T04 输出，缺失分组暂停阶段与不完整状态不丢弃")
    func detailUsesStatisticsWithoutFlatteningStates() throws {
        let record = try ReviewFixture.record(interrupted: true, completeness: .cannotSeparateActivePauses)
        let review = try TrainingStatistics.review(for: record, calendar: ReviewFixture.calendar)
        #expect(review.heartRate == (try TrainingStatistics.heartRate(for: record)))
        #expect(review.activeEnergy == (try TrainingStatistics.activeEnergy(for: record)))
        #expect(review.heartRate.runs.count == 3)
        #expect(review.heartRate.gaps == record.heartRate.gaps)
        #expect(review.heartRate.pauses == record.pauses)
        #expect(review.heartRate.segments == record.segments)
        #expect(review.heartRate.completeness == .incomplete && review.heartRate.includesInterruption)
        #expect(review.duration == .available(seconds: 220, completeness: .incomplete))
        #expect(review.segments.map(\.duration) == [.available(seconds: 100, completeness: .incomplete), .available(seconds: 120, completeness: .incomplete)])
        #expect(review.activeEnergy.completeness == .cannotSeparateActivePauses)
        #expect(!review.heartRate.runs.flatMap(\.samples).contains { $0.beatsPerMinute == 0 || $0.beatsPerMinute == 220 })
    }
    @Test("能量各状态具名显示，缺失不变为零", arguments: EnergyCompleteness.allCases)
    func everyEnergyStateIsPresented(status: EnergyCompleteness) throws {
        let record = try ReviewFixture.record(energy: nil, completeness: status)
        let energy = try TrainingStatistics.activeEnergy(for: record)
        if case .noData(let state) = energy { #expect(state != .complete) }
        else { Issue.record("缺失必须为 noData") }
        #expect((ReviewText.energyCompleteness(energy.completeness) != nil) == (status != .cannotSeparateActivePauses))
        #expect(EstimatedTitleLabel("活动热量").text == "活动热量（估算）")
        #expect(NoDataLabel().text == "暂无数据")
        let partial = try TrainingStatistics.activeEnergy(for: ReviewFixture.record(energy: 70, completeness: status))
        #expect((ReviewText.energyCompleteness(partial.completeness) == nil) == (status != .missingSamples))
    }
    @Test("全缺心率仍传递 noData 与 incomplete，不伪造汇总")
    func missingHeartRateRetainsCompleteness() throws {
        let result = try TrainingStatistics.review(for: ReviewFixture.record(noHeart: true), calendar: ReviewFixture.calendar)
        #expect(result.heartRate.summary == .noData && result.heartRate.runs.isEmpty)
        #expect(result.heartRate.completeness == .incomplete)
        #expect(HeartRateVerticalScale(runs: result.heartRate.runs) == nil)
    }
    @Test("052 决定 5 替代 040 四等分：保留有效读数留白、整数刻度、排除暂停异常值")
    func heartRateAxisUsesActualReadings() throws {
        let review = try TrainingStatistics.heartRate(for: ReviewFixture.record())
        let scale = try #require(HeartRateVerticalScale(runs: review.runs))
        #expect(scale.minimum == 97.5)
        #expect(scale.maximum == 162.5)
        #expect(scale.ticks == [100, 120, 140, 160])
        let timeTicks = HeartRateReviewView(review).timeTicks
        #expect(timeTicks.first == ReviewFixture.start)
        #expect(timeTicks.last == ReviewFixture.start.addingTimeInterval(240))
        let recordedTicks = HeartRateReviewView(
            review, recordedInterval: ReviewFixture.start.addingTimeInterval(-60)...ReviewFixture.start.addingTimeInterval(300)
        ).timeTicks
        #expect(recordedTicks.first == ReviewFixture.start.addingTimeInterval(-60))
        #expect(recordedTicks.last == ReviewFixture.start.addingTimeInterval(300))
        #expect(HeartRateReviewView(try TrainingStatistics.heartRate(for: ReviewFixture.record(empty: true))).timeTicks.isEmpty)
    }
    @Test("同日多次分别进入列表，月度一天两次并保留部分热量状态")
    func sameDayMultipleRecordsAndPartialMonth() throws {
        let a = try ReviewFixture.record()
        let b = try ReviewFixture.record(interrupted: true, energy: nil, start: ReviewFixture.start.addingTimeInterval(3600))
        let source = try TrainingStatistics.monthly(records: [a, b], month: ReviewFixture.month, calendar: ReviewFixture.calendar)
        let view = MonthlyPresentation(source)
        #expect(view.source.recordsByDay[ReviewFixture.day] == [a, b])
        #expect(view.totals.trainingDays == 1 && view.totals.trainingCount == 2)
        #expect(view.totals.duration == .available(seconds: 440, completeness: .incomplete))
        #expect(view.totals.activeEnergy == .available(try EstimatedActiveEnergy(kilocalories: 100, completeness: .missingSamples)))
        #expect(view.footnote?.contains("数据不完整") == true && view.footnote?.contains("含中断记录") == true)
        #expect(view.policyNotice == nil)
    }
    @Test("P-04 空中断保留在日期列表，显示暂未计入汇总且小计不冒充全月")
    func unresolvedEmptyInterruptionIsVisible() throws {
        let a = try ReviewFixture.record()
        let empty = try ReviewFixture.record(interrupted: true, empty: true, energy: nil)
        let source = try TrainingStatistics.monthly(records: [a, empty], month: ReviewFixture.month, calendar: ReviewFixture.calendar)
        let view = MonthlyPresentation(source)
        #expect(view.pendingRecordIDs == [empty.id])
        #expect(view.policyNotice == "有 1 次训练暂未计入汇总")
        #expect(view.heading == "已明确规则记录小计（非全月总量）")
        #expect(view.totals.trainingCount == 1)
        #expect(source.recordsByDay[ReviewFixture.day] == [a, empty])
        let detail = try TrainingStatistics.review(for: empty, calendar: ReviewFixture.calendar)
        #expect(detail.countingPolicyRequired && detail.duration == .noData)
    }
    @Test("跨月详情与月历使用 T04 开始月归属，不拆成两次")
    func crossMonthUsesStartAttribution() throws {
        let start = ReviewFixture.calendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 59))!
        let record = try ReviewFixture.record(start: start)
        let september = try TrainingStatistics.monthly(records: [record], month: ReviewFixture.month, calendar: ReviewFixture.calendar)
        let october = try TrainingStatistics.monthly(records: [record], month: YearMonth(year: 2026, month: 10), calendar: ReviewFixture.calendar)
        #expect(MonthlyPresentation(september).totals.trainingCount == 1)
        #expect(MonthlyPresentation(october).totals.trainingCount == 0)
    }
    @Test("中断健康展示没有已保存分支；正常记录仅明确 saved 才显示成功")
    func interruptedHealthCannotClaimSuccess() {
        let interrupted = TrainingHealthStatusView(.interrupted(recordedThrough: ReviewFixture.start))
        #expect(interrupted.text == "中断记录仅保留在 App，不写入健康")
        let statuses: [EndedHealthWriteStatus] = [.notRequested, .awaitingConfirmation, .retryPending(.unknown), .needsAuthorization]
        for status in statuses { #expect(!TrainingHealthStatusView(.ended(at: ReviewFixture.start, health: status)).text.contains("已保存")) }
        #expect(TrainingHealthStatusView(.ended(at: ReviewFixture.start, health: .saved(HealthWorkoutID(UUID())))).text == "已保存到健康")
    }
    @Test("建议依据只展示实际快照，原要求与个人建议分开")
    func adviceUsesFrozenActualBasis() throws {
        let version = PlanVersionID(UUID())
        let basis = try RecommendationBasis(usedMaterials: [.course(version: version, part: .wod, section: ReviewFixture.content.wod), .height(Height(centimetres: 170))])
        let text = ReviewText.basis(basis, catalog: nil)
        #expect(text.contains("WOD原要求：划船 500 m") && text.contains("身高 170 cm"))
        #expect(!text.contains("体重") && !text.contains("出生"))
    }
    @Test("复盘组件在浅深色和辅助字号可渲染，输出虚构视觉样例", arguments: [ColorScheme.light, .dark])
    func reviewComponentsRender(scheme: ColorScheme) throws {
        let record = try ReviewFixture.record(interrupted: true, completeness: .cannotSeparateActivePauses)
        let heart = try TrainingStatistics.heartRate(for: record)
        let month = try TrainingStatistics.monthly(records: [record], month: ReviewFixture.month, calendar: ReviewFixture.calendar)
        let content = VStack(spacing: 16) {
            MonthSummaryCard(MonthlyPresentation(month))
            HeartRateReviewView(heart)
            TrainingHealthStatusView(record.conclusion)
        }.padding(20).frame(width: 393).environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, .accessibility1)
        let renderer = ImageRenderer(content: content)
        let image = try #require(renderer.cgImage)
        #expect(image.width == 393 && image.height > 600)
        #if os(macOS)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: "/private/tmp/slashwod-review-\(scheme == .light ? "light" : "dark").png"))
        #endif
    }
    @Test("049 短训练和缺失心率仍显示轮次，首末时间不与轮次挤在同一行")
    func shortRoundChartRenders() throws {
        let base = try ReviewFixture.record(noHeart: true)
        let end = base.startedAt.addingTimeInterval(60)
        let rounds = [0.0, 20, 40, 60].map { TrainingRound(part: .wod, timestamp: base.startedAt.addingTimeInterval($0)) }
        let record = try TrainingRecord(id: base.id, startedAt: base.startedAt, conclusion: .ended(at: end, health: .notRequested),
            segments: [TimedSegment(part: .wod, interval: RecordedInterval(start: base.startedAt, end: end))], pauses: [],
            heartRate: base.heartRate, activeEnergy: base.activeEnergy, startSnapshot: base.startSnapshot,
            notes: base.notes, localSave: .saved, phoneSync: .acknowledged, rounds: rounds)
        let chart = HeartRateReviewView(try TrainingStatistics.heartRate(for: record), rounds: rounds)
        #expect(chart.timeTicks == [base.startedAt, end])
        let renderer = ImageRenderer(content: chart.padding(20).frame(width: 393)
            .background(SlashWODColor.background.color(for: .light)).environment(\.colorScheme, .light))
        let image = try #require(renderer.cgImage)
        #expect(image.width == 393 && chart.roundMarkers.count == 4)
        #if os(macOS)
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to:
            URL(fileURLWithPath: "/private/tmp/slashwod-049-short.png"))
        #endif
    }

    @Test("049 轮次曲线与部分卡片在深浅色、辅助字号下可渲染", arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility1])
    func roundsRender(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let rounds = [30.0, 65, 115, 140, 190, 230].map {
            TrainingRound(part: $0 < 120 ? .strengthAndSkill : .wod,
                          timestamp: ReviewFixture.start.addingTimeInterval($0))
        }
        let record = try ReviewFixture.record(rounds: rounds)
        let detail = TrainingDetailView(record: record, calendar: ReviewFixture.calendar, catalog: nil, onNotes: { _ in })
        let renderer = ImageRenderer(content: detail.detailContent(for: record, exporting: true)
            .padding(20).frame(width: 393).background(SlashWODColor.background.color(for: scheme))
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
        let image = try #require(renderer.cgImage)
        #expect(image.width == 393 && image.height > 800)
        #if os(macOS)
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to:
            URL(fileURLWithPath: "/private/tmp/slashwod-049-\(scheme == .light ? "light" : "dark")-\(size.isAccessibilitySize ? "accessibility" : "default").png"))
        #endif
    }

    @Test("043 三部分合并卡与旧版整体建议：深浅色、长文字、辅助字号", arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility1])
    func mergedPartsRender(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let text = String(repeating: "资料有限，请关注动作质量并合理安排休息。", count: 8)
        let content = TrainingContent(strengthAndSkill: .init(text: "前蹲 5 × 5 @ 60", unitStatus: .unspecified),
            wod: ReviewFixture.content.wod, conditioning: .init(text: "平板支撑 3 组", unitStatus: .notApplicable))
        let advice = RecommendationSet(items: [], insufficient: [InsufficientRecommendation(part: .wod, subject: "划船", reason: "未填写相关能力")], freshness: .outdated, generation: .completed,
            partTexts: PartAdviceTexts(strengthAndSkill: "单位未明确，暂不给具体重量。" + text, conditioning: "注意躯干姿势。"))
        for legacy in [false, true] {
            let recommendations = legacy ? RecommendationSet(items: [], insufficient: [], freshness: .current,
                generation: .completed, introduction: "旧版整体建议：" + text) : advice
            let record = try ReviewFixture.record(content: content, recommendations: recommendations)
            let detail = TrainingDetailView(record: record, calendar: ReviewFixture.calendar, catalog: nil, onNotes: { _ in })
            let renderer = ImageRenderer(content: detail.detailContent(for: record, exporting: true)
                .padding(20).frame(width: 393).background(SlashWODColor.background.color(for: scheme))
                .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
            let image = try #require(renderer.cgImage)
            #expect(image.height > 1200)
            #if os(macOS)
            let bitmap = NSBitmapImageRep(cgImage: image)
            try #require(bitmap.representation(using: .png, properties: [:])).write(to:
                URL(fileURLWithPath: "/private/tmp/slashwod-043-\(legacy ? "legacy" : "parts")-\(scheme == .light ? "light" : "dark")\(size.isAccessibilitySize ? "-accessibility" : "").png"))
            if !legacy && size == .large && scheme == .dark {
                let interactive = ImageRenderer(content: detail.detailContent(for: record, exporting: false)
                    .buttonStyle(AccessibleButtonStyle())
                    .padding(20).frame(width: 393).background(SlashWODColor.background.color(for: scheme))
                    .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
                let bitmap = NSBitmapImageRep(cgImage: try #require(interactive.cgImage))
                try #require(bitmap.representation(using: .png, properties: [:])).write(to:
                    URL(fileURLWithPath: "/private/tmp/slashwod-043-parts-interactive.png"))
            }
            #endif
        }
    }

    @Test("逐部分资料不足即使没有建议文本也展示，其他部分保持空白")
    func insufficientBelongsToItsPart() throws {
        let recommendations = RecommendationSet(items: [], insufficient: [
            InsufficientRecommendation(part: .wod, subject: "划船", reason: "缺少相关能力")
        ], freshness: .current, generation: .completed)
        func height(_ part: TrainingPart) throws -> Int {
            let renderer = ImageRenderer(content: VStack {
                Text("课表")
                PartAdviceView(recommendations: recommendations, part: part, catalog: nil)
            }.frame(width: 353))
            return try #require(renderer.cgImage).height
        }
        #expect(try height(.wod) > height(.strengthAndSkill) + 30)
        #expect(try height(.strengthAndSkill) == height(.conditioning))
    }

    @Test("分享图使用完整详情内容，高度由底部卡片决定")
    func detailSnapshotIsNotViewportClipped() throws {
        let record = try ReviewFixture.record()
        let detail = TrainingDetailView(record: record, calendar: ReviewFixture.calendar, catalog: nil, onNotes: { _ in })
        let content = detail.detailContent(for: record, exporting: true)
            .padding(20).frame(width: 393)
            .background(SlashWODColor.background.color(for: .light))
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: 393, height: nil)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == 786 && image.height > 2000)
        #if os(macOS)
        let bitmap = NSBitmapImageRep(cgImage: image)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: "/private/tmp/slashwod-detail-share.png"))
        #endif
    }
}
#if os(macOS)
import AppKit
#endif


@Suite("V3 月历与复盘") @MainActor
struct ArchiveReviewTests {
    private func month(_ records: [TrainingRecord]) throws -> MonthlyStatistics {
        try TrainingStatistics.monthly(records: records, month: ReviewFixture.month, calendar: ReviewFixture.calendar)
    }

    @Test("选日按本地开练时间排列，去重并在删除后保留选中日")
    func selectedDaySessions() throws {
        let morning = try ReviewFixture.record(noHeart: true, rpe: 8)
        let evening = try ReviewFixture.record(start: ReviewFixture.start.addingTimeInterval(8 * 3600))
        let prior = try ReviewFixture.record(start: ReviewFixture.start.addingTimeInterval(-86400))
        let day = ReviewFixture.day
        let initial = try month([evening, prior, morning, evening])
        #expect(initial.selection(nil, fallback: nil) == day)
        #expect(initial.chronologicalRecords(on: day).map(\.id) == [morning.id, evening.id])
        let session = ReadinessTrendLookup.Session(morning)
        #expect(session.rpe == 8 && session.activeSeconds == 220)
        let remaining = try month([morning, prior])
        #expect(remaining.chronologicalRecords(on: day) == [morning])
        let cleared = try month([prior])
        #expect(cleared.selection(day, fallback: nil) == day)
        #expect(cleared.chronologicalRecords(on: day).isEmpty)
        let empty = try month([])
        #expect(empty.selection(nil, fallback: day) == day)
        #expect(empty.personalRecordCount == 0)
    }

    @Test("月历直出同日多练和空历史，辅助字号与窄屏展开列表",
          arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility3])
    func archiveRendering(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let first = try ReviewFixture.record(noHeart: true, rpe: 7)
        let last = try ReviewFixture.record(interrupted: true, start: ReviewFixture.start.addingTimeInterval(3600))
        func render(_ records: [TrainingRecord], width: CGFloat) throws -> CGImage {
            let stats = TrainingStatisticsView(records: records, calendar: ReviewFixture.calendar,
                initialDate: ReviewFixture.start, catalog: nil, onOpenReadinessTrend: {}, onNotes: { _ in })
            let source = try month(records)
            let content = VStack(alignment: .leading, spacing: 16) {
                stats.monthContent(source)
            }
            .padding(20).frame(width: width).background(SlashWODColor.background.color(for: scheme))
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size)
            let image = try #require(ImageRenderer(content: content).cgImage)
            #expect(image.width == Int(width))
            return image
        }
        let empty = try render([], width: 393)
        let single = try render([first], width: 393)
        let both = try render([last, first], width: 393)
        #expect(empty.height > 300)
        #expect(both.height > single.height && single.height > empty.height)
        if size.isAccessibilitySize {
            #expect(empty.height >= 30 * 44)
        } else {
            let narrow = try render([], width: 320)
            #expect(narrow.height > empty.height)
        }
        #if os(macOS)
        for (state, image) in [("empty", empty), ("sessions", both)] {
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: URL(fileURLWithPath: "/private/tmp/slashwod-080-\(state)-\(scheme)-\(size).png"))
        }
        #endif
    }

    @Test("复盘从开练快照取自评，练后 RPE 独立，旧记录无空白卡",
          arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility3])
    func frozenAndPostWorkoutEffort(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let checkIn = PreWorkoutCheckIn(day: ReviewFixture.day, feeling: .tired,
            recordedAt: ReviewFixture.start.addingTimeInterval(-600))
        let both = try ReviewFixture.record(checkIn: checkIn, rpe: 9)
        let legacy = try ReviewFixture.record(rpe: 9)
        let empty = try ReviewFixture.record()
        let summary = TrainingEffortSummary(record: both)
        #expect(summary.checkIn == checkIn && summary.rpe == 9)
        #expect(TrainingEffortSummary(record: legacy).checkIn == nil)
        #expect(TrainingEffortSummary(record: legacy).rpe == 9)
        func render(_ record: TrainingRecord) throws -> CGImage {
            let detail = TrainingDetailView(record: record, calendar: ReviewFixture.calendar, catalog: nil, onNotes: { _ in })
            let content = detail.detailContent(for: record, exporting: true)
                .padding(20).frame(width: 393).background(SlashWODColor.background.color(for: scheme))
                .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size)
            return try #require(ImageRenderer(content: content).cgImage)
        }
        let full = try render(both)
        let postOnly = try render(legacy)
        let noEffort = try render(empty)
        #expect(full.width == 393 && full.height > postOnly.height)
        #expect(postOnly.height > noEffort.height)
        #if os(macOS)
        let png = try #require(NSBitmapImageRep(cgImage: full).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: "/private/tmp/slashwod-080-effort-\(scheme)-\(size).png"))
        #endif
    }

    #if os(iOS) || os(macOS)
    @Test("分享分段扣除暂停，隐藏心率改变海报和贴纸输出")
    func sharingMetrics() throws {
        let artwork = ShareArtworkData(record: try ReviewFixture.record())
        #expect(artwork.hasHeartRate)
        let noHeart = ShareArtworkData(record: try ReviewFixture.record(noHeart: true))
        #expect(!noHeart.hasHeartRate)
        #expect(artwork.splits?.contains(ReviewText.duration(100)) == true)
        let poster = try #require(PosterAndStickerRenderer.poster(artwork, theme: .dark, showVenue: false))
        let privatePoster = try #require(PosterAndStickerRenderer.poster(artwork, theme: .dark,
            showVenue: false, showHeartRate: false))
        #expect(PosterAndStickerRenderer.pngData(poster) != PosterAndStickerRenderer.pngData(privatePoster))
        let sticker = try #require(PosterAndStickerRenderer.sticker(artwork, options: .init()))
        let privateSticker = try #require(PosterAndStickerRenderer.sticker(artwork, options: .init(showHeartRate: false)))
        #expect(PosterAndStickerRenderer.pngData(sticker) != PosterAndStickerRenderer.pngData(privateSticker))
    }
    #endif
}
