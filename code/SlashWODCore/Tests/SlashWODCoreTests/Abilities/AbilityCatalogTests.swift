import Foundation
import SlashWODCore
import Testing

struct AbilityCatalogTests {
    @Test("T13：128 条逐项匹配附件；116 主索引＋12 补充，分类计数一致")
    func catalogMatchesEverySourceRowAndCategoryCount() throws {
        let catalog = try MovementCatalog()
        #expect(catalog.movements.count == 128)
        #expect(Set(catalog.movements.map(\.id)).count == 128)
        #expect(catalog.movements.filter(\.isSupplement).count == 12)
        let primary = catalog.movements.filter { !$0.isSupplement }
        #expect(primary.count == 116)
        let expected = ["杠铃与举重": 32, "哑铃": 16, "壶铃与药球": 5, "单杠、吊环与攀绳": 28,
                        "倒立与倒立撑": 10, "核心、GHD 与平衡": 11, "徒手、跳跃与跳绳": 13, "有氧器械": 1]
        #expect(Dictionary(grouping: primary, by: \.category).mapValues(\.count) == expected)
        #expect(Dictionary(grouping: catalog.movements.filter(\.isSupplement), by: \.category).mapValues(\.count)
                == ["杠铃与举重": 3, "有氧": 5, "徒手／跳跃": 1, "复合动作": 1, "单杠": 1, "核心": 1])
        #expect(catalog.movement(sourceNumber: "CF-047") == nil)
        #expect(catalog.movement(sourceNumber: "CF-054") == nil)
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        let attachment = try String(contentsOf: root.appendingPathComponent("需求文档/内置动作库.md"), encoding: .utf8)
        let source = try #require(attachment.components(separatedBy: "## 不作为独立动作计数").first)
        var matched = Set<String>()
        for line in source.components(separatedBy: .newlines) where line.hasPrefix("| CF-") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells[0].count == 6 else { continue }
            let item = try #require(catalog.movement(sourceNumber: cells[0]))
            matched.insert(cells[0])
            #expect(item.chineseName == cells[1])
            let linkCell = item.isSupplement ? cells[4] : cells[2]
            let linkStart = try #require(linkCell.range(of: "]("))
            let linkEnd = try #require(linkCell[linkStart.upperBound...].firstIndex(of: ")"))
            #expect(item.sourceURL.absoluteString == String(linkCell[linkStart.upperBound..<linkEnd]))
            if item.isSupplement {
                #expect(item.englishName == cells[2])
                #expect(item.category == cells[3])
                #expect(item.variantNotes == linkCell.components(separatedBy: "；").dropFirst().joined(separator: "；"))
            } else {
                #expect(item.englishName == String(linkCell.dropFirst().prefix { $0 != "]" }))
                #expect(item.variantNotes == cells[3])
            }
            #expect(!item.aliases.isEmpty)
            #expect(item.aliases.contains(item.chineseName) && item.aliases.contains(item.englishName))
            #expect(item.sourceURL.host == "www.crossfit.com")
            #expect(UUID(uuidString: item.id.rawValue) != nil)
        }
        #expect(matched == Set(catalog.movements.map(\.sourceNumber)))
        #expect(try MovementCatalog().movements == catalog.movements)
    }

    @Test("T13：原思维导图 19 项均可检索；泛称返回候选而不误合并变式")
    func originalNineteenAliasesAndVariantsStayDistinct() throws {
        let catalog = try MovementCatalog()
        let aliases: [(String, Set<String>)] = [
            ("前蹲", ["CF-002"]), ("后蹲", ["CF-012"]), ("实力推", ["CF-004"]), ("借力推", ["CF-005"]),
            ("分腿挺", ["CF-100"]), ("半挺", ["CF-006"]), ("高抓", ["CF-082"]), ("下蹲抓", ["CF-120"]),
            ("过头蹲", ["CF-003"]), ("脚触杠", ["CF-071", "CF-109"]), ("实力引体", ["CF-108"]),
            ("借力引体", ["CF-070"]), ("蝶式引体", ["CF-019"]), ("胸触杠引体", ["CF-066", "CF-104", "CF-128"]),
            ("单杠双力臂", ["CF-065", "CF-103"]), ("双摇（1分钟）", ["CF-025"]), ("爬墙", ["CF-116"]),
            ("倒立撑", ["CF-020", "CF-043", "CF-067", "CF-068", "CF-105"]), ("倒立走", ["CF-055"])]
        #expect(aliases.count == 19)
        for (alias, ids) in aliases { #expect(Set(catalog.search(alias).map(\.sourceNumber)) == ids) }
        #expect(catalog.search("  strict PRESS  ").map(\.sourceNumber) == ["CF-004"])
        #expect(catalog.search("Power Jerk").map(\.sourceNumber) == ["CF-006"])
        #expect(catalog.search("Clean").map(\.sourceNumber) == ["CF-021"])
        for pair in [("CF-103", "CF-107"), ("CF-065", "CF-069"), ("CF-080", "CF-119"), ("CF-070", "CF-108")] {
            #expect(catalog.movement(sourceNumber: pair.0)?.id != catalog.movement(sourceNumber: pair.1)?.id)
        }
    }

    @Test("T13：用户不能自建动作、伪造目录定义或将系列泛称保存为精确能力")
    func builtInOnlyRejectsUnknownForgedAndUnresolvedMovements() throws {
        let fixture = try AbilityFixture()
        #expect(throws: ContractError.self) {
            try fixture.editor.review(movementID: MovementID(rawValue: "user-created"), performance: fixture.strength(), performedOn: nil, enteredOn: fixture.day)
        }
        for number in ["CF-021", "CF-061", "CF-096", "CF-098", "CF-028"] {
            #expect(throws: ContractError.self) { try fixture.review(number, fixture.strength()) }
        }
        let forged = try AbilityRecord(id: AbilityRecordID(UUID()), movement: MovementDefinition(id: fixture.id("CF-121"), capability: .strength),
                                      performance: fixture.strength(), performedOn: nil, enteredOn: fixture.day)
        let profile = try AbilityProfile(records: [forged], selections: [], deletedRecordIDs: [])
        #expect(throws: ContractError.self) { try AbilityProfileEditor(profile: profile, catalog: fixture.catalog) }
        #expect(fixture.editor.profile.records.isEmpty)
    }

    @Test("T13：技巧四类预设及固定 60 秒不可混用；未定指标仅保留掌握状态")
    func skillPresetsRejectEveryMismatchedMetric() throws {
        let fixture = try AbilityFixture()
        let levels: [SkillLevel] = [.continuousRepetitions(try RepetitionCount(8)), .continuousDistance(try Distance(value: 10, unit: .m)),
                                    .duration(seconds: try PositiveDuration(20)), .repetitionsInTime(count: try RepetitionCount(50), seconds: try PositiveDuration(60))]
        for (index, number) in ["CF-108", "CF-055", "CF-074", "CF-025"].enumerated() {
            for (other, level) in levels.enumerated() {
                let performance = AbilityPerformance.skill(SkillPerformance(mastery: .can, level: level))
                if index == other { _ = try fixture.review(number, performance) }
                else { #expect(throws: ContractError.self) { try fixture.review(number, performance) } }
            }
        }
        #expect(throws: ContractError.self) {
            try fixture.review("CF-025", .skill(SkillPerformance(mastery: .can, level: .repetitionsInTime(count: RepetitionCount(50), seconds: PositiveDuration(30)))))
        }
        for item in fixture.catalog.movements {
            if case .skill(let preset) = item.capability, preset == nil {
                #expect(item.pendingMapping != nil)
                _ = try fixture.review(item.sourceNumber, .skill(SkillPerformance(mastery: .can, level: nil)))
                for level in levels {
                    #expect(throws: ContractError.self) { try fixture.review(item.sourceNumber, .skill(SkillPerformance(mastery: .can, level: level))) }
                }
            }
        }
    }

    @Test("T13：逐项映射明确，静态保持不用次数；待确认项不得静默补指标")
    func everyMovementHasExplicitCapabilityAndReviewedPreset() throws {
        let catalog = try MovementCatalog()
        let durations: Set<String> = ["CF-011", "CF-044", "CF-052", "CF-058", "CF-074", "CF-075", "CF-130"]
        let pending: Set<String> = ["CF-072", "CF-076", "CF-078", "CF-088", "CF-089"]
        let machines: [String: AerobicMachine] = ["CF-090": .rower, "CF-122": .airBike, "CF-123": .skiErg]
        var strengthCount = 0, skillCount = 0, aerobicCount = 0
        for item in catalog.movements {
            switch item.capability {
            case .strength:
                strengthCount += 1
                #expect(["杠铃与举重", "哑铃", "壶铃与药球"].contains(item.category))
            case .aerobic(let machine):
                aerobicCount += 1
                #expect(["CF-090", "CF-121", "CF-122", "CF-123", "CF-124", "CF-125"].contains(item.sourceNumber))
                #expect(machine == machines[item.sourceNumber])
            case .skill(let preset):
                skillCount += 1
                if durations.contains(item.sourceNumber) { #expect(preset == .duration) }
                else if pending.contains(item.sourceNumber) { #expect(preset == nil && item.pendingMapping != nil) }
                else if item.sourceNumber == "CF-055" { #expect(preset == .continuousDistance) }
                else if item.sourceNumber == "CF-025" { #expect(preset == .repetitionsInTime(seconds: try PositiveDuration(60))) }
                else { #expect(preset == .continuousRepetitions) }
            }
        }
        #expect(strengthCount == 56 && skillCount == 66 && aerobicCount == 6)
    }

    @Test("T13：跑步／划船不用重量次数；器械 cal 仅限三类器械且不进入活动或月度热量")
    func machineCaloriesRestrictedAndNeverEnterEnergyTotals() throws {
        var fixture = try AbilityFixture()
        let cal = AbilityPerformance.aerobic(.machineCalories(try MachineCalories(value: 20), elapsed: try PositiveDuration(60), machineModel: "虚构测试型号"))
        let training = try StatsFixture.record(energy: 200)
        let before = try StatsFixture.totals([training])
        for item in fixture.catalog.movements {
            if ["CF-090", "CF-122", "CF-123"].contains(item.sourceNumber) {
                let review = try fixture.review(item.sourceNumber, cal)
                try fixture.editor.confirm(review, makeCurrent: true)
            } else { #expect(throws: ContractError.self) { try fixture.review(item.sourceNumber, cal) } }
            if case .aerobic = item.capability {
                #expect(throws: ContractError.self) { try fixture.review(item.sourceNumber, fixture.strength()) }
                _ = try fixture.review(item.sourceNumber, fixture.distance(2000, .m, 480))
            }
        }
        #expect(fixture.editor.profile.records.count == 3)
        #expect(try StatsFixture.totals([training]) == before)
        #expect(training.activeEnergy.kilocalories == 200)
        // T04 statisticsTypesRejectMachineCaloriesAndBareNumbers 另以真实编译负例验证不可传入汇总。
    }
}

struct AbilityFixture {
    let catalog: MovementCatalog
    var editor: AbilityProfileEditor
    let day = try! CalendarDay(year: 2026, month: 9, day: 20)
    init() throws {
        catalog = try MovementCatalog()
        editor = try AbilityProfileEditor(catalog: catalog)
    }
    func id(_ number: String) throws -> MovementID { try #require(catalog.movement(sourceNumber: number)).id }
    func strength(_ weight: Decimal = 70, _ unit: WeightUnit = .kg, _ count: Int = 5) throws -> AbilityPerformance {
        .strength(.repetitions(weight: try Weight(value: weight, unit: unit), count: try RepetitionCount(count)))
    }
    func distance(_ value: Decimal, _ unit: DistanceUnit, _ elapsed: Double) throws -> AbilityPerformance {
        .aerobic(.distance(try Distance(value: value, unit: unit), elapsed: try PositiveDuration(elapsed), machineModel: nil))
    }
    func review(_ number: String = "CF-002", _ performance: AbilityPerformance, performedOn: CalendarDay? = nil) throws -> AbilityReview {
        try editor.review(movementID: id(number), performance: performance, performedOn: performedOn, enteredOn: day)
    }
}
