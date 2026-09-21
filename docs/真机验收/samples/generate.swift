// 仅生成虚构验收材料；不连接设备、HealthKit 或 AI。
import Foundation
import SlashWODCore

func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "21000000-0000-0000-0000-%012d", n))! }
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let day = try CalendarDay(year: 2026, month: 9, day: 20)
let empty = TrainingSection(text: "", unitStatus: .notApplicable)
let content = TrainingContent(strengthAndSkill: TrainingSection(text: "【虚构验收】前蹲 5 × 5，40 kg", unitStatus: .explicitInText), wod: TrainingSection(text: "【虚构验收】3 轮：划船 200 m、徒手深蹲 10 次", unitStatus: .explicitInText), conditioning: TrainingSection(text: "平板支撑 3 × 20 秒", unitStatus: .notApplicable))
let noAdvice = RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested)
let catalog = try MovementCatalog()
let movement = catalog.movements.first { $0.chineseName == "前蹲" }!
func ability(_ id: Int, _ weight: Decimal, unit: WeightUnit = .kg) throws -> AbilityRecord {
    try AbilityRecord(id: AbilityRecordID(uuid(id)), movement: movement.definition,
        performance: .strength(.repetitions(weight: Weight(value: weight, unit: unit), count: RepetitionCount(5))), performedOn: nil, enteredOn: day)
}
let a = try ability(101, 155, unit: .lb)
let b = try ability(102, 60)
func profile(_ records: [AbilityRecord], _ current: CurrentAbility, deleted: Set<AbilityRecordID> = []) throws -> AbilityProfile {
    try AbilityProfile(records: records, selections: [AbilitySelection(key: a.key, current: current)], deletedRecordIDs: deleted)
}
let initialProfile = try profile([a], .selected(a.id))
let person = PersonalProfile(nickname: "虚构验收员甲", birthMonth: try YearMonth(year: 1994, month: 6), sex: nil, height: nil, bodyWeight: nil)
let pending = try ConfirmedPlan(id: PlanID(uuid(201)), version: PlanVersionID(uuid(202)), enteredOn: day, content: content, watchSync: .notRequested, recommendations: noAdvice)
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute))! }
func record(_ id: Int, _ start: Date, _ seconds: Double, interrupted: Bool = false, energy: Decimal? = 200, detailed: Bool = false, notes: String = "虚构样例，不是实际训练") throws -> TrainingRecord {
    let end = start.addingTimeInterval(seconds)
    func interval(_ a: Double, _ b: Double) throws -> RecordedInterval { try RecordedInterval(start: start.addingTimeInterval(a), end: start.addingTimeInterval(b)) }
    let snapshot = TrainingStartSnapshot(planID: PlanID(uuid(300 + id)), planVersion: PlanVersionID(uuid(400 + id)), enteredOn: day, content: content, recommendations: noAdvice)
    return try TrainingRecord(id: SessionID(uuid(id)), startedAt: start,
        conclusion: interrupted ? .interrupted(recordedThrough: end) : .ended(at: end, health: .notRequested),
        segments: detailed ? [TimedSegment(part: .strengthAndSkill, interval: interval(0, 900)), TimedSegment(part: .wod, interval: interval(900, seconds))] : [TimedSegment(part: .wod, interval: interval(0, seconds))],
        pauses: detailed ? [ActivePause(interval: interval(300, 600))] : [],
        heartRate: HeartRateSeries(samples: detailed ? [(0.0,100.0),(300,180),(600,120),(900,140),(1500,160)].map { try HeartRateSample(timestamp: start.addingTimeInterval($0.0), beatsPerMinute: $0.1) } : [], gaps: detailed ? [HeartRateGap(interval: interval(1000, 1200))] : []),
        activeEnergy: EstimatedActiveEnergy(kilocalories: energy, completeness: energy == nil ? .missingSamples : .complete),
        startSnapshot: snapshot, notes: TrainingNotes(strengthAndSkill: nil, wod: notes, conditioning: nil), localSave: .saved, phoneSync: .notRequested)
}
let r1 = try record(1, date(20, 9, 0), 1800, detailed: true)
let r2 = try record(2, date(20, 18, 0), 600, interrupted: true, energy: nil)
let r3 = try record(3, date(30, 23, 40), 2400, energy: 100)
func write(_ name: String, records: [TrainingRecord] = [], abilities: AbilityProfile? = nil, pendingPlan: ConfirmedPlan? = nil, deleted: [DeletedTraining] = [], retired: [RetiredPlan] = []) throws {
    let file = try BackupFile(contents: BackupContents(trainings: records, deletedTrainings: deleted, abilities: abilities ?? initialProfile, personalProfile: person, pendingPlan: pendingPlan, retiredPlans: retired))
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let bytes = try encoder.encode(file)
    guard try BackupService.decode(bytes) == file else { fatalError("round trip mismatch") }
    try bytes.write(to: output.appendingPathComponent(name))
    print("Validated virtual backup: \(name)")
}
try write("S01-统计与能力.json", records: [r1,r2,r3])
try write("S02-同身份冲突.json", records: [record(1, date(20,9,0),1800,detailed:true,notes:"冲突版本：不得覆盖本机补记")], abilities: profile([ability(101, 80),b], .selected(b.id)))
try write("S03-待练课表.json", pendingPlan: pending)
try write("S04-删除与替换标记.json", abilities: profile([b], .cleared, deleted:[a.id]), deleted:[DeletedTraining(id:r1.id,healthDeletion:.notApplicable)], retired:[RetiredPlan(id:pending.id,version:pending.version,reason:.replaced)])
try write("S05-只有历史无当前.json", abilities: profile([b], .neverSet))
try Data("{broken".utf8).write(to:output.appendingPathComponent("S06-损坏备份.json"))
try Data("{\"version\":999,\"contents\":{}}".utf8).write(to:output.appendingPathComponent("S07-不兼容版本.json"))
// 验证这些文件能经过生产合并器：不替代设备文件选择器验收。
let local = LocalData(trainings:[], deletedTrainings:[], abilities:try AbilityProfile(records:[],selections:[],deletedRecordIDs:[]), personalProfile:person, preparation:TrainingPreparation(draft:nil,pendingPlan:nil),retiredPlans:[],aiConsent:AIConsent(courseParsing:false,abilityRecommendations:false,bodyInformation:false,providerModelTraining:false),displayPreferences:DisplayPreferences(weightUnit:.kg))
func read(_ name:String) throws -> BackupFile { try BackupService.decode(Data(contentsOf:output.appendingPathComponent(name))) }
let once = try BackupService.merge(read("S01-统计与能力.json"),into:local).data
let twice = try BackupService.merge(read("S01-统计与能力.json"),into:once).data
precondition(once == twice)
let conflict = try BackupService.merge(read("S02-同身份冲突.json"),into:once).data
precondition(conflict.trainings == once.trainings && conflict.abilities.records.contains(a) && conflict.abilities.records.contains(b))
let cleared = try BackupService.merge(read("S04-删除与替换标记.json"),into:local).data
let noRevival = try BackupService.merge(read("S01-统计与能力.json"),into:cleared).data
precondition(!noRevival.trainings.contains { $0.id == r1.id })
precondition(noRevival.abilities.selections.first?.current == .cleared)
let retired = try BackupService.merge(read("S03-待练课表.json"),into:cleared).data
precondition(retired.preparation.pendingPlan == nil)
let stats = try TrainingStatistics.monthly(records:[r1,r2,r3],month:YearMonth(year:2026,month:9),calendar:calendar)
print("Production statistics: \(stats.summary)")
let heart = try TrainingStatistics.heartRate(for: r1)
if case .available(let average, let maximum, _) = heart.summary {
    precondition(average.value == 130 && maximum.value == 160)
} else { fatalError("expected virtual heart-rate summary") }
for name in ["S06-损坏备份.json", "S07-不兼容版本.json"] {
    var rejected = false
    do { _ = try read(name) } catch { rejected = true }
    precondition(rejected)
    print("Expected invalid backup rejected: \(name)")
}
print("Virtual heart rate: average 130, maximum 160; pause reading 180 excluded.")
print("Fixture round trips and merge assertions passed; NO DEVICE ACCEPTANCE EXECUTED.")
