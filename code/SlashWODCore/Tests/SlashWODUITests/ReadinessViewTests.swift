#if os(iOS) || os(macOS)
import Foundation
import SwiftUI
import Testing
import SlashWODCore
@testable import SlashWODUI

@MainActor @Suite("准备状态可视化") struct ReadinessViewTests {
    @Test("同日两练、详情返回与删除刷新保持选择，移出窗口才回落")
    func trendSelection() throws {
        let calendar = ReviewFixture.calendar
        let first = try ReviewFixture.record(noHeart: true)
        let second = try ReviewFixture.record(start: first.startedAt.addingTimeInterval(3600))
        let today = try CalendarDay(date: first.startedAt.addingTimeInterval(86400), calendar: calendar)
        let yesterday = ReviewFixture.day
        let keys = [yesterday, today]
        #expect(ReadinessTrendView.day(at: -0.5, in: keys) == yesterday)
        #expect(ReadinessTrendView.day(at: 0.49, in: keys) == yesterday)
        #expect(ReadinessTrendView.day(at: 0.5, in: keys) == today)
        #expect(ReadinessTrendView.day(at: 1.5, in: keys) == today)
        #expect(ReadinessTrendView.day(at: .nan, in: keys) == nil)
        let lookup = try ReadinessTrendLookup(records: [second, first], calendar: calendar)
        let selection = lookup.selection(nil, in: keys)
        #expect(selection == yesterday)
        #expect(lookup.selection(today, in: keys) == today)
        let sessions = lookup.sessions(on: yesterday)
        #expect(sessions.map(\.id) == [first.id, second.id])
        let row = try #require(sessions.first)
        #expect(row.activeSeconds == 220 && row.rpe == nil && row.score == nil && row.missingLoad)
        let refreshed = try ReadinessTrendLookup(records: [second, second], calendar: calendar)
        #expect(refreshed.sessions(on: yesterday).map(\.id) == [second.id])
        let empty = try ReadinessTrendLookup(records: [], calendar: calendar)
        #expect(empty.selection(selection, in: keys) == yesterday)
        #expect(empty.selection(selection, in: [today]) == today)
        #expect(empty.selection(nil, in: keys) == today)
    }

    @Test("V3 仪表与选中日卡片在窄屏明暗和大字号下可渲染", arguments: [ColorScheme.light, .dark],
          [DynamicTypeSize.large, .accessibility3])
    func v3Cards(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let calendar = ReviewFixture.calendar
        let records = try [ReviewFixture.record(noHeart: true),
                           ReviewFixture.record(start: ReviewFixture.start.addingTimeInterval(3600))]
        let lookup = try ReadinessTrendLookup(records: records, calendar: calendar)
        let night = RecoveryNight(date: ReviewFixture.start, hrv: 48, sleepHours: 5.5,
                                  coreHours: 3, deepHours: 1, remHours: 1.5)
        let result = ReadinessCalculator.calculate(nights: [night], records: records,
            at: ReviewFixture.start.addingTimeInterval(7200), calendar: calendar)
        let content = VStack(spacing: 16) {
            ReadinessGaugeCard(result: result, wording: result.level.message)
            ReadinessTrendPreview(result: result)
            ReadinessTrendView(result: result, calendar: calendar, lookup: lookup,
                currentDay: ReviewFixture.day, onOpenToday: {}, onOpenSession: { _ in })
        }.padding(.horizontal, 20).frame(width: 320)
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size)
        let image = try #require(ImageRenderer(content: content).cgImage)
        #expect(image.width == 320 && image.height > 600)

