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
            .noInterruptedSession, .invalidContinuationSync, .policyNotDefined(.advanceWhilePaused),
            .roundWhilePaused, .noRoundToUndo, .phoneRoundNotEnabled
        ]
        let syncErrors: [SyncError] = [.wrongChannel, .reusedMessageID, .invalidSequence, .identityMismatch,
            .alignmentRequired, .reusedMirrorInstance, .invalidInbox, .unsupportedInboxVersion(987654)]
        let deviceErrors: [WorkoutDeviceError] = [.authorization(.available), .authorization(.healthDataUnavailable),
            .authorization(.workoutWriteNotDetermined), .authorization(.workoutWriteDenied),
            .startFailed, .anotherWorkoutStarted, .databaseLocked, .unavailable, .operationUnconfirmed,
            .identityMismatch, .busy, .invalidJournal, .pendingSystemOperation, .noNextPart, .roundSaveFailed]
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
        for raw in ["planNotConfirmed", "WorkoutDeviceError.busy", error.description] {
            let text = WatchWorkoutError.controllerNotice(raw)
            #expect(text == "训练数据保存或状态核对尚未完成，请检查当前训练状态。")
        }
    }

    @Test("中文控制器与镜像提示保留含义，只去掉冒号后的内部错误")
    func chineseControllerNoticesKeepTheirMeaning() {
        for message in ["训练状态尚未核实，未发送对齐。", "镜像数据编码失败",
                        "训练已恢复，手机镜像尚未连接。"] {
            #expect(WatchWorkoutError.controllerNotice(message) == message)
        }
        for prefix in ["镜像指令未确认", "镜像状态未通过校验", "训练数据保存或状态核对失败",
                       "训练已停止，但中断记录尚未可靠保存"] {
            #expect(WatchWorkoutError.controllerNotice(prefix + "：storageUnavailable") == prefix)
            #expect(WatchWorkoutError.controllerNotice(prefix + "：SomeError(detail: internal)") == prefix)
        }
    }

    @MainActor @Test("授权提示在实际授权可用后清除，不影响其他问题")
    func availableAuthorizationClearsOnlyAuthorizationNotice() {
        let feedback = WatchWorkoutFeedback()
        feedback.report(WorkoutDeviceError.authorization(.workoutWriteDenied))
        feedback[.storage] = "保存待处理"
        for authorization in [WorkoutAuthorization.workoutWriteDenied, .workoutWriteNotDetermined, .healthDataUnavailable] {
            feedback.clearResolvedAuthorization(authorization)
            #expect(feedback[.authorization] != nil)
        }
        feedback.clearResolvedAuthorization(.available)
        #expect(feedback[.authorization] == nil)
        #expect(feedback[.storage] == "保存待处理")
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

    @Test("轮次保存失败单独保留，其他操作成功不清除")
    @MainActor func roundSaveFailureSurvivesOtherOperations() async throws {
        let feedback = WatchWorkoutFeedback()
        feedback.report(WorkoutDeviceError.roundSaveFailed)
        #expect(feedback[.round] == "轮次保存失败，请重试。")
        #expect(feedback[.operation] == nil)
        try await feedback.perform {}
        #expect(feedback[.round] == "轮次保存失败，请重试。")
    }
}
