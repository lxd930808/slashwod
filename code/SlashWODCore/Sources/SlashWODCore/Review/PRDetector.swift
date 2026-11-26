import CryptoKit
import Foundation

public enum PRDetector {
    public static func detect(record: TrainingRecord, strengthLog: StrengthLog?, wodScore: WODScore?,
                              profile: AbilityProfile, history: [TrainingRecord], catalog: MovementCatalog) -> [PRHighlight] {
        let past = history.filter { $0.id != record.id && $0.startedAt < record.startedAt && $0.localSave == .saved }
        var highlights = strengthHighlights(record: record, entries: strengthLog?.entries ?? [],
            profile: profile, history: past, catalog: catalog)
        if !record.conclusion.isInterrupted, let wodScore,
           let highlight = wodHighlight(record: record, score: wodScore, history: past) {
            highlights.append(highlight)
        }
        return highlights
    }

    static func performance(of entry: StrengthLogEntry) -> StrengthPerformance {
        entry.repetitions.value == 1 ? .oneRepMax(weight: entry.weight)
            : .repetitions(weight: entry.weight, count: entry.repetitions)
    }

    static func bestWeight(movement: MovementID, reps: Int, profile: AbilityProfile) -> Weight? {
        heaviest(profile.records.compactMap {
            guard $0.key.movement == movement, case .strength(let performance) = $0.performance,
                  performance.reps == reps else { return nil }
            return performance.weight
        })
    }

    private struct Lift: Hashable {
        let movement: MovementID
        let reps: Int
    }

    private static func strengthHighlights(record: TrainingRecord, entries: [StrengthLogEntry],
                                           profile: AbilityProfile, history: [TrainingRecord],
                                           catalog: MovementCatalog) -> [PRHighlight] {
        guard !entries.isEmpty else { return [] }
        let past = Dictionary(grouping: history.flatMap { $0.strengthLog?.entries ?? [] }) {
            Lift(movement: $0.movement, reps: $0.repetitions.value)
        }
        let groups = Dictionary(grouping: entries) { Lift(movement: $0.movement, reps: $0.repetitions.value) }
        return groups.keys.sorted { ($0.movement.rawValue, $0.reps) < ($1.movement.rawValue, $1.reps) }.compactMap { lift in
            let recorded = bestWeight(movement: lift.movement, reps: lift.reps, profile: profile)
            let earlierLifts = past[lift, default: []].map(\.weight)
            guard let name = catalog.movement(id: lift.movement)?.chineseName,
                  let next = heaviest(groups[lift, default: []].map(\.weight)),
                  let previous = heaviest(earlierLifts + [recorded].compactMap { $0 }),
                  isHeavier(next, than: previous),
                  let converted = try? WeightDisplay.convertedValue(previous, to: next.unit) else { return nil }
            let label = lift.reps == 1 ? "1RM" : "\(lift.reps)RM"
            let delta = decimalText(next.value - converted)
            let performance = groups[lift, default: []].first(where: { $0.weight == next }).map(performance(of:))
            return PRHighlight(id: id(record, "lift:\(lift.movement.rawValue):\(lift.reps):\(next.value):\(next.unit.rawValue)"),
                title: "\(name) · \(label)", previousBest: "\(decimalText(converted)) \(next.unit.rawValue)",
                newBest: "\(decimalText(next.value)) \(next.unit.rawValue)", deltaText: "+\(delta) \(next.unit.rawValue)",
                movementID: lift.movement, strengthPerformance: performance)
        }
    }

    private static func wodHighlight(record: TrainingRecord, score: WODScore, history: [TrainingRecord]) -> PRHighlight? {
        guard score.value.isValid else { return nil }
        let stage = record.scoredWODStage(for: score)
        let benchmark = score.benchmarkID ?? stage.flatMap(benchmarkID(for:))
        let text = normalized(stage?.text ?? record.startSnapshot.content.wod.text)
        let current = comparable(score)
        var past: [WODScore] = []
        for old in history where !old.conclusion.isInterrupted {
            guard let score = old.wodScore, score.value.isValid else { continue }
            let oldStage = old.scoredWODStage(for: score)
            let oldBenchmark = score.benchmarkID ?? oldStage.flatMap(benchmarkID(for:))
            let oldText = normalized(oldStage?.text ?? old.startSnapshot.content.wod.text)
            let sameWorkout: Bool
            if let benchmark, let oldBenchmark {
                sameWorkout = benchmark.caseInsensitiveCompare(oldBenchmark) == .orderedSame
            } else {
                sameWorkout = !text.isEmpty && text == oldText
            }
            if sameWorkout, current.isBetter(than: comparable(score)) != nil { past.append(score) }
        }
        guard !past.isEmpty, past.allSatisfy({ current.isBetter(than: comparable($0)) == true }) else { return nil }
        let best = past.sorted { $0.formattedText < $1.formattedText }.reduce(past[0]) { best, candidate in
            comparable(candidate).isBetter(than: comparable(best)) == true ? candidate : best
        }
        let title = BenchmarkWODCatalog.all.first { $0.id == benchmark }?.name ?? stage?.title ?? "WOD"
        return PRHighlight(id: id(record, "wod:\(score.stageID ?? ""):\(score.scaling.rawValue):\(score.formattedText)"), title: title,
            previousBest: best.formattedText, newBest: score.formattedText, deltaText: delta(score.value, from: best.value),
            benchmarkID: benchmark)
    }

    public static func benchmarkID(for stage: WorkoutStage) -> String? {
        BenchmarkWODCatalog.all.first { stage.id == "benchmark-\($0.id)" }?.id
    }

    private static func comparable(_ score: WODScore) -> WODScore {
        WODScore(value: score.value, scaling: score.scaling)
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func delta(_ value: WODScoreValue, from previous: WODScoreValue) -> String? {
        switch (value, previous) {
        case let (.forTime(seconds), .forTime(oldSeconds)): return "−\(oldSeconds - seconds) 秒"
        case (.forTime, .timeCapped): return "首次按时完赛"
        case let (.amrap(rounds, reps), .amrap(oldRounds, oldReps)):
            if rounds == oldRounds { return "+\(reps - oldReps) 次" }
            return "+\(rounds - oldRounds) 轮"
        case let (.timeCapped(_, reps, _), .timeCapped(_, oldReps, _)): return "+\(reps - oldReps) 次"
        case let (.emom(rounds, _, weight), .emom(oldRounds, _, oldWeight)):
            if rounds != oldRounds { return "+\(rounds - oldRounds) 轮" }
            if let weight, let oldWeight { return "+\(decimalText(weight - oldWeight)) kg" }
            return nil
        default: return nil
        }
    }

    private static func heaviest(_ weights: [Weight]) -> Weight? {
        weights.max { isHeavier($1, than: $0) }
    }

    static func isHeavier(_ weight: Weight, than other: Weight) -> Bool {
        (try? WeightDisplay.compare(weight, other)) == .orderedDescending
    }

    private static func decimalText(_ value: Decimal) -> String {
        var value = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        return NSDecimalNumber(decimal: rounded).stringValue
    }

    private static func id(_ record: TrainingRecord, _ result: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data("\(record.id.rawValue.uuidString):\(result)".utf8)))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

extension StrengthPerformance {
    var reps: Int {
        switch self {
        case .oneRepMax: 1
        case .repetitions(_, let count): count.value
        }
    }

    var weight: Weight {
        switch self {
        case .oneRepMax(let weight), .repetitions(let weight, _): weight
        }
    }
}
