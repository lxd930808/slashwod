#if DEBUG && targetEnvironment(simulator)
import Foundation
import UIKit
import SlashWODCore
import SlashWODPersistence
import SlashWODWorkout

/// Explicit simulator-only fixture; never reads the user's store or enables Watch/Health delivery.
/// abilities-ai alone permits production AI after explicit in-app consent, using synthetic text.
@MainActor enum VisualAuditFixture {
    static func strengthGateway(scenario: String, grant: AIConsentGrant) -> (any AIGateway)? {
        guard scenario.hasPrefix("strength-ai-") else { return nil }
        let fake = FakeAIGateway(enabled: false, grant: grant, service: grant.service)
        Task { @MainActor in
            // Bounded, low-cost polling is only for the synthetic screenshot fixture.
            for _ in 0..<300 {
                if fake.sentCount > 0 { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard fake.sentCount > 0 else { return }
            if scenario == "strength-ai-loading" { try? await Task.sleep(for: .seconds(120)) }
            if scenario != "strength-ai-result" { fake.complete(0, with: .failure(.offline)); return }
            do {
                let catalog = try MovementCatalog()
                let back = catalog.movements.first { $0.chineseName == "后蹲" }!.id.rawValue
                let front = catalog.movements.first { $0.chineseName == "前蹲" }!.id.rawValue
                let rows: [[String: Any]] = [
                    ["movementIDs": [back], "weight": 70, "unit": "kg", "percent": NSNull(), "repetitions": 5, "sets": 4,
                     "source": "notes", "quote": "后蹲用了70kg，4组5次"],
                    ["movementIDs": [front], "weight": NSNull(), "unit": NSNull(), "percent": 75, "repetitions": 3, "sets": 3,
                     "source": "course", "quote": "前蹲 3x3 @75%"]
                ]
                fake.complete(0, with: .success(try JSONSerialization.data(withJSONObject: ["rows": rows])))
            } catch { fake.complete(0, with: .failure(.invalidResponse)) }
        }
        return fake.gateway
    }

    static func prepareLive(_ model: PhoneLiveWorkout, scenario: String, root: URL) throws {
        let fixture = try data(scenario: "pending")
        guard let pending = fixture.preparation.pendingPlan else { return }
        let plan = try ConfirmedPlan(id: pending.id, version: pending.version, enteredOn: pending.enteredOn,
            content: pending.content, watchSync: .acknowledged(version: pending.version), recommendations: pending.recommendations)
        let id = SessionID(UUID()), instance = UUID(), started = Date().addingTimeInterval(-920)
        var state = TrainingSessionState(plan: plan)
        func reduce(_ event: SessionEvent, _ seconds: Double) throws {
            state = try TrainingSessionStateMachine.reduce(state, event: event, at: started.addingTimeInterval(seconds)).state
        }
        try reduce(.command(.start(id: id, authorization: .ready), source: .watch), 0)
        try reduce(.command(.advance(to: .wod), source: .watch), 600)
        if scenario == "live-paused" { try reduce(.command(.pause, source: .watch), 900) }
        try reduce(.checkpoint, 920)
        let sender = try SyncCoordinator(plan: plan, sessionID: id, preparation: AuditTransport(channel: .preparation))
        try sender.attachMirror(AuditTransport(channel: .mirror(instance: instance)))
        try sender.alignMirror(instance: instance, state: state)
        let receiver = try SyncReceiver(channel: .mirror(instance: instance), sessionID: id, planVersion: plan.version,
            store: WorkoutFileStore(url: root.appendingPathComponent("audit-mirror.json")))
        let binding = WorkoutMirrorBinding(wire: AuditMirrorChannel(), coordinator: sender, receiver: receiver)
        model.attach(binding, coordinator: sender)
        if scenario == "live-paused" {
            sender.disconnectMirror(instance: instance)
            model.attach(binding, coordinator: sender)
        }
    }

    static func prepareImages(_ coordinator: CaptureCoordinator) throws {
        try coordinator.begin(on: CalendarDay(year: 2026, month: 9, day: 20))
        let images = (1...5).compactMap { index in
            UIGraphicsImageRenderer(size: CGSize(width: 240, height: 320)).image { context in
                UIColor.darkGray.setFill(); context.fill(CGRect(x: 0, y: 0, width: 240, height: 320))
                ("视觉核对 \(index)\n虚构课表图片\nFront Squat\n5 × 5 @ 60 kg" as NSString).draw(
                    in: CGRect(x: 16, y: 24, width: 208, height: 260),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 22), .foregroundColor: UIColor.white])
            }.pngData()
        }
        try coordinator.addImages(images)
        coordinator.useManualEntry()
        try coordinator.edit(.strengthAndSkill, text: "前蹲 5 × 5，60 kg\n推举 3 × 8，40\n每组间充分休息")
        try coordinator.edit(.wod, text: "3 轮：划船 500 m，波比跳 12 次")
        try coordinator.edit(.conditioning, text: "轻松跑 800 m")
        coordinator.showCapture()
    }
    static func finishPlateAdvice(_ coordinator: CaptureCoordinator) {
        guard let plan = coordinator.pendingPlan else { return }
        Task { @MainActor in
            try await Task.sleep(for: .seconds(16))
            guard coordinator.pendingPlan?.version == plan.version else { return }
            let completed = try ConfirmedPlan(id: plan.id, version: plan.version, enteredOn: plan.enteredOn,
                content: plan.content, watchSync: plan.watchSync,
                recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .completed))
            coordinator.advice.restore(completed, subjects: [])
            coordinator.refreshConfirmedEffects()
        }
    }

    static func data(scenario: String) throws -> LocalData {
        if ReadinessVisualAudit.scenarios.contains(scenario) { return try ReadinessVisualAudit.data(scenario: scenario) }
        let day = try CalendarDay(year: 2026, month: 9, day: 20)
        let content = TrainingContent(
            strengthAndSkill: TrainingSection(text: scenario.hasPrefix("course-plates") ? "前蹲 5 × 5 @ 80% 1RM" : "前蹲 5 × 5，60 kg\n每组间充分休息", unitStatus: .explicitInText),
            wod: TrainingSection(text: scenario.hasPrefix("course-plates") ? "AMRAP 12′ · 推举 60 / 40 kg" : "3 轮：划船 500 m，波比跳 12 次", unitStatus: .explicitInText),
            conditioning: TrainingSection(text: "轻松跑 800 m", unitStatus: .explicitInText))
        let recommendations = RecommendationSet(items: [], insufficient: [], freshness: .current, generation: scenario == "course-plates-loading" ? .generating : scenario == "advice-failed" ? .failed(.explained("视觉核对：个人建议暂时无法生成，可稍后重试")) : .notRequested)
        let movement = MovementDefinition(id: MovementID(rawValue: "795f6b61-c8a0-5e83-9720-96b3788cc52c"), capability: .strength)
        let current = try AbilityRecord(id: AbilityRecordID(UUID()), movement: movement,
            performance: .strength(.repetitions(weight: Weight(value: 70, unit: .kg), count: RepetitionCount(5))), performedOn: day, enteredOn: day)
        let historical = try AbilityRecord(id: AbilityRecordID(UUID()), movement: movement,
            performance: .strength(.repetitions(weight: Weight(value: 65, unit: .kg), count: RepetitionCount(5))), performedOn: nil,
            enteredOn: CalendarDay(year: 2026, month: 8, day: 15))
        let maxRecord = try AbilityRecord(id: AbilityRecordID(UUID()), movement: movement,
            performance: .strength(.oneRepMax(weight: Weight(value: 90, unit: .kg))), performedOn: nil, enteredOn: day)
        let abilities = try AbilityProfile(records: [current, historical, maxRecord],
            selections: [AbilitySelection(key: current.key, current: .selected(current.id)), AbilitySelection(key: maxRecord.key, current: .selected(maxRecord.id))], deletedRecordIDs: [])
        let plan = try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: day,
            content: content, watchSync: .failed(.explained("视觉核对：未连接 Watch")), recommendations: recommendations)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
        func record(hour: Int, interrupted: Bool = false, failed: Bool = false) throws -> TrainingRecord {
            let start = calendar.date(from: DateComponents(year: 2026, month: 9, day: 20, hour: hour))!
            func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
            return try TrainingRecord(id: SessionID(UUID()), startedAt: start,
                conclusion: interrupted ? .interrupted(recordedThrough: at(2400)) : .ended(at: at(2400), health: .notRequested),
                segments: [TimedSegment(part: .strengthAndSkill, interval: RecordedInterval(start: start, end: at(1200))),
                    TimedSegment(part: .wod, interval: RecordedInterval(start: at(1200), end: at(2400)))],
                pauses: [ActivePause(interval: RecordedInterval(start: at(900), end: at(960)))],
                heartRate: HeartRateSeries(samples: stride(from: 0, through: 2400, by: 30).map { try HeartRateSample(timestamp: at(Double($0)), beatsPerMinute: Double(120 + ($0 / 30) % 50)) }, gaps: []),
                activeEnergy: EstimatedActiveEnergy(kilocalories: scenario == "energy" ? Decimal(string: "413.0499999999711232") : interrupted ? nil : 312, completeness: scenario == "energy" ? .cannotSeparateActivePauses : interrupted ? .missingSamples : .complete),
                startSnapshot: TrainingStartSnapshot(planID: plan.id, planVersion: plan.version, enteredOn: day, content: content, recommendations: recommendations),
                notes: TrainingNotes(strengthAndSkill: "前蹲 60 kg × 5 次，硬拉降到 90 kg", wod: nil, conditioning: nil),
                localSave: failed ? .failed(.explained("视觉核对：模拟保存失败")) : .saved, phoneSync: .notRequested)
        }
        if scenario.hasPrefix("heart-load-") {
            let trainings = try (0..<6).map { offset in
                let start = calendar.date(byAdding: .month, value: -offset, to: calendar.startOfDay(for: Date()))!
                let end = start.addingTimeInterval(600)
                let record = try TrainingRecord(id: SessionID(UUID()), startedAt: start,
                    conclusion: .ended(at: end, health: .notRequested),
                    segments: [TimedSegment(part: .wod, interval: RecordedInterval(start: start, end: end))],
                    pauses: [ActivePause(interval: RecordedInterval(start: start.addingTimeInterval(200), end: start.addingTimeInterval(220)))],
                    heartRate: HeartRateSeries(samples: stride(from: 0, through: 600, by: 5).map { second in
                        try HeartRateSample(timestamp: start.addingTimeInterval(Double(second)), beatsPerMinute: Double(100 + (second / 100) * 20 + offset))
                    }, gaps: [HeartRateGap(interval: RecordedInterval(start: start.addingTimeInterval(400), end: start.addingTimeInterval(450)))]),
                    activeEnergy: EstimatedActiveEnergy(kilocalories: 100, completeness: .complete),
                    startSnapshot: TrainingStartSnapshot(planID: plan.id, planVersion: plan.version, enteredOn: day, content: content, recommendations: recommendations),
                    notes: TrainingNotes(strengthAndSkill: nil, wod: nil, conditioning: nil), localSave: .saved, phoneSync: .acknowledged)
                let reference = MaximumHeartRateReference(value: try HeartRateValue(190), source: .manual)
                return try record.deliveryCopy(localSave: .saved, phoneSync: .acknowledged,
                    heartRateLoad: .some(HeartRateLoadSnapshot(record: record, reference: reference)))
            }
            return LocalData(trainings: trainings, deletedTrainings: [], abilities: abilities,
                personalProfile: PersonalProfile(nickname: "虚构核对", birthMonth: try YearMonth(year: 1995, month: 4), sex: nil, height: nil, bodyWeight: nil, manualMaximumHeartRate: try HeartRateValue(190)),
                preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [], aiConsent: SettingsCoordinator.noConsent,
                displayPreferences: DisplayPreferences(weightUnit: .kg))
        }
        if scenario.hasPrefix("strength-") {
            let catalog = try MovementCatalog()
            let back = catalog.movements.first { $0.chineseName == "后蹲" }!.id
            let front = catalog.movements.first { $0.chineseName == "前蹲" }!.id
            let deadlift = catalog.movements.first { $0.chineseName == "硬拉" }!.id
            let backAbility = try AbilityRecord(id: AbilityRecordID(UUID()), movement: catalog.movement(id: back)!.definition,
                performance: .strength(.oneRepMax(weight: Weight(value: 100, unit: .kg))), performedOn: nil, enteredOn: day)
            let frontAbility = try AbilityRecord(id: AbilityRecordID(UUID()), movement: catalog.movement(id: front)!.definition,
                performance: .strength(.repetitions(weight: Weight(value: 70, unit: .kg), count: RepetitionCount(5))), performedOn: nil, enteredOn: day)
            let profile = try AbilityProfile(records: [backAbility, frontAbility], selections: [backAbility, frontAbility].map {
                AbilitySelection(key: $0.key, current: .selected($0.id))
            }, deletedRecordIDs: [])
            let content = TrainingContent(strengthAndSkill: TrainingSection(text: "后蹲 5x5 @80kg\n前蹲 3x3 @75%\n硬拉 3x5 @90kg", unitStatus: .explicitInText, defaultWeightUnit: .kg),
                                          wod: plan.content.wod, conditioning: plan.content.conditioning)
            let entries = try [(back, 80, 5, 5), (front, 85, 3, 3), (deadlift, 90, 5, 3)].map {
                try StrengthLogEntry(movement: $0.0, weight: Weight(value: Decimal($0.1), unit: .kg), repetitions: RepetitionCount($0.2), sets: $0.3)
            }
            let log = try StrengthLog.confirm(entries: entries, profile: profile, previous: nil, at: Date())
            let trainings = try (0..<6).map { offset in
                let start = calendar.date(byAdding: .month, value: -offset, to: calendar.startOfDay(for: Date()))!
                return try TrainingRecord(id: SessionID(UUID()), startedAt: start,
                    conclusion: .ended(at: start.addingTimeInterval(1800), health: .notRequested),
                    segments: [TimedSegment(part: .strengthAndSkill, interval: RecordedInterval(start: start, end: start.addingTimeInterval(1800)))],
                    pauses: [], heartRate: HeartRateSeries(samples: [], gaps: []), activeEnergy: EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples),
                    startSnapshot: TrainingStartSnapshot(planID: plan.id, planVersion: plan.version, enteredOn: day, content: content, recommendations: recommendations),
                    notes: TrainingNotes(strengthAndSkill: scenario.hasPrefix("strength-ai-") ? "后蹲用了70kg，4组5次" : nil, wod: nil, conditioning: nil), localSave: .saved, phoneSync: .notRequested,
                    strengthLog: scenario == "strength-editor" || scenario.hasPrefix("strength-ai-") ? nil : log)
            }
            return LocalData(trainings: trainings, deletedTrainings: [], abilities: profile,
                personalProfile: PersonalProfile(nickname: "视觉核对", birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
                preparation: TrainingPreparation(draft: nil, pendingPlan: nil), retiredPlans: [], aiConsent: SettingsCoordinator.noConsent,
                displayPreferences: DisplayPreferences(weightUnit: .kg))
        }
        return try LocalData(trainings: scenario == "empty" ? [] : scenario == "energy" ? [record(hour: 9)] : [record(hour: 9), record(hour: 19, interrupted: true), record(hour: 12, failed: true)],
            deletedTrainings: [], abilities: scenario == "empty" ? AbilityProfile(records: [], selections: [], deletedRecordIDs: []) : abilities,
            personalProfile: PersonalProfile(nickname: scenario == "empty" ? nil : "视觉核对", birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
            preparation: TrainingPreparation(draft: nil, pendingPlan: ["pending", "course-plates", "course-plates-loading", "advice-failed"].contains(scenario) ? plan : nil), retiredPlans: [],
            aiConsent: SettingsCoordinator.noConsent, displayPreferences: DisplayPreferences(weightUnit: .kg))
    }
}
@MainActor private final class AuditTransport: DeviceSyncTransport {
    let channel: SyncChannel
    var isReachable: Bool { true }
    init(channel: SyncChannel) { self.channel = channel }
    func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        completion(.notSent(.explained("视觉核对：不会向真实设备发送指令")))
    }
}
@MainActor private final class AuditMirrorChannel: WorkoutMirrorChannel {
    var isReachable: Bool { false }
    var onData: (@MainActor (Data) -> Void)?
    var onDisconnect: (@MainActor () -> Void)?
    func send(_ data: Data, completion: @escaping @MainActor @Sendable (Bool) -> Void) { completion(false) }
}
#endif
