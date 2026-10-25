import Foundation
import SlashWODCore
import Testing

@Suite("056 力量相对容量") struct RelativeVolumeTests {
    let catalog = try! MovementCatalog()
    var back: MovementID { catalog.movements.first { $0.chineseName == "后蹲" }!.id }
    var front: MovementID { catalog.movements.first { $0.chineseName == "前蹲" }!.id }
    var deadlift: MovementID { catalog.movements.first { $0.chineseName == "硬拉" }!.id }
    var empty: AbilityProfile { try! AbilityProfile(records: [], selections: [], deletedRecordIDs: []) }
    func ability(_ movement: MovementID, _ value: Decimal, reps: Int? = nil, unit: WeightUnit = .kg) throws -> AbilityRecord {
        let weight = try Weight(value: value, unit: unit)
        let performance: StrengthPerformance = try reps.map { .repetitions(weight: weight, count: try RepetitionCount($0)) } ?? .oneRepMax(weight: weight)
        return try AbilityRecord(id: AbilityRecordID(UUID()), movement: catalog.movement(id: movement)!.definition,
            performance: .strength(performance), performedOn: nil, enteredOn: CalendarDay(year: 2026, month: 9, day: 20))
    }
    func profile(_ records: [AbilityRecord], current: [AbilityRecord]? = nil) throws -> AbilityProfile {
        try AbilityProfile(records: records, selections: (current ?? records).map { AbilitySelection(key: $0.key, current: .selected($0.id)) }, deletedRecordIDs: [])
    }
    func entry(_ movement: MovementID, weight: Decimal = 80, reps: Int = 5, sets: Int = 5, unit: WeightUnit = .kg) throws -> StrengthLogEntry {
        try StrengthLogEntry(movement: movement, weight: Weight(value: weight, unit: unit), repetitions: RepetitionCount(reps), sets: sets)
    }
    func log(_ entries: [StrengthLogEntry], _ profile: AbilityProfile, previous: StrengthLog? = nil) throws -> StrengthLog {
        try StrengthLog.confirm(entries: entries, profile: profile, previous: previous, at: StatsFixture.date())
    }

    @Test("100kg 后蹲 5×5@80 得20；重编辑冻结已有与缺失参考，新动作读取当前档案")
    func freezing() throws {
        let original = try log([entry(back), entry(front)], profile([ability(back, 100)]))
        #expect(try RelativeVolume.calculate(original).total == 20)
        let changed = try profile([ability(back, 110), ability(front, 100), ability(deadlift, 200)])
        let edited = try log(original.entries + [entry(deadlift, weight: 100)], changed, previous: original)
        #expect(edited.references.first { $0.movement == back }?.weight.value == 100)
        #expect(!edited.references.contains { $0.movement == front })
        #expect(edited.references.first { $0.movement == deadlift }?.weight.value == 200)
        #expect(try RelativeVolume.calculate(edited).total == Decimal(string: "32.5"))
    }

    @Test("明确1RM优先；只选当前的最少次数，不回退历史或已清除值")
    func currentSelection() throws {
        let max = try ability(back, 100)
        let low = try ability(back, 80, reps: 3)
        let high = try ability(back, 150, reps: 5)
        let historical = try ability(back, 200, reps: 2)
        #expect(try OneRepMaxResolver.resolve(back, profile: profile([max, low, high]))?.source == .recorded(max.id))
        let chosen = try #require(try OneRepMaxResolver.resolve(back, profile: profile([low, high, historical], current: [low, high])))
        #expect(chosen.weight.value == 88)
        #expect(chosen.isEstimated)
        let cleared = try AbilityProfile(records: [max], selections: [AbilitySelection(key: max.key, current: .cleared)], deletedRecordIDs: [])
        #expect(try OneRepMaxResolver.resolve(back, profile: cleared) == nil)
        #expect(try OneRepMaxResolver.resolve(back, profile: profile([max], current: [])) == nil)
    }

