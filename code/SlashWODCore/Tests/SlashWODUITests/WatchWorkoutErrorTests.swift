import Foundation
import SlashWODCore
import SlashWODUI
import SlashWODWorkout
import Testing

struct WatchWorkoutErrorTests {
    @Test("Watch 错误逐项映射为中文，不包含内部名或关联数据")
    func knownErrorsNeverLeakInternalNames() {
        let sessionErrors: [SessionRejection] = [
            .invalidTime, .timeMovedBackwards, .invalidReliableTime, .missingReliableTime,
            .planNotConfirmed, .planNotSynced(.failed(.explained("INTERNAL_PAYLOAD"))), .noTrainingContent,
            .emptyPart(.strengthAndSkill), .alreadyStarted, .notStarted, .sessionFinished, .recoveryPending,
            .watchUnavailable, .phoneStartNotEnabled, .missingAuthorization("INTERNAL_PAYLOAD"), .reusedSessionID,
            .samePart, .cannotMoveBackwards, .zeroLengthStage, .noSwitchToUndo,
            .alreadyPaused, .notPaused, .endAlreadyRequested, .endNotRequested,
            .recoveryNotPending, .recoveryIdentityMismatch, .recoveryTimingMismatch,
            .noInterruptedSession, .invalidContinuationSync, .policyNotDefined(.advanceWhilePaused)
        ]
        let syncErrors: [SyncError] = [.wrongChannel, .reusedMessageID, .invalidSequence, .identityMismatch,
            .alignmentRequired, .reusedMirrorInstance, .invalidInbox, .unsupportedInboxVersion(987654)]
        let deviceErrors: [WorkoutDeviceError] = [.authorization(.available), .authorization(.healthDataUnavailable),
            .authorization(.workoutWriteNotDetermined), .authorization(.workoutWriteDenied),
            .startFailed, .anotherWorkoutStarted, .databaseLocked, .unavailable, .operationUnconfirmed,
            .identityMismatch, .busy, .invalidJournal, .pendingSystemOperation, .noNextPart]
        let id = SessionID(UUID())
        let persistenceErrors: [PersistenceError] = [.storageUnavailable, .unsupportedVersion(987654),
            .invalidDocument, .concurrentModification, .recordNotFound(id), .identityConflict(id), .invalidSaveState]
        let errors: [any Error] = sessionErrors + syncErrors + deviceErrors + persistenceErrors + [
            TrainingSaveError(cause: .storageUnavailable, id: id, recoveryAvailable: false, latestStatusPersisted: false)
        ]
        for error in errors {
            let text = WatchWorkoutError.message(error)
            #expect(text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })
            #expect(!text.contains(String(describing: error)))
            for internalName in ["SessionRejection", "SyncError", "WorkoutDeviceError", "PersistenceError",
                                 "TrainingSaveError", "INTERNAL_PAYLOAD", "987654", id.rawValue.uuidString] {
                #expect(!text.contains(internalName))
            }
        }
        #expect(WatchWorkoutError.message(SessionRejection.planNotConfirmed) == "iPhone 正在更新训练内容，请等同步完成后再开始")
        #expect(WatchWorkoutError.message(SessionRejection.planNotSynced(.notRequested)) == WatchWorkoutError.updatingPlan)
        #expect(WatchWorkoutError.message(SyncError.identityMismatch) == WatchWorkoutError.updatingPlan)
    }

    @Test("未知错误及控制器诊断字符串不透传，已知中文操作指引保留")
    func unknownErrorsAndControllerDiagnosticsAreSafe() {
        let error = NSError(domain: "PRIVATE_INTERNAL_TYPE", code: 12,
            userInfo: [NSLocalizedDescriptionKey: "PRIVATE_INTERNAL_PAYLOAD"])
        #expect(WatchWorkoutError.message(error) == WatchWorkoutError.unknown)
        #expect(WatchWorkoutError.controllerNotice(nil) == nil)
        #expect(WatchWorkoutError.controllerNotice("手机镜像尚未连接；请在手表上操作。") == "手机镜像尚未连接；请在手表上操作。")
        for raw in ["planNotConfirmed", "训练数据保存或状态核对失败：storageUnavailable", error.description] {
            let text = WatchWorkoutError.controllerNotice(raw)
            #expect(text == "训练数据保存或状态核对尚未完成，请检查当前训练状态。")
        }
    }

    @MainActor @Test("开始中的保存、权限及恢复错误不归入可清除的同步提示")
    func startFailureCategoriesSurvivePreparationSuccess() {
        let feedback = WatchWorkoutFeedback()
        feedback.report(SessionRejection.planNotConfirmed, category: .start)
        #expect(feedback[.start] == WatchWorkoutError.updatingPlan)
        feedback.report(WorkoutDeviceError.identityMismatch, category: .start)
        #expect(feedback[.start] == WatchWorkoutError.updatingPlan)
        feedback.report(PersistenceError.storageUnavailable, category: .start)
        feedback.report(WorkoutDeviceError.authorization(.workoutWriteDenied), category: .start)
        feedback.report(WorkoutDeviceError.pendingSystemOperation, category: .start)
        feedback.report(SessionRejection.invalidContinuationSync, category: .start)
        feedback.preparationSucceeded()
        #expect(feedback[.continuation] != nil)
        #expect(feedback[.preparation] == nil && feedback[.start] == nil)
        #expect(feedback[.storage] == WatchWorkoutError.message(PersistenceError.storageUnavailable))
        #expect(feedback[.authorization] == WorkoutAuthorization.workoutWriteDenied.guidance)
        #expect(feedback[.recovery] == WatchWorkoutError.message(WorkoutDeviceError.pendingSystemOperation))
    }
}
