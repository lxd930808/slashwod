import Foundation

public enum WorkoutScaling: String, Codable, CaseIterable, Sendable {
    case rx, scaled

    public var label: String { self == .rx ? "Rx" : "Scaled" }
}

public enum WODScoreValue: Codable, Equatable, Sendable {
    case amrap(rounds: Int, extraReps: Int)
    case forTime(seconds: Int)
    case timeCapped(capSeconds: Int, completedReps: Int, remainingNote: String?)
    case emom(completedRounds: Int, totalRounds: Int, peakWeightKg: Decimal?)
}

public struct WODScore: Codable, Equatable, Sendable {
    public let value: WODScoreValue
    public let scaling: WorkoutScaling
    public let rpe: Int?
    public let benchmarkID: String?
    public let stageID: String?

    public init(value: WODScoreValue, scaling: WorkoutScaling, rpe: Int? = nil, benchmarkID: String? = nil, stageID: String? = nil) {
        self.value = value
        self.scaling = scaling
        self.rpe = rpe
        self.benchmarkID = benchmarkID
        self.stageID = stageID
    }

    public var formattedText: String {
        switch value {
        case .amrap(let rounds, let extraReps):
            return "\(rounds) 轮 + \(extraReps) 次 · \(scaling.label)"
        case .forTime(let seconds):
            return "\(Self.clock(seconds)) · \(scaling.label)"
        case .timeCapped(let cap, let reps, _):
            return "CAP \(Self.clock(cap)) (\(reps) reps)"
        case .emom(let completed, let total, let peak):
            let weight = peak.map { " · \($0) kg" } ?? ""
            return "\(completed)/\(total) 轮\(weight) · \(scaling.label)"
        }
    }

    /// 比较同一档位、同一基准的结果。无基准标识时由调用方确认是同一训练。
    public func isBetter(than other: WODScore) -> Bool? {
        guard scaling == other.scaling, benchmarkID == other.benchmarkID else { return nil }
        switch (value, other.value) {
        case let (.amrap(rounds, reps), .amrap(otherRounds, otherReps)):
            return (rounds, reps) > (otherRounds, otherReps)
        case let (.forTime(seconds), .forTime(otherSeconds)):
            return seconds < otherSeconds
        case let (.timeCapped(cap, reps, _), .timeCapped(otherCap, otherReps, _)):
            return cap == otherCap ? reps > otherReps : nil
        case let (.forTime(seconds), .timeCapped(cap, _, _)):
            return seconds <= cap ? true : nil
        case let (.timeCapped(cap, _, _), .forTime(seconds)):
            return seconds <= cap ? false : nil
        case let (.emom(completed, total, peak), .emom(otherCompleted, otherTotal, otherPeak)):
            guard total == otherTotal else { return nil }
            if completed != otherCompleted { return completed > otherCompleted }
            if let peak, let otherPeak { return peak > otherPeak }
            return peak == otherPeak ? false : nil
        default:
            return nil
        }
    }

    private static func clock(_ seconds: Int) -> String {
        let magnitude = seconds.magnitude
        let remainder = magnitude % 60
        return "\(seconds < 0 ? "-" : "")\(magnitude / 60):\(remainder < 10 ? "0" : "")\(remainder)"
    }
}

public struct PRHighlight: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let previousBest: String?
    public let newBest: String
    public let deltaText: String?
    public let movementID: MovementID?
    public let strengthPerformance: StrengthPerformance?
    public let benchmarkID: String?

    public init(id: UUID = UUID(), title: String, previousBest: String? = nil, newBest: String,
                deltaText: String? = nil, movementID: MovementID? = nil, benchmarkID: String? = nil,
                strengthPerformance: StrengthPerformance? = nil) {
        self.id = id
        self.title = title
        self.previousBest = previousBest
        self.newBest = newBest
        self.deltaText = deltaText
        self.movementID = movementID
        self.strengthPerformance = strengthPerformance
        self.benchmarkID = benchmarkID
    }
}

public enum HeartRateSourceMetadata: Codable, Equatable, Sendable {
    case appleWatch
    case bleStrap(name: String, batteryPercent: Int?)
    case none
}
