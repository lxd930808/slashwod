#if os(iOS) || os(watchOS)
import Foundation
import HealthKit
import SlashWODCore

/// 仅写体能训练摘要；不重放本机心率/能量样本，不扩大 P-03 删除范围。
@MainActor public final class HealthKitHealthService: HealthService {
    private let store = HKHealthStore()
    private static let sessionKey = "com.slashwod.savedSessionID"
    public init() {}
    public func writeAuthorization() -> HealthWriteAuthorization {
        guard HKHealthStore.isHealthDataAvailable() else { return .unavailable }
        switch store.authorizationStatus(for: .workoutType()) {
        case .sharingAuthorized: return .authorized
        case .sharingDenied, .notDetermined: return .needsAuthorization
        @unknown default: return .unavailable
        }
    }
    private func lookup(_ session: SessionID, expected: HealthWorkoutID?) async -> HKWorkout? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        var predicates = [
            HKQuery.predicateForObjects(withMetadataKey: Self.sessionKey, allowedValues: [session.rawValue.uuidString]),
            HKQuery.predicateForObjects(from: HKSource.default())
        ]
        if let expected { predicates.append(HKQuery.predicateForObject(with: expected.rawValue)) }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        let results: [HKSample]? = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: .workoutType(), predicate: predicate, limit: 2, sortDescriptors: nil) { _, samples, error in
                continuation.resume(returning: error == nil ? samples : nil)
            }
            store.execute(query)
        }
        // 无结果、查询失败或多条均不能证明准确关联；读权限是否获批不可观察。
        guard let results, results.count == 1, let workout = results[0] as? HKWorkout,
              workout.sourceRevision.source == HKSource.default(),
              workout.metadata?[Self.sessionKey] as? String == session.rawValue.uuidString else { return nil }
        return workout
    }
    public func confirmedWorkout(for session: SessionID, expected: HealthWorkoutID?) async -> HealthWorkoutID? {
        await lookup(session, expected: expected).map { HealthWorkoutID($0.uuid) }
    }
    public func save(_ record: TrainingRecord) async -> EndedHealthWriteStatus {
        guard let end = record.endedAt, record.localSave == .saved else { return .awaitingConfirmation }
        guard writeAuthorization() == .authorized else { return .needsAuthorization }
        // 保存端也使用稳定 sync 身份/固定版本作第二层防重；不以 query 空结果作为重写依据。
        let metadata: [String: Any] = [Self.sessionKey: record.id.rawValue.uuidString,
            HKMetadataKeySyncIdentifier: "slashwod.workout.\(record.id.rawValue.uuidString)", HKMetadataKeySyncVersion: 1]
        let interval: RecordedInterval
        do { interval = try RecordedInterval(start: record.startedAt, end: end) }
        catch { return .retryPending(.explained("训练有效时长尚未确认")) }
        let duration = TimedSegment(part: .wod, interval: interval).totalDuration(excluding: record.pauses)
        let energy = record.activeEnergy.kilocalories.map { HKQuantity(unit: .kilocalorie(), doubleValue: NSDecimalNumber(decimal: $0).doubleValue) }
        // HKWorkout 摘要构造保留明确的暂停扣除时长和可靠活动热量；不调用 live builder.finishWorkout 再建第二条。
        let workout = HKWorkout(activityType: .crossTraining, start: record.startedAt, end: end, duration: duration,
            totalEnergyBurned: energy, totalDistance: nil, metadata: metadata)
        return await withCheckedContinuation { continuation in
            store.save(workout) { success, error in
                if success && error == nil { continuation.resume(returning: .saved(HealthWorkoutID(workout.uuid))) }
                else if let error = error as? HKError {
                    if error.code == .errorAuthorizationDenied || error.code == .errorAuthorizationNotDetermined {
                        continuation.resume(returning: .needsAuthorization)
                    } else if error.code == .errorDatabaseInaccessible || error.code == .errorHealthDataUnavailable || error.code == .errorHealthDataRestricted {
                        continuation.resume(returning: .retryPending(.unknown))
                    } else { continuation.resume(returning: .awaitingConfirmation) }
                } else { continuation.resume(returning: .awaitingConfirmation) }
            }
        }
    }
    public func delete(session: SessionID, expected: HealthWorkoutID?) async -> HealthDeletionStatus {
        guard writeAuthorization() == .authorized else {
            return .retryPending(workout: expected, failure: .explained("请到系统设置 → 健康 → 数据访问与设备开启写权限"))
        }
        guard let workout = await lookup(session, expected: expected) else { return .awaitingConfirmation(workout: expected) }
        let id = HealthWorkoutID(workout.uuid)
        return await withCheckedContinuation { continuation in
            // 精确对象删除，不调用时间段批量删除，也不请求删除关联传感样本。
            store.delete(workout) { success, error in
                continuation.resume(returning: success && error == nil ? .deleted : .retryPending(workout: id, failure: .unknown))
            }
        }
    }
}
#endif
