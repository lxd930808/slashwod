import Foundation
import SlashWODCore
import Testing

@Test("草稿最多十二张，解码不能绕过上限；本机只有一个草稿槽")
func draftImageLimit() throws {
    let ids = (0..<12).map { _ in ImageID(UUID()) }
    let twelve = try roundTrip(SelectedImages(references: ids))
    #expect(twelve.references.count == 12)
    #expect(throws: (any Error).self) { try SelectedImages(references: ids + [ImageID(UUID())]) }
    let data = try editingJSON(twelve) { $0["references"] = (0..<13).map { _ in UUID().uuidString } }
    #expect(throws: (any Error).self) { try JSONDecoder().decode(SelectedImages.self, from: data) }
    let preparation = try roundTrip(TrainingPreparation(draft: Fixture.draft, pendingPlan: Fixture.plan))
    #expect(preparation.draft?.confirmation == .draft)
    #expect(preparation.pendingPlan?.confirmation == .confirmed)
}

@Test("能力指标按动作预设，四种指标及器械 cal 不混用")
func abilityMetricsAreDistinct() throws {
    let presets: [SkillMetric] = [.continuousRepetitions, .continuousDistance, .duration, .repetitionsInTime(seconds: try PositiveDuration(60))]
    let levels: [SkillLevel] = [.continuousRepetitions(try RepetitionCount(8)), .continuousDistance(try Distance(value: 10, unit: .m)),
                              .duration(seconds: try PositiveDuration(20)), .repetitionsInTime(count: try RepetitionCount(50), seconds: try PositiveDuration(60))]
    for (index, preset) in presets.enumerated() {
        let movement = MovementDefinition(id: MovementID(rawValue: "fixture-skill-\(index)"), capability: .skill(preset: preset))
        for (levelIndex, level) in levels.enumerated() {
            if index == levelIndex {
                _ = try roundTrip(AbilityRecord(id: AbilityRecordID(UUID()), movement: movement,
                    performance: .skill(SkillPerformance(mastery: .can, level: level)), performedOn: nil, enteredOn: Fixture.day))
            } else {
                #expect(throws: (any Error).self) { try AbilityRecord(id: AbilityRecordID(UUID()), movement: movement,
                    performance: .skill(SkillPerformance(mastery: .can, level: level)), performedOn: nil, enteredOn: Fixture.day) }
            }
        }
    }
    let running = MovementDefinition(id: MovementID(rawValue: "fixture-running"), capability: .aerobic(machine: nil))
    #expect(throws: (any Error).self) { try AbilityRecord(id: AbilityRecordID(UUID()), movement: running,
        performance: .aerobic(.machineCalories(try MachineCalories(value: 20), elapsed: try PositiveDuration(60), machineModel: nil)),
        performedOn: nil, enteredOn: Fixture.day) }
    let unknownMapping = MovementDefinition(id: MovementID(rawValue: "unmapped-fixture"), capability: .skill(preset: nil))
    _ = try roundTrip(AbilityRecord(id: AbilityRecordID(UUID()), movement: unknownMapping,
        performance: .skill(SkillPerformance(mastery: .unknown, level: nil)), performedOn: nil, enteredOn: Fixture.day))
    #expect(throws: (any Error).self) { try AbilityRecord(id: AbilityRecordID(UUID()), movement: unknownMapping,
        performance: .skill(SkillPerformance(mastery: .can, level: levels[0])), performedOn: nil, enteredOn: Fixture.day) }
    let invalid = try editingJSON(Fixture.ability) {
        $0["movement"] = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(running))
    }
    #expect(throws: (any Error).self) { try JSONDecoder().decode(AbilityRecord.self, from: invalid) }
}

