import Foundation

public struct WODScoreDraft: Sendable {
    public enum Format: String, CaseIterable, Sendable {
        case amrap = "AMRAP"
        case forTime = "For Time"
        case emom = "EMOM"
    }
    public enum CapEntry: String, CaseIterable, Sendable {
        case completed = "已完成"
        case remaining = "还差"
    }

    public var format: Format
    public var scaling: WorkoutScaling?
    public var rounds = ""
    public var extraReps = "0"
    public var minutes = ""
    public var seconds = ""
    public var capped = false
    public var capEntry: CapEntry = .completed
    public var completedReps = ""
    public var remainingReps = ""
    public var totalReps = ""
    public var capMinutes = ""
    public var capRemainder = "0"
    public var emomTotal = ""
    public var peakWeight = ""
    public let stage: WorkoutStage
    public let lockedCapSeconds: Int?
    public let lockedEMOMTotal: Int?
    public let inferredFormat: Format?
    public let recordedRounds: Int
    private let savedScore: WODScore?

    public init(record: TrainingRecord, stage: WorkoutStage) {
        self.stage = stage
        let saved = record.wodScore.flatMap { record.scoredWODStage(for: $0)?.id == stage.id ? $0 : nil }
        savedScore = saved
        let benchmark = BenchmarkWODCatalog.all.first { $0.id == PRDetector.benchmarkID(for: stage) }
        let inferred = StageTimerSpec.infer(from: stage.text)
        let timer = stage.timer == .free ? inferred : stage.timer ?? inferred
        var configuredCap: Int?
        var configuredTotal: Int?
        switch timer {
        case .amrap: inferredFormat = .amrap
        case .forTime(let cap):
            inferredFormat = .forTime
            if let cap, cap > 0, cap <= Int.max / 60 { configuredCap = cap * 60 }
        case .emom(_, let total):
            inferredFormat = .emom
            if total > 0 { configuredTotal = total }
        default: inferredFormat = nil
        }
        if configuredCap == nil, inferredFormat == .forTime {
            configuredCap = Self.capInText(stage.text).flatMap { $0 > 0 ? $0 : nil }
            if configuredCap == nil, case .forTime(let cap) = inferred, let cap, cap > 0, cap <= Int.max / 60 {
                configuredCap = cap * 60
            }
        }
        lockedCapSeconds = configuredCap
        lockedEMOMTotal = configuredTotal
        format = inferredFormat ?? .forTime
        scaling = saved?.scaling ?? benchmark.map { stage.text.contains($0.scaledText) ? .scaled : .rx }
        let segments = record.segments.filter {
            $0.kind == .active && ($0.stageID == stage.id || ($0.stageID == nil && $0.part == .wod))
        }
        recordedRounds = record.rounds?.filter {
            $0.stageID == stage.id || ($0.stageID == nil && $0.part == .wod)
        }.count ?? 0
        if inferredFormat == .amrap, recordedRounds > 0 { rounds = String(recordedRounds) }
        let duration = segments.duration(of: .active, excluding: record.pauses)
        if !record.conclusion.isInterrupted, duration >= 1, duration < Double(Int.max) {
            let elapsed = Int(duration)
            minutes = String(elapsed / 60)
            seconds = String(elapsed % 60)
            if let configuredCap, elapsed >= configuredCap { capped = true }
        }
        totalReps = Self.explicitTotal(in: stage.text).map(String.init) ?? ""
        if let saved {
            switch saved.value {
            case .amrap(let rounds, let reps):
                format = .amrap
                self.rounds = String(rounds)
                extraReps = String(reps)
            case .forTime(let seconds):
                format = .forTime
                capped = false
                minutes = String(seconds / 60)
                self.seconds = String(seconds % 60)
            case .timeCapped(let seconds, let reps, _):
                format = .forTime
                capped = true
                capMinutes = String(seconds / 60)
                capRemainder = String(seconds % 60)
                completedReps = String(reps)
            case .emom(let rounds, let total, let peak):
                format = .emom
                self.rounds = String(rounds)
                emomTotal = String(total)
                peakWeight = peak.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            }
        }
    }

