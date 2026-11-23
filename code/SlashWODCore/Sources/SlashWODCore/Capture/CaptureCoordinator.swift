import Foundation
import Combine

public enum CaptureError: Error, Equatable {
    case imageLimit, existingDraft, noDraft, unresolvedCandidates, emptyContent, pendingPlanChanged, missingReview, invalidMode
}

/// 只有 confirm 能写待练槽、调用 T06/T12；所有输入逐次落盘，取消只是停止在途请求。
@MainActor public final class CaptureCoordinator: ObservableObject {
    public enum Screen { case capture, parsing, review, completed }
    @Published public private(set) var screen = Screen.capture
    @Published public private(set) var draft: TrainingDraft?
    @Published public private(set) var review: CaptureReviewState?
    @Published public private(set) var failure: String?
    @Published public private(set) var unsavedEdits: [TrainingPart: String] = [:]
    @Published public private(set) var cleanupWarning: String?
    @Published public private(set) var confirmedPlan: ConfirmedPlan?
    @Published public private(set) var sync: SyncCoordinator?
    @Published public private(set) var isAssociatingMovements = false
    public let advice: AdviceCoordinator
    private let repository: any TrainingRepository
    private let files: any DraftFiles
    private let gateway: any AIGateway
    private let planDelivery: PlanDeliveryLedger?
    private let transport: any DeviceSyncTransport
    private var confirming = false
    @Published public private(set) var recommendationsSync: PlanSyncStatus = .notRequested
    private var attempt: UUID?
    private var requestID: AIRequestID?

    public init(repository: any TrainingRepository, files: any DraftFiles, gateway: any AIGateway,
                transport: any DeviceSyncTransport, advice: AdviceCoordinator, planDelivery: PlanDeliveryLedger? = nil) {
        self.planDelivery = planDelivery
        self.repository = repository; self.files = files; self.gateway = gateway
        self.transport = transport; self.advice = advice
        draft = repository.snapshot().contents.preparation.draft
        if let draft {
            do { review = try files.loadReview(draft: draft) }
            catch { failure = "草稿核对资料读取失败，原草稿仍保留，请重试或明确放弃。" }
        }
        do { try files.cleanCompletedDrafts(keeping: draft?.id) }
        catch { cleanupWarning = "已完成草稿的图片副本清理失败，请重试清理。" }
    }
    /// 启动/导入后接回现有待练槽，不重新确认或抹去旧建议；重新同步由用户发起。
    public func restorePendingConnection(sessionID: SessionID? = nil) throws {
        guard let plan = pendingPlan else { return }
        guard advice.pendingPlan?.id != plan.id || advice.pendingPlan?.version != plan.version else { return }
        let next = try SyncCoordinator(plan: plan, sessionID: planDelivery?.session(for: plan) ?? sessionID ?? SessionID(UUID()), preparation: transport, planDelivery: planDelivery)
        try repository.savePreparation(TrainingPreparation(draft: repository.snapshot().contents.preparation.draft,
            pendingPlan: next.plan), retiredPlans: repository.snapshot().contents.retiredPlans)
        advice.restore(next.plan, subjects: next.plan.subjects)
        sync = next; confirmedPlan = next.plan; recommendationsSync = next.recommendationsSync
    }