    @Test("Epley 边界与两位小数", arguments: [1, 5, 10, 11])
    func epley(_ reps: Int) throws {
        let record = try ability(front, 70, reps: reps)
        let reference = try OneRepMaxResolver.resolve(front, profile: profile([record]))
        if reps == 11 { #expect(reference == nil) }
        else {
            #expect(reference?.weight.value == [1: Decimal(70), 5: Decimal(string: "81.67")!, 10: Decimal(string: "93.33")!][reps])
        }
    }

    @Test("缺参考不计入；lb精确换算、超过1RM照实计算与按动作汇总")
    func unitsAndWarnings() throws {
        let p = try profile([ability(back, Decimal(string: "45.359237")!), ability(front, 70, reps: 5)])
        let value = try log([entry(back, weight: 100, reps: 1, sets: 1, unit: .lb),
                             entry(back, weight: 200, reps: 1, sets: 1, unit: .lb), entry(front), entry(deadlift)], p)
        let result = try RelativeVolume.calculate(value)
        #expect(result.movements.first { $0.movement == back }?.value == 3)
        #expect(result.exceedsReference && result.usesEstimatedReference)
        #expect(result.excludedMovements == [deadlift])
        #expect(result.movements.map(\.movement) == [front, back])
        #expect(RelativeVolume.formatted(try #require(result.total)) == Decimal(string: "27.5")!.formatted(.number.precision(.fractionLength(1))))
        #expect(try RelativeVolume.calculate(log([entry(deadlift)], empty)).total == nil)
    }

    @Test("领域与解码拒绝空记录、非力量动作、无效组数和引用不一致")
    func invariants() throws {
        #expect(throws: ContractError.self) { try StrengthLog(entries: [], references: [], confirmedAt: StatsFixture.date()) }
        let skill = try #require(catalog.movements.first { $0.capability != .strength })
        #expect(throws: ContractError.self) { try entry(skill.id) }
        #expect(throws: ContractError.self) { try entry(back, sets: 0) }
        let reference = try #require(try OneRepMaxResolver.resolve(front, profile: profile([ability(front, 100)])))
        #expect(throws: ContractError.self) { try StrengthLog(entries: [entry(back)], references: [reference], confirmedAt: StatsFixture.date()) }
        #expect(throws: ContractError.self) { try StrengthLog(entries: [entry(front)], references: [reference, reference], confirmedAt: StatsFixture.date()) }
        #expect(throws: ContractError.self) {
            try OneRepMaxReference(movement: front, weight: Weight(value: 100, unit: .kg),
                source: .estimated(fromRecord: AbilityRecordID(UUID()), weight: Weight(value: 70, unit: .kg), repetitions: RepetitionCount(5)))
        }
        let valid = try log([entry(back)], empty)
        let data = try JSONEncoder().encode(valid)
        #expect(try JSONDecoder().decode(StrengthLog.self, from: data) == valid)
        let invalid = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"sets\":5", with: "\"sets\":0")
        #expect(throws: ContractError.self) { try JSONDecoder().decode(StrengthLog.self, from: Data(invalid.utf8)) }
    }

    @Test("旧训练解码为未核对；交付复制与清除覆盖保留所有其他字段")
    func legacyAndCopies() throws {
        let original = try StatsFixture.record()
        #expect(try JSONDecoder().decode(TrainingRecord.self, from: JSONEncoder().encode(original)).strengthLog == nil)
        let value = try log([entry(back)], profile([ability(back, 100)]))
        let record = try original.deliveryCopy(localSave: .saved, phoneSync: .acknowledged, strengthLog: .some(value))
        #expect(try record.deliveryCopy(localSave: .notSaved, phoneSync: .notRequested).strengthLog == value)
        let cleared = try record.deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(nil))
        #expect(cleared == original)
    }

    @Test("月度沿用去重、有效分段、开始月份；六个月缺失保留nil，清除与删除减少汇总")
    func monthlyAndTrend() throws {
        let content = TrainingContent(strengthAndSkill: TrainingSection(text: "后蹲 5x5@80kg", unitStatus: .explicitInText),
            wod: TrainingSection(text: "硬拉 5x5@80kg", unitStatus: .explicitInText), conditioning: TrainingSection(text: "", unitStatus: .notApplicable))
        let snapshot = TrainingStartSnapshot(planID: Fixture.snapshot.planID, planVersion: Fixture.snapshot.planVersion,
            enteredOn: Fixture.snapshot.enteredOn, content: content, recommendations: Fixture.snapshot.recommendations)
        let value = try log([entry(back)], profile([ability(back, 100)]))
        let start = StatsFixture.date(30, 23, 50)
        let a = try StatsFixture.record(id: 51, start: start,
            segments: [TimedSegment(part: .strengthAndSkill, interval: StatsFixture.interval(0, 1800, base: start))], snapshot: snapshot)
            .deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(value))
        let b = try StatsFixture.record(id: 52,
            segments: [TimedSegment(part: .strengthAndSkill, interval: StatsFixture.interval(0, 1800))], snapshot: snapshot)
        let skipped = try StatsFixture.record(id: 56, snapshot: snapshot)
        let skippedWithLog = try StatsFixture.record(id: 57, snapshot: snapshot)
            .deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(value))
        let noSegments = try StatsFixture.record(id: 53, segments: [], snapshot: snapshot)
            .deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(value))
        // 用明确的空力量快照验证 WOD 不计入。
        let wodContent = TrainingContent(strengthAndSkill: TrainingSection(text: "", unitStatus: .notApplicable), wod: content.wod, conditioning: content.conditioning)
        let wodSnapshot = TrainingStartSnapshot(planID: snapshot.planID, planVersion: snapshot.planVersion, enteredOn: snapshot.enteredOn,
            content: wodContent, recommendations: snapshot.recommendations)
        let onlyWod = try StatsFixture.record(id: 55, snapshot: wodSnapshot).deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(value))
        let trend = try TrainingStatistics.relativeVolumeTrend(records: [a, a, b, noSegments, onlyWod, skipped, skippedWithLog], through: StatsFixture.month, calendar: StatsFixture.calendar)
        #expect(trend.count == 6 && trend.first?.month.month == 4)
        #expect(trend.dropLast().allSatisfy { $0.total == nil })
        #expect(trend.last?.total == 20 && trend.last?.trainingCount == 2 && trend.last?.confirmedCount == 1)
        let cleared = try a.deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(nil))
        #expect(try TrainingStatistics.relativeVolume(records: [cleared, b], month: StatsFixture.month, calendar: StatsFixture.calendar).total == nil)
        #expect(try TrainingStatistics.relativeVolume(records: [b], month: StatsFixture.month, calendar: StatsFixture.calendar).confirmedCount == 0)
        #expect(throws: StatisticsError.conflictingRecords(a.id)) {
            try TrainingStatistics.relativeVolume(records: [a, cleared], month: StatsFixture.month, calendar: StatsFixture.calendar)
        }
    }

    @Test("趋势跨年保持六个月与开始月归属，有数据按动作降序")
    func trendAcrossYear() throws {
        let value = try log([entry(back)], profile([ability(back, 100)]))
        let start = StatsFixture.date(30, 23, 50)
        let a = try StatsFixture.record(start: start,
            segments: [TimedSegment(part: .strengthAndSkill, interval: StatsFixture.interval(0, 1800, base: start))])
            .deliveryCopy(localSave: .saved, phoneSync: .notRequested, strengthLog: .some(value))
        let trend = try TrainingStatistics.relativeVolumeTrend(records: [a], through: YearMonth(year: 2027, month: 2), calendar: StatsFixture.calendar)
        #expect(trend.map { $0.month.month } == [9, 10, 11, 12, 1, 2])
        #expect(trend.first?.total == 20)
        #expect(trend.dropFirst().allSatisfy { $0.total == nil })
    }

    @Test("预填常见组次写法", arguments: ["5x5", "5×5", "5*5", "5 x 5", "5 sets of 5", "5-5-5-5-5", "5组×5次", "5组5次", "5 组 x 5 次", "5×5次"])
    func prefillSets(_ notation: String) throws {
        let rows = try parse("后蹲 \(notation) @80kg")
        #expect(rows.count == 1)
        #expect(rows.first?.movement == back && rows.first?.sets == "5" && rows.first?.repetitions == "5")
        #expect(rows.first?.amount == "80" && rows.first?.unit == .kg)
    }
    func parse(_ text: String, unit: WeightUnit? = .kg, p: AbilityProfile? = nil) throws -> [StrengthLogDraftRow] {
        try LocalStrengthLogParser(catalog: catalog).parse(TrainingSection(text: text, unitStatus: .unspecified, defaultWeightUnit: unit), profile: p ?? empty)
    }
    @Test("重量单位遵守051，只取紧随本数字的单位", arguments: ["@80kg", "80 kg", "80", "80lb", "80公斤", "80磅"])
    func prefillUnits(_ text: String) throws {
        let row = try #require(parse("前蹲 5x5 \(text)", unit: .lb).first)
        #expect(row.amount == "80")
        #expect(row.unit == (["@80kg", "80 kg", "80公斤"].contains(text) ? .kg : .lb))
    }
    @Test("百分比有无@均使用参考换算；缺参考不当成重量", arguments: ["@75%", "75%", "75 %"])
    func prefillPercent(_ notation: String) throws {
        let text = "后蹲 5x5 \(notation)"
        let row = try #require(parse(text, p: profile([ability(back, 100)])).first)
        #expect(row.amount == "75" && row.unit == .kg && row.notice == "按百分比换算，请核对")
        let missing = try #require(parse(text).first)
        #expect(missing.amount.isEmpty && missing.unit == nil)
    }

    @Test("阶梯拆行、歧义不选动作、缺单位留空、百分比需1RM、非力量与无组次忽略")
    func prefillEdgeCases() throws {
        let ladder = try parse("后蹲 5-3-1 @80kg")
        #expect(ladder.map(\.repetitions) == ["5", "3", "1"] && ladder.allSatisfy { $0.sets == "1" })
        #expect(try parse("深蹲 5x5 @80kg").first?.movement == nil)
        #expect(try parse("后蹲 + 硬拉 5x5 @80kg").first?.movement == nil)
        #expect(try parse("后蹲 5-3-5 @80kg").map(\.sets) == ["2", "1"])
        #expect(try parse("后蹲 5x5 80", unit: nil).first?.unit == nil)
        let mixed = try parse("后蹲 5x5 80lb\n前蹲 5x5 80", unit: .kg)
        #expect(mixed.map(\.unit) == [.lb, .kg])
        #expect(try parse("后蹲 5x5 @75%").first?.amount == "")
        let row = try #require(parse("后蹲 5x5 @75%", p: profile([ability(back, 100)])).first)
        #expect(row.amount == "75" && row.unit == .kg && row.notice == "按百分比换算，请核对")
        #expect(try parse("休息2分钟\n后蹲技术练习\n引体向上 5x5\n完全未知 5x5 80").isEmpty)
        #expect(throws: ContractError.self) { try StrengthLogDraftRow().entry() }
    }
}