    public func score(rpe: Int?) throws -> WODScore {
        guard let scaling else { throw ContractError.invalidValue("choose workout scaling") }
        let value: WODScoreValue
        switch format {
        case .amrap:
            guard let rounds = Int(rounds), let reps = Int(extraReps) else { throw invalid }
            value = .amrap(rounds: rounds, extraReps: reps)
        case .forTime where capped:
            guard let cap = lockedCapSeconds ?? Self.clock(minutes: capMinutes, seconds: capRemainder), cap > 0 else { throw invalid }
            let reps: Int
            let note: String?
            switch capEntry {
            case .completed:
                guard let completed = Int(completedReps) else { throw invalid }
                reps = completed
                if case .timeCapped(let oldCap, let oldReps, let oldNote) = savedScore?.value,
                   oldCap == cap, oldReps == completed { note = oldNote }
                else { note = nil }
            case .remaining:
                guard let total = Int(totalReps), let remaining = Int(remainingReps),
                      remaining > 0, total >= remaining else { throw invalid }
                reps = total - remaining
                note = "差 \(remaining) 次"
            }
            if let total = Int(totalReps), total > 0, reps >= total { throw invalid }
            value = .timeCapped(capSeconds: cap, completedReps: reps, remainingNote: note)
        case .forTime:
            guard let elapsed = Self.clock(minutes: minutes, seconds: seconds),
                  lockedCapSeconds.map({ elapsed <= $0 }) ?? true else { throw invalid }
            value = .forTime(seconds: elapsed)
        case .emom:
            guard let complete = Int(rounds), let total = lockedEMOMTotal ?? Int(emomTotal) else { throw invalid }
            let normalized = peakWeight.replacingOccurrences(of: ",", with: ".")
            let peak = normalized.isEmpty ? nil : Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
            guard normalized.isEmpty || (peak != nil && normalized.wholeMatch(of: /[0-9]+(?:\.[0-9]+)?/) != nil),
                  complete > 0 || peak == nil else { throw invalid }
            value = .emom(completedRounds: complete, totalRounds: total, peakWeightKg: peak)
        }
        guard value.isValid else { throw invalid }
        let benchmarkID = savedScore?.benchmarkID ?? PRDetector.benchmarkID(for: stage)
        return WODScore(value: value, scaling: scaling, rpe: rpe, benchmarkID: benchmarkID, stageID: stage.id)
    }

    private var invalid: ContractError { .invalidValue("invalid WOD score fields") }

    private static func clock(minutes: String, seconds: String) -> Int? {
        guard let minutes = Int(minutes), let seconds = Int(seconds), minutes >= 0, (0...59).contains(seconds),
              minutes <= (Int.max - seconds) / 60 else { return nil }
        return 60 * minutes + seconds
    }

    private static func explicitTotal(in text: String) -> Int? {
        let text = text.lowercased()
        let labeled = text.firstMatch(of: /(?:总次数|total\s+reps)\s*[:：]?\s*([0-9]+)\b/)
        let counted = text.firstMatch(of: /共计?\s*([0-9]+)\s*(?:次|reps?\b)/)
        guard let count = (labeled?.1 ?? counted?.1).flatMap({ Int($0) }), count > 0 else { return nil }
        return count
    }

    private static func capInText(_ text: String) -> Int? {
        let text = text.lowercased()
        if let match = text.firstMatch(of: /\bcap\s*[:：]?\s*([0-9]+):([0-5][0-9])\b/) {
            return clock(minutes: String(match.1), seconds: String(match.2))
        }
        if let match = text.firstMatch(of: /\bcap\s*[:：]?\s*([0-9]+)\s*(?:minutes?\b|mins?\b|m\b|分钟)/) {
            return clock(minutes: String(match.1), seconds: "0")
        }
        return nil
    }
}
