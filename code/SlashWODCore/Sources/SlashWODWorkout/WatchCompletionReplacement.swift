import SlashWODCore

/// 接收下一份课表前核对旧 Watch 训练的本地保存状态。
@MainActor
public enum WatchCompletionReplacement {
    public static func prepare(_ controller: WorkoutController, repository: any TrainingRepository) throws {
        guard controller.state.phase == .finished else { return }
        guard let id = controller.state.id else { throw PersistenceError.invalidSaveState }
        // 删除已先持久落盘；completedRecord() 按契约返回 nil，不能将此误认成保存失败。
        if repository.snapshot().contents.deletedTrainings.contains(where: { $0.id == id }) {
            guard try repository.durableRecord(id: id) == nil else { throw PersistenceError.identityConflict(id) }
            return
        }
        if case .deferred = try repository.durableRecord(id: id)?.localSave { return }
        try controller.preserveCompletion()
        guard try controller.completedRecord()?.localSave == .saved else {
            throw PersistenceError.storageUnavailable
        }
    }
}