@Test("不同目标当前能力并存，删除后未设置不回退历史，完成日期可空")
func currentAbilitiesAndDates() throws {
    let movement = MovementDefinition(id: MovementID(rawValue: "fixture-row"), capability: .aerobic(machine: .rower))
    var records: [AbilityRecord] = []
    for performance in [AerobicPerformance.distance(try Distance(value: 500, unit: .m), elapsed: try PositiveDuration(120), machineModel: nil),
                        .distance(try Distance(value: 2, unit: .km), elapsed: try PositiveDuration(480), machineModel: "虚构型号"),
                        .machineCalories(try MachineCalories(value: 20), elapsed: try PositiveDuration(60), machineModel: nil)] {
        records.append(try AbilityRecord(id: AbilityRecordID(UUID()), movement: movement, performance: .aerobic(performance),
            performedOn: CalendarDay(year: 2026, month: 8, day: 15), enteredOn: Fixture.day))
    }
    let profile = try roundTrip(AbilityProfile(records: records,
        selections: records.map { AbilitySelection(key: $0.key, current: .selected($0.id)) }, deletedRecordIDs: []))
    #expect(profile.selections.count == 3)
    #expect(records[1].performance.target == AbilityPerformance.aerobic(
        .distance(try Distance(value: 2000, unit: .m), elapsed: try PositiveDuration(400), machineModel: nil)).target)
    let previous = Fixture.ability
    let afterDelete = try roundTrip(AbilityProfile(records: [previous],
        selections: [AbilitySelection(key: previous.key, current: .cleared)], deletedRecordIDs: [AbilityRecordID(UUID())]))
    #expect(afterDelete.selections[0].current == .cleared)
    #expect(afterDelete.records == [previous])
    #expect(try roundTrip(CurrentAbility.neverSet) != afterDelete.selections[0].current)
    #expect(try roundTrip(previous).performedOn == nil)
    #expect(records[0].performedOn != records[0].enteredOn)
    #expect(throws: (any Error).self) { try AbilityProfile(records: records,
        selections: [AbilitySelection(key: records[0].key, current: .selected(records[1].id))], deletedRecordIDs: []) }
    #expect(throws: (any Error).self) { try AbilityProfile(records: [previous], selections: [], deletedRecordIDs: [previous.id]) }
}

@Test("跨午夜按开始日，跳过不造分段，中断只有可靠截止和健康不适用")
func recordBoundaries() throws {
    let record = try roundTrip(Fixture.training())
    #expect(record.segments.map(\.part) == [.strengthAndSkill, .conditioning])
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 23, minute: 40)))
    let overnight = try TrainingRecord(id: Fixture.session, startedAt: start,
        conclusion: .ended(at: start.addingTimeInterval(2400), health: .notRequested), segments: [], pauses: [],
        heartRate: record.heartRate, activeEnergy: record.activeEnergy, startSnapshot: record.startSnapshot,
        notes: record.notes, localSave: .notSaved, phoneSync: .notRequested)
    #expect(try overnight.attributionDay(in: calendar) == CalendarDay(year: 2026, month: 9, day: 30))
    let interrupted = try roundTrip(Fixture.training(conclusion: .interrupted(recordedThrough: Fixture.date.addingTimeInterval(1200))))
    #expect(interrupted.endedAt == nil)
    #expect(interrupted.recordedThrough == Fixture.date.addingTimeInterval(1200))
    #expect(interrupted.isDataIncomplete)
    #expect(interrupted.healthWrite == .notApplicable)
    let duplicateSegment = try editingJSON(record) { json in
        let segments = json["segments"] as! [Any]
        json["segments"] = [segments[0], segments[0]]
    }
    #expect(throws: (any Error).self) { try JSONDecoder().decode(TrainingRecord.self, from: duplicateSegment) }
}

@Test("开练快照保留旧课表、建议失败及未更新状态")
func snapshotsStayFrozen() throws {
    let record = try Fixture.training()
    let editedPlan = try ConfirmedPlan(id: Fixture.planID, version: PlanVersionID(UUID()), enteredOn: Fixture.day,
        content: TrainingContent(strengthAndSkill: Fixture.emptySection, wod: Fixture.emptySection, conditioning: Fixture.emptySection),
        watchSync: .notRequested, recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .generating))
    let copy = try roundTrip(record)
    #expect(copy.startSnapshot.content != editedPlan.content)
    #expect(copy.startSnapshot.recommendations.freshness == .outdated)
    #expect(copy.startSnapshot.recommendations.generation == .failed(.explained("测试用网络失败")))
    #expect(copy.startSnapshot.recommendations.items[0].basis == Fixture.basis)
}

