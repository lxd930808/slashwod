import Foundation
import SlashWODCore
import Testing

@Test("R1：零、负值及非有限心率在构造与解码时均被拒绝")
func heartRateRejectsInvalidReadings() throws {
    let valid = try roundTrip(HeartRateSample(timestamp: Fixture.date, beatsPerMinute: 120))
    for value in [0.0, -50, .nan, .infinity, -.infinity] {
        #expect(throws: ContractError.self) { try HeartRateSample(timestamp: Fixture.date, beatsPerMinute: value) }
        #expect(throws: ContractError.self) { try HeartRateValue(value) }
    }
    for value in [0, -50] {
        let data = try editingJSON(valid) { $0["beatsPerMinute"] = value }
        #expect(throws: ContractError.self) { try JSONDecoder().decode(HeartRateSample.self, from: data) }
        try rejectsJSON(HeartRateSummary.self, "{\"available\":{\"average\":\(value),\"maximum\":120,\"completeness\":\"complete\"}}")
        try rejectsJSON(HeartRateSummary.self, "{\"available\":{\"average\":120,\"maximum\":\(value),\"completeness\":\"complete\"}}")
    }
    let decoder = JSONDecoder()
    decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
    for value in ["inf", "-inf", "nan"] {
        let data = try editingJSON(valid) { $0["beatsPerMinute"] = value }
        #expect(throws: ContractError.self) { try decoder.decode(HeartRateSample.self, from: data) }
    }
}

private func rejectsJSON<T: Decodable>(_ type: T.Type, _ json: String) throws {
    #expect(throws: ContractError.self) { try JSONDecoder().decode(type, from: Data(json.utf8)) }
}

@Test("R2：数量、次数、所有用时与目标量拒绝非正值，解码不能绕过")
func quantitiesRejectInvalidValues() throws {
    for value in [Decimal(0), -75, .nan] {
        #expect(throws: ContractError.self) { try Weight(value: value, unit: .kg) }
        #expect(throws: ContractError.self) { try Distance(value: value, unit: .m) }
        #expect(throws: ContractError.self) { try MachineCalories(value: value) }
        #expect(throws: ContractError.self) { try Height(centimetres: value) }
        #expect(throws: ContractError.self) { try PositiveDecimal(value) }
        #expect(throws: ContractError.self) { try EstimatedActiveEnergy(kilocalories: value, completeness: .complete) }
    }
    for value in [0, -1] {
        #expect(throws: ContractError.self) { try StrengthPerformance.repetitions(weight: Fixture.weight, count: RepetitionCount(value)) }
        #expect(throws: ContractError.self) { try SkillLevel.continuousRepetitions(RepetitionCount(value)) }
        try rejectsJSON(Weight.self, "{\"value\":\(value),\"unit\":\"kg\"}")
        try rejectsJSON(Distance.self, "{\"value\":\(value),\"unit\":\"m\"}")
        try rejectsJSON(MachineCalories.self, "{\"value\":\(value)}")
        try rejectsJSON(Height.self, "{\"centimetres\":\(value)}")
        try rejectsJSON(PersonalProfile.self, "{\"bodyWeight\":{\"value\":\(value),\"unit\":\"kg\"}}")
        try rejectsJSON(PersonalProfile.self, "{\"height\":{\"centimetres\":\(value)}}")
        try rejectsJSON(EstimatedActiveEnergy.self, "{\"kilocalories\":\(value),\"completeness\":\"complete\"}")
        try rejectsJSON(StrengthPerformance.self, "{\"repetitions\":{\"weight\":{\"value\":60,\"unit\":\"kg\"},\"count\":\(value)}}")
        try rejectsJSON(SkillLevel.self, "{\"continuousRepetitions\":{\"_0\":\(value)}}")
        try rejectsJSON(SkillLevel.self, "{\"repetitionsInTime\":{\"count\":\(value),\"seconds\":60}}")
        try rejectsJSON(SkillLevel.self, "{\"repetitionsInTime\":{\"count\":5,\"seconds\":\(value)}}")
        try rejectsJSON(SkillLevel.self, "{\"duration\":{\"seconds\":\(value)}}")
        try rejectsJSON(SkillMetric.self, "{\"repetitionsInTime\":{\"seconds\":\(value)}}")
        try rejectsJSON(AerobicPerformance.self, "{\"distance\":{\"_0\":{\"value\":500,\"unit\":\"m\"},\"elapsed\":\(value)}}")
        try rejectsJSON(AerobicPerformance.self, "{\"machineCalories\":{\"_0\":{\"value\":20},\"elapsed\":\(value)}}")
        try rejectsJSON(AbilityTarget.self, "{\"strengthRepetitions\":{\"_0\":\(value)}}")
        try rejectsJSON(AbilityTarget.self, "{\"distanceMetres\":{\"_0\":\(value)}}")
    }
    for value in [0.0, -1, .nan, .infinity, -.infinity] {
        #expect(throws: ContractError.self) { try PositiveDuration(value) }
    }
    let decoder = JSONDecoder()
    decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
    for value in ["inf", "-inf", "nan"] {
        #expect(throws: ContractError.self) { try decoder.decode(PositiveDuration.self, from: Data("\"\(value)\"".utf8)) }
    }
    // 下界以上的值正常往返，不擅自增加体格或运动表现的产品上下限。
    _ = try roundTrip(Weight(value: 0.5, unit: .lb))
    _ = try roundTrip(Distance(value: 0.5, unit: .km))
    _ = try roundTrip(MachineCalories(value: 0.5))
    _ = try roundTrip(Height(centimetres: 0.5))
    _ = try roundTrip(RepetitionCount(1))
    _ = try roundTrip(PositiveDuration(0.5))
    _ = try roundTrip(PositiveDecimal(0.5))
    _ = try roundTrip(HeartRateValue(0.5))
    #expect(throws: ContractError.self) { try Fixture.interval(0, 0) }
    try rejectsJSON(RecordedInterval.self, "{\"start\":0,\"end\":0}")
}

