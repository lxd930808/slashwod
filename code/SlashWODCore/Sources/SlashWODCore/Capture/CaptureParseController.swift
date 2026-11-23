import Combine
import Foundation

@MainActor public protocol BackgroundExecutionTask: AnyObject {
    func end()
}

@MainActor public protocol BackgroundExecutionProvider: AnyObject {
    func beginTask(named name: String, onExpire: @escaping @MainActor () -> Void) -> any BackgroundExecutionTask
}

@MainActor private final class NoBackgroundExecution: BackgroundExecutionProvider, BackgroundExecutionTask {
    func beginTask(named name: String, onExpire: @escaping @MainActor () -> Void) -> any BackgroundExecutionTask { self }
    func end() {}
}

public protocol CaptureImageOCR: Sendable {
    func recognize(_ images: [(ImageID, Data)], progress: @Sendable (Int) async -> Void) async throws -> [WorkoutSource]
}

@MainActor public final class CaptureParseController: ObservableObject {
    @Published public private(set) var progress = ParsingProgress(imageCount: 0)
    @Published public private(set) var showingProgress = false
    @Published public private(set) var isParsing = false

    private let coordinator: CaptureCoordinator
    private let ocr: any CaptureImageOCR
    private let backgroundExecution: any BackgroundExecutionProvider
    private var backgroundTask: (any BackgroundExecutionTask)?
    private var recognition: Task<Void, Never>?
    private var attempt: UUID?

    public init(coordinator: CaptureCoordinator, ocr: any CaptureImageOCR,
                backgroundExecution: (any BackgroundExecutionProvider)? = nil) {
        self.coordinator = coordinator
        self.ocr = ocr
        self.backgroundExecution = backgroundExecution ?? NoBackgroundExecution()
    }

    public func startParsing() {
        guard !isParsing, let draft = coordinator.draft, coordinator.review != nil,
              !draft.images.references.isEmpty else { return }
        let token = UUID()
        attempt = token
        progress = ParsingProgress(imageCount: draft.images.references.count)
        coordinator.showRecognitionProgress()
        showingProgress = true
        isParsing = true
        var expired = false
        let protection = backgroundExecution.beginTask(named: "SlashWOD.CaptureParse") { [weak self] in
            expired = true
            guard let self, self.attempt == token else { return }
            // 系统窗口仅保护本机工作。百炼上传交给后台 URLSession 继续。
            self.endBackgroundTask()
        }
        if expired { protection.end() } else { backgroundTask = protection }
        recognition = Task { [weak self] in
            await self?.recognizeAndParse(draft, token: token)
        }
    }

    public func cancel() {
        attempt = nil
        recognition?.cancel()
        recognition = nil
        coordinator.cancel()
        endBackgroundTask()
        showingProgress = false
        isParsing = false
    }

    private func recognizeAndParse(_ draft: TrainingDraft, token: UUID) async {
        guard attempt == token, coordinator.draft?.version == draft.version else { return }
        let sources: [WorkoutSource]
        do {
            if let cached = coordinator.review?.recognizedSources {
                sources = cached
            } else {
                let images = try draft.images.references.map { ($0, try coordinator.image($0)) }
                sources = try await ocr.recognize(images) { [weak self] count in
                    await self?.recognized(count, token: token)
                }
                guard attempt == token, coordinator.draft?.version == draft.version else { return }
                try coordinator.saveRecognizedSources(sources)
            }
        } catch {
            guard attempt == token else { return }
            coordinator.reportRecognitionFailure()
            progress.fail(.recognition, reason: coordinator.failure ?? "未能识别图片文字")
            finishAttempt()
            return
        }
        recognition = nil
        progress.beginAI(at: Date())
        do {
            try coordinator.parse(sources: sources) { [weak self] in
                guard let self, self.attempt == token else { return }
                if self.coordinator.screen == .review {
                    self.progress.complete()
                    self.showingProgress = false
                } else if let failure = self.coordinator.failure {
                    self.progress.receiveFailure(failure)
                }
                self.finishAttempt()
            }
        } catch {
            progress.fail(.organizing, reason: "未能开始整理，请重试。")
            finishAttempt()
        }
    }

    private func recognized(_ count: Int, token: UUID) {
        guard attempt == token else { return }
        progress.recognized(count)
    }

    private func finishAttempt() {
        attempt = nil
        recognition = nil
        endBackgroundTask()
        isParsing = false
    }

    private func endBackgroundTask() {
        let task = backgroundTask
        backgroundTask = nil
        task?.end()
    }
}
