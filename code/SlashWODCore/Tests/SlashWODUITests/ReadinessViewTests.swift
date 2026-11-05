#if os(iOS) || os(macOS)
import Foundation
import SwiftUI
import Testing
import SlashWODCore
import SlashWODUI

@MainActor @Suite("066 准备状态渲染") struct ReadinessViewTests {
    @Test("恢复卡片区分昨晚与均值，提示文案可核对")
    func recoveryText() {
        let result = textResult(lastNightSleep: 5.7)
        #expect(ReadinessDisplayText.recoveryAverages(for: result) == "近 7 天均值：HRV 83.9 ms · 静息 54.7 bpm")
        #expect(ReadinessDisplayText.sleep(for: result) == "睡眠：昨晚 5.7 小时 · 近 7 天均值 6.3 小时")
        #expect(ReadinessDisplayText.shortSleepNotice(for: result) ==
            "昨晚记录不足 6 小时，可按身体感受调整强度。这条提示不改变上方结论。")
    }

    @Test("缺失文案保留均值，今天未记录不提示")
    func missingRecoveryText() {
        let result = textResult(lastNightSleep: nil)
        #expect(ReadinessDisplayText.sleep(for: result) == "睡眠：昨晚 暂无数据 · 近 7 天均值 6.4 小时")
        #expect(ReadinessDisplayText.shortSleepNotice(for: result) == nil)
        let empty = ReadinessCalculator.calculate(nights: [], trainings: [], at: result.calculatedAt, calendar: .current)
        #expect(ReadinessDisplayText.recoveryAverages(for: empty) == "近 7 天均值：HRV 暂无数据 · 静息 暂无数据")
        #expect(ReadinessDisplayText.sleep(for: empty) == "睡眠：昨晚 暂无数据 · 近 7 天均值 暂无数据")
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

    @Test("三种可用状态与短睡提示的明暗和大字号", arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility3])
    func renders(scheme: ColorScheme, size: DynamicTypeSize) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 14))!
        for (count, lastNightSleep) in [(0, 8.0), (3, 8.0), (30, 8.0), (30, 5.7)] {
            let nights: [RecoveryNight] = count == 0 ? [] : (0..<count).map { offset in
                RecoveryNight(date: calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: date))!,
                    hrv: offset == 2 ? nil : 50, restingHeartRate: 55, sleepHours: offset == 0 ? lastNightSleep : 8)
            }
            let result = ReadinessCalculator.calculate(nights: nights, trainings: [], at: date, calendar: calendar)
            let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 16) {
                ReadinessSummaryCard(result: result, wording: result.level.message)
                ReadinessDetailsView(result: result)
                ReadinessTrendView(result: result)
            }.padding(20).frame(width: 393)
                .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
            let image = try #require(renderer.cgImage)
            #expect(image.width == 393 && image.height > 600)
        }
    }
}
#endif
