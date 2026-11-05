import Accessibility
import Foundation
@testable import SlashWODCore
@testable import SlashWODUI
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#endif

@Suite("052 批次 C 心率图展示")
struct HeartRateChartTests {
    private let start = ReviewFixture.start
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
    private func run(_ values: [Double]) throws -> HeartRateCurveRun {
        HeartRateCurveRun(samples: try values.enumerated().map {
            try HeartRateSample(timestamp: at(Double($0.offset) * 10), beatsPerMinute: $0.element)
        })
    }

    @Test("052 决定 5：保留 040 ±2.5 范围，20 不足两项时降为 10、5", arguments: [
        ([100.0, 160], [100.0, 120, 140, 160]),
        ([106.0, 123], [110.0, 120]),
        ([103.0, 113], [105.0, 110, 115]),
        ([127.0], [125.0]),
        ([127.5], [125.0, 130]),
        ([107.92, 179.6], [120.0, 140, 160, 180])
    ])
    func verticalTicks(example: ([Double], [Double])) throws {
        let scale = try #require(HeartRateVerticalScale(runs: [run(example.0)]))
        #expect(scale.minimum == example.0.min()! - 2.5)
        #expect(scale.maximum == example.0.max()! + 2.5)
        #expect(scale.ticks == example.1)
        #expect(scale.ticks.allSatisfy { (scale.minimum...scale.maximum).contains($0) })
        #expect(HeartRateVerticalScale(runs: []) == nil)
    }

