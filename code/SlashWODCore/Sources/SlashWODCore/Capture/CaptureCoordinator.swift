import Foundation
import Combine

public enum CaptureError: Error, Equatable {
    case workoutActive, invalidImage, imageLimit, existingDraft, noDraft, unresolvedCandidates, emptyContent, pendingPlanChanged, missingReview, invalidMode, unavailablePlan
}

public enum PlanImportResolution: Sendable {
    case replace, appendStages
}

/// 草稿逐次落盘，确认与激活共用同一待练槽和 Watch 同步链路。
@MainActor public final class CaptureCoordinator: ObservableObject {
    public enum Screen { case capture, parsing, review, completed }
    @Published public private(set) var screen = Screen.capture
    @Published public private(set) var draft: TrainingDraft?
    @Published public private(set) var review: CaptureReviewState?
    @Published public private(set) var failure: String?
    @Published public private(set) var unsavedStages: [WorkoutStage]?
    public var editableStages: [WorkoutStage] { unsavedStages ?? draft?.content.effectiveStages ?? [] }
    @Published public private(set) var unsavedEdits: [TrainingPart: String] = [:]
    @Published public private(set) var cleanupWarning: String?
    @Published public private(set) var shareImportWarning: String?
    @Published public private(set) var confirmedPlan: ConfirmedPlan?
    @Published public private(set) var sync: SyncCoordinator?
    @Published public private(set) var isAssociatingMovements = false
    public let advice: AdviceCoordinator
    private let repository: any TrainingRepository
    private let files: any DraftFiles
    private let thumbnails: WhiteboardThumbnails?
    public var canParseImages: Bool { gateway.canParseImages }
    private let gateway: any AIGateway
    private let planDelivery: PlanDeliveryLedger?
    private let transport: any DeviceSyncTransport
    public var isTrainingActive: () -> Bool = { false }
    private var confirming = false
    @Published public private(set) var recommendationsSync: PlanSyncStatus = .notRequested
    private var attempt: UUID?
    private var requestID: AIRequestID?

    public init(repository: any TrainingRepository, files: any DraftFiles, gateway: any AIGateway,
                transport: any DeviceSyncTransport, advice: AdviceCoordinator, planDelivery: PlanDeliveryLedger? = nil,
                thumbnails: WhiteboardThumbnails? = nil) {
        self.planDelivery = planDelivery
        self.thumbnails = thumbnails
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
        try savePreparation(draft: draft, pendingPlan: next.plan)
        advice.restore(next.plan, subjects: next.plan.subjects)
        sync = next; confirmedPlan = next.plan; recommendationsSync = next.recommendationsSync
    }

    public var pendingPlan: ConfirmedPlan? { repository.snapshot().contents.preparation.pendingPlan }
    public var queuedPlans: [ConfirmedPlan] {
        repository.snapshot().contents.preparation.queuedPlans.sorted {
            let a = $0.effectiveScheduledDay, b = $1.effectiveScheduledDay
            return (a.year, a.month, a.day) < (b.year, b.month, b.day)
        }
    }

    /// 预览不改变待练槽，也不生成 Watch 消息。
    public func queuedPlan(id: PlanID) -> ConfirmedPlan? {
        queuedPlans.first { $0.id == id }
    }

    @discardableResult public func schedule(_ plan: ConfirmedPlan, on day: CalendarDay, today: CalendarDay, replacingCurrent: Bool = false) throws -> ConfirmedPlan {
        guard !isTrainingActive() else { throw CaptureError.workoutActive }
        let data = repository.snapshot().contents
        let repeatsCurrent = data.preparation.pendingPlan?.id == plan.id
        if repeatsCurrent, !replacingCurrent, day == today, let current = data.preparation.pendingPlan { return current }
        let retired = data.retiredPlans.contains { $0.id == plan.id }
        guard !retired else { throw CaptureError.unavailablePlan }
        let scheduled = try ConfirmedPlan(id: repeatsCurrent && !replacingCurrent ? PlanID(UUID()) : plan.id,
            version: day == today || repeatsCurrent ? PlanVersionID(UUID()) : plan.version,
            enteredOn: repeatsCurrent && !replacingCurrent ? today : plan.enteredOn, content: plan.content, watchSync: .notRequested,
            recommendations: repeatsCurrent ? .init(items: [], insufficient: [], freshness: .current, generation: .notRequested) : plan.recommendations,
            subjects: plan.subjects, scheduledDay: day, whiteboardImages: plan.whiteboardImages, boxReference: plan.boxReference,
            adjustedRecommendations: repeatsCurrent ? nil : plan.adjustedRecommendations, customMovements: plan.linkedCustomMovements ?? [],
            parseFallback: plan.parseFallback, isFreeWorkout: plan.isFreeWorkout)
        var queue = data.preparation.queuedPlans.filter { $0.id != plan.id }
        guard day == today else {
            queue.append(scheduled)
            try savePreparation(draft: draft, pendingPlan: pendingPlan, queuedPlans: queue)
            objectWillChange.send()
            return scheduled
        }
        var retiredPlans = data.retiredPlans
        if let current = data.preparation.pendingPlan {
            queue.removeAll { $0.id == current.id }
            if replacingCurrent && current.id != scheduled.id {
                retiredPlans.append(.init(id: current.id, version: current.version, reason: .replaced))
            } else if current.id != scheduled.id {
                queue.append(try current.withSyncStatus(.notRequested))
            }
        }
        let next = try SyncCoordinator(plan: scheduled, sessionID: SessionID(UUID()), preparation: transport, planDelivery: planDelivery)
        try savePreparation(draft: draft, pendingPlan: scheduled, retiredPlans: retiredPlans, queuedPlans: queue)
        sync = next
        confirmedPlan = scheduled
        recommendationsSync = next.recommendationsSync
        failure = nil
        do {
            confirming = true
            defer { confirming = false }
            if scheduled.recommendations.generation == .notRequested && !scheduled.recommendations.hasAdvice {
                try advice.confirm(scheduled, subjects: scheduled.subjects)
                if let plan = advice.pendingPlan { try next.replacePlan(plan) }
            } else {
                advice.restore(scheduled, subjects: scheduled.subjects)
            }
            confirming = false
            _ = try next.sendPlan(id: MessageID(UUID()))
            refreshConfirmedEffects()
        } catch {
            failure = "课表已设为今日待练，Watch 同步未完成，可重试。"
        }
        return confirmedPlan ?? scheduled
    }

    @discardableResult public func consume(_ inbox: SharedCourseInbox, today: CalendarDay) throws -> Int {
        try consume([inbox], today: today)
    }

    @discardableResult public func consume(_ inboxes: [SharedCourseInbox], today: CalendarDay) throws -> Int {
        var failures = 0
        var pending: [(entry: SharedCourseEntry, inbox: SharedCourseInbox)] = []
        for inbox in inboxes {
            let batch = try inbox.pending()
            failures += batch.unreadable
            pending += batch.entries.map { ($0, inbox) }
        }
        pending.sort { ($0.entry.savedAt, $0.entry.id.rawValue.uuidString) < ($1.entry.savedAt, $1.entry.id.rawValue.uuidString) }
        var deferred = false
        for (entry, inbox) in pending {
            if draft != nil && (entry.destination == .today || entry.scheduledDay == today) {
                deferred = true
                continue
            }
            do {
                try importSharedCourse(entry, today: today)
                try inbox.acknowledge(entry.id)
            } catch { failures += 1 }
        }
        if failures > 0 {
            shareImportWarning = "有 \(failures) 份分享课表未完成导入，已保留在收件箱。"
        } else {
            shareImportWarning = deferred ? "分享的今日课表已保留，当前录入完成后会自动导入。" : nil
        }
        return failures
    }