@Test("个人资料全空与填写往返，出生年月无日，四项同意互不合并")
func profileAndConsent() throws {
    _ = try roundTrip(Fixture.profile)
    let filled = PersonalProfile(nickname: "虚构测试者", birthMonth: try YearMonth(year: 1990, month: 6), sex: .female,
                                 height: try Height(centimetres: 170), bodyWeight: Fixture.weight)
    _ = try roundTrip(filled)
    #expect(throws: (any Error).self) { try YearMonth(year: 1990, month: 13) }
    #expect(throws: (any Error).self) { try CalendarDay(year: 2026, month: 2, day: 30) }
    for bits in 0..<16 {
        let consent = AIConsent(courseParsing: bits & 1 != 0, abilityRecommendations: bits & 2 != 0,
                                bodyInformation: bits & 4 != 0, providerModelTraining: bits & 8 != 0)
        let copy = try roundTrip(consent)
        let restored = (copy.courseParsing ? 1 : 0) + (copy.abilityRecommendations ? 2 : 0) +
            (copy.bodyInformation ? 4 : 0) + (copy.providerModelTraining ? 8 : 0)
        #expect(restored == bits)
    }
}

@Test("备份 v1 完整往返，保留删除重试与旧课表状态，排除草稿图片")
func backupContentsAndExclusions() throws {
    let backup = try Fixture.backup()
    let deleted = DeletedTraining(id: SessionID(UUID()), healthDeletion: .retryPending(workout: Fixture.healthID, failure: .unknown))
    let retired = RetiredPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), reason: .used)
    let contents = try BackupContents(trainings: backup.contents.trainings, deletedTrainings: [deleted], abilities: Fixture.abilities,
        personalProfile: Fixture.profile, pendingPlan: Fixture.plan, retiredPlans: [retired])
    let copy = try roundTrip(BackupFile(contents: contents))
    #expect(copy.contents.trainings[0].heartRate == backup.contents.trainings[0].heartRate)
    #expect(copy.contents.trainings[0].pauses == backup.contents.trainings[0].pauses)
    #expect(copy.contents.deletedTrainings == [deleted])
    #expect(copy.contents.retiredPlans == [retired])
    let local = LocalData(trainings: contents.trainings, deletedTrainings: contents.deletedTrainings,
        abilities: contents.abilities, personalProfile: contents.personalProfile,
        preparation: TrainingPreparation(draft: Fixture.draft, pendingPlan: contents.pendingPlan),
        retiredPlans: contents.retiredPlans, aiConsent: Fixture.consent, displayPreferences: DisplayPreferences(weightUnit: .kg))
    _ = try roundTrip(PersistenceDocument(contents: local))
    let json = String(decoding: try JSONEncoder().encode(copy), as: UTF8.self)
    #expect(!json.contains("images") && !json.contains("references") && !json.contains("draft"))
    #expect(!json.contains(Fixture.draft.images.references[0].rawValue.uuidString))
    #expect(throws: (any Error).self) { try BackupContents(trainings: [Fixture.training(localSave: .notSaved)],
        deletedTrainings: [], abilities: Fixture.abilities, personalProfile: Fixture.profile, pendingPlan: nil, retiredPlans: []) }
    #expect(throws: (any Error).self) { try BackupContents(trainings: [], deletedTrainings: [], abilities: Fixture.abilities,
        personalProfile: Fixture.profile, pendingPlan: Fixture.plan,
        retiredPlans: [RetiredPlan(id: Fixture.planID, version: Fixture.version, reason: .replaced)]) }
}

@Test("备份未知新增字段兼容，高版本明确拒绝且先于内容解码")
func backupVersionCompatibility() throws {
    let backup = try Fixture.backup()
    let extra = try editingJSON(backup) { json in
        json["futureTopLevel"] = ["value": 1]
        var contents = json["contents"] as! [String: Any]
        contents["futureContents"] = true
        var plan = contents["pendingPlan"] as! [String: Any]
        plan["futurePlan"] = "ignored"
        contents["pendingPlan"] = plan
        json["contents"] = contents
    }
    #expect(try JSONDecoder().decode(BackupFile.self, from: extra) == backup)
    for version in [0, 2, 999] {
        let data = Data("{\"version\":\(version),\"contents\":null}".utf8)
        #expect(throws: ContractError.unsupportedVersion(kind: "backup format", found: version)) {
            try JSONDecoder().decode(BackupFile.self, from: data)
        }
        #expect(throws: ContractError.unsupportedVersion(kind: "persistence schema", found: version)) {
            try JSONDecoder().decode(PersistenceDocument.self, from: data)
        }
    }
    #expect(throws: (any Error).self) { try JSONDecoder().decode(BackupFile.self, from: Data("{\"contents\":{}}".utf8)) }
}