    public var pendingPlan: ConfirmedPlan? { repository.snapshot().contents.preparation.pendingPlan }
    public var canConfirm: Bool {
        guard let draft, review != nil, unsavedEdits.isEmpty, !isAssociatingMovements else { return false }
        return TrainingPart.allCases.contains { !draft.content[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    public func begin(on day: CalendarDay, editing: Bool = false, supplementing: Bool = false) throws {
        guard !editing || !supplementing else { throw CaptureError.invalidMode }
        guard draft == nil else { throw CaptureError.existingDraft }
        let pending = pendingPlan
        let supplementing = supplementing && pending != nil
        var state = CaptureReviewState(basePlan: pending, editing: editing, supplementing: supplementing)
        if editing || supplementing { state.subjects = pending?.subjects ?? [] }
        let value = TrainingDraft(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: editing ? pending?.enteredOn ?? day : day,
            content: editing || supplementing ? pending?.content ?? .emptyCapture : .emptyCapture,
            images: try SelectedImages(references: []))
        try commit(value, review: state)
        screen = editing ? .review : .capture; failure = nil; confirmedPlan = nil
    }
    public func resume() throws {
        guard let draft else { throw CaptureError.noDraft }
        if review == nil { review = try files.loadReview(draft: draft) }
        screen = review?.reviewed == true || review?.editing == true ? .review : .capture
    }
    public func showCapture() { cancelParsing(); screen = .capture }
    public func cancel() { cancelParsing() } // 离开／取消选择不清槽、不清图片。
    public func useManualEntry() { cancelParsing(); screen = .review }

    public func abandon() throws {
        guard let draft else { return }
        // 先落盘清槽。失败仍保留原草稿与图片，不能声称放弃成功。
        try repository.savePreparation(TrainingPreparation(draft: nil, pendingPlan: pendingPlan),
            retiredPlans: repository.snapshot().contents.retiredPlans)
        cancelParsing(); self.draft = nil; review = nil; unsavedEdits = [:]; screen = .capture
        clean(draft.id)
    }
    public func retryCleanup() {
        do { try files.cleanCompletedDrafts(keeping: draft?.id); cleanupWarning = nil }
        catch { cleanupWarning = "图片副本清理失败，请重试清理。" }
    }
    public func addImages(_ data: [Data]) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        guard draft.images.references.count + data.count <= 5 else { throw CaptureError.imageLimit }
        guard !data.isEmpty else { return }
        var ids = draft.images.references
        for bytes in data {
            let id = ImageID(UUID()); try files.putImage(bytes, id: id, draft: draft.id); ids.append(id)
        }
        review.recognizedSources = nil
        try commit(copy(draft, images: try SelectedImages(references: ids)), review: review)
        cancelParsing()
    }
    public func removeImage(_ id: ImageID) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        guard draft.images.references.contains(id) else { return }
        review.recognizedSources = nil
        try commit(copy(draft, images: try SelectedImages(references: draft.images.references.filter { $0 != id })), review: review)
        // 移出本次选择，副本仍属于草稿，只在确认／明确放弃时统一清理。
        cancelParsing()
    }
    public func image(_ id: ImageID) throws -> Data {
        guard let draft else { throw CaptureError.noDraft }
        return try files.image(id: id, draft: draft.id)
    }
    public func saveRecognizedSources(_ sources: [WorkoutSource]) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        review.recognizedSources = sources
        try files.saveReview(review, draft: draft)
        self.review = review
    }
    public func edit(_ part: TrainingPart, text: String) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        cancelParsing()
        // 单位来自原文数字后的证据；无单位重量在确认时按偏好固化。
        let status = TrainingSection.textUnitStatus(text)
        if text != draft.content[part].text {
            review.subjects.removeAll { $0.part == part }
            review.movementSuggestions?.removeAll { $0.part == part }
            review.supplementalParsedText[part] = nil
            for index in review.candidates.indices where review.candidates[index].part == part {
                review.candidates[index].dismissedByManualEdit = true
                review.candidates[index].resolved = true
            }
        }
        review.reviewed = true
        do {
            try commit(copy(draft, content: draft.content.replacing(part, with: TrainingSection(text: text, unitStatus: status))), review: review)
            unsavedEdits[part] = nil
        } catch { unsavedEdits[part] = text; throw error }
        cancelParsing()
    }
    public func linkMovement(_ movement: MovementID, part: TrainingPart, original: String) throws {
        guard let draft, var review, !original.isEmpty, draft.content[part].text.contains(original),
              try MovementCatalog().movement(id: movement) != nil else { throw CaptureError.noDraft }
        cancelParsing()
        review.movementSuggestions?.removeAll { $0.part == part && $0.original == original }
        review.subjects.removeAll { $0.part == part && $0.original == original && $0.movement == movement }
        review.subjects.append(AdviceSubject(id: UUID().uuidString, part: part, movement: movement, original: original))
        try commit(copy(draft), review: review)
    }
    public func resolve(_ id: UUID, sourceIDs: Set<String>) throws {
        guard unsavedEdits.isEmpty, let draft, var review, let index = review.candidates.firstIndex(where: { $0.id == id }),
              !review.candidates[index].dismissedByManualEdit else { throw CaptureError.unresolvedCandidates }
        var group = review.candidates[index]
        guard !sourceIDs.isEmpty, sourceIDs.isSubset(of: Set(group.sources.map(\.id))) else { throw CaptureError.unresolvedCandidates }
        let chosenText = group.sources.filter { sourceIDs.contains($0.id) }.map(\.text).joined(separator: "\n")
        var text = draft.content[group.part].text
        if !group.appliedText.isEmpty, let range = text.range(of: group.appliedText) {
            text.replaceSubrange(range, with: chosenText)
        } else {
            text = [text, chosenText].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        group.selectedSourceIDs = sourceIDs
        group.appliedText = chosenText
        group.resolved = true
        review.candidates[index] = group
        review.subjects.removeAll { $0.part == group.part && !text.contains($0.original) }
        review.movementSuggestions?.removeAll { $0.part == group.part && !text.contains($0.original) }
        try commit(copy(draft, content: draft.content.replacing(group.part, with: captureSection(text))), review: review)
    }

    public func applySupplementalParsedText(_ part: TrainingPart, replacing: Bool) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        guard let extra = review.supplementalParsedText[part], !extra.isEmpty else { return }
        let text = replacing ? extra : [draft.content[part].text, extra].filter { !$0.isEmpty }.joined(separator: "\n")
        if replacing {
            review.subjects.removeAll { $0.part == part }
            review.movementSuggestions?.removeAll { $0.part == part }
        }
        review.supplementalParsedText[part] = nil
        review.reviewed = true
        try commit(copy(draft, content: draft.content.replacing(part, with: captureSection(text))), review: review)
    }

    /// 来源由设备 OCR／用户提供，不能由待校验模型输出反向构造。
    public func parse(sources: [WorkoutSource], onComplete: (@MainActor () -> Void)? = nil) throws {
        guard let draft, review != nil, unsavedEdits.isEmpty else { throw CaptureError.noDraft }
        cancelParsing(); failure = nil; screen = .parsing
        let token = UUID(); attempt = token
        let id = gateway.parse(sources: sources) { [weak self] result in
            guard let self, self.attempt == token, self.draft?.version == draft.version else { return }
            self.attempt = nil; self.requestID = nil
            defer { onComplete?() }
            switch result {
            case .failure(let error): self.failure = error.message
            case .success(let result):
                guard var state = self.review else { return }
                let content = self.merge(result, into: &state)
                do {
                    try self.commit(self.copy(draft, content: content), review: state)
                    self.screen = .review
                } catch { self.failure = ParsingProgress.resultSaveFailure }
            }
        }
        if attempt == token { requestID = id }
    }

    private func merge(_ result: WorkoutParseReview, into state: inout CaptureReviewState) -> TrainingContent {
        var content = TrainingContent.emptyCapture
        state.candidates = []
        state.subjects = []
        state.movementSuggestions = []
        state.supplementalParsedText = [:]
        state.reviewed = true
        for part in TrainingPart.allCases {
            let candidates = result.candidates.filter { $0.part == part }.map { CaptureCandidate(part: part, sources: $0.sources) }
            let parsedText = ([result.content[part].text] + candidates.map(\.appliedText))
                .filter { !$0.isEmpty }.joined(separator: "\n")
            if state.supplementing, let base = state.basePlan, !trimmed(base.content[part].text).isEmpty {
                content = content.replacing(part, with: base.content[part])
                state.subjects += base.subjects.filter { $0.part == part }
                if !trimmed(parsedText).isEmpty && trimmed(parsedText) != trimmed(base.content[part].text) {
                    state.supplementalParsedText[part] = parsedText
                }
            } else {
                content = content.replacing(part, with: captureSection(parsedText))
                state.candidates += candidates
                state.subjects += result.subjects.filter { $0.part == part }
                state.movementSuggestions?.append(contentsOf: result.movementSuggestions.filter { $0.part == part })
            }
        }
        return content
    }

    private func captureSection(_ text: String) -> TrainingSection {
        TrainingSection(text: text, unitStatus: TrainingSection.textUnitStatus(text))
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// 只发送当前草稿文字和公开动作目录；保留原分类、正文、单位与手动关联。
    public func associateMovements() throws {
        guard let draft, review != nil, unsavedEdits.isEmpty else { throw CaptureError.noDraft }
        var sources: [WorkoutSource] = []
        for part in TrainingPart.allCases {
            for line in draft.content[part].text.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
                let id = UUID().uuidString
                sources.append(WorkoutSource(id: id, occurrence: id, text: line, unitStatus: draft.content[part].unitStatus))
            }
        }
        guard !sources.isEmpty else { throw CaptureError.emptyContent }
        cancelParsing(); failure = nil; isAssociatingMovements = true
        let token = UUID(); attempt = token
        let id = gateway.parse(sources: sources) { [weak self] result in
            guard let self, self.attempt == token, self.draft?.version == draft.version else { return }
            self.attempt = nil; self.requestID = nil; self.isAssociatingMovements = false
            switch result {
            case .failure(let error): self.failure = error.message
            case .success(let result):
                guard var state = self.review else { return }
                // 关联专用请求不采用模型重新整理的正文，只取当前原文能对应的关联。
                for subject in result.subjects {
                    for part in TrainingPart.allCases where draft.content[part].text.components(separatedBy: "\n").contains(subject.original) {
                        guard !state.subjects.contains(where: { $0.part == part && $0.original == subject.original }) else { continue }
                        state.subjects.append(AdviceSubject(id: UUID().uuidString, part: part, movement: subject.movement, original: subject.original))
                    }
                }
                state.movementSuggestions = result.movementSuggestions.flatMap { suggestion in
                    TrainingPart.allCases.compactMap { part -> MovementSuggestion? in
                        guard draft.content[part].text.components(separatedBy: "\n").contains(suggestion.original),
                              !state.subjects.contains(where: { $0.part == part && $0.original == suggestion.original }) else { return nil }
                        return MovementSuggestion(part: part, original: suggestion.original, movementIDs: suggestion.movementIDs)
                    }
                }
                do {
                    try self.commit(self.copy(draft), review: state)
                    if state.subjects.isEmpty && (state.movementSuggestions ?? []).isEmpty {
                        self.failure = "未找到明确的内置动作，请手动关联；课表原文已保留。"
                    }
                } catch { self.failure = "动作关联未能保存，请重试。" }
            }
        }
        if attempt == token { requestID = id }
    }
    public func unlinkMovement(_ id: String) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        cancelParsing()
        review.subjects.removeAll { $0.id == id }
        try commit(copy(draft), review: review)
    }

    public func reportRecognitionFailure() {
        cancelParsing(); screen = .parsing; failure = "未能识别图片文字，可重试或手动填写。"
    }
    public func showRecognitionProgress() { cancelParsing(); screen = .parsing; failure = nil }

    @discardableResult public func confirm() throws -> ConfirmedPlan {
        guard let draft, let review else { throw CaptureError.noDraft }
        guard canConfirm else { throw CaptureError.emptyContent }
        let old = pendingPlan
        guard old?.id == review.basePlan?.id, old?.version == review.basePlan?.version else { throw CaptureError.pendingPlanChanged }
        var content = draft.content.freezingWeightUnit(repository.snapshot().contents.displayPreferences.weightUnit)
        if review.supplementing, let old {
            for part in TrainingPart.allCases where draft.content[part] == old.content[part] && !trimmed(old.content[part].text).isEmpty {
                content = content.replacing(part, with: old.content[part])
            }
        }
        let plan = try ConfirmedPlan(id: review.editing || review.supplementing ? old?.id ?? draft.id : draft.id,
            version: PlanVersionID(UUID()), enteredOn: draft.enteredOn, content: content,
            watchSync: .notRequested, recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested), subjects: review.subjects)
        let nextSync = try SyncCoordinator(plan: plan, sessionID: SessionID(UUID()), preparation: transport, planDelivery: planDelivery)
        var retired = repository.snapshot().contents.retiredPlans
        if let old, old.id != plan.id { retired.append(RetiredPlan(id: old.id, version: old.version, reason: .replaced)) }
        try repository.savePreparation(TrainingPreparation(draft: nil, pendingPlan: plan), retiredPlans: retired)
        // 此后正式内容已经保存；清理／网络失败分别报告，不把保存成功退回可重复确认的草稿。
        cancelParsing(); self.draft = nil; self.review = nil; failure = nil; confirmedPlan = plan; sync = nextSync; screen = .completed
        clean(draft.id)
        confirming = true
        defer { confirming = false }
        try advice.confirm(plan, subjects: review.subjects)
        if let value = advice.pendingPlan { try nextSync.replacePlan(value) }
        confirming = false
        _ = try nextSync.sendPlan(id: MessageID(UUID()))
        refreshConfirmedEffects()
        return confirmedPlan ?? plan
    }
    /// 组合根在 T09/T06 回调完成后调用。仍校验仓储中的身份版本，旧回调不能覆盖另一份内容。
    public func refreshConfirmedEffects() {
        guard !confirming, let sync, let current = pendingPlan, current.id == sync.plan.id, current.version == sync.plan.version,
              advice.pendingPlan?.version == current.version else { return }
        do {
            if let value = advice.pendingPlan, value.recommendations != sync.plan.recommendations {
                _ = try sync.updateRecommendations(value.recommendations, id: MessageID(UUID()))
            }
            recommendationsSync = sync.recommendationsSync
            try advice.updateWatchSync(sync.plan.watchSync, planID: current.id, version: current.version)
            guard let value = advice.pendingPlan else { return }
            try repository.savePreparation(TrainingPreparation(draft: repository.snapshot().contents.preparation.draft, pendingPlan: value),
                retiredPlans: repository.snapshot().contents.retiredPlans)
            confirmedPlan = value
            failure = nil
        } catch { failure = "课表已保存，最新同步或建议状态未能保存，请重试保存状态。" }
    }
    public func reportPreparationIssue(_ message: String) { failure = message }

    public func receivePlanReceipt(_ packet: SyncPacket) {
        guard let sync, let current = pendingPlan, current.id == sync.plan.id, current.version == sync.plan.version else { return }
        sync.receivePlanReceipt(packet)
        refreshConfirmedEffects()
    }
    public func retrySync() throws {
        guard let sync, pendingPlan?.version == sync.plan.version else { return }
        if sync.plan.watchSync == .acknowledged(version: sync.plan.version), recommendationsSync != .acknowledged(version: sync.plan.version) {
            _ = try sync.updateRecommendations(sync.plan.recommendations, id: MessageID(UUID()))
        } else { _ = try sync.sendPlan(id: MessageID(UUID())) }
        refreshConfirmedEffects()
    }
    /// 仅由 T06 已核验的 Watch 快照调用。先冻结请求，保存失败也不允许晚到结果写回。
    public func trainingDidStart(_ snapshot: TrainingStartSnapshot) throws {
        guard let current = pendingPlan, current.id == snapshot.planID, current.version == snapshot.planVersion else { return }
        guard current.content == snapshot.content, current.enteredOn == snapshot.enteredOn else { throw SyncError.identityMismatch }
        if advice.pendingPlan != nil { try advice.trainingDidStart(snapshot) }
        sync = nil; confirmedPlan = nil
        var retired = repository.snapshot().contents.retiredPlans
        if !retired.contains(where: { $0.id == current.id && $0.version == current.version && $0.reason == .used }) {
            retired.append(RetiredPlan(id: current.id, version: current.version, reason: .used))
        }
        do {
            try repository.savePreparation(TrainingPreparation(draft: repository.snapshot().contents.preparation.draft, pendingPlan: nil), retiredPlans: retired)
            recommendationsSync = .notRequested; failure = nil
        } catch {
            failure = "Watch 已开练，待练状态尚未保存；建议已冻结，请重新核对训练状态。"
            throw error
        }
    }
    private func clean(_ id: PlanID) {
        do { try files.removeDraft(id); cleanupWarning = nil }
        catch { cleanupWarning = "课表操作已保存，图片副本清理失败，请重试清理。" }
    }
    private func cancelParsing() {
        isAssociatingMovements = false
        attempt = nil
        if let requestID { gateway.cancel(requestID) }
        requestID = nil
        if screen == .parsing { screen = .capture }
    }
    private func copy(_ value: TrainingDraft, content: TrainingContent? = nil, images: SelectedImages? = nil) -> TrainingDraft {
        TrainingDraft(id: value.id, version: PlanVersionID(UUID()), enteredOn: value.enteredOn,
            content: content ?? value.content, images: images ?? value.images)
    }
    private func commit(_ value: TrainingDraft, review: CaptureReviewState) throws {
        try files.saveReview(review, draft: value)
        try repository.savePreparation(TrainingPreparation(draft: value, pendingPlan: pendingPlan),
            retiredPlans: repository.snapshot().contents.retiredPlans)
        draft = value; self.review = review
    }
}
