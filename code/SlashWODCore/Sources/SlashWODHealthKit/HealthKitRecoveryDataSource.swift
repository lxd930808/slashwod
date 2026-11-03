#if os(iOS) || os(watchOS)
import Foundation
import HealthKit
import SlashWODCore

@MainActor public final class HealthKitRecoveryDataSource: RecoveryDataSource {
    private let store = HKHealthStore()
    public init() {}

    public func requestReadAccess() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw RecoveryReadError.unavailable }
        try await store.requestAuthorization(toShare: [], read: [
            HKQuantityType(.heartRateVariabilitySDNN), HKQuantityType(.restingHeartRate),
            HKQuantityType(.appleSleepingWristTemperature), HKCategoryType(.sleepAnalysis)
        ])
    }

    public func nights(through date: Date, calendar: Calendar) async throws -> [RecoveryNight] {
        guard HKHealthStore.isHealthDataAvailable() else { throw RecoveryReadError.unavailable }
        let today = calendar.startOfDay(for: date)
        guard let first = calendar.date(byAdding: .day, value: -36, to: today),
              let firstWindow = RecoveryAggregation.nightWindow(endingOn: first, calendar: calendar) else { return [] }
        let sleep = try await samples(HKCategoryType(.sleepAnalysis), from: firstWindow.start, to: date)
            .compactMap { $0 as? HKCategorySample }
        let hrv = try await samples(HKQuantityType(.heartRateVariabilitySDNN), from: firstWindow.start, to: date)
            .compactMap { $0 as? HKQuantitySample }
        let resting = try await samples(HKQuantityType(.restingHeartRate), from: first, to: date)
            .compactMap { $0 as? HKQuantitySample }
        let temperature = try await samples(HKQuantityType(.appleSleepingWristTemperature), from: firstWindow.start, to: date)
            .compactMap { $0 as? HKQuantitySample }
        return (0...36).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: first),
                  let window = RecoveryAggregation.nightWindow(endingOn: day, calendar: calendar),
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            let nightStart = window.start
            let end = min(window.end, date)
            let asleepValues = Set([
                HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
                HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
                HKCategoryValueSleepAnalysis.asleepREM.rawValue
            ])
            let asleep = sleep.filter { asleepValues.contains($0.value) && $0.startDate < end && $0.endDate > nightStart }
            func duration(_ value: HKCategoryValueSleepAnalysis? = nil) -> Double? {
                RecoveryAggregation.hours(asleep.filter { value == nil || $0.value == value!.rawValue }
                    .map { RecoveryInterval(start: $0.startDate, end: $0.endDate) }, from: nightStart, to: end)
            }
            let nightHRV = hrv.filter { sample in
                guard sample.startDate >= nightStart, sample.endDate <= end else { return false }
                if !asleep.isEmpty {
                    return asleep.contains { $0.startDate <= sample.startDate && $0.endDate >= sample.endDate }
                }
                let hour = calendar.component(.hour, from: sample.startDate)
                return hour >= 18 || hour < 12
            }
            return RecoveryNight(date: day,
                hrv: mean(nightHRV, unit: .secondUnit(with: .milli), range: 1...300),
                restingHeartRate: mean(resting.filter { $0.startDate >= day && $0.startDate < nextDay },
                    unit: HKUnit.count().unitDivided(by: .minute()), range: 25...150),
                sleepHours: duration(),
                wristTemperature: mean(temperature.filter { $0.startDate >= nightStart && $0.startDate < end },
                    unit: .degreeCelsius(), range: 25...45),
                coreHours: duration(.asleepCore), deepHours: duration(.asleepDeep), remHours: duration(.asleepREM))
        }
    }

    private func mean(_ samples: [HKQuantitySample], unit: HKUnit, range: ClosedRange<Double>) -> Double? {
        let values = Dictionary(grouping: samples, by: \.startDate).values.compactMap { group -> Double? in
            let values = group.map { $0.quantity.doubleValue(for: unit) }.filter { $0.isFinite && range.contains($0) }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private func samples(_ type: HKSampleType, from start: Date, to end: Date) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type,
                predicate: HKQuery.predicateForSamples(withStart: start, end: end),
                limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, result, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: result ?? []) }
            }
            store.execute(query)
        }
    }
}

public enum RecoveryReadError: Error { case unavailable }
#endif
