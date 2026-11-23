#if DEBUG && targetEnvironment(simulator)
import Foundation
import SlashWODCore

@MainActor enum ReadinessVisualAudit {
    static let scenarios = ["readiness-main", "readiness-short-sleep", "today-readiness-high", "today-readiness-low",
        "readiness-partial", "readiness-load-only", "readiness-baseline",
        "readiness-adverse", "readiness-extreme", "readiness-trend", "readiness-consent"]
    static let date = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 3, hour: 14))!

    static func data(scenario: String) throws -> LocalData {
        let base = try VisualAuditFixture.data(scenario: "pending")
        let plan = base.preparation.pendingPlan!
        let calendar = Calendar.current
        let offsets = scenario == "readiness-adverse" || scenario == "readiness-extreme"
            ? [-33, -31, -26, -24, -19, -17, -12, -10, -5, -3, -1]
            : [-33, -31, -26, -24, -19, -17, -12, -10, -5, -1]
        let trainings = try offsets.map { offset in
            let start = calendar.date(byAdding: .day, value: offset, to: date)!
            let end = start.addingTimeInterval(1200)
            let record = try TrainingRecord(id: SessionID(UUID()), startedAt: start,
                conclusion: .ended(at: end, health: .notRequested),
                segments: [TimedSegment(part: .wod, interval: RecordedInterval(start: start, end: end))], pauses: [],
                heartRate: HeartRateSeries(samples: stride(from: 0, through: 1200, by: 10).map {
                    try HeartRateSample(timestamp: start.addingTimeInterval(Double($0)), beatsPerMinute: 150)
                }, gaps: []),
                activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
                startSnapshot: TrainingStartSnapshot(planID: plan.id, planVersion: plan.version, enteredOn: plan.enteredOn,
                    content: plan.content, recommendations: plan.recommendations),
                notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil),
                localSave: .saved, phoneSync: .notRequested)
            let reference = try MaximumHeartRateReference(value: HeartRateValue(200), source: .manual)
            return try record.deliveryCopy(localSave: .saved, phoneSync: .notRequested,
                heartRateLoad: .some(HeartRateLoadSnapshot(record: record, reference: reference)))
        }
        return LocalData(trainings: trainings, deletedTrainings: [], abilities: base.abilities,
            personalProfile: base.personalProfile, preparation: base.preparation, retiredPlans: [],
            aiConsent: SettingsCoordinator.noConsent, displayPreferences: base.displayPreferences)
    }

    static func nights(scenario: String) -> [RecoveryNight] {
        guard scenario != "readiness-load-only" else { return [] }
        let count = scenario == "readiness-baseline" ? 3 : 30
        return (0..<count).map { index in
            let missing = scenario == "readiness-trend" && index == 4
            let shortSleep = scenario == "readiness-short-sleep" && index == 0
            let adverse = scenario == "readiness-adverse" && index < 7
            let extreme = scenario == "readiness-extreme" && index < 7
            return RecoveryNight(date: Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: -index, to: date)!),
                hrv: missing || scenario == "readiness-partial" ? nil
                    : extreme ? 10 : adverse || (scenario == "today-readiness-low" && index < 7) ? 35 : 50,
                restingHeartRate: missing ? nil : extreme ? 100 : adverse ? 66 : 55,
                sleepHours: missing ? nil : extreme ? 2 : adverse ? 6 : shortSleep ? 5.7 : 8,
                wristTemperature: missing ? nil : 34, coreHours: missing ? nil : shortSleep ? 1.7 : 4,
                deepHours: missing ? nil : 1.5, remHours: missing ? nil : 2.5)
        }
    }
}

@MainActor final class ReadinessAuditSource: RecoveryDataSource {
    private let scenario: String
    init(scenario: String) { self.scenario = scenario }
    func requestReadAccess() async throws {}
    func nights(through date: Date, calendar: Calendar) async throws -> [RecoveryNight] {
        ReadinessVisualAudit.nights(scenario: scenario)
    }
}
#endif
