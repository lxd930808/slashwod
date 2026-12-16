#if os(macOS) || os(iOS)
import Foundation
import SlashWODCore
import SlashWODUI
import SwiftUI
import Testing

@MainActor @Suite("B03 今日页离屏渲染") struct B03TodayViewTests {
    @Test(arguments: [ColorScheme.light, .dark], [DynamicTypeSize.large, .accessibility3])
    func rendersEmptyAndMultiStageStates(scheme: ColorScheme, size: DynamicTypeSize) throws {
        let calendar = Calendar(identifier: .gregorian)
        let date = Date(timeIntervalSince1970: 1_790_787_600)
        let emptyResult = ReadinessCalculator.calculate(nights: [], trainings: [], at: date, calendar: calendar)
        let sleep = RecoveryNight(date: calendar.startOfDay(for: date), hrv: 65, restingHeartRate: 55, sleepHours: 5)
        let shortSleep = ReadinessCalculator.calculate(nights: [sleep], trainings: [], at: date, calendar: calendar)
        try render(width: 320, scheme: scheme, size: size) {
            TodayReadinessCard(summary: .init(result: emptyResult, checkIn: nil), onCheckIn: {}, onDetails: {})
            PreWorkoutCheckInCard(summary: .init(result: emptyResult, checkIn: nil), edit: {}, today: {})
            TodayEmptyActions(onRecord: {}, onBox: {}, onLibrary: {}, onFree: {})
        }
        let multiStage = TrainingContent.fromStages([
            .init(id: "warmup", title: "热身", text: "轻松划船", isWarmup: true),
            .init(id: "a", title: "举重力量", partRole: .strengthAndSkill, text: "前蹲 75% 1RM", timer: .emom(everySeconds: 120, rounds: 6)),
            .init(id: "b", title: "WOD", partRole: .wod, text: "12 Cal Row · 8 Thrusters", timer: .amrap(minutes: 12)),
            .init(id: "c", title: "核心素质", partRole: .conditioning, text: "3 × 15 GHD Sit-ups")
        ])
        let checkIn = try PreWorkoutCheckIn(day: CalendarDay(date: date, calendar: calendar), feeling: .tired, recordedAt: date)
        let summary = ReadinessCheckInSummary(result: shortSleep, checkIn: checkIn)
        try render(width: 320, scheme: scheme, size: size) {
            PreWorkoutCheckInCard(summary: summary, edit: {}, today: {}, adjust: {})
            TodayAdjustmentComparison(content: multiStage, choice: .replace(.run))
        }
        try render(width: 393, scheme: scheme, size: size) {
            PreWorkoutCheckInSheet(summary: summary) { _ in Issue.record("渲染不应写入自评") }.frame(height: 800)
        }
        try render(width: 393, scheme: scheme, size: size) {
            TodayAdjustmentSheet(content: multiStage, apply: { _ in Issue.record("预览不应应用调整") },
                edit: {}, tools: {}, standard: {}).frame(height: 800)
        }
        for track in ScalingAssistant.ReadinessTrack.allCases {
            try render(width: 393, scheme: scheme, size: size) {
                TodayReadinessCard(summary: summary, onCheckIn: {}, onDetails: {})
                TodayHeroWorkoutCard(title: "多段力量与耐力训练", content: multiStage, track: track,
                    recommendations: nil, preview: track == .standard, plate: { _ in },
                    advice: {}, adjust: {}, start: {}, delete: {}) {
                        Text("本机体操建议")
                    } management: { Text("课表管理") }
                TodayEmptyActions(onRecord: {}, onBox: {}, onLibrary: {}, onFree: {}, allTools: {})
                TodayWorkoutCards(content: multiStage, recommendations: nil, track: track, onPlate: { _ in })
            }
        }
    }

    private func render<Content: View>(width: CGFloat, scheme: ColorScheme, size: DynamicTypeSize,
                                      @ViewBuilder content: () -> Content) throws {
        let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16).frame(width: width)
            .environment(\.colorScheme, scheme).environment(\.dynamicTypeSize, size))
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int(width) && image.height > 235)
    }
}
#endif
