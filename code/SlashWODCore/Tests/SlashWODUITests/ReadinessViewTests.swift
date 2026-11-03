#if os(iOS) || os(macOS)
import Foundation
import SwiftUI
import Testing
import SlashWODCore
import SlashWODUI

@MainActor @Suite("066 准备状态渲染") struct ReadinessViewTests {
    @Test("三种可用状态的明暗与大字号", arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility3])
    func renders(scheme: ColorScheme, size: DynamicTypeSize) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 14))!
        for count in [0, 3, 30] {
            let nights: [RecoveryNight] = count == 0 ? [] : (0..<count).map { offset in
                RecoveryNight(date: calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: date))!,
                    hrv: offset == 2 ? nil : 50, restingHeartRate: 55, sleepHours: 8)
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