    @Test("40 分钟保留首末，选整 10 分钟，去掉近末端刻度")
    func timeTicksMatchDesign() {
        let bounds = at(12 * 60)...at(52 * 60)
        #expect(HeartRateTimeAxis.ticks(in: bounds, calendar: ReviewFixture.calendar) ==
                [12, 20, 30, 40, 52].map { at(Double($0) * 60) })
    }

    @Test("不足 20 分钟用 5 分钟，短训练仅首末，边界恰好 5 分钟可保留")
    func shortTimeTicks() {
        #expect(HeartRateTimeAxis.ticks(in: at(2 * 60)...at(20 * 60), calendar: ReviewFixture.calendar) ==
                [2, 10, 15, 20].map { at(Double($0) * 60) })
        #expect(HeartRateTimeAxis.ticks(in: at(0)...at(20 * 60), calendar: ReviewFixture.calendar) ==
                [0, 10, 20].map { at(Double($0) * 60) })
        #expect(HeartRateTimeAxis.ticks(in: at(0)...at(60)) == [at(0), at(60)])
        #expect(HeartRateTimeAxis.ticks(in: at(0)...at(0)).isEmpty)
        #expect(HeartRateTimeAxis.ticks(in: nil).isEmpty)
    }

    @Test("长训练首末间距采用 12%，分钟取整按指定时区且保留端点秒数")
    func longTimeTicksAndTimeZone() {
        var calendar = ReviewFixture.calendar
        calendar.timeZone = TimeZone(secondsFromGMT: 5 * 3600 + 45 * 60)!
        let bounds = at(13)...at(7213)
        let ticks = HeartRateTimeAxis.ticks(in: bounds, calendar: calendar)
        #expect(ticks.first == bounds.lowerBound && ticks.last == bounds.upperBound)
        #expect(ticks.count > 2)
        for tick in ticks.dropFirst().dropLast() {
            #expect(tick.timeIntervalSince(bounds.lowerBound) >= 864)
            #expect(bounds.upperBound.timeIntervalSince(tick) >= 864)
            #expect(calendar.component(.minute, from: tick).isMultiple(of: 10))
            #expect(calendar.component(.second, from: tick) == 0)
        }
        #expect(Set(ticks).count == ticks.count)
    }

    @Test("图例仅列实际有效读数、可用平均、暂停及显式缺失")
    func legendPresence() throws {
        let review = try TrainingStatistics.heartRate(for: ReviewFixture.record())
        #expect(HeartRateLegendItem.items(for: review) == [.readings, .average, .pause, .missing])
        let noData = try TrainingStatistics.heartRate(for: ReviewFixture.record(noHeart: true))
        #expect(HeartRateLegendItem.items(for: noData) == [.pause, .missing])
        #expect(HeartRateLegendItem.items(for: try TrainingStatistics.heartRate(for: ReviewFixture.record(empty: true))).isEmpty)
        let complete = HeartRateReview(summary: review.summary, runs: review.runs, gaps: [], pauses: [],
                                       segments: review.segments, completeness: .complete, includesInterruption: false)
        #expect(HeartRateLegendItem.items(for: complete) == [.readings, .average])
    }

    @Test("拖动只取当前连续组最近的真实读数，不插值、不跨组吸附或外推")
    func selectionUsesActualSamples() throws {
        let review = try TrainingStatistics.heartRate(for: ReviewFixture.record())
        func selected(_ seconds: Double) -> HeartRateSelection? {
            HeartRateSelection.resolve(at: at(seconds), review: review, rounds: [])
        }
        #expect(selected(14)?.value == .reading(review.runs[0].samples[1]))
        #expect(selected(14)?.timestamp == at(14))
        #expect(selected(14)?.valueTimestamp == at(20))
        #expect(selected(70)?.value == .reading(review.runs[1].samples[0])) // 单样本 run
        for seconds in [-1.0, 25, 60, 69, 75, 100, 109, 231, 240, 241] {
            #expect(selected(seconds)?.value == .missing)
        }
        #expect(HeartRateSelection.resolve(at: nil, review: review, rounds: []) == nil)
        #expect(HeartRateSelection.resolve(at: at(14), review: review, rounds: [], enabled: false) == nil)
    }

    @Test("暂停优先于重叠缺失，区间为左闭右开，结束后可读真实样本")
    func pauseAndMissingSelection() throws {
        let samples = try [0.0, 20, 60, 70, 100, 110, 230].map {
            try HeartRateSample(timestamp: at($0), beatsPerMinute: 120)
        }
        let pause = ActivePause(interval: try RecordedInterval(start: at(80), end: at(100)))
        let gap = HeartRateGap(interval: try RecordedInterval(start: at(30), end: at(60)))
        let overlap = HeartRateGap(interval: try RecordedInterval(start: at(85), end: at(95)))
        let review = HeartRateReview(summary: .noData, runs: [HeartRateCurveRun(samples: samples)],
                                    gaps: [gap, overlap], pauses: [pause], segments: [],
                                    completeness: .incomplete, includesInterruption: false)
        func selected(_ seconds: Double) -> HeartRateSelection? {
            HeartRateSelection.resolve(at: at(seconds), review: review, rounds: [])
        }
        for seconds in [80.0, 90, 99.9] {
            #expect(selected(seconds)?.value == .paused)
            #expect(selected(seconds)?.valueText == "暂停中")
        }
        for seconds in [30.0, 45, 59.9] {
            #expect(selected(seconds)?.value == .missing)
            #expect(selected(seconds)?.valueText == "暂无数据")
        }
        #expect(selected(60)?.value == .reading(samples[2]))
        #expect(selected(100)?.value == .reading(samples[4]))
    }

    @Test("部分边界属于新部分，已完成轮次各自编号，缺失／暂停仍保留上下文")
    func selectionContext() throws {
        let review = try TrainingStatistics.heartRate(for: ReviewFixture.record())
        let rounds = HeartRateRoundMarker.make([
            TrainingRound(part: .strengthAndSkill, timestamp: at(10)),
            TrainingRound(part: .strengthAndSkill, timestamp: at(65)),
            TrainingRound(part: .wod, timestamp: at(150))
        ])
        func selected(_ seconds: Double) -> HeartRateSelection? {
            HeartRateSelection.resolve(at: at(seconds), review: review, rounds: rounds)
        }
        #expect(selected(0)?.part == .strengthAndSkill && selected(0)?.round == nil)
        #expect(selected(20)?.round?.label == "R1")
        #expect(selected(45)?.value == .missing && selected(45)?.round?.label == "R1")
        #expect(selected(90)?.value == .paused && selected(90)?.round?.label == "R2")
        // 邻近实测读数在前一部分，提示必须配该读数的时间和部分，不冒充边界上的新测量。
        #expect(selected(120)?.valueTimestamp == at(110))
        #expect(selected(120)?.part == .strengthAndSkill && selected(120)?.round?.label == "R2")
        #expect(selected(230)?.part == .wod && selected(230)?.round?.label == "R1")
        let noHeart = try TrainingStatistics.heartRate(for: ReviewFixture.record(noHeart: true))
        let boundary = HeartRateSelection.resolve(at: at(120), review: noHeart, rounds: rounds)
        #expect(boundary?.part == .wod && boundary?.round == nil)
        #expect(selected(240)?.part == .wod)
        #expect(selected(241)?.part == nil && selected(241)?.round == nil)
    }

    @Test("Audio Graph 分组保留断线，数据源只用有效样本，并支持更新") @MainActor
    func audioGraphRetainsRuns() throws {
        let review = try TrainingStatistics.heartRate(for: ReviewFixture.record())
        let graph = HeartRateAudioGraph(review: review, bounds: at(0)...at(240), summary: "区间描述")
        let descriptor = graph.makeChartDescriptor()
        #expect(descriptor.series.map { $0.dataPoints.count } == review.runs.map { $0.samples.count })
        #expect(descriptor.series.allSatisfy { $0.isContinuous })
        #expect(descriptor.summary == "区间描述")
        #expect(descriptor.yAxis?.range == 97.5...162.5)
        let empty = try TrainingStatistics.heartRate(for: ReviewFixture.record(empty: true))
        HeartRateAudioGraph(review: empty, bounds: nil, summary: "无数据").updateChartDescriptor(descriptor)
        #expect(descriptor.series.isEmpty && descriptor.summary == "无数据")
    }

    @Test("分享显式禁用选择，线与面积均按 run 分 series")
    func chartWiring() throws {
        let ui = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/SlashWODUI/Review")
        let detail = try String(contentsOf: ui.appendingPathComponent("TrainingDetailView.swift"), encoding: .utf8)
        #expect(detail.contains("selectionEnabled: !exporting"))
        let chart = try String(contentsOf: ui.appendingPathComponent("HeartRateReviewView.swift"), encoding: .utf8)
        #expect(chart.components(separatedBy: "series: .value(\"连续读数组\", runIndex)").count == 3)
        #expect(chart.contains(".chartXSelection(value:"))
        #expect(chart.contains(".accessibilityValue(Text(verbatim: intervalAccessibilityText))"))
    }

    @Test("设计稿长曲线、无轮次与辅助字号离屏渲染", arguments: [false, true], [DynamicTypeSize.large, .accessibility5]) @MainActor
    func chartRenders(hasRounds: Bool, size: DynamicTypeSize) throws {
        let base = try ReviewFixture.record()
        let samples: [HeartRateSample] = try stride(from: 0.0, through: 2400.0, by: 15.0).map { seconds in
            let oscillation: Double = 30.0 * sin(seconds / 100.0)
            let beatsPerMinute: Double = 135.0 + oscillation + seconds / 160.0
            return try HeartRateSample(timestamp: at(720.0 + seconds), beatsPerMinute: beatsPerMinute)
        }
        let record = try TrainingRecord(id: base.id, startedAt: at(720),
            conclusion: .ended(at: at(3120), health: .notRequested),
            segments: [TimedSegment(part: .strengthAndSkill, interval: RecordedInterval(start: at(720), end: at(2220))),
                       TimedSegment(part: .wod, interval: RecordedInterval(start: at(2220), end: at(3120)))],
            pauses: [ActivePause(interval: RecordedInterval(start: at(1200), end: at(1320)))],
            heartRate: HeartRateSeries(samples: samples, gaps: [HeartRateGap(interval: RecordedInterval(start: at(1800), end: at(1920)))]),
            activeEnergy: base.activeEnergy, startSnapshot: base.startSnapshot, notes: base.notes, localSave: .saved, phoneSync: .acknowledged,
            rounds: hasRounds ? [2400.0, 2580, 2760, 2940, 3060].map { TrainingRound(part: .wod, timestamp: at($0)) } : nil)
        let view = HeartRateReviewView(try TrainingStatistics.heartRate(for: record), showSummary: false,
                                      recordedInterval: record.startedAt...record.recordedThrough, rounds: record.rounds)
            .padding(20).frame(width: 393).environment(\.colorScheme, .light).environment(\.dynamicTypeSize, size)
        let image = try #require(ImageRenderer(content: view).cgImage)
        #expect(image.width == 393 && image.height > 300)
        #if os(macOS)
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to:
            URL(fileURLWithPath: "/private/tmp/slashwod-052-c-\(hasRounds ? "rounds" : "no-rounds")-\(size).png"))
        #endif
    }
}
