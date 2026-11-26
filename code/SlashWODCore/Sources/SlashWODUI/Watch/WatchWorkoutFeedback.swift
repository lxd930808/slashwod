import Observation
import SlashWODCore
import SlashWODWorkout

/// 只描述展示进度和提示；不保存、放宽或替代训练身份校验。
@MainActor @Observable
public final class WatchWorkoutFeedback {
    public enum Category: CaseIterable, Hashable {
        case preparation, start, storage, health, recovery, continuation, delivery, authorization, operation, round
    }
    private var messages: [Category: String] = [:]
    private var pendingOperations = 0
    public private(set) var preparationFailed = false
    public var isSynchronizing: Bool { pendingOperations > 0 }
    public init() {}

    public subscript(category: Category) -> String? {
        get { messages[category] }
        set { messages[category] = newValue }
    }
    public var notices: [String] { Category.allCases.compactMap { messages[$0] } }

    public func report(_ error: any Error, category: Category = .operation) {
        // 准备槽的落盘失败属于可重试同步；训练记录保存、开始日志与恢复问题独立保留。
        // 替换准备槽前旧训练的保存失败，由调用者明确报告到 storage。
        let target: Category
        if error is TrainingSaveError || (error is PersistenceError && category != .preparation) { target = .storage }
        else if case WorkoutDeviceError.authorization = error { target = .authorization }
        // 只有轮次计数／撤销成功才说明已补记，其他操作成功不能清除。
        else if error as? WorkoutDeviceError == .roundSaveFailed { target = .round }
        else if let error = error as? WorkoutDeviceError,
                [.invalidJournal, .pendingSystemOperation, .operationUnconfirmed].contains(error) { target = .recovery }
        else if let error = error as? SessionRejection,
                [.recoveryPending, .recoveryIdentityMismatch, .recoveryTimingMismatch].contains(error) { target = .recovery }
        else if let error = error as? SessionRejection,
                [.reusedSessionID, .invalidContinuationSync, .noInterruptedSession].contains(error) { target = .continuation }
        else { target = category }
        if category == .start, let error = error as? WorkoutDeviceError, error == .identityMismatch {
            self[target] = WatchWorkoutError.updatingPlan
        } else {
            self[target] = WatchWorkoutError.message(error)
        }
    }

    /// 包住接收和安装的完整窗口；计数避免重入时一个完成回调提前取消另一个的等待状态。
    public func synchronize<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        pendingOperations += 1
        defer { pendingOperations -= 1 }
        do {
            let result = try await operation()
            preparationSucceeded()
            return result
        } catch {
            preparationFailed = true
            self[.preparation] = "训练内容同步未完成。"
            report(error, category: .preparation)
            // 错误细节之外始终提供可操作的重试入口说明。
            self[.preparation] = "\(self[.preparation] ?? "") 请点“检查同步”重试。"
            throw error
        }
    }

    public func preparationSucceeded() {
        preparationFailed = false
        self[.preparation] = nil
        self[.start] = nil
    }

    public func perform(_ operation: @MainActor () async throws -> Void) async throws {
        try await operation()
        self[.operation] = nil
    }

    public func clearResolvedAuthorization(_ authorization: WorkoutAuthorization) {
        if authorization == .available { self[.authorization] = nil }
    }

    public func start(_ operation: @MainActor () async throws -> Void) async throws {
        try await perform(operation)
        self[.preparation] = nil
        self[.start] = nil
        // 控制器成功开始已确认必要授权可用。
        clearResolvedAuthorization(.available)
    }
}

/// 展示层白名单映射：关联值、系统描述与未知错误均不直接输出。
public enum WatchWorkoutError {
    public static let updatingPlan = "iPhone 正在更新训练内容，请等同步完成后再开始"
    public static let unknown = "操作未完成，请稍后重试；如仍失败，请重新打开 App。"

    public static func message(_ error: any Error) -> String {
        switch error {
        case let error as SessionRejection: session(error)
        case let error as SyncError: sync(error)
        case let error as WorkoutDeviceError: device(error)
        case let error as PersistenceError: persistence(error)
        case is TrainingSaveError: "训练保存尚未完成，请保留此页并重试保存。"
        default: unknown
        }
    }

    /// 中文提示保留关键事实；冒号后可能是直接拼接的内部错误，不能透传。
    public static func controllerNotice(_ issue: String?) -> String? {
        guard let issue else { return nil }
        guard let first = issue.unicodeScalars.first, (19968...40959).contains(first.value) else {
            return "训练数据保存或状态核对尚未完成，请检查当前训练状态。"
        }
        return String(issue.prefix { $0 != "：" && $0 != ":" })
    }