        let empty = ReadinessCalculator.calculate(nights: [], records: [], at: ReviewFixture.start, calendar: calendar)
        let emptyLookup = try ReadinessTrendLookup(records: [], calendar: calendar)
        let day = try #require(empty.days.last)
        let emptyContent = VStack {
            ReadinessGaugeCard(result: empty, wording: empty.level.message)
            ReadinessSelectedDayCard(day: day, key: ReviewFixture.day, lookup: emptyLookup,
                onOpenToday: {}, onOpenSession: { _ in })
        }.padding(.horizontal, 20).frame(width: 320)
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size)
        #expect(ImageRenderer(content: emptyContent).cgImage != nil)
    }

    @Test("恢复卡片区分昨晚与均值，提示文案可核对")
    func recoveryText() {
        let result = textResult(lastNightSleep: 5.7)
        let sleep = ReadinessDeviationReading(result: result, signal: .sleep)
        #expect(sleep.displayText == "睡眠：昨晚 5.7 小时 · 近 7 天均值 6.3 小时")
        #expect(sleep.accessibilityValue.contains("昨晚 5.7 小时，近 7 天读数 6.3 小时"))
        #expect(ReadinessDisplayText.shortSleepNotice(for: result) ==
            "昨晚记录不足 6 小时，可按身体感受调整强度。这条提示不改变上方结论。")
    }

    @Test("缺失文案保留均值，今天未记录不提示")
    func missingRecoveryText() {
        let result = textResult(lastNightSleep: nil)
        let sleep = ReadinessDeviationReading(result: result, signal: .sleep)
        #expect(sleep.displayText.hasPrefix("睡眠：昨晚 暂无数据 · 近 7 天均值 6.4 小时"))
        #expect(sleep.accessibilityValue.contains("昨晚 暂无数据，近 7 天读数 6.4 小时"))
        #expect(ReadinessDisplayText.shortSleepNotice(for: result) == nil)
        let empty = ReadinessCalculator.calculate(nights: [], trainings: [], at: result.calculatedAt, calendar: .current)
        #expect(ReadinessDeviationReading(result: empty, signal: .sleep).displayText ==
            "睡眠：昨晚 暂无数据 · 近 7 天均值 暂无数据")
    }

    @Test("提示文案遵守试用边界", arguments: [5.9, 6.0, 6.1, nil] as [Double?])
    func noticeBoundary(hours: Double?) {
        #expect((ReadinessDisplayText.shortSleepNotice(for: textResult(lastNightSleep: hours)) != nil)
            == (hours.map { $0 < 6 } ?? false))
    }

    private func textResult(lastNightSleep: Double?) -> ReadinessResult {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 14))!
        let nights = (0..<7).map { offset in
            RecoveryNight(date: calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: date))!,
                hrv: 83.9, restingHeartRate: 54.7, sleepHours: offset == 0 ? lastNightSleep : 6.4)
        }
        return ReadinessCalculator.calculate(nights: nights, trainings: [], at: date, calendar: calendar)
    }

    @Test("四种可用状态的明暗与大字号", arguments: [ColorScheme.light, .dark],
        [DynamicTypeSize.large, .accessibility3, .accessibility5])
    func renders(scheme: ColorScheme, size: DynamicTypeSize) throws {
        for availability in [ReadinessAvailability.complete, .partial, .loadOnly, .buildingBaseline] {
            let result = makeResult(availability: availability)
            #expect(result.availability == availability)
            for width in [CGFloat(320), CGFloat(393)] {
                let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 16) {
                    ReadinessSummaryCard(result: result, wording: result.level.message, showsSignalBasis: true)
                    ReadinessDetailsView(result: result)
                    ReadinessTrendView(result: result)
                }.padding(20).frame(width: width)
                    .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
                let image = try #require(renderer.cgImage)
                #expect(image.width == Int(width) && image.height > 600)
            }
        }
    }

    @Test("基线居中，不利方向统一在左侧，刻度保留原始符号")
    func positionsAndThresholds() throws {
        #expect(ReadinessDeviationSignal.hrv.thresholds == [-0.1, -0.2])
        #expect(ReadinessDeviationSignal.sleep.thresholds == [-0.1, -0.2])
        #expect(ReadinessDeviationSignal.restingHeartRate.thresholds == [0.05, 0.1])
        #expect(ReadinessDeviationSignal.load.thresholds == [0.1, 0.3])
        for signal in ReadinessDeviationSignal.allCases {
            let baseline = reading(signal, deviation: 0)
            #expect(baseline.markerPosition == 0.5)
            let adverse = reading(signal, deviation: signal.thresholds[0])
            let adversePosition = try #require(adverse.markerPosition)
            #expect(adversePosition < 0.5)
            let significant = reading(signal, deviation: signal.thresholds[1])
            let significantPosition = try #require(significant.markerPosition)
            #expect(significantPosition < adversePosition)
            let oppositePosition = try #require(reading(signal, deviation: -signal.thresholds[0]).markerPosition)
            #expect(oppositePosition > 0.5)
        }
        #expect(reading(.restingHeartRate, deviation: 0.05).deviationText == "高于基线 5%")
        #expect(reading(.hrv, deviation: -0.1).deviationText == "低于基线 10%")
    }

    @Test("缺失偏离不生成落点，已有均值也不冒报正常位置")
    func missingHasNoMarker() throws {
        for signal in ReadinessDeviationSignal.allCases {
            let means: [Double?] = [nil, 50]
            for mean in means {
                let missing = ReadinessDeviationReading(signal: signal, mean: mean, baseline: nil, deviation: nil)
                #expect(missing.markerPosition == nil)
                #expect(missing.deviationText == "暂无数据")
                #expect(missing.accessibilityValue.contains("偏离暂无数据"))
                #expect(missing.accessibilityValue.contains("基线 暂无数据"))
                if mean != nil {
                    #expect(missing.displayText == "\(signal.title) · 50 \(signal.unit) · 暂无基线")
                    #expect(missing.valueText == "50 \(signal.unit) · 暂无基线")
                    #expect(missing.accessibilityValue.contains("近 7 天读数 \(missing.currentText)"))
                } else {
                    #expect(missing.displayText == "\(signal.title) · 暂无数据")
                    #expect(missing.valueText == "暂无数据")
                }
                // 卡头已写明名称的负荷卡只渲染数值，不重复信号名。
                #expect(missing.displayText == "\(signal.title) · \(missing.valueText)")
                #expect(!missing.valueText.contains(signal.title))
                let renderer = ImageRenderer(content: ReadinessDeviationView(reading: missing)
                    .padding(20).frame(width: 320).environment(\.dynamicTypeSize, .accessibility3))
                #expect(renderer.cgImage != nil)
            }
        }
        for availability in [ReadinessAvailability.partial, .loadOnly, .buildingBaseline] {
            let result = makeResult(availability: availability)
            #expect(ReadinessDeviationReading(result: result, signal: .hrv).markerPosition == nil)
        }
    }

    @Test("极端偏离不出轨道，阈值位置固定，朗读仍保留实际幅度")
    func extremes() throws {
        for signal in ReadinessDeviationSignal.allCases {
            let adverse = reading(signal, deviation: signal.reversesDirection ? 2 : -2)
            let opposite = reading(signal, deviation: signal.reversesDirection ? -2 : 2)
            #expect(adverse.markerPosition == 0)
            #expect(opposite.markerPosition == 1)
            #expect(adverse.exceedsRange && opposite.exceedsRange)
            #expect(adverse.displayText == "\(signal.title) · \(adverse.currentText) · 超出量程")
            #expect(adverse.accessibilityValue.contains("200%"))
            #expect(adverse.accessibilityValue.contains("基线 \(adverse.baselineText)"))
            #expect(adverse.accessibilityValue.contains("超出轨道显示范围"))
            #expect(adverse.position(for: signal.thresholds[0]) ==
                reading(signal, deviation: 0).position(for: signal.thresholds[0]))
            for deviation in [Double.nan, .infinity, -.infinity] {
                #expect(reading(signal, deviation: deviation).markerPosition == nil)
            }
        }
    }

    @Test("越过各自阈值的轨道可渲染", arguments: [ColorScheme.light, .dark],
        [DynamicTypeSize.large, .accessibility3, .accessibility5])
    func rendersThresholds(scheme: ColorScheme, size: DynamicTypeSize) throws {
        for signal in ReadinessDeviationSignal.allCases {
            for deviation in signal.thresholds + [0, signal.reversesDirection ? 2 : -2] {
                let renderer = ImageRenderer(content: VStack(spacing: 0) {
                    ReadinessDeviationView(reading: reading(signal, deviation: deviation),
                        showsAxisLabels: signal == .load)
                    if signal != .load { ReadinessRecoveryAxis() }
                }
                    .padding(20).frame(width: 320)
                    .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
                #expect(renderer.cgImage != nil)
            }
        }
    }

    @Test("恢复分项共用刻度，默认字号紧凑呈现")
    func compactRecovery() throws {
        let renderer = ImageRenderer(content: VStack(spacing: 0) {
            ForEach([ReadinessDeviationSignal.hrv, .restingHeartRate, .sleep], id: \.self) { signal in
                ReadinessDeviationView(reading: reading(signal, deviation: 0), showsAxisLabels: false)
            }
            ReadinessRecoveryAxis()
        }.frame(width: 280).environment(\.dynamicTypeSize, .large))
        let image = try #require(renderer.cgImage)
        #expect(image.height <= 260)
    }

    @Test("百分比偏离格式化不出现负零")
    func percentFormattingAvoidsNegativeZero() {
        #expect(ReadinessDeviationReading.percent(0.0) == "0%")
        #expect(ReadinessDeviationReading.percent(-0.0) == "0%")
        #expect(ReadinessDeviationReading.percent(-0.004) == "0%")
        #expect(ReadinessDeviationReading.percent(0.04) == "+4%")
        #expect(ReadinessDeviationReading.percent(-0.1) == "-10%")
    }

    private func reading(_ signal: ReadinessDeviationSignal, deviation: Double?) -> ReadinessDeviationReading {
        ReadinessDeviationReading(signal: signal, mean: 50, baseline: 50, deviation: deviation)
    }

    private func makeResult(availability: ReadinessAvailability) -> ReadinessResult {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 14))!
        let count = availability == .loadOnly ? 0 : availability == .buildingBaseline ? 3 : 30
        let nights = (0..<count).map { offset in
            RecoveryNight(date: calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: date))!,
                hrv: availability == .partial ? nil : 50, restingHeartRate: 55, sleepHours: 8)
        }
        let trainings = [-1, -7, -14, -21, -28].map { offset in
            ReadinessTrainingDay(date: calendar.date(byAdding: .day, value: offset, to: date)!, load: 100)
        }
        return ReadinessCalculator.calculate(nights: nights, trainings: trainings, at: date, calendar: calendar)
    }
}
#endif
