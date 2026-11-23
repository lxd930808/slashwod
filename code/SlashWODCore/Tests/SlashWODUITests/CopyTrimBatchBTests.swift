import Foundation
import SlashWODRepositoryTestSupport
import SlashWODCore
@testable import SlashWODUI
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#endif

@Suite("052 批次 B 纯展示与接线")
struct CopyTrimBatchBTests {
    @Test(arguments: [(0.0, "0 分"), (59.9, "0 分"), (60.0, "1 分"), (3599.0, "59 分"),
                      (3600.0, "1 小时 0 分"), (40800.0, "11 小时 20 分"), (90061.0, "25 小时 1 分")])
    func monthDurationUsesExistingSeconds(_ seconds: Double, _ expected: String) {
        #expect(ReviewText.monthDuration(.available(seconds: seconds, completeness: .complete)) == expected)
        #expect(ReviewText.monthDuration(.available(seconds: seconds, completeness: .incomplete)) == expected)
        #expect(ReviewText.monthDuration(.noData) == "暂无数据")
    }
    @Test func recognitionAndElapsedTimeAreRealProgress() {
        let start = Date(timeIntervalSince1970: 1000)
        var progress = ParsingProgress(imageCount: 3)
        #expect(progress.state(.recognition) == .running)
        #expect(progress.state(.organizing) == .waiting)
        #expect(progress.state(.result) == .waiting)
        #expect(progress.recognizedCount == 0)
        progress.recognized(1)
        #expect(progress.detail(.recognition, at: start) == "第 2 / 3 张")
        #expect(progress.accessibilityLabel(.recognition, at: start).contains("第 2 张，共 3 张"))
        progress.recognized(0)
        #expect(progress.recognizedCount == 1)
        progress.recognized(3)
        #expect(progress.recognizedCount == 3)
        progress.beginAI(at: start)
        #expect(progress.state(.recognition) == .completed)
        #expect(progress.detail(.recognition, at: start) == "3 张已识别")
        #expect(progress.detail(.organizing, at: start.addingTimeInterval(12)) == "已用时 0:12")
        #expect(progress.detail(.organizing, at: start.addingTimeInterval(75)) == "已用时 1:15")
        #expect(progress.detail(.organizing, at: start.addingTimeInterval(-1)) == "已用时 0:00")
        #expect(progress.state(.result) == .waiting)
        #expect(!progress.isComplete)
        progress.complete()
        #expect(progress.isComplete)
        #expect(ParsingProgress.Step.allCases.allSatisfy { progress.state($0) == .completed })
    }
    @Test func failureAndRetryKeepSuccessfulRecognition() {
        var progress = ParsingProgress(imageCount: 3)
        progress.recognized(1)
        progress.fail(.recognition, reason: "图片无法读取")
        #expect(!progress.canReuseRecognition)
        #expect(progress.state(.organizing) == .waiting)
        progress = ParsingProgress(imageCount: 3)
        progress.beginAI(at: .distantPast)
        progress.receiveFailure("网络连接中断")
        #expect(progress.canReuseRecognition)
        #expect(progress.state(.organizing) == .failed("网络连接中断"))
        #expect(progress.state(.result) == .waiting)
        let retry = Date(timeIntervalSince1970: 2000)
        progress.beginAI(at: retry)
        #expect(!progress.hasFailure)
        #expect(progress.recognizedCount == 3)
        #expect(progress.detail(.organizing, at: retry) == "已用时 0:00")
        progress.receiveFailure(ParsingProgress.resultSaveFailure)
        #expect(progress.state(.organizing) == .completed)
        #expect(progress.state(.result) == .failed(ParsingProgress.resultSaveFailure))
        #expect(progress.canReuseRecognition)
    }
    @Test func calendarRoutingAndAccessibleDates() throws {
        let record = try ReviewFixture.record()
        func presentation(_ records: [TrainingRecord], now: Date = ReviewFixture.start) -> TrainingCalendarDayPresentation {
            TrainingCalendarDayPresentation(day: ReviewFixture.day, records: records, calendar: ReviewFixture.calendar, now: now)
        }
        #expect(presentation([]).destination == .none)
        #expect(presentation([record]).destination == .detail)
        #expect(presentation([record, try ReviewFixture.record()]).destination == .list)
        #expect(presentation([]).accessibilityLabel == "2026年9月20日，今天，无训练记录")
        #expect(presentation([], now: ReviewFixture.start.addingTimeInterval(-86400)).isFuture)
        let interrupted = presentation([try ReviewFixture.record(interrupted: true)])
        #expect(interrupted.includesInterruption)
        #expect(interrupted.accessibilityLabel.contains("含中断记录"))
        #expect(ReviewText.dateTitle(ReviewFixture.start, calendar: ReviewFixture.calendar) == "9月20日 周日")
        var local = ReviewFixture.calendar; local.timeZone = TimeZone(secondsFromGMT: -10 * 3600)!
        #expect(ReviewText.dateTitle(ReviewFixture.start, calendar: local) == "9月19日 周六")
    }
    @Test func wodOrderAndProportions() {
        let types = WODType.allCases
        let counts = [types[0]: 2, types[1]: 5, types[2]: 2, types[3]: 0]
        #expect(ReviewText.sortedWODTypes(counts) == [types[1], types[0], types[2]])
        #expect(ReviewText.wodProportion(types[1], counts: counts) == 1)
        #expect(ReviewText.wodProportion(types[0], counts: counts) == 0.4)
        #expect(ReviewText.sortedWODTypes([types[0]: 0]).isEmpty)
        #expect(ReviewText.wodProportion(types[0], counts: [:]) == 0)
    }
    @Test func pendingSummaryRetainsAllIDsAndZeroVersusMissing() throws {
        let records = try [ReviewFixture.record(interrupted: true, empty: true), ReviewFixture.record(interrupted: true, empty: true)]
        let month = MonthlyPresentation(try TrainingStatistics.monthly(records: records, month: ReviewFixture.month, calendar: ReviewFixture.calendar))
        #expect(month.pendingRecordIDs.count == 2)
        #expect(month.policyNotice == "有 2 次训练暂未计入汇总")
        #expect(month.totals.trainingCount == 0)
        #expect(Set(month.pendingRecordIDs) == Set(records.map(\.id)))
        let empty = MonthlyPresentation(try TrainingStatistics.monthly(records: [], month: ReviewFixture.month, calendar: ReviewFixture.calendar))
        #expect(empty.policyNotice == nil)
        #expect(empty.footnote == nil)
        #expect(empty.durationText == "0 分")
        #expect(empty.isEmptyMonth)
        #expect(month.durationText == "暂无数据")
        #expect(!month.isEmptyMonth)
    }
    @Test func dayCardCombinesWarningsAndKeepsMissingValues() throws {
        let record = try ReviewFixture.record(interrupted: true, noHeart: true, energy: nil)
        let review = try TrainingStatistics.review(for: record, calendar: ReviewFixture.calendar)
        let card = TrainingDayCardPresentation(record: record, review: review)
        #expect(card.metrics == "平均心率暂无数据 · 活动热量暂无数据")
        #expect(card.notice == "训练中断 · 数据不完整 · 未写入健康")
        #expect(!card.notice!.contains("补记"))
        let original = try ReviewFixture.record()
        for status in [EndedHealthWriteStatus.saved(HealthWorkoutID(UUID())), .notRequested, .awaitingConfirmation, .retryPending(.unknown), .needsAuthorization] {
            let normal = try TrainingRecord(id: original.id, startedAt: original.startedAt,
                conclusion: .ended(at: original.conclusion.recordedThrough, health: status),
                segments: original.segments, pauses: original.pauses,
                heartRate: HeartRateSeries(samples: original.heartRate.samples, gaps: []), activeEnergy: original.activeEnergy,
                startSnapshot: original.startSnapshot, notes: original.notes, localSave: original.localSave, phoneSync: original.phoneSync)
            let normalReview = try TrainingStatistics.review(for: normal, calendar: ReviewFixture.calendar)
            let normalCard = TrainingDayCardPresentation(record: normal, review: normalReview)
            #expect(normalCard.metrics?.contains(" bpm · 100 kcal") == true)
            switch status {
            case .saved: #expect(normalCard.notice == nil)
            case .notRequested: #expect(normalCard.notice == "尚未保存到健康")
            case .awaitingConfirmation: #expect(normalCard.notice == "健康保存结果待确认")
            case .retryPending: #expect(normalCard.notice == "健康待补存")
            case .needsAuthorization: #expect(normalCard.notice == "健康保存需要授权")
            }
        }
    }
    @Test func appWiringPreservesSaveBoundaryAndCancellation() throws {
        func source(_ path: String) throws -> String { try String(contentsOf: TestRepository.codeURL(path), encoding: .utf8) }
        let flow = try source("SlashWOD/Capture/CaptureFlowView.swift")
        let controller = try source("SlashWODCore/Sources/SlashWODCore/Capture/CaptureParseController.swift")
        #expect(controller.contains("if let cached = coordinator.review?.recognizedSources"))
        #expect(controller.contains("try coordinator.saveRecognizedSources(sources)"))
        #expect(controller.contains("try coordinator.parse(sources: sources)"))
        #expect(flow.contains("parseController.startParsing()"))
        #expect(flow.contains("parseController.cancel()\n                        dismiss()"))
        #expect(!flow.contains(".onChange(of: scenePhase)") && !flow.contains(".onDisappear"))
        #expect(flow.contains("Button(\"收起页面，后台继续解析\") { dismiss() }"))
        #expect(flow.contains("parseController.cancel()\n        model.useManualEntry()"))
        #expect(flow.contains("model.screen == .review && !showingProgress"))
        let coordinator = try source("SlashWODCore/Sources/SlashWODCore/Capture/CaptureCoordinator.swift")
        #expect(coordinator.contains("self.failure = ParsingProgress.resultSaveFailure"))
        let ocr = try source("SlashWOD/Capture/CaptureServices.swift")
        let perform = try #require(ocr.range(of: "try VNImageRequestHandler(data: data).perform([request])"))
        let callback = try #require(ocr.range(of: "await progress(index + 1)"))
        #expect(perform.lowerBound < callback.lowerBound)
        let detail = try source("SlashWODCore/Sources/SlashWODUI/Review/TrainingDetailView.swift")
        #expect(detail.contains("index == 0 ? \" · 含休息与准备\" : \"\""))
        #expect(detail.contains("navigationTitle(ReviewText.dateTitle(record.startedAt, calendar: calendar))"))
        #expect(detail.contains("if exporting { Text(ReviewText.dateTitle(record.startedAt, calendar: calendar))"))
        #expect(detail.contains("showsUnit: true"))
        let statistics = try source("SlashWODCore/Sources/SlashWODUI/Review/TrainingStatisticsView.swift")
        #expect(statistics.contains("if entries.count == 1, let record = entries.first { detail(record) }"))
        #expect(statistics.contains("if presentation.destination == .none"))
        #expect(statistics.contains("presentation.pendingRecordIDs.first"))
    }
    @Test(arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5]) @MainActor
    func summaryRendersWithLargeType(_ size: DynamicTypeSize) throws {
        let month = MonthlyPresentation(try TrainingStatistics.monthly(records: [ReviewFixture.record(interrupted: true)], month: ReviewFixture.month, calendar: ReviewFixture.calendar))
        let renderer = ImageRenderer(content: MonthSummaryCard(month).padding(20).frame(width: 393)
            .environment(\.dynamicTypeSize, size))
        let image = try #require(renderer.cgImage)
        #expect(image.width == 393)
        let normal = ImageRenderer(content: MonthSummaryCard(month).padding(20).frame(width: 393)
            .environment(\.dynamicTypeSize, .large))
        if size.isAccessibilitySize { #expect(image.height > (try #require(normal.cgImage)).height * 3 / 2) }
        #if os(macOS)
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: "/private/tmp/slashwod-052-b-summary-\(size).png"))
        #endif
    }
}