    private static func session(_ error: SessionRejection) -> String {
        switch error {
        case .planNotConfirmed, .planNotSynced: updatingPlan
        case .invalidTime, .timeMovedBackwards, .invalidReliableTime, .missingReliableTime:
            "训练计时尚未核实，请等待状态核对。"
        case .noTrainingContent, .emptyPart: "当前部分没有训练内容，请在 iPhone 核对课表。"
        case .alreadyStarted: "训练已经开始，请查看当前训练。"
        case .notStarted: "训练尚未开始，请先选择起始部分。"
        case .sessionFinished: "本次训练已结束，请查看保存结果。"
        case .recoveryPending, .recoveryNotPending, .recoveryIdentityMismatch, .recoveryTimingMismatch:
            "训练状态待核对，暂不能继续操作。"
        case .watchUnavailable: "手表暂时无法连接，请在手表上检查训练状态。"
        case .phoneStartNotEnabled: "请在手表上开始训练。"
        case .missingAuthorization: "缺少训练所需权限，请检查健康授权。"
        case .reusedSessionID, .invalidContinuationSync: "续练身份尚未确认，请检查同步后再试。"
        case .samePart, .cannotMoveBackwards: "只能切换到后面的训练部分。"
        case .zeroLengthStage: "当前部分刚开始，请稍后再切换。"
        case .unknownStage: "这个阶段已不在当前课表中。"
        case .transitionRequired: "当前没有可结束的过渡休息。"
        case .stageAlreadyFinished: "当前阶段已拍表，请开始下一阶段或结束训练。"
        case .noNextStage: "课表已没有后续阶段。"
        case .noSwitchToUndo: "当前没有可撤销的切换。"
        case .alreadyPaused: "训练已经暂停。"
        case .notPaused: "训练正在进行，无需继续。"
        case .endAlreadyRequested: "请先确认或取消结束训练。"
        case .endNotRequested: "请先点击结束训练，再确认结束。"
        case .noInterruptedSession: "没有可继续的中断训练。"
        case .policyNotDefined: "当前训练状态暂不支持此操作。"
        case .strengthSetUnavailable: "当前无法完成本组，请等下一组开表或继续训练后再试。"
        case .roundWhilePaused: "训练已暂停，继续后再计轮次。"
        case .noRoundToUndo: "当前没有可撤销的轮次。"
        case .phoneRoundNotEnabled: "请在手表上计轮次。"
        }
    }
    private static func sync(_ error: SyncError) -> String {
        switch error {
        case .identityMismatch: updatingPlan
        case .alignmentRequired: "两端训练状态尚未对齐，请检查同步。"
        case .invalidInbox: "同步资料尚未读取成功，请检查同步后重试。"
        case .unsupportedInboxVersion: "同步资料版本暂不支持，请更新两端 App。"
        case .wrongChannel, .reusedMessageID, .invalidSequence, .reusedMirrorInstance:
            "同步消息未能确认，请检查同步后重试。"
        }
    }
    private static func device(_ error: WorkoutDeviceError) -> String {
        switch error {
        case .authorization(let status): status.guidance ?? "健康授权状态待核对，请稍后重试。"
        case .startFailed: "训练未能开始，请检查健康授权后重试。"
        case .anotherWorkoutStarted: "已有其他训练正在使用健康会话，请先检查手表上的训练。"
        case .databaseLocked: "健康资料暂不可用，请解锁设备后重试。"
        case .unavailable: "健康训练服务暂不可用，请稍后重试。"
        case .operationUnconfirmed, .pendingSystemOperation: "系统训练状态尚未确认，请等待核对。"
        case .identityMismatch: "训练身份尚未核实，请检查同步及恢复状态。"
        case .busy: "上一项操作尚未完成，请稍候再试。"
        case .invalidJournal: "训练恢复资料无法读取，请保留资料并重新打开 App。"
        case .noNextPart: "已经是最后一个训练部分。"
        case .roundSaveFailed: "轮次保存失败，请重试。"
        }
    }
    private static func persistence(_ error: PersistenceError) -> String {
        switch error {
        case .storageUnavailable: "本地资料暂时无法保存或读取，请稍后重试。"
        case .unsupportedVersion: "本地资料版本暂不支持，请更新 App。"
        case .invalidDocument: "本地资料无法核对，请保留资料并重新打开 App。"
        case .concurrentModification: "资料正在更新，请稍后重试。"
        case .recordNotFound: "未找到对应训练记录，请检查保存状态。"
        case .identityConflict: "训练记录关联不一致，请保留资料并检查保存状态。"
        case .invalidSaveState: "训练保存状态尚未确认，请检查后重试。"
        }
    }
}
