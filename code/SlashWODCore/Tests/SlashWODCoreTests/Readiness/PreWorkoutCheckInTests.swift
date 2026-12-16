import Foundation
import SlashWODCore
import Testing

@Suite("练前自评与系统估计") struct PreWorkoutCheckInTests {
    @Test func draftOnlyCommitsExplicitConfirmation() {
        var values: [PreWorkoutFeeling] = []
        var draft = PreWorkoutDraft(current: nil)
        #expect(draft.feeling == nil)
        draft.confirm { values.append($0) }
        draft.feeling = .great
        draft = PreWorkoutDraft(current: nil)
        #expect(values.isEmpty)
        draft.feeling = .tired
        #expect(values.isEmpty)
        draft.confirm { values.append($0) }
        #expect(values == [.tired])
    }

    @Test func localMidnightAndUnorderedConfirmations() throws {
        let calendar = ReadinessFixture.calendar
        let now = ReadinessFixture.now
        let day = try CalendarDay(date: now, calendar: calendar)
        let early = PreWorkoutCheckIn(day: day, feeling: .okay, recordedAt: now)
        let late = PreWorkoutCheckIn(day: day, feeling: .great, recordedAt: now.addingTimeInterval(1))
        let history = [late, early]
        #expect(PreWorkoutCheckIn.latest(in: history, on: day) == late)
        #expect(PreWorkoutCheckIn.frozen(in: history, at: now, calendar: calendar) == early)
        #expect(PreWorkoutCheckIn.frozen(in: history, at: now.addingTimeInterval(-1), calendar: calendar) == nil)
        #expect(PreWorkoutCheckIn.frozen(in: history, at: ReadinessFixture.day(1), calendar: calendar) == nil)
    }

    @Test func noRecoverySignalsStillAllowsEditingWithoutChangingEstimate() throws {
        let system = ReadinessFixture.calculate([], trainings: [])
        let day = try CalendarDay(date: ReadinessFixture.now, calendar: ReadinessFixture.calendar)
        let current = PreWorkoutCheckIn(day: day, feeling: .okay, recordedAt: ReadinessFixture.now)
        var draft = PreWorkoutDraft(current: current)
        #expect(draft.feeling == .okay)
        draft.feeling = .tired
        let summary = ReadinessCheckInSummary(result: system, checkIn: current)
        #expect(summary.checkIn?.feeling == .okay)
        #expect(summary.result?.availability == .loadOnly)
        #expect(summary.result == system)
    }

    @Test func positiveFeelingCannotRaiseIntensityOrEnterWording() throws {
        let system = ReadinessFixture.calculate(ReadinessFixture.nights(hrv: 35))
        let value = try PreWorkoutCheckIn(day: CalendarDay(date: ReadinessFixture.now, calendar: ReadinessFixture.calendar),
            feeling: .great, recordedAt: ReadinessFixture.now)
        let summary = ReadinessCheckInSummary(result: system, checkIn: value)
        #expect(summary.result?.level == .reduced)
        #expect(ScalingAssistant.defaultTrack(for: summary.result) == .adjusted)
        let result = try #require(summary.result)
        let request = try RecoveryWordingRequest(result: result, enabled: true,
            grant: ReadinessFixture.grant(true), service: .deepseek)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(Set(json.keys) == ["level", "hrv", "restingHeartRate", "sleep", "allowedWording"])
    }

    @Test func previewOnlyUsesFormalMovements() {
        let stages = [
            WorkoutStage(id: "warm", title: "热身", text: "前蹲", isWarmup: true),
            WorkoutStage(id: "a", title: "力量", partRole: .strengthAndSkill, text: "前蹲 100 kg"),
            WorkoutStage(id: "b", title: "耐力", partRole: .wod, text: "12 Cal Row")
        ]
        let content = TrainingContent.fromStages(stages)
        #expect(ScalingAssistant.Adjustment.lighter.preview(for: stages[1]) != nil)
        #expect(ScalingAssistant.Adjustment.protect(.wrist).preview(for: stages[0]) == nil)
        #expect(ScalingAssistant.Adjustment.protect(.wrist).cues(for: content)[.strengthAndSkill] != nil)
        #expect(ScalingAssistant.Adjustment.replace(.run).cues(for: content)[.wod] != nil)
        #expect(ScalingAssistant.Adjustment.replace(.row).cues(for: content).isEmpty)
        #expect(content.effectiveStages == stages)
    }
}
