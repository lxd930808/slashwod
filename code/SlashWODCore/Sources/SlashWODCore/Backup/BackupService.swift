import Foundation

public struct BackupMergeResult: Sendable {
    public let data: LocalData
    /// 含身份和原因，供 T18 展示；无静默冲突覆盖。
    public let notices: [String]
}

public enum BackupService {
    public static func export(_ data: LocalData) throws -> Data {
        let file = BackupFile(contents: try BackupContents(trainings: data.trainings.filter { $0.localSave == .saved },
            deletedTrainings: data.deletedTrainings, abilities: data.abilities, personalProfile: data.personalProfile,
            pendingPlan: data.preparation.pendingPlan, retiredPlans: data.retiredPlans))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(file)
    }
    public static func decode(_ bytes: Data) throws -> BackupFile { try JSONDecoder().decode(BackupFile.self, from: bytes) }

    /// 纯合并，无 HealthKit、任务日志、AI 或 Watch 副作用。整体成功后由仓储原子提交。
    public static func merge(_ backup: BackupFile, into local: LocalData, isNewLibrary: Bool = false) throws -> BackupMergeResult {
        let incoming = backup.contents
        var notices: [String] = []
        var trainings = local.trainings
        var deleted = local.deletedTrainings
        for item in incoming.deletedTrainings {
            if trainings.contains(where: { $0.id == item.id }) {
                notices.append("训练 \(item.id.rawValue)：删除信息冲突，保留本机记录")
            } else if !deleted.contains(where: { $0.id == item.id }) { deleted.append(item) }
        }
        for item in incoming.trainings {
            if deleted.contains(where: { $0.id == item.id }) { notices.append("训练 \(item.id.rawValue)：已删除，跳过") }
            else if let existing = trainings.first(where: { $0.id == item.id }) {
                if existing != item { notices.append("训练 \(item.id.rawValue)：冲突，保留本机") }
            } else { trainings.append(item) }
        }
        var abilities = local.abilities.records
        // 相同身份的本机有效记录与备份墓碑冲突也保留本机。
        let incomingDeleted = incoming.abilities.deletedRecordIDs.subtracting(abilities.map(\.id))
        let deletedAbilities = local.abilities.deletedRecordIDs.union(incomingDeleted)
        for id in incoming.abilities.deletedRecordIDs where abilities.contains(where: { $0.id == id }) {
            notices.append("能力 \(id.rawValue)：删除信息冲突，保留本机")
        }
        for item in incoming.abilities.records {
            if deletedAbilities.contains(item.id) { notices.append("能力 \(item.id.rawValue)：已删除，跳过") }
            else if let existing = abilities.first(where: { $0.id == item.id }) {
                if existing != item { notices.append("能力 \(item.id.rawValue)：冲突，保留本机") }
            } else { abilities.append(item) }
        }
        var selections = local.abilities.selections
        for choice in incoming.abilities.selections {
            let index = selections.firstIndex { $0.key == choice.key }
            let current = index.map { selections[$0].current } ?? .neverSet
            guard current == .neverSet else {
                if current != choice.current { notices.append("当前能力 \(choice.key.movement.rawValue)：保留本机选择（含主动清空）") }
                continue
            }
            if case .selected(let id) = choice.current,
               !abilities.contains(where: { $0.id == id && $0.key == choice.key }) {
                notices.append("当前能力 \(choice.key.movement.rawValue)：选择已失效，跳过"); continue
            }
            if let index { selections[index] = choice } else { selections.append(choice) }
        }
        let profile = try AbilityProfile(records: abilities, selections: selections, deletedRecordIDs: deletedAbilities)
        var retired = local.retiredPlans
        for item in incoming.retiredPlans where !retired.contains(where: { $0.id == item.id }) {
            if local.preparation.pendingPlan?.id == item.id {
                notices.append("课表 \(item.id.rawValue)：状态冲突，保留本机待练")
            } else { retired.append(item) }
        }
        // 完成记录也是课表已使用的可靠证据，旧格式未带 retired 时同样防复活。
        for record in trainings where !retired.contains(where: { $0.id == record.startSnapshot.planID })
            && local.preparation.pendingPlan?.id != record.startSnapshot.planID {
            retired.append(RetiredPlan(id: record.startSnapshot.planID, version: record.startSnapshot.planVersion, reason: .used))
        }
        var pending = local.preparation.pendingPlan
        if let plan = incoming.pendingPlan {
            if let old = pending {
                if old != plan { notices.append("待练课表 \(plan.id.rawValue)：已有本机待练，跳过备份版本") }
            } else if let old = retired.first(where: { $0.id == plan.id }) {
                notices.append("待练课表 \(plan.id.rawValue)：\(old.reason == .used ? "已使用" : "已替换")，跳过")
            } else {
                pending = try ConfirmedPlan(id: plan.id, version: plan.version, enteredOn: plan.enteredOn,
                    content: plan.content, watchSync: .notRequested, recommendations: plan.recommendations)
                notices.append("已恢复待练课表，须重新同步 Watch；不会自动开始训练")
            }
        }
        // 个人资料没有“主动清空”标记；不能将全空误当新设备。由仓储确认库从未建立。
        let personal = isNewLibrary ? incoming.personalProfile : local.personalProfile
        if !isNewLibrary && local.personalProfile != incoming.personalProfile {
            notices.append("个人资料冲突：保留本机资料")
        }
        if !incoming.trainings.isEmpty {
            notices.append("恢复的健康状态是原设备备份时的历史信息，尚未核对当前健康数据库；导入不会补写健康或重建补存任务")
        }
        return BackupMergeResult(data: LocalData(trainings: trainings, deletedTrainings: deleted, abilities: profile,
            personalProfile: personal, preparation: TrainingPreparation(draft: local.preparation.draft, pendingPlan: pending),
            retiredPlans: retired, aiConsent: local.aiConsent, displayPreferences: local.displayPreferences), notices: notices)
    }
}
