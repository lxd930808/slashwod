import Foundation

public struct RecoveryNight: Equatable, Sendable {
    public let date: Date
    public let hrv: Double?
    public let restingHeartRate: Double?
    public let sleepHours: Double?
    public let wristTemperature: Double?
    public let coreHours: Double?
    public let deepHours: Double?
    public let remHours: Double?

    public init(date: Date, hrv: Double? = nil, restingHeartRate: Double? = nil,
                sleepHours: Double? = nil, wristTemperature: Double? = nil,
                coreHours: Double? = nil, deepHours: Double? = nil, remHours: Double? = nil) {
        self.date = date
        self.hrv = Self.valid(hrv, in: 1...300)
        self.restingHeartRate = Self.valid(restingHeartRate, in: 25...150)
        self.sleepHours = Self.valid(sleepHours, in: 0.25...16)
        self.wristTemperature = Self.valid(wristTemperature, in: 25...45)
        self.coreHours = Self.valid(coreHours, in: 0...16)
        self.deepHours = Self.valid(deepHours, in: 0...16)
        self.remHours = Self.valid(remHours, in: 0...16)
    }

    private static func valid(_ value: Double?, in range: ClosedRange<Double>) -> Double? {
        guard let value, value.isFinite, range.contains(value) else { return nil }
        return value
    }
}

public struct RecoveryInterval: Sendable {
    public let start: Date
    public let end: Date
    public init(start: Date, end: Date) { self.start = start; self.end = end }
}

public enum RecoveryAggregation {
    public static func nightWindow(endingOn day: Date, calendar: Calendar) -> RecoveryInterval? {
        guard let previous = calendar.date(byAdding: .day, value: -1, to: day),
              let start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: previous),
              let end = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) else { return nil }
        return RecoveryInterval(start: start, end: end)
    }

    public static func hours(_ intervals: [RecoveryInterval], from start: Date, to end: Date) -> Double? {
        let clipped = intervals.compactMap { interval -> RecoveryInterval? in
            let lower = max(start, interval.start)
            let upper = min(end, interval.end)
            guard lower.timeIntervalSinceReferenceDate.isFinite,
                  upper.timeIntervalSinceReferenceDate.isFinite, upper > lower else { return nil }
            return RecoveryInterval(start: lower, end: upper)
        }.sorted { $0.start < $1.start }
        guard let first = clipped.first else { return nil }
        var lower = first.start
        var upper = first.end
        var seconds = 0.0
        for interval in clipped.dropFirst() {
            if interval.start <= upper { upper = max(upper, interval.end) }
            else {
                seconds += upper.timeIntervalSince(lower)
                lower = interval.start; upper = interval.end
            }
        }
        seconds += upper.timeIntervalSince(lower)
        return seconds / 3600
    }
}

@MainActor public protocol RecoveryDataSource: AnyObject {
    func requestReadAccess() async throws
    func nights(through date: Date, calendar: Calendar) async throws -> [RecoveryNight]
}
