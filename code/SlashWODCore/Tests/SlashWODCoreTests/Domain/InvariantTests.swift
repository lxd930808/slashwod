import Foundation
import SlashWODCore
import Testing

@Test("I1：第四类无法解码，固定字段保留三类与顺序")
func exactlyThreeParts() throws {
    #expect(throws: (any Error).self) { try JSONDecoder().decode(TrainingPart.self, from: Data("\"warmup\"".utf8)) }
    // 穷尽 switch 不设置 default；新增枚举分支会导致编译失败。
    func order(_ part: TrainingPart) -> Int {
        switch part { case .strengthAndSkill: 0; case .wod: 1; case .conditioning: 2 }
    }
    #expect(TrainingPart.allCases.map(order) == [0, 1, 2])
    let content = try roundTrip(Fixture.content)
    #expect(TrainingPart.allCases.map { content[$0] } == [content.strengthAndSkill, content.wod, content.conditioning])
    #expect(content[.wod].text == "划船 500 m")
}

@Test("I2：缺失保留为空，零值不能冒充有效热量、心率或次数")
func absenceIsNotZero() throws {
    let missing = try roundTrip(EstimatedActiveEnergy(kilocalories: nil, completeness: .missingSamples))
    #expect(missing.kilocalories == nil)
    #expect(throws: ContractError.self) { try EstimatedActiveEnergy(kilocalories: 0, completeness: .complete) }
    #expect(throws: ContractError.self) { try HeartRateValue(0) }
    #expect(throws: ContractError.self) { try RepetitionCount(0) }
    #expect(try roundTrip(HeartRateSummary.noData) == .noData)
    #expect(try roundTrip(SkillPerformance(mastery: .can, level: nil)).level == nil)
    let series = try roundTrip(HeartRateSeries(samples: [], gaps: [HeartRateGap(interval: Fixture.interval(0, 10))]))
    #expect(series.samples.isEmpty && series.gaps.count == 1)
    #expect(try roundTrip(Fixture.profile).bodyWeight == nil)
}

@Test("I3：重量缺单位拒绝解码，原始 lb 与课表单位未知保留")
func weightRequiresUnit() throws {
    for json in ["155", "{\"value\":155}", "{\"value\":155,\"unit\":\"unknown\"}"] {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Weight.self, from: Data(json.utf8)) }
    }
    let record = try roundTrip(Fixture.ability)
    #expect(record.performance == .strength(.repetitions(weight: try Weight(value: 155, unit: .lb), count: try RepetitionCount(5))))
    #expect(try roundTrip(Fixture.plan).content.strengthAndSkill.unitStatus == .unspecified)
    #expect(try roundTrip(Fixture.snapshot).content.strengthAndSkill.unitStatus == .unspecified)
    // 力量表现只接受 Weight；显示偏好不能修改已保存的重量。
    _ = try roundTrip(DisplayPreferences(weightUnit: .kg))
    #expect(record == Fixture.ability)
}

@Test("I4：三种保存状态独立、必须显式传入、缺字段不默认为成功")
func savingDoesNotImplySuccess() throws {
    let record = try roundTrip(Fixture.training(localSave: .failed(.unknown)))
    #expect(record.localSave == .failed(.unknown))
    #expect(record.phoneSync == .awaitingAcknowledgement(Fixture.messageID))
    #expect(record.healthWrite == .retryPending(.unknown))
    for key in ["localSave", "phoneSync", "conclusion"] {
        let data = try editingJSON(record) { $0.removeValue(forKey: key) }
        #expect(throws: (any Error).self) { try JSONDecoder().decode(TrainingRecord.self, from: data) }
    }
    for json in ["true", "false", "null", "{}"] {
        let data = Data(json.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(LocalSaveStatus.self, from: data) }
        #expect(throws: (any Error).self) { try JSONDecoder().decode(WatchToPhoneSyncStatus.self, from: data) }
        #expect(throws: (any Error).self) { try JSONDecoder().decode(HealthWriteStatus.self, from: data) }
    }
}

@Test("I5：活动热量无法构造精确值，外部字段不能覆盖估算属性")
func energyIsAlwaysEstimated() throws {
    let data = try editingJSON(try EstimatedActiveEnergy(kilocalories: 200, completeness: .complete)) {
        $0["isEstimated"] = false
    }
    let decoded = try JSONDecoder().decode(EstimatedActiveEnergy.self, from: data)
    #expect(decoded.isEstimated)
    #expect(try roundTrip(decoded).isEstimated)
    #expect(try roundTrip(try EstimatedActiveEnergy(kilocalories: nil, completeness: .cannotSeparateActivePauses)).completeness == .cannotSeparateActivePauses)
    // 器械 cal 为独立类型，不能赋给活动热量。
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(EstimatedActiveEnergy.self, from: JSONEncoder().encode(try MachineCalories(value: 20)))
    }
}

@Test("I6：阶段时长只从区间扣暂停，正常休息保留，重复暂停不重复扣")
func durationIsDerived() throws {
    let segment = try TimedSegment(part: .strengthAndSkill, interval: Fixture.interval(0, 1500))
    #expect(segment.totalDuration(excluding: []) == 1500) // 训练 20 分钟加正常休息 5 分钟
    let pauses = try [ActivePause(interval: Fixture.interval(600, 900))]
    #expect(segment.totalDuration(excluding: pauses) == 1200)
    #expect(segment.totalDuration(excluding: pauses + pauses) == 1200)
    #expect(try segment.totalDuration(excluding: [ActivePause(interval: Fixture.interval(-100, 100)),
        ActivePause(interval: Fixture.interval(50, 150)), ActivePause(interval: Fixture.interval(1400, 1600))]) == 1250)
    let data = try editingJSON(segment) { $0["totalDuration"] = 99999 }
    let decoded = try JSONDecoder().decode(TimedSegment.self, from: data)
    #expect(decoded.totalDuration(excluding: pauses) == 1200)
    #expect(decoded.kind == .active && decoded.stageID == nil)
    let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
    #expect(encoded["totalDuration"] == nil)
    #expect(throws: (any Error).self) { try Fixture.interval(10, 0) }
}

@Test("I7：技巧未知不等于不会，布尔不能解码为掌握状态")
func masteryHasThreeStates() throws {
    func classify(_ value: SkillMastery) -> String {
        switch value { case .unknown: "unknown"; case .cannot: "cannot"; case .can: "can" }
    }
    let states = try SkillMastery.allCases.map { try roundTrip($0) }
    #expect(Set(states.map(classify)).count == 3)
    #expect(states.contains(.unknown) && states.contains(.cannot) && states.contains(.can))
    #expect(throws: (any Error).self) { try JSONDecoder().decode(SkillMastery.self, from: Data("false".utf8)) }
}

@Test("I8：依据须结构化且非空，拒绝虚构、多列和少列的资料")
func basisListsActualMaterials() throws {
    #expect(throws: (any Error).self) { try RecommendationBasis(usedMaterials: []) }
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(RecommendationBasis.self, from: Data("\"根据你的能力\"".utf8))
    }
    let basis = try roundTrip(Fixture.basis)
    try basis.validate(actualUsed: basis.usedMaterials.reversed())
    #expect(throws: (any Error).self) { try basis.validate(actualUsed: [.ability(Fixture.ability)]) }
    #expect(throws: (any Error).self) { try basis.validate(actualUsed: basis.usedMaterials + [.bodyWeight(Fixture.weight)]) }
    #expect(throws: (any Error).self) { try basis.validate(actualUsed: basis.usedMaterials + [basis.usedMaterials[0]]) }
}