@Test("R3：非空分段连续铺满记录，拒绝首尾缺口、中间空隙、重叠")
func segmentsCoverEntireRecord() throws {
    let original = try Fixture.training()
    func record(_ segments: [TimedSegment], conclusion: TrainingConclusion) throws -> TrainingRecord {
        try TrainingRecord(id: original.id, startedAt: original.startedAt, conclusion: conclusion,
            segments: segments, pauses: [], heartRate: original.heartRate, activeEnergy: original.activeEnergy,
            startSnapshot: original.startSnapshot, notes: original.notes, localSave: .saved, phoneSync: .notRequested)
    }
    let endings: [TrainingConclusion] = [.ended(at: Fixture.date.addingTimeInterval(3600), health: .notRequested),
        .interrupted(recordedThrough: Fixture.date.addingTimeInterval(3600))]
    for ending in endings {
        let validSegments = try [TimedSegment(part: .strengthAndSkill, interval: Fixture.interval(0, 600)),
                                 TimedSegment(part: .conditioning, interval: Fixture.interval(600, 3600))]
        let valid = try roundTrip(record(validSegments, conclusion: ending))
        #expect(valid.segments.reduce(0) { $0 + $1.totalDuration(excluding: []) } == 3600)
        _ = try roundTrip(record([], conclusion: ending))
        for (firstStart, firstEnd, secondStart, secondEnd) in [
            (0.0, 600.0, 3000.0, 3600.0), // 一小时内只覆盖二十分钟。
            (1, 600, 600, 3600), (0, 600, 600, 3599), (0, 601, 600, 3600)
        ] {
            let segments = try [TimedSegment(part: .strengthAndSkill, interval: Fixture.interval(firstStart, firstEnd)),
                                TimedSegment(part: .conditioning, interval: Fixture.interval(secondStart, secondEnd))]
            #expect(throws: ContractError.self) { try record(segments, conclusion: ending) }
            let data = try editingJSON(valid) { $0["segments"] = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(segments)) }
            #expect(throws: ContractError.self) { try JSONDecoder().decode(TrainingRecord.self, from: data) }
        }
    }
    // P-04 保留无可靠时长的空中断形状；是否参与次数统计仍待确认。
    _ = try roundTrip(record([], conclusion: .interrupted(recordedThrough: Fixture.date)))
    let segment = try TimedSegment(part: .wod, interval: Fixture.interval(0, 60))
    #expect(segment.totalDuration(excluding: [ActivePause(interval: segment.interval)]) == 0)
}

@Test("R4：正常结束拒绝健康不适用，中断仍固定不适用")
func endedHealthStatusIsApplicable() throws {
    let ended = try roundTrip(TrainingConclusion.ended(at: Fixture.date, health: .notRequested))
    #expect(ended.healthWrite == .notRequested)
    let data = try editingJSON(ended) { json in
        var payload = json["ended"] as! [String: Any]
        payload["health"] = ["notApplicable": [:]]
        json["ended"] = payload
    }
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(TrainingConclusion.self, from: data) }
    #expect(try roundTrip(TrainingConclusion.interrupted(recordedThrough: Fixture.date)).healthWrite == .notApplicable)
}
