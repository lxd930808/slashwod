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
            pendingPlan: data.preparation.pendingPlan, retiredPlans: data.retiredPlans,
            queuedPlans: data.preparation.queuedPlans, preWorkoutCheckIns: data.preWorkoutCheckIns))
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
                else { notices.append("训练 \(item.id.rawValue)：重复记录，未再添加") }
            } else { trainings.append(item) }
        }
        var customMovements = local.abilities.customMovements
        var movementIDs = Set(customMovements.map(\.id))
        for movement in incoming.abilities.customMovements where movementIDs.insert(movement.id).inserted {
            customMovements.append(movement)
        }
        let catalog = try MovementCatalog(customMovements: customMovements)
        let localCustomIDs = Set(local.abilities.customMovements.map(\.id))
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
                else { notices.append("能力 \(item.id.rawValue)：重复记录，未再添加") }
            } else if localCustomIDs.contains(item.movement.id),
                      catalog.movement(id: item.movement.id)?.definition != item.movement {
                notices.append("能力 \(item.id.rawValue)：自建动作能力类型冲突，保留本机定义")
            } else { abilities.append(item) }
        }
        var selections = local.abilities.selections
        for choice in incoming.abilities.selections {
            let index = selections.firstIndex { $0.key == choice.key }
            let current = index.map { selections[$0].current } ?? .neverSet
            guard current == .neverSet else {
                if current != choice.current {
                    let state = current == .cleared ? "保留本机未设置状态" : "当前选择保留本机"
                    let history: String
                    if case .selected(let id) = choice.current,
                       !local.abilities.records.contains(where: { $0.id == id }), abilities.contains(where: { $0.id == id }) {
                        history = "；备份有效记录已合并到历史"
                    } else { history = "" }
                    notices.append("当前能力 \(choice.key.movement.rawValue)：保留本机选择；\(state)\(history)")
                }
                continue
            }
            if case .selected(let id) = choice.current,
               !abilities.contains(where: { $0.id == id && $0.key == choice.key }) {
                notices.append("当前能力 \(choice.key.movement.rawValue)：选择已失效，跳过"); continue
            }
            if let index { selections[index] = choice } else { selections.append(choice) }
            if case .selected = choice.current {
                notices.append("当前能力 \(choice.key.movement.rawValue)：恢复备份明确选择的当前记录")
            }
        }
        let profile = try AbilityProfile(records: abilities, selections: selections, deletedRecordIDs: deletedAbilities,
            customMovements: customMovements)
        var retired = local.retiredPlans
        let localPlanIDs = Set(local.preparation.queuedPlans.map(\.id) + [local.preparation.pendingPlan?.id].compactMap { $0 })
        for item in incoming.retiredPlans where !retired.contains(where: { $0.id == item.id }) {
            if localPlanIDs.contains(item.id) {
                notices.append("课表 \(item.id.rawValue)：状态冲突，保留本机待练")
            } else { retired.append(item) }
        }
        // 完成记录也是课表已使用的可靠证据，旧格式未带 retired 时同样防复活。
        for record in trainings where !retired.contains(where: { $0.id == record.startSnapshot.planID })
            && !localPlanIDs.contains(record.startSnapshot.planID) {
            retired.append(RetiredPlan(id: record.startSnapshot.planID, version: record.startSnapshot.planVersion, reason: .used))
        }
        var pending = local.preparation.pendingPlan
        if let plan = incoming.pendingPlan {
            if let old = pending {
                if old != plan { notices.append("待练课表 \(plan.id.rawValue)：已有本机待练，跳过备份版本") }
                else { notices.append("待练课表 \(plan.id.rawValue)：重复记录，未再添加") }
            } else if let old = retired.first(where: { $0.id == plan.id }) {
                let status: String = switch old.reason {
                case .used: "已使用"
                case .replaced: "已替换"
                case .deleted: "已删除"
                }
                notices.append("待练课表 \(plan.id.rawValue)：\(status)，跳过")
            } else if localPlanIDs.contains(plan.id) {
                notices.append("待练课表 \(plan.id.rawValue)：已有本机排期，跳过备份版本")
            } else {
                pending = try plan.withSyncStatus(.notRequested)
                notices.append("已恢复待练课表，须重新同步 Watch；不会自动开始训练")
            }
        }
        var queuedPlans = local.preparation.queuedPlans
        let unavailablePlanIDs = localPlanIDs.union(retired.map(\.id))
        for plan in incoming.queuedPlans where !unavailablePlanIDs.contains(plan.id) {
            queuedPlans.append(try plan.withSyncStatus(.notRequested))
        }
        // 个人资料没有“主动清空”标记；不能将全空误当新设备。由仓储确认库从未建立。
        let personal = isNewLibrary ? incoming.personalProfile : local.personalProfile
        if isNewLibrary { notices.append("个人资料：已恢复备份资料") }
        if !isNewLibrary && local.personalProfile != incoming.personalProfile {
            notices.append("个人资料冲突：保留本机资料")
        }
        if !incoming.trainings.isEmpty {
            notices.append("恢复的健康状态是原设备备份时的历史信息，尚未核对当前健康数据库；导入不会补写健康或重建补存任务")
        }
        notices = notices.map { notice in
            var text = notice
            for record in incoming.trainings {
                let date = record.startedAt.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_CN")))
                text = text.replacingOccurrences(of: "训练 \(record.id.rawValue)", with: "训练 \(date) · \(record.id.rawValue.uuidString.prefix(8))")
            }
            for record in incoming.abilities.records {
                let name = catalog.movement(id: record.movement.id)?.chineseName ?? record.movement.id.rawValue
                text = text.replacingOccurrences(of: "能力 \(record.id.rawValue)", with: "能力 \(name) · \(record.id.rawValue.uuidString.prefix(8))")
            }
            for movement in catalog.movements {
                text = text.replacingOccurrences(of: "当前能力 \(movement.id.rawValue)", with: "当前能力 \(movement.chineseName)")
            }
            return text
        }
        // 相同本地日和确认时间视为同一条，冲突时保留本机感受。
        var seen = Dictionary(grouping: local.preWorkoutCheckIns, by: \.day).mapValues { Set($0.map(\.recordedAt)) }
        let additional = incoming.preWorkoutCheckIns.filter { seen[$0.day, default: []].insert($0.recordedAt).inserted }
        return BackupMergeResult(data: LocalData(trainings: trainings, deletedTrainings: deleted, abilities: profile,
            personalProfile: personal, preparation: TrainingPreparation(draft: local.preparation.draft, pendingPlan: pending,
                queuedPlans: queuedPlans),
            retiredPlans: retired, aiConsent: local.aiConsent, displayPreferences: local.displayPreferences,
            preWorkoutCheckIns: additional + local.preWorkoutCheckIns), notices: notices)
    }
}