    public func reportShareInboxUnavailable() {
        shareImportWarning = "暂时无法读取分享收件箱，下次打开 App 时会重试。"
    }

    private func importSharedCourse(_ entry: SharedCourseEntry, today: CalendarDay) throws {
        let data = repository.snapshot().contents
        guard data.preparation.pendingPlan?.id != entry.id,
              !data.preparation.queuedPlans.contains(where: { $0.id == entry.id }),
              !data.retiredPlans.contains(where: { $0.id == entry.id }),
              !data.trainings.contains(where: { $0.startSnapshot.planID == entry.id }) else { return }
        let day = entry.destination == .today ? today : entry.scheduledDay
        let imageIDs = thumbnails == nil ? [] : entry.images.map(\.id)
        let plan = try ConfirmedPlan(id: entry.id, version: PlanVersionID(UUID()), enteredOn: entry.enteredOn,
            content: entry.content.freezingWeightUnit(data.displayPreferences.weightUnit), watchSync: .notRequested,
            recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested),
            scheduledDay: day, whiteboardImages: imageIDs)
        do {
            if let thumbnails {
                for image in entry.images { try thumbnails.archive(image.data, id: image.id) }
            }
            try schedule(plan, on: day, today: today)
        } catch {
            if let thumbnails {
                for id in imageIDs { try? thumbnails.remove(id) }
            }
            throw error
        }
    }

    @discardableResult public func importBoxWorkout(_ version: BoxWorkoutVersion, today: CalendarDay,
                                                       on day: CalendarDay? = nil, resolution: PlanImportResolution? = nil) throws -> ConfirmedPlan {
        let day = day ?? today
        guard draft == nil else { throw CaptureError.existingDraft }
        let reference = version.reference
        if let plan = pendingPlan, plan.effectiveScheduledDay == day, plan.boxReference == reference {
            if resolution == .appendStages { return try importPlan(plan, on: day, today: today, resolution: resolution) }
            return plan
        }
        if let plan = queuedPlans.first(where: { $0.effectiveScheduledDay == day && $0.boxReference == reference }) {
            if day != today { return plan }
            return try importPlan(plan, on: day, today: today, resolution: resolution)
        }
        let content = version.trainingContent
        guard content.effectiveStages.contains(where: { !$0.isWarmup && !trimmed($0.text).isEmpty }) else {
            throw CaptureError.emptyContent
        }
        let local = repository.snapshot().contents
        let defaultUnit = local.displayPreferences.weightUnit
        func section(_ part: TrainingPart) -> TrainingSection {
            let section = content[part]
            return section.defaultWeightUnit == nil ? section.frozen(defaultUnit: defaultUnit) : section
        }
        let plan = try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: today,
            content: .init(strengthAndSkill: section(.strengthAndSkill), wod: section(.wod),
                           conditioning: section(.conditioning), stages: content.stages),
            watchSync: .notRequested, recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested),
            subjects: localSubjects(for: content, profile: local.abilities,
                customMovements: local.abilities.customMovements, preserving: []),
            scheduledDay: day, boxReference: reference, customMovements: local.abilities.customMovements)
        return try importPlan(plan, on: day, today: today, resolution: resolution)
    }

    @discardableResult public func importPlan(_ plan: ConfirmedPlan, on day: CalendarDay, today: CalendarDay,
                                             resolution: PlanImportResolution? = nil) throws -> ConfirmedPlan {
        guard draft == nil else { throw CaptureError.existingDraft }
        guard day == today, let current = pendingPlan, current.effectiveScheduledDay == today else {
            return try schedule(plan, on: day, today: today)
        }
        switch resolution {
        case .appendStages:
            let additions = stagesWithUniqueIDs(plan.content.effectiveStages, after: current.content.effectiveStages)
            let stages = current.content.effectiveStages + additions
            let staged = TrainingContent.fromStages(stages)
            let defaultUnit = repository.snapshot().contents.displayPreferences.weightUnit
            func section(_ part: TrainingPart) -> TrainingSection {
                let earlierUnit = trimmed(current.content[part].text).isEmpty ? nil : current.content[part].defaultWeightUnit
                let unit = earlierUnit ?? plan.content[part].defaultWeightUnit ?? defaultUnit
                return staged[part].frozen(defaultUnit: unit)
            }
            let content = TrainingContent(strengthAndSkill: section(.strengthAndSkill), wod: section(.wod),
                conditioning: section(.conditioning), stages: stages)
            let combined = try ConfirmedPlan(id: current.id, version: PlanVersionID(UUID()), enteredOn: current.enteredOn,
                content: content, watchSync: .notRequested,
                recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested),
                subjects: mergedSubjects(current.subjects, plan.subjects), scheduledDay: day, whiteboardImages: current.whiteboardImages,
                customMovements: (current.linkedCustomMovements ?? []) + (plan.linkedCustomMovements ?? [])
                    .filter { movement in !(current.linkedCustomMovements ?? []).contains { $0.id == movement.id } },
                parseFallback: current.parseFallback)
            return try schedule(combined, on: day, today: today, replacingCurrent: true)
        case .replace:
            return try schedule(plan, on: day, today: today, replacingCurrent: true)
        case nil:
            // 保留既有调用端的排期行为。今日入口显式传入用户选项。
            return try schedule(plan, on: day, today: today)
        }
    }

    public func beginBenchmark(_ plan: ConfirmedPlan, today: CalendarDay,
                               resolution: PlanImportResolution = .replace) throws {
        let appending = resolution == .appendStages && pendingPlan?.effectiveScheduledDay == today
        try begin(on: today, editing: appending)
        try saveStages(editableStages + stagesWithUniqueIDs(plan.content.effectiveStages, after: editableStages))
        if let draft, var review {
            review.subjects = appending ? mergedSubjects(review.subjects, plan.subjects) : plan.subjects
            try commit(copy(draft), review: review)
        }
        useManualEntry()
    }

    @discardableResult public func activateScheduledPlanIfNeeded(today: CalendarDay) throws -> ConfirmedPlan? {
        guard !isTrainingActive() else { return nil }
        let current = pendingPlan
        let isStale = current.map { $0.effectiveScheduledDay.isoDateString < today.isoDateString } ?? false
        guard current == nil || isStale else { return nil }
        if let current, draft != nil, review?.basePlan?.id == current.id { return nil }
        if let next = queuedPlans.first(where: { $0.effectiveScheduledDay == today }) {
            return try activateQueuedPlan(id: next.id, today: today)
        }
        guard isStale, let current else { return nil }
        let data = repository.snapshot().contents
        var queue = data.preparation.queuedPlans.filter { $0.id != current.id }
        queue.append(try current.withSyncStatus(.notRequested))
        try savePreparation(draft: draft, pendingPlan: nil, queuedPlans: queue)
        advice.clearPending()
        sync = nil
        confirmedPlan = nil
        recommendationsSync = .notRequested
        objectWillChange.send()
        return nil
    }

    @discardableResult public func activateQueuedPlan(id: PlanID, today: CalendarDay) throws -> ConfirmedPlan {
        if let current = pendingPlan, current.id == id { return current }
        guard let queued = queuedPlan(id: id) else { throw CaptureError.unavailablePlan }
        return try schedule(queued, on: today, today: today)
    }

    public func removeQueuedPlan(id: PlanID) throws {
        guard !isTrainingActive() else { throw CaptureError.workoutActive }
        let data = repository.snapshot().contents
        guard let queued = data.preparation.queuedPlans.first(where: { $0.id == id }) else {
            throw CaptureError.unavailablePlan
        }
        let remaining = data.preparation.queuedPlans.filter { $0.id != queued.id }
        var retired = data.retiredPlans
        if !retired.contains(where: { $0.id == queued.id }) {
            retired.append(RetiredPlan(id: queued.id, version: queued.version, reason: .deleted))
        }
        try savePreparation(draft: draft, pendingPlan: pendingPlan, retiredPlans: retired, queuedPlans: remaining)
        if confirmedPlan?.id == queued.id { confirmedPlan = pendingPlan }
        objectWillChange.send()
        if let thumbnails, !queued.whiteboardImages.isEmpty {
            let current = repository.snapshot().contents
            let plans = current.preparation.queuedPlans + [current.preparation.pendingPlan].compactMap { $0 }
            let draftImages = (current.preparation.draft?.images.references ?? []) + (review?.importedImageIDs ?? [])
            let references = Set(plans.flatMap(\.whiteboardImages) + draftImages + current.trainings.flatMap {
                $0.whiteboardImages + $0.startSnapshot.whiteboardImages
            })
            for image in Set(queued.whiteboardImages).subtracting(references) {
                try? thumbnails.remove(image)
            }
        }
    }

    @discardableResult public func repeatTraining(_ record: TrainingRecord, on day: CalendarDay, today: CalendarDay) throws -> ConfirmedPlan {
        let snapshot = record.startSnapshot
        guard snapshot.content.effectiveStages.contains(where: { !$0.isWarmup && !trimmed($0.text).isEmpty }) else {
            throw CaptureError.emptyContent
        }
        let plan = try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: today,
            content: snapshot.content, watchSync: .notRequested,
            recommendations: .init(items: [], insufficient: [], freshness: .current, generation: .notRequested),
            whiteboardImages: record.whiteboardImages, boxReference: snapshot.boxReference)
        return try schedule(plan, on: day, today: today)
    }

    public var canConfirm: Bool {
        guard let draft, review != nil, unsavedEdits.isEmpty, unsavedStages == nil, !isAssociatingMovements else { return false }
        return TrainingPart.allCases.contains { !draft.content[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    public func begin(on day: CalendarDay, editing: Bool = false, supplementing: Bool = false,
                      scheduledDay: CalendarDay? = nil) throws {
        guard (!editing || !supplementing), scheduledDay == nil || !editing && !supplementing else { throw CaptureError.invalidMode }
        guard draft == nil else { throw CaptureError.existingDraft }
        let pending = pendingPlan
        let supplementing = supplementing && pending != nil
        var state = CaptureReviewState(basePlan: pending, editing: editing, supplementing: supplementing)
        if editing || supplementing { state.subjects = pending?.subjects ?? [] }
        let value = TrainingDraft(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: editing ? pending?.enteredOn ?? day : day,
            content: editing || supplementing ? pending?.content ?? .emptyCapture : .emptyCapture,
            images: try SelectedImages(references: []), scheduledDay: scheduledDay)
        try commit(value, review: state)
        screen = editing ? .review : .capture; failure = nil; confirmedPlan = nil
    }
    public func beginStages(on today: CalendarDay, scheduledDay: CalendarDay? = nil,
                            content: TrainingContent? = nil) throws {
        try begin(on: today, scheduledDay: scheduledDay)
        if let content, !content.effectiveStages.isEmpty { try saveStages(content.effectiveStages) }
        useManualEntry()
    }

    public func setScheduledDay(_ day: CalendarDay?, today: CalendarDay) throws {
        guard let draft, let review else { throw CaptureError.noDraft }
        guard day.map({ $0.isoDateString >= today.isoDateString }) ?? true else { throw CaptureError.invalidMode }
        let scheduled = day == today ? nil : day
        guard scheduled != draft.scheduledDay || today != draft.enteredOn else { return }
        cancelParsing()
        try commit(TrainingDraft(id: draft.id, version: PlanVersionID(UUID()), enteredOn: today,
            content: draft.content, images: draft.images, scheduledDay: scheduled), review: review)
    }

    public func discardDraftIfEmpty() throws {
        guard let draft, draft.images.references.isEmpty, review?.importedImageIDs?.isEmpty != false else { return }
        if let review, review.editing, let basePlan = review.basePlan {
            guard unsavedEdits.isEmpty, unsavedStages == nil, draft.scheduledDay == nil,
                  draft.content == basePlan.content, review.subjects == basePlan.subjects else { return }
        } else {
            guard editableStages.allSatisfy({ trimmed($0.text).isEmpty }),
                  unsavedEdits.values.allSatisfy({ trimmed($0).isEmpty }) else { return }
        }
        try abandon()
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
        let importedImages = review?.importedImageIDs ?? []
        // 先落盘清槽。失败仍保留原草稿与图片，不能声称放弃成功。
        try savePreparation(draft: nil, pendingPlan: pendingPlan)
        cancelParsing(); self.draft = nil; review = nil; unsavedEdits = [:]; unsavedStages = nil; screen = .capture
        if let thumbnails {
            for id in draft.images.references + importedImages {
                do { try thumbnails.remove(id) }
                catch { cleanupWarning = "草稿缩略图清理未完成。" }
            }
        }
        clean(draft.id)
    }
    public func retryCleanup() {
        do { try files.cleanCompletedDrafts(keeping: draft?.id); cleanupWarning = nil }
        catch { cleanupWarning = "图片副本清理失败，请重试清理。" }
    }
    public func addImages(_ data: [Data]) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        guard draft.images.references.count + data.count <= SelectedImages.maxCount else { throw CaptureError.imageLimit }
        guard !data.isEmpty else { return }
        var ids = draft.images.references
        for bytes in data {
            let id = ImageID(UUID()); try files.putImage(bytes, id: id, draft: draft.id); ids.append(id)
        }
        review.recognizedSources = nil
        try commit(copy(draft, images: try SelectedImages(references: ids)), review: review)
        cancelParsing()
    }
    public func finishImageBatch() throws {
        guard let draft, var review, screen == .review, !draft.images.references.isEmpty else { return }
        review.importedImageIDs = Array((draft.images.references + (review.importedImageIDs ?? [])).prefix(WhiteboardThumbnails.limit))
        review.recognizedSources = nil
        try commit(copy(draft, images: SelectedImages(references: [])), review: review)
    }

    public func removeImage(_ id: ImageID) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        guard draft.images.references.contains(id) else { return }
        review.recognizedSources = nil
        try commit(copy(draft, images: try SelectedImages(references: draft.images.references.filter { $0 != id })), review: review)
        // 草稿原图仍在原目录，只清理可能由上次中断确认留下的缩略图。
        if let thumbnails { try? thumbnails.remove(id) }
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
        guard let draft, var review, unsavedStages == nil else { throw CaptureError.noDraft }
        cancelParsing()
        // 单位来自原文数字后的证据；无单位重量在确认时按偏好固化。
        let status = TrainingSection.textUnitStatus(text)
        if text != draft.content[part].text {
            review.subjects.removeAll { $0.part == part }
            review.movementSuggestions?.removeAll { $0.part == part }
            review.supplementalParsedText[part] = nil
            review.supplementalParsedStages?[part] = nil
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
    public func addStage(part: TrainingPart, isWarmup: Bool = false) throws {
        var stages = editableStages
        stages.append(WorkoutStage(id: UUID().uuidString, title: isWarmup ? "热身参考" : part.captureTitle,
            partRole: part, text: "", isWarmup: isWarmup))
        try saveStages(stages)
    }

    public func addStage(preset: WorkoutStageKind) throws {
        try saveStages(editableStages + [WorkoutStage(id: UUID().uuidString, title: preset.title,
            partRole: preset.defaultRole, text: "", isWarmup: preset.isReferenceByDefault, stageKind: preset)])
    }

    public func editStage(_ id: String, title: String? = nil, text: String? = nil, isWarmup: Bool? = nil, timer: StageTimerSpec? = nil, inferTimer: Bool = false) throws {
        var stages = editableStages
        guard let index = stages.firstIndex(where: { $0.id == id }) else { throw CaptureError.noDraft }
        if let title { stages[index].title = title }
        if let text {
            stages[index].updatingText(text)
            if stages[index].stageKind == .custom {
                stages[index].partRole = CourseStageParser.inferredPart(text, defaultPart: .conditioning)
            }
            if stages[index].isWarmup && stages[index].hasManualTimer != true { stages[index].timer = nil }
        }
        if let isWarmup {
            stages[index].stageKind = stages[index].resolvedKind
            stages[index].isWarmup = isWarmup
            if stages[index].partRole == nil { stages[index].partRole = stages[index].resolvedKind.defaultRole }
            if stages[index].hasManualTimer != true {
                stages[index].timer = isWarmup ? nil : StageTimerSpec.infer(from: stages[index].text)
            }
        }
        if !stages[index].isWarmup {
            if let timer {
                stages[index].timer = timer
                stages[index].hasManualTimer = true
            } else if inferTimer {
                stages[index].timer = StageTimerSpec.infer(from: stages[index].text)
                stages[index].hasManualTimer = nil
            }
        }
        try saveStages(stages)
    }

    public func removeStage(_ id: String) throws {
        guard editableStages.contains(where: { $0.id == id }) else { return }
        try saveStages(editableStages.filter { $0.id != id })
    }

    public func removeEmptyStage(_ id: String) throws {
        var stages = editableStages
        guard let index = stages.firstIndex(where: { $0.id == id }), trimmed(stages[index].text).isEmpty else { return }
        stages.remove(at: index)
        try saveStages(stages)
    }

    public func moveStage(_ id: String, by offset: Int) throws {
        var stages = editableStages
        guard let index = stages.firstIndex(where: { $0.id == id }),
              offset == -1 || offset == 1, stages.indices.contains(index + offset) else { return }
        stages.swapAt(index, index + offset)
        try saveStages(stages)
    }

    public func retryStageEdits() throws {
        if let unsavedStages { try saveStages(unsavedStages) }
    }

    private func saveStages(_ stages: [WorkoutStage]) throws {
        guard let draft, var state = review, unsavedEdits.isEmpty else { throw CaptureError.noDraft }
        cancelParsing()
        let orderedStages = stages.map { stage in
            var stage = stage
            stage.stageKind = stage.resolvedKind
            if stage.partRole == nil { stage.partRole = stage.resolvedKind.defaultRole }
            return stage
        }
        let staged = TrainingContent.fromStages(orderedStages)
        func section(_ part: TrainingPart) -> TrainingSection {
            guard let unit = draft.content[part].defaultWeightUnit else { return staged[part] }
            return staged[part].frozen(defaultUnit: unit)
        }
        let content = TrainingContent(strengthAndSkill: section(.strengthAndSkill), wod: section(.wod),
            conditioning: section(.conditioning), stages: orderedStages)
        for index in state.candidates.indices {
            guard let id = state.candidates[index].stageID else { continue }
            let previous = draft.content.effectiveStages.first { $0.id == id }
            let changed = stages.first { $0.id == id }
            if previous?.text != changed?.text || previous?.isWarmup != changed?.isWarmup {
                state.candidates[index].dismissedByManualEdit = true
                state.candidates[index].resolved = true
            }
        }
        for part in TrainingPart.allCases where content[part].text != draft.content[part].text {
            state.subjects.removeAll { $0.part == part && !content[part].text.contains($0.original) }
            state.movementSuggestions?.removeAll { $0.part == part && !content[part].text.contains($0.original) }
            for index in state.candidates.indices where state.candidates[index].part == part
                && !content[part].text.contains(state.candidates[index].appliedText) {
                state.candidates[index].dismissedByManualEdit = true
                state.candidates[index].resolved = true
            }
        }
        state.reviewed = true
        do {
            try commit(copy(draft, content: content), review: state)
            unsavedStages = nil
        } catch {
            unsavedStages = stages
            throw error
        }
    }

    public func linkMovement(_ movement: MovementID, part: TrainingPart, original: String) throws {
        let customMovements = repository.snapshot().contents.abilities.customMovements
        guard unsavedEdits.isEmpty, unsavedStages == nil, let draft, var review, !original.isEmpty,
              draft.content[part].text.contains(original),
              try MovementCatalog(customMovements: customMovements).movement(id: movement) != nil else { throw CaptureError.noDraft }
        cancelParsing()
        review.movementSuggestions?.removeAll { $0.part == part && $0.original == original }
        review.subjects.removeAll { $0.part == part && $0.original == original && $0.movement == movement }
        review.subjects.append(AdviceSubject(id: UUID().uuidString, part: part, movement: movement, original: original))
        try commit(copy(draft), review: review)
    }
    public func resolve(_ id: UUID, sourceIDs: Set<String>) throws {
        guard unsavedEdits.isEmpty, unsavedStages == nil, let draft, var review,
              let index = review.candidates.firstIndex(where: { $0.id == id }),
              !review.candidates[index].dismissedByManualEdit else { throw CaptureError.unresolvedCandidates }
        var group = review.candidates[index]
        guard !sourceIDs.isEmpty, sourceIDs.isSubset(of: Set(group.sources.map(\.id))) else { throw CaptureError.unresolvedCandidates }
        let chosenText = group.sources.filter { sourceIDs.contains($0.id) }.map(\.text).joined(separator: "\n")
        if let stageID = group.stageID, let line = group.stageLine {
            var stages = draft.content.effectiveStages
            guard let stage = stages.firstIndex(where: { $0.id == stageID }) else { throw CaptureError.unresolvedCandidates }
            var lines = stages[stage].text.components(separatedBy: "\n")
            let previousLines = group.appliedText.components(separatedBy: "\n")
            guard line >= 0, line <= lines.count, previousLines.count <= lines.count - line,
                  Array(lines[line..<(line + previousLines.count)]) == previousLines else {
                throw CaptureError.unresolvedCandidates
            }
            let replacement = chosenText.components(separatedBy: "\n")
            lines.replaceSubrange(line..<(line + previousLines.count), with: replacement)
            stages[stage].updatingText(lines.joined(separator: "\n"))
            if stages[stage].isWarmup { stages[stage].timer = nil }
            group.selectedSourceIDs = sourceIDs
            group.appliedText = chosenText
            group.resolved = true
            review.candidates[index] = group
            for other in review.candidates.indices where review.candidates[other].stageID == stageID {
                if let otherLine = review.candidates[other].stageLine, otherLine > line {
                    review.candidates[other].stageLine = otherLine + replacement.count - previousLines.count
                }
            }
            let content = TrainingContent.fromStages(stages)
            review.subjects.removeAll { $0.part == group.part && !content[group.part].text.contains($0.original) }
            review.movementSuggestions?.removeAll { $0.part == group.part && !content[group.part].text.contains($0.original) }
            try commit(copy(draft, content: content), review: review)
            return
        }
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
        guard let draft, var review, unsavedEdits.isEmpty, unsavedStages == nil else { throw CaptureError.noDraft }
        guard let extra = review.supplementalParsedText[part], !extra.isEmpty else { return }
        let content: TrainingContent
        if let stages = review.supplementalParsedStages?[part] {
            var current = draft.content.effectiveStages
            let insertion = current.firstIndex { !$0.isWarmup && $0.partRole == part } ?? current.endIndex
            if replacing { current.removeAll { !$0.isWarmup && $0.partRole == part } }
            let position = replacing ? insertion : current.lastIndex { !$0.isWarmup && $0.partRole == part }.map { $0 + 1 } ?? current.endIndex
            current.insert(contentsOf: stages, at: position)
            content = .fromStages(current)
        } else {
            let text = replacing ? extra : [draft.content[part].text, extra].filter { !$0.isEmpty }.joined(separator: "\n")
            content = draft.content.replacing(part, with: captureSection(text))
        }
        if replacing {
            review.subjects.removeAll { $0.part == part }
            review.movementSuggestions?.removeAll { $0.part == part }
        }
        review.supplementalParsedText[part] = nil
        review.supplementalParsedStages?[part] = nil
        review.reviewed = true
        try commit(copy(draft, content: content), review: review)
    }

    /// 来源由设备 OCR／用户提供，不能由待校验模型输出反向构造。
    public func parse(sources: [WorkoutSource], fallbackToLocal: Bool = false, onComplete: (@MainActor () -> Void)? = nil) throws {
        try requestParse(sources: sources, fallbackToLocal: fallbackToLocal, organizeOCRStages: fallbackToLocal,
            onComplete: onComplete)
    }

    public func parsePastedText(_ text: String, useAI: Bool, onComplete: (@MainActor () -> Void)? = nil) throws {
        let targetDay = draft.map { $0.scheduledDay ?? $0.enteredOn }
        let stages = CourseStageParser.stages(in: text, targetDay: targetDay)
        guard !stages.isEmpty else { throw CaptureError.emptyContent }
        let sources = stages.flatMap { $0.text.split(separator: "\n").map { CourseStageParser.source(for: String($0)) } }
        if useAI, gateway.isEnabled {
            try requestParse(sources: sources, fallbackToLocal: true, pastedStages: stages, onComplete: onComplete)
        } else {
            try applyLocalReview(content: .fromStages(stages))
            onComplete?()
        }
    }

    func fallbackPastedText(_ text: String) throws {
        let targetDay = draft.map { $0.scheduledDay ?? $0.enteredOn }
        let stages = CourseStageParser.stages(in: text, targetDay: targetDay)
        guard !stages.isEmpty else { throw CaptureError.emptyContent }
        try applyLocalReview(content: .fromStages(stages), fallback: .timeout, code: .netTimeout)
    }

    func parseImages(_ images: [Data], onFailure: @escaping @MainActor (AIGatewayFailure) -> Void,
                     onComplete: @escaping @MainActor () -> Void) throws {
        try requestParse(sources: [], images: images, onImageFailure: onFailure, onComplete: onComplete)
    }

    private func requestParse(sources: [WorkoutSource], images: [Data] = [], fallbackToLocal: Bool = false,
                              pastedStages: [WorkoutStage]? = nil, organizeOCRStages: Bool = false,
                              onImageFailure: (@MainActor (AIGatewayFailure) -> Void)? = nil,
                              onComplete: (@MainActor () -> Void)? = nil) throws {
        guard let draft, review != nil, unsavedEdits.isEmpty, unsavedStages == nil else { throw CaptureError.noDraft }
        cancelParsing(); failure = nil; screen = .parsing
        let token = UUID(); attempt = token
        let receive: @MainActor (Result<WorkoutParseReview, AIGatewayFailure>) -> Void = { [weak self] result in
            guard let self, self.attempt == token, self.draft?.version == draft.version else { return }
            self.attempt = nil; self.requestID = nil
            if case .failure(let error) = result, let onImageFailure {
                onImageFailure(error)
                return
            }
            defer { onComplete?() }
            switch result {
            case .failure(let gatewayError):
                if let pastedStages {
                    do { try self.applyLocalReview(content: .fromStages(pastedStages), fallback: .init(gatewayError), code: gatewayError.diagnosticCode) }
                    catch { self.failure = ParsingProgress.resultSaveFailure }
                } else if fallbackToLocal {
                    do { try self.reviewRecognizedText(sources, fallback: .init(gatewayError), code: gatewayError.diagnosticCode) }
                    catch { self.failure = sources.isEmpty ? gatewayError.message : ParsingProgress.resultSaveFailure }
                } else {
                    self.failure = gatewayError.message
                }
            case .success(var result):
                guard var state = self.review else { return }
                if let pastedStages {
                    result = self.retainingPastedStages(pastedStages, with: result)
                } else if organizeOCRStages {
                    result = self.organizingOCRStages(result, sources: sources)
                }
                let content = self.merge(result, into: &state, startingWith: draft.content)
                state.reviewedUsingVision = images.isEmpty ? nil : true
                do {
                    try self.commit(self.copy(draft, content: content), review: state)
                    self.screen = .review
                } catch { self.failure = ParsingProgress.resultSaveFailure }
            }
        }
        let targetDay = draft.scheduledDay ?? draft.enteredOn
        let id = images.isEmpty ? gateway.parse(sources: sources, targetDay: targetDay, receive: receive)
            : gateway.parseMultimodal(images: images, fallbackSources: sources, targetDay: targetDay, receive: receive)
        if attempt == token { requestID = id }
    }

    private func retainingPastedStages(_ stages: [WorkoutStage], with result: WorkoutParseReview) -> WorkoutParseReview {
        var stages = stages
        // 没有明确阶段标题时，复用已验证的行分类重组。
        if stages.count == 1, let first = stages.first, first.title == TrainingPart.wod.captureTitle, first.timer == nil {
            let parts = Dictionary(uniqueKeysWithValues: TrainingPart.allCases.map { part in
                (part, Set(result.content[part].text.components(separatedBy: "\n")))
            })
            var classified: [WorkoutStage] = []
            for line in first.text.components(separatedBy: "\n") {
                let part = TrainingPart.allCases.first { parts[$0]?.contains(line) == true }
                    ?? classified.last?.partRole ?? .wod
                if let last = classified.indices.last, classified[last].partRole == part {
                    let text = classified[last].text + "\n" + line
                    classified[last].updatingText(text)
                } else {
                    classified.append(WorkoutStage(id: UUID().uuidString, title: part.captureTitle, partRole: part, text: line,
                        timer: StageTimerSpec.infer(from: line)))
                }
            }
            stages = classified
        }
        let content = TrainingContent.fromStages(stages)
        let subjects = result.subjects.filter { content[$0.part].text.contains($0.original) }
        let suggestions = result.movementSuggestions.filter { content[$0.part].text.contains($0.original) }
        return WorkoutParseReview(content: content, candidates: [], subjects: subjects, movementSuggestions: suggestions)
    }

    private func organizingOCRStages(_ result: WorkoutParseReview, sources: [WorkoutSource]) -> WorkoutParseReview {
        let parsed = TrainingPart.allCases.flatMap { part in
            CourseStageParser.stages(in: result.content[part].text, defaultPart: part)
        }
        guard parsed.contains(where: { $0.isWarmup || $0.title.hasPrefix("Part ") }) else { return result }
        let order = sources.map(\.text)
        func position(_ stage: WorkoutStage) -> Int {
            guard let line = stage.text.split(separator: "\n").first else { return Int.max }
            return order.firstIndex(where: { $0.contains(line) }) ?? Int.max
        }
        let stages = parsed.sorted { position($0) < position($1) }
        let content = TrainingContent.fromStages(stages)
        return WorkoutParseReview(content: content, candidates: result.candidates,
            subjects: result.subjects.filter { content[$0.part].text.contains($0.original) },
            movementSuggestions: result.movementSuggestions.filter { content[$0.part].text.contains($0.original) })
    }

    public func reviewLocalText(_ text: String) throws {
        guard let draft, var state = review, unsavedEdits.isEmpty, unsavedStages == nil else { throw CaptureError.noDraft }
        let text = trimmed(text)
        guard !text.isEmpty else { throw CaptureError.emptyContent }
        cancelParsing()
        state.reviewed = true
        if state.supplementing, !draft.content[.wod].text.isEmpty {
            state.supplementalParsedText[.wod] = text
            try commit(copy(draft), review: state)
        } else {
            let text = [draft.content[.wod].text, text].filter { !$0.isEmpty }.joined(separator: "\n")
            try commit(copy(draft, content: draft.content.replacing(.wod, with: captureSection(text))), review: state)
        }
        screen = .review
        failure = nil
    }

    func resumeRecognizedReview(fallback: CaptureParseFallback, code: AIDiagnosticCode?) throws {
        guard let draft, var review else { throw CaptureError.noDraft }
        cancelParsing()
        review.parseFallback = fallback
        review.parseDiagnosticCode = code
        try files.saveReview(review, draft: draft)
        self.review = review
        try resume()
    }

    public func reviewRecognizedText(_ sources: [WorkoutSource], fallback: CaptureParseFallback? = nil,
                                     code: AIDiagnosticCode? = nil) throws {
        let grouped = Dictionary(grouping: sources, by: \.occurrence)
        var occurrences: Set<String> = []
        var selected: [(text: String, alternatives: [WorkoutSource])] = []
        for source in sources where occurrences.insert(source.occurrence).inserted {
            let options = grouped[source.occurrence] ?? [source]
            if Set(options.map(\.text)).count > 1 {
                let preferred = CaptureCandidate(part: .wod, sources: options).appliedText
                selected.append((preferred, options))
            } else {
                selected.append((source.text, []))
            }
        }
        let targetDay = draft.map { $0.scheduledDay ?? $0.enteredOn }
        let sections = CourseStageParser.sections(in: selected.map(\.text), targetDay: targetDay)
        let stages = sections.map(\.stage)
        guard !stages.isEmpty else { throw CaptureError.emptyContent }
        let candidates = sections.flatMap { section in
            let stage = section.stage
            let lines = stage.text.components(separatedBy: "\n")
            return section.sourceIndices.enumerated().compactMap { line, sourceIndex -> CaptureCandidate? in
                let source = selected[sourceIndex]
                guard !source.alternatives.isEmpty, lines[line] == source.text else { return nil }
                return CaptureCandidate(part: stage.partRole ?? .wod, sources: source.alternatives,
                    stageID: stage.id, stageLine: line)
            }
        }
        try applyLocalReview(content: .fromStages(stages), candidates: candidates, fromOCR: true, fallback: fallback, code: code)
    }

    private func applyLocalReview(content: TrainingContent, candidates: [CaptureCandidate] = [],
                                  fromOCR: Bool = false, fallback: CaptureParseFallback? = nil,
                                  code: AIDiagnosticCode? = nil) throws {
        guard let draft, var state = review, unsavedEdits.isEmpty, unsavedStages == nil else { throw CaptureError.noDraft }
        cancelParsing()
        let result = WorkoutParseReview(content: content, candidates: [])
        let merged = merge(result, into: &state, startingWith: draft.content)
        let included = Set(merged.effectiveStages.map(\.id))
        state.candidates += candidates.filter { $0.stageID.map(included.contains) == true }
        state.reviewedUsingLocalOCR = fromOCR ? true : nil
        state.parseFallback = fallback
        state.parseDiagnosticCode = code
        try commit(copy(draft, content: merged), review: state)
        screen = .review
        failure = nil
    }

    private func merge(_ result: WorkoutParseReview, into state: inout CaptureReviewState,
                       startingWith original: TrainingContent) -> TrainingContent {
        let previous = state
        var content = state.supplementing ? original : .emptyCapture
        state.candidates = []
        state.subjects = []
        state.movementSuggestions = []
        state.supplementalParsedText = [:]
        state.supplementalParsedStages = nil
        state.reviewedUsingLocalOCR = nil
        state.reviewedUsingVision = nil
        state.parseFallback = nil
        state.parseDiagnosticCode = nil
        state.reviewed = true
        if let stages = result.content.stages {
            if state.supplementing, let base = state.basePlan {
                let extras = stages.filter { stage in
                    if stage.isWarmup { return !base.content.effectiveStages.contains { $0.isWarmup && $0.text == stage.text } }
                    guard let part = stage.partRole else { return true }
                    return trimmed(base.content[part].text).isEmpty
                }
                content = .fromStages(base.content.effectiveStages + extras)
            } else {
                content = result.content
            }
        }
        for part in TrainingPart.allCases {
            let candidates = result.candidates.filter { $0.part == part }.map { CaptureCandidate(part: part, sources: $0.sources) }
            let parsedText = ([result.content[part].text] + candidates.map(\.appliedText))
                .filter { !$0.isEmpty }.joined(separator: "\n")
            if state.supplementing, let base = state.basePlan, !trimmed(base.content[part].text).isEmpty {
                content = content.replacing(part, with: base.content[part])
                state.subjects += base.subjects.filter { $0.part == part }
                if !trimmed(parsedText).isEmpty && trimmed(parsedText) != trimmed(base.content[part].text) {
                    state.supplementalParsedText[part] = parsedText
                    if let stages = result.content.stages, candidates.isEmpty {
                        if state.supplementalParsedStages == nil { state.supplementalParsedStages = [:] }
                        state.supplementalParsedStages?[part] = stages.filter { !$0.isWarmup && $0.partRole == part }
                    }
                }
            } else {
                let section = captureSection(parsedText)
                if result.content.stages == nil || content[part].text != section.text {
                    content = content.replacing(part, with: section)
                }
                state.candidates += candidates
                state.subjects += result.subjects.filter { $0.part == part }
                state.movementSuggestions?.append(contentsOf: result.movementSuggestions.filter { $0.part == part })
            }
        }
        guard !state.supplementing else { return content }
        let existing = original.effectiveStages
        guard !existing.isEmpty else { return content }
        let unique = content.effectiveStages.filter { incoming in
            !existing.contains { stage in
                trimmed(stage.text) == trimmed(incoming.text) && stage.resolvedKind == incoming.resolvedKind
            }
        }
        let additions = stagesWithUniqueIDs(unique, after: existing)
        state.subjects = previous.subjects + state.subjects.filter { candidate in
            !previous.subjects.contains { $0.part == candidate.part && $0.original == candidate.original && $0.movement == candidate.movement }
        }
        state.movementSuggestions = (previous.movementSuggestions ?? []) + (state.movementSuggestions ?? [])
        let combined = TrainingContent.fromStages(existing + additions)
        state.subjects.removeAll { !combined[$0.part].text.contains($0.original) }
        state.movementSuggestions?.removeAll { !combined[$0.part].text.contains($0.original) }
        if !result.candidates.isEmpty || !previous.candidates.isEmpty {
            state.candidates = previous.candidates + state.candidates
        }
        return combined
    }

    private func stagesWithUniqueIDs(_ stages: [WorkoutStage], after existing: [WorkoutStage]) -> [WorkoutStage] {
        var ids = Set(existing.map(\.id))
        return stages.map { stage in
            if ids.insert(stage.id).inserted { return stage }
            let id = stage.id + "-" + UUID().uuidString
            ids.insert(id)
            var copy = WorkoutStage(id: id, title: stage.title, partRole: stage.partRole,
                text: stage.text, timer: stage.timer, isWarmup: stage.isWarmup, stageKind: stage.stageKind)
            copy.hasManualTimer = stage.hasManualTimer
            return copy
        }
    }

    private func localSubjects(for content: TrainingContent, profile: AbilityProfile,
                               customMovements: [CustomMovementDefinition], preserving subjects: [AdviceSubject]) -> [AdviceSubject] {
        let current = Set(profile.selections.compactMap { selection -> AbilityRecordID? in
            if case .selected(let id) = selection.current { return id }
            return nil
        })
        let known = Set(profile.records.filter { current.contains($0.id) }.map { $0.movement.id })
        guard !known.isEmpty, let catalog = try? MovementCatalog(customMovements: customMovements) else { return subjects }
        var linked = subjects
        for stage in content.effectiveStages where !stage.isWarmup {
            guard let part = stage.partRole else { continue }
            for line in stage.text.split(whereSeparator: \.isNewline).map(String.init) {
                guard content[part].text.contains(line),
                      !linked.contains(where: { $0.part == part && $0.original == line }),
                      let movement = catalog.knownMovement(in: line, among: known) else { continue }
                linked.append(AdviceSubject(id: UUID().uuidString, part: part, movement: movement.id, original: line))
            }
        }
        return linked
    }

    private func mergedSubjects(_ existing: [AdviceSubject], _ additions: [AdviceSubject]) -> [AdviceSubject] {
        var result = existing
        for subject in additions where !result.contains(where: {
            $0.part == subject.part && $0.original == subject.original && $0.movement == subject.movement
        }) {
            result.append(AdviceSubject(id: UUID().uuidString, part: subject.part, movement: subject.movement, original: subject.original))
        }
        return result
    }

    private func captureSection(_ text: String) -> TrainingSection {
        TrainingSection(text: text, unitStatus: TrainingSection.textUnitStatus(text))
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// 只发送当前草稿文字和公开动作目录；保留原分类、正文、单位与手动关联。
    public func associateMovements() throws {
        guard let draft, review != nil, unsavedEdits.isEmpty, unsavedStages == nil else { throw CaptureError.noDraft }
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
        guard unsavedEdits.isEmpty, unsavedStages == nil, let draft, var review else { throw CaptureError.noDraft }
        cancelParsing()
        review.subjects.removeAll { $0.id == id }
        try commit(copy(draft), review: review)
    }

    public func reportRecognitionFailure() {
        cancelParsing(); screen = .parsing; failure = "未能识别图片文字，可重试或手动填写。"
    }
    public func showRecognitionProgress() { cancelParsing(); screen = .parsing; failure = nil }

    @discardableResult public func confirm(today: CalendarDay? = nil) throws -> ConfirmedPlan {
        guard !isTrainingActive() else { throw CaptureError.workoutActive }
        guard let draft, let review else { throw CaptureError.noDraft }
        guard canConfirm else { throw CaptureError.emptyContent }
        let old = pendingPlan
        let target = today ?? draft.enteredOn
        let isQueued = draft.scheduledDay.map { $0.isoDateString > target.isoDateString } ?? false
        guard isQueued || (old?.id == review.basePlan?.id && old?.version == review.basePlan?.version) else {
            throw CaptureError.pendingPlanChanged
        }
        let unit = repository.snapshot().contents.displayPreferences.weightUnit
        let draftContent = draft.content
        let nonemptyStages = draftContent.stages?.filter { !trimmed($0.text).isEmpty }
        var content = TrainingContent(strengthAndSkill: draftContent.strengthAndSkill, wod: draftContent.wod,
            conditioning: draftContent.conditioning, stages: nonemptyStages).freezingWeightUnit(unit)
        if review.supplementing, let old {
            for part in TrainingPart.allCases where draft.content[part] == old.content[part] && !trimmed(old.content[part].text).isEmpty {
                content = content.replacing(part, with: old.content[part])
            }
        }
        let previous = review.editing || review.supplementing ? old : nil
        let archived = Array((draft.images.references + (review.importedImageIDs ?? [])).prefix(WhiteboardThumbnails.limit))
        if let thumbnails {
            do {
                for id in archived { try thumbnails.archive(image(id), id: id) }
            } catch {
                for id in archived { try? thumbnails.remove(id) }
                throw error
            }
        }
        let available = (thumbnails == nil ? [] : archived) + (previous?.whiteboardImages ?? [])
        let imageIDs = Array(available.prefix(WhiteboardThumbnails.limit))
        var saved = false
        defer {
            if !saved, let thumbnails {
                for id in archived { try? thumbnails.remove(id) }
            }
        }
        let abilities = repository.snapshot().contents.abilities
        let customMovements = abilities.customMovements
        let knownIDs = Set(customMovements.map(\.id))
        let previousMovements = (previous?.linkedCustomMovements ?? []).filter { !knownIDs.contains($0.id) }
        let subjects = localSubjects(for: content, profile: abilities,
            customMovements: customMovements + previousMovements, preserving: review.subjects)
        let plan = try ConfirmedPlan(id: !isQueued && (review.editing || review.supplementing) ? old?.id ?? draft.id : draft.id,
            version: PlanVersionID(UUID()), enteredOn: draft.enteredOn, content: content,
            watchSync: .notRequested, recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested),
            subjects: subjects, scheduledDay: isQueued ? draft.scheduledDay : (today ?? draft.scheduledDay ?? previous?.scheduledDay), whiteboardImages: imageIDs,
            boxReference: previous?.boxReference,
            adjustedRecommendations: content == previous?.content ? previous?.adjustedRecommendations : nil,
            customMovements: customMovements + previousMovements,
            parseFallback: review.parseFallback ?? (review.editing ? previous?.parseFallback : nil))
        if isQueued {
            var queue = queuedPlans
            queue.append(plan)
            try savePreparation(draft: nil, pendingPlan: old, queuedPlans: queue)
            saved = true
            cancelParsing()
            self.draft = nil; self.review = nil; failure = nil; confirmedPlan = plan; screen = .completed
            clean(draft.id)
            return plan
        }
        let nextSync = try SyncCoordinator(plan: plan, sessionID: SessionID(UUID()), preparation: transport, planDelivery: planDelivery)
        var retired = repository.snapshot().contents.retiredPlans
        if let old, old.id != plan.id { retired.append(RetiredPlan(id: old.id, version: old.version, reason: .replaced)) }
        try savePreparation(draft: nil, pendingPlan: plan, retiredPlans: retired)
        saved = true
        // 此后正式内容已经保存；清理／网络失败分别报告，不把保存成功退回可重复确认的草稿。
        cancelParsing(); self.draft = nil; self.review = nil; failure = nil; confirmedPlan = plan; sync = nextSync; screen = .completed
        clean(draft.id)
        do {
            confirming = true
            defer { confirming = false }
            try advice.confirm(plan, subjects: subjects)
            if let value = advice.pendingPlan { try nextSync.replacePlan(value) }
            confirming = false
            _ = try nextSync.sendPlan(id: MessageID(UUID()))
            refreshConfirmedEffects()
        } catch {
            failure = "课表已保存，Watch 同步或个人建议可稍后重试。"
        }
        return confirmedPlan ?? plan
    }
    public enum PlateSaveState: Equatable, Sendable {
        case ready, generating, changed, training
    }

    public func plateSaveState(version: PlanVersionID) -> PlateSaveState {
        guard !isTrainingActive() else { return .training }
        guard !confirming, let current = pendingPlan, current.version == version else { return .changed }
        return current.recommendations.generation == .generating ? .generating : .ready
    }

    public func setCoursePlates(_ items: [StagePlates], version: PlanVersionID) throws {
        let status = plateSaveState(version: version)
        guard status != .training else { throw CaptureError.workoutActive }
        guard status == .ready, let current = pendingPlan else { throw CaptureError.pendingPlanChanged }
        let updated = try current.replacingPlates(items)
        let next = try SyncCoordinator(plan: updated, sessionID: SessionID(UUID()), preparation: transport, planDelivery: planDelivery)
        try savePreparation(draft: draft, pendingPlan: updated)
        sync = next
        confirmedPlan = updated
        recommendationsSync = next.recommendationsSync
        advice.restore(updated, subjects: updated.subjects)
        do {
            _ = try next.sendPlan(id: MessageID(UUID()))
            refreshConfirmedEffects()
        } catch { failure = "配重已保存，请稍后重试同步到 Watch。" }
    }

    public func setSessionCue(_ text: String, for part: TrainingPart, version: PlanVersionID) throws {
        guard let plan = pendingPlan, plan.version == version else { throw CaptureError.pendingPlanChanged }
        try saveSessionCues(plan.withSessionCue(text, for: part))
    }

    public func setSessionScaling(_ cues: [TrainingPart: String], version: PlanVersionID) throws {
        guard let plan = pendingPlan, plan.version == version else { throw CaptureError.pendingPlanChanged }
        try saveSessionCues(plan.withSessionScaling(cues))
    }

    private func saveSessionCues(_ updated: ConfirmedPlan) throws {
        guard !isTrainingActive() else { throw CaptureError.workoutActive }
        try savePreparation(draft: draft, pendingPlan: updated)
        advice.applySavedSessionCue(updated)
        confirmedPlan = updated
        refreshConfirmedEffects()
    }

    /// 组合根在 T09/T06 回调完成后调用。仍校验仓储中的身份版本，旧回调不能覆盖另一份内容。
    public func refreshConfirmedEffects() {
        guard !confirming, let sync, let current = pendingPlan, current.id == sync.plan.id, current.version == sync.plan.version,
              advice.pendingPlan?.version == current.version else { return }
        do {
            if let value = advice.pendingPlan, value.watchRecommendations != sync.plan.recommendations {
                _ = try sync.updateRecommendations(value.watchRecommendations, id: MessageID(UUID()))
            }
            recommendationsSync = sync.recommendationsSync
            try advice.updateWatchSync(sync.plan.watchSync, planID: current.id, version: current.version)
            guard let value = advice.pendingPlan else { return }
            try savePreparation(draft: draft, pendingPlan: value)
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
        guard let current = pendingPlan, current.id == snapshot.planID, current.version == snapshot.planVersion else {
            if let queued = queuedPlan(id: snapshot.planID), queued.version == snapshot.planVersion {
                guard queued.content == snapshot.content, queued.enteredOn == snapshot.enteredOn else { throw SyncError.identityMismatch }
                let data = repository.snapshot().contents
                let retired = data.retiredPlans + [RetiredPlan(id: queued.id, version: queued.version, reason: .used)]
                try savePreparation(draft: draft, pendingPlan: pendingPlan, retiredPlans: retired,
                    queuedPlans: data.preparation.queuedPlans.filter { $0.id != queued.id })
                objectWillChange.send()
            }
            return
        }
        guard current.content == snapshot.content, current.enteredOn == snapshot.enteredOn else { throw SyncError.identityMismatch }
        if advice.pendingPlan != nil { try advice.trainingDidStart(snapshot) }
        sync = nil; confirmedPlan = nil
        var retired = repository.snapshot().contents.retiredPlans
        if !retired.contains(where: { $0.id == current.id && $0.version == current.version && $0.reason == .used }) {
            retired.append(RetiredPlan(id: current.id, version: current.version, reason: .used))
        }
        do {
            try savePreparation(draft: draft, pendingPlan: nil, retiredPlans: retired)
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
            content: content ?? value.content, images: images ?? value.images, scheduledDay: value.scheduledDay)
    }
    private func commit(_ value: TrainingDraft, review: CaptureReviewState) throws {
        try files.saveReview(review, draft: value)
        try savePreparation(draft: value, pendingPlan: pendingPlan)
        draft = value; self.review = review
    }

    private func savePreparation(draft: TrainingDraft?, pendingPlan: ConfirmedPlan?,
                                 retiredPlans: [RetiredPlan]? = nil, queuedPlans: [ConfirmedPlan]? = nil) throws {
        let data = repository.snapshot().contents
        try repository.savePreparation(TrainingPreparation(draft: draft, pendingPlan: pendingPlan,
            queuedPlans: queuedPlans ?? data.preparation.queuedPlans), retiredPlans: retiredPlans ?? data.retiredPlans)
    }
}