@Test("跨设备重复、过期课表、错误会话均拒绝；未确认不等于成功")
func messageAdmission() throws {
    let message = try DeviceMessage(id: Fixture.messageID, sessionID: Fixture.session, planVersion: Fixture.version, payload: .command(.pause))
    let copy = try roundTrip(message)
    let fresh = MessageContext(sessionID: Fixture.session, planVersion: Fixture.version, handledMessageIDs: [])
    #expect(copy.disposition(for: fresh) == .eligible)
    let handled = MessageContext(sessionID: Fixture.session, planVersion: Fixture.version, handledMessageIDs: [message.id])
    #expect(copy.disposition(for: try roundTrip(handled)) == .duplicate)
    #expect(copy.disposition(for: MessageContext(sessionID: Fixture.session, planVersion: PlanVersionID(UUID()), handledMessageIDs: [])) == .stalePlanVersion)
    #expect(copy.disposition(for: MessageContext(sessionID: SessionID(UUID()), planVersion: Fixture.version, handledMessageIDs: [])) == .wrongSession)
    let pending = try roundTrip(CommandDelivery.awaitingAcknowledgement(message.id))
    #expect(pending != .confirmed(replyTo: message.id, receipt: .applied))
    for key in ["sessionID", "planVersion", "id"] {
        let data = try editingJSON(message) { $0.removeValue(forKey: key) }
        #expect(throws: (any Error).self) { try JSONDecoder().decode(DeviceMessage.self, from: data) }
    }
    #expect(throws: (any Error).self) { try DeviceMessage(id: message.id, sessionID: Fixture.session,
        planVersion: PlanVersionID(UUID()), payload: .plan(Fixture.plan)) }
}

@Test("旧课表的同步回执不能证明新版已同步")
func planAcknowledgementMustMatchVersion() throws {
    #expect(throws: (any Error).self) {
        try ConfirmedPlan(id: Fixture.planID, version: PlanVersionID(UUID()), enteredOn: Fixture.day,
            content: Fixture.content, watchSync: .acknowledged(version: Fixture.version), recommendations: Fixture.recommendations)
    }
    let data = try editingJSON(Fixture.plan) {
        $0["watchSync"] = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(
            PlanSyncStatus.acknowledged(version: PlanVersionID(UUID()))))
    }
    #expect(throws: (any Error).self) { try JSONDecoder().decode(ConfirmedPlan.self, from: data) }
}

@Test("冻结的最小 v1 JSON 可读取；同记录不同内容仍保留相同身份")
func frozenV1WireShape() throws {
    let data = Data("""
    {"version":1,"contents":{"trainings":[],"deletedTrainings":[],
    "abilities":{"records":[],"selections":[],"deletedRecordIDs":[]},
    "personalProfile":{},"retiredPlans":[]}}
    """.utf8)
    let backup = try JSONDecoder().decode(BackupFile.self, from: data)
    #expect(backup.version == 1 && backup.contents.pendingPlan == nil)
    #expect(backup.contents.personalProfile == Fixture.profile)
    let edited = try AbilityRecord(id: Fixture.abilityID, movement: Fixture.ability.movement,
        performance: .strength(.repetitions(weight: try Weight(value: 160, unit: .lb), count: try RepetitionCount(5))),
        performedOn: nil, enteredOn: Fixture.day)
    #expect(try roundTrip(edited).id == Fixture.ability.id)
    #expect(edited != Fixture.ability) // T17 可区分身份重复与内容冲突。
    #expect(AbilityPerformance.strength(.oneRepMax(weight: Fixture.weight)).target !=
        AbilityPerformance.strength(.repetitions(weight: Fixture.weight, count: try RepetitionCount(1))).target)
}
