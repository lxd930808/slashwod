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
    private var deadline: Task<Void, Never>?
    private let visualTimeout: Duration
    @Published public private(set) var usingVision = false

    public init(coordinator: CaptureCoordinator, ocr: any CaptureImageOCR,
                backgroundExecution: (any BackgroundExecutionProvider)? = nil, visualTimeout: Duration = .seconds(12)) {
        self.coordinator = coordinator
        self.ocr = ocr
        self.visualTimeout = visualTimeout
        self.backgroundExecution = backgroundExecution ?? NoBackgroundExecution()
    }

    public func startParsing(localOnly: Bool = false, fallbackToLocal: Bool = false) {
        guard !isParsing, let draft = coordinator.draft, coordinator.review != nil,
              !draft.images.references.isEmpty else { return }
        let token = UUID()
        attempt = token
        usingVision = !localOnly && coordinator.canParseImages
        progress = ParsingProgress(imageCount: draft.images.references.count)
        coordinator.showRecognitionProgress()
        showingProgress = true
        isParsing = true
        var expired = false
        let protection = backgroundExecution.beginTask(named: "SlashWOD.CaptureParse") { [weak self] in
            expired = true
            guard let self, self.attempt == token else { return }
            // 系统窗口保护本机工作。DeepSeek上传可由后台 URLSession 继续。
            self.endBackgroundTask()
        }
        if expired { protection.end() } else { backgroundTask = protection }
        recognition = Task { [weak self] in
            guard let self else { return }
            if self.usingVision {
                await self.startVision(draft, token: token)
            } else {
                await self.recognizeAndParse(draft, token: token, localOnly: localOnly, fallbackToLocal: fallbackToLocal)
            }
        }
    }

    public func startTextParsing(_ text: String, useAI: Bool) throws {
        guard !isParsing else { return }
        let token = UUID()
        attempt = token
        progress = ParsingProgress(imageCount: 0)
        if useAI { progress.beginAI(at: Date()) }
        showingProgress = true
        isParsing = true
        do {
            try coordinator.parsePastedText(text, useAI: useAI) { [weak self] in
                self?.completeReview(token: token)
            }
            if useAI, attempt == token {
                armDeadline(token: token) { [weak self] in
                    guard let self else { return }
                    do { try self.coordinator.fallbackPastedText(text) }
                    catch { self.coordinator.reportRecognitionFailure() }
                    self.completeReview(token: token)
                }
            }
        } catch {
            cancel()
            throw error
        }
    }

    public func cancel() {
        attempt = nil
        recognition?.cancel()
        recognition = nil
        deadline?.cancel()
        deadline = nil
        usingVision = false
        coordinator.cancel()
        endBackgroundTask()
        showingProgress = false
        isParsing = false
    }

    private func startVision(_ draft: TrainingDraft, token: UUID) async {
        do {
            let originals = try draft.images.references.map { try coordinator.image($0) }
            let images = try await Task.detached(priority: .userInitiated) {
                try originals.map { try WhiteboardImage.jpeg(from: $0, maximumEdge: 2560, quality: 0.82) }
            }.value
            guard attempt == token, coordinator.draft?.version == draft.version else { return }
            recognition = nil
            try coordinator.parseImages(images, onFailure: { [weak self] error in
                self?.fallBackFromVision(draft, token: token, error: error)
            }, onComplete: { [weak self] in
                self?.completeReview(token: token)
            })
            guard attempt == token, usingVision else { return }
            armDeadline(token: token) { [weak self] in
                self?.fallBackFromVision(draft, token: token, error: .timeout.withCode(.netTimeout))
            }
        } catch {
            fallBackFromVision(draft, token: token, error: .generationFailed(.unknown))
        }
    }

    private func fallBackFromVision(_ draft: TrainingDraft, token: UUID, error: AIGatewayFailure) {
        guard attempt == token, usingVision, coordinator.draft?.version == draft.version else { return }
        deadline?.cancel()
        deadline = nil
        usingVision = false
        coordinator.showRecognitionProgress()
        progress = ParsingProgress(imageCount: draft.images.references.count)
        recognition = Task { [weak self] in
            await self?.recognizeAndParse(draft, token: token, localOnly: true, fallbackToLocal: true,
                fallback: .init(error), code: error.diagnosticCode)
        }
    }

    private func recognizeAndParse(_ draft: TrainingDraft, token: UUID, localOnly: Bool, fallbackToLocal: Bool,
                                   fallback: CaptureParseFallback? = nil, code: AIDiagnosticCode? = nil) async {
        guard attempt == token, coordinator.draft?.version == draft.version else { return }
        let canReuseLocalReview = coordinator.review?.reviewedUsingLocalOCR == true && coordinator.review?.recognizedSources != nil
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
        if localOnly {
            do {
                if let fallback, canReuseLocalReview {
                    try coordinator.resumeRecognizedReview(fallback: fallback, code: code)
                } else {
                    try coordinator.reviewRecognizedText(sources, fallback: fallback, code: code)
                }
                progress.complete()
                showingProgress = false
            } catch {
                progress.fail(.organizing, reason: "本机识别没有可核对的文字，可尝试重拍或手动填写。")
            }
            finishAttempt()
            return
        }
        progress.beginAI(at: Date())
        do {
            try coordinator.parse(sources: sources, fallbackToLocal: fallbackToLocal) { [weak self] in
                self?.completeReview(token: token)
            }
            if fallbackToLocal, attempt == token {
                armDeadline(token: token) { [weak self] in
                    guard let self else { return }
                    do { try self.coordinator.reviewRecognizedText(sources, fallback: .timeout, code: .netTimeout) }
                    catch { self.coordinator.reportRecognitionFailure() }
                    self.completeReview(token: token)
                }
            }
        } catch {
            progress.fail(.organizing, reason: "未能开始整理，请重试。")
            finishAttempt()
        }
    }

    private func armDeadline(token: UUID, action: @escaping @MainActor () -> Void) {
        deadline = Task { [weak self, visualTimeout] in
            do { try await Task.sleep(for: visualTimeout) } catch { return }
            guard self?.attempt == token else { return }
            action()
        }
    }

    private func completeReview(token: UUID) {
        guard attempt == token else { return }
        if coordinator.screen == .review {
            progress.complete()
            showingProgress = false
        } else if let failure = coordinator.failure {
            progress.receiveFailure(failure)
        }
        finishAttempt()
    }

    private func recognized(_ count: Int, token: UUID) {
        guard attempt == token else { return }
        progress.recognized(count)
    }

    private func finishAttempt() {
        deadline?.cancel()
        deadline = nil
        usingVision = false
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
