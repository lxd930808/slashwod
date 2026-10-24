#if os(iOS) || os(watchOS)
import Foundation
import HealthKit
import SlashWODCore

/// 仅写体能训练摘要；不重放本机心率/能量样本，不扩大 P-03 删除范围。
@MainActor public final class HealthKitHealthService: HealthService {
    private let store = HKHealthStore()
    private static let sessionKey = "com.slashwod.savedSessionID"
    private static let partKey = "com.slashwod.part"
    private static let countKey = "com.slashwod.workoutCount"
    public init() {}
    public func writeAuthorization() -> HealthWriteAuthorization {
        guard HKHealthStore.isHealthDataAvailable() else { return .unavailable }
        switch store.authorizationStatus(for: .workoutType()) {
        case .sharingAuthorized: return .authorized
        case .sharingDenied, .notDetermined: return .needsAuthorization
        @unknown default: return .unavailable
        }
    }
    /// 一次训练按阶段写成多条（054），每条带同一 session 身份与总条数；旧记录为单条且无条数。
    /// complete 时须条数齐全且含 expected 才算确认；删除时只核对身份与来源，以便清理部分残留。
    private func lookup(_ session: SessionID, expected: HealthWorkoutID?, complete: Bool = true) async -> [HKWorkout]? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        let id = session.rawValue.uuidString
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(withMetadataKey: Self.sessionKey, allowedValues: [id]),
            HKQuery.predicateForObjects(from: HKSource.default())
        ])
        let byStart = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)
        let results: [HKSample]? = await withCheckedContinuation { continuation in
            let query = HKSampleQuery(sampleType: .workoutType(), predicate: predicate, limit: HKObjectQueryNoLimit,
                                      sortDescriptors: [byStart]) { _, samples, error in
                continuation.resume(returning: error == nil ? samples : nil)
            }
            store.execute(query)
        }
        // 无结果、查询失败或条数不符均不能证明准确关联；读权限是否获批不可观察。
        guard let workouts = results as? [HKWorkout], !workouts.isEmpty,
              workouts.allSatisfy({ $0.sourceRevision.source == HKSource.default() && $0.metadata?[Self.sessionKey] as? String == id })
        else { return nil }
        guard complete else { return workouts }
        let counts = workouts.map { $0.metadata?[Self.countKey] as? Int ?? 1 }
        guard counts.allSatisfy({ $0 == workouts.count }),
              expected.map({ expected in workouts.contains { $0.uuid == expected.rawValue } }) ?? true else { return nil }
        return workouts
    }
    public func confirmedWorkout(for session: SessionID, expected: HealthWorkoutID?) async -> HealthWorkoutID? {
        await lookup(session, expected: expected)?.first.map { HealthWorkoutID($0.uuid) }
    }
    public func save(_ record: TrainingRecord) async -> EndedHealthWriteStatus {
        guard let end = record.endedAt, record.localSave == .saved else { return .awaitingConfirmation }
        guard writeAuthorization() == .authorized else { return .needsAuthorization }
        let pieces: [AppleWorkoutPiece]
        do { pieces = try record.appleWorkoutPieces(end: end) }
        catch { return .retryPending(.explained("训练有效时长尚未确认")) }
        let single = record.activeEnergy.kilocalories.map { NSDecimalNumber(decimal: $0).doubleValue }
        var workouts: [HKWorkout] = []
        for piece in pieces {
            // 保存端也使用稳定 sync 身份/固定版本作第二层防重；不以 query 空结果作为重写依据。
            let suffix = piece.part.map { ".\($0.rawValue)" } ?? ""
            var metadata: [String: Any] = [Self.sessionKey: record.id.rawValue.uuidString, Self.countKey: pieces.count,
                HKMetadataKeySyncIdentifier: "slashwod.workout.\(record.id.rawValue.uuidString)\(suffix)", HKMetadataKeySyncVersion: 1]
            if let part = piece.part { metadata[Self.partKey] = part.rawValue }
            // 单条沿用记录热量；多条按阶段有效区间查询系统样本，查不到则不写，不按比例估摊。
            var kilocalories = single
            if pieces.count > 1, single != nil { kilocalories = await energy(in: piece.activeIntervals) }
            let burned = kilocalories.map { HKQuantity(unit: .kilocalorie(), doubleValue: $0) }
            // HKWorkout 摘要构造保留明确的暂停扣除时长和可靠活动热量；不调用 live builder.finishWorkout 再建第二条。
            workouts.append(HKWorkout(activityType: piece.category.activityType, start: piece.interval.start, end: piece.interval.end,
                duration: piece.duration, totalEnergyBurned: burned, totalDistance: nil, metadata: metadata))
        }
        let first = HealthWorkoutID(workouts[0].uuid), objects = workouts
        return await withCheckedContinuation { continuation in
            store.save(objects) { success, error in
                if success && error == nil { continuation.resume(returning: .saved(first)) }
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
        guard let workouts = await lookup(session, expected: expected, complete: false) else { return .awaitingConfirmation(workout: expected) }
        let id = expected ?? HealthWorkoutID(workouts[0].uuid)
        return await withCheckedContinuation { continuation in
            // 精确对象删除，不调用时间段批量删除，也不请求删除关联传感样本。
            store.delete(workouts) { success, error in
                continuation.resume(returning: success && error == nil ? .deleted : .retryPending(workout: id, failure: .unknown))
            }
        }
    }
    /// 有效区间内系统记录的活动热量合计；查询失败或无样本返回 nil。
    private func energy(in intervals: [DateInterval]) async -> Double? {
        var total = 0.0
        for interval in intervals {
            let predicate = HKQuery.predicateForSamples(withStart: interval.start, end: interval.end, options: .strictStartDate)
            let value: Double? = await withCheckedContinuation { continuation in
                let query = HKStatisticsQuery(quantityType: HKQuantityType(.activeEnergyBurned), quantitySamplePredicate: predicate,
                                              options: .cumulativeSum) { _, statistics, error in
                    let sum = statistics?.sumQuantity()?.doubleValue(for: .kilocalorie())
                    continuation.resume(returning: error == nil ? sum ?? 0 : nil)
                }
                store.execute(query)
            }
            guard let value else { return nil }
            total += value
        }
        return total > 0 && total.isFinite ? total : nil
    }
}

private extension AppleWorkoutCategory {
    var activityType: HKWorkoutActivityType {
        switch self {
        case .traditionalStrengthTraining: .traditionalStrengthTraining
        case .crossTraining: .crossTraining
        }
    }
}
#endif
