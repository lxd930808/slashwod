import Foundation

public enum TrainingPart: String, Codable, CaseIterable, Sendable {
    case strengthAndSkill, wod, conditioning
}

public enum StageTimerKind: String, Codable, Sendable {
    case free, amrap, forTime, emom, tabata, restCountdown
}

public enum StageTimerSpec: Codable, Equatable, Sendable {
    case free
    case amrap(minutes: Int)
    case forTime(capMinutes: Int?)
    case emom(everySeconds: Int, rounds: Int)
    case tabata(workSeconds: Int, restSeconds: Int, rounds: Int)
    case restCountdown(seconds: Int)

    public var kind: StageTimerKind {
        switch self {
        case .free: .free
        case .amrap: .amrap
        case .forTime: .forTime
        case .emom: .emom
        case .tabata: .tabata
        case .restCountdown: .restCountdown
        }
    }

    public static func infer(from text: String) -> StageTimerSpec? {
        let text = text.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        // 优先采用白板上第一个能完整识别的赛制行，避免把下一行的动作次数当作时长。
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let minuteUnit = #"(?:minutes?\b|mins?\b|m\b|['’′]|分钟|分|:00\b)"#
        let capPattern = #"(?:\bcap\b|(?:时间上限|时限|关门(?:时间)?))\s*[:：]?\s*([0-9]+)(?::([0-9]{2})|\s*(?:分钟|分|mins?\b|minutes?\b))?(?![\w:.])"#
        for (index, line) in lines.enumerated() {
            if let match = captures(#"(?<![\w.-])(?<![0-9]:)([0-9]+)\s*"# + minuteUnit + #"\s*(?:amrap\b|循环|最多轮数|尽可能多轮)"#, in: line)
                ?? captures(#"\bamrap\b\s*:?\s*([0-9]+)(?:\s*"# + minuteUnit + #"|(?![\w.:]))"#, in: line),
               let minutes = Int(match[0]), minutes > 0 {
                return .amrap(minutes: minutes)
            }
            if let match = captures(#"\b(?:(emom)|e([0-9]+)mom)\s*(?:[x×:]\s*)?([0-9]+)(?![\w.])"#, in: line),
               let minutes = match[0].isEmpty ? Int(match[1]) : 1,
               let rounds = Int(match[2]), minutes > 0, minutes <= Int.max / 60, rounds > 0 {
                return .emom(everySeconds: minutes * 60, rounds: rounds)
            }
            if let match = captures(#"每\s*([0-9]+)\s*分钟\s*(?:做|完成)?\s*1\s*组\s*[x×*]\s*([0-9]+)\s*[轮组]"#, in: line),
               let minutes = Int(match[0]), let rounds = Int(match[1]),
               minutes > 0, minutes <= Int.max / 60, rounds > 0 {
                return .emom(everySeconds: minutes * 60, rounds: rounds)
            }
            if let match = captures(#"每\s*([0-9]+)?\s*分钟\s*(?:[,，]\s*共|[x×*]|共)\s*([0-9]+)\s*(?:分钟|分|轮|组)?(?![0-9.])"#, in: line),
               let rounds = Int(match[1]), rounds > 0 {
                let minutes = match[0].isEmpty ? 1 : (Int(match[0]) ?? 0)
                if minutes > 0, minutes <= Int.max / 60 {
                    let isExplicitRounds = line.range(of: #"每\s*[0-9]*\s*分钟\s*[x×*]"#, options: .regularExpression) != nil
                        || line.range(of: #"[0-9]+\s*[轮组]"#, options: .regularExpression) != nil
                    let effectiveRounds = isExplicitRounds ? rounds : (rounds % minutes == 0 ? rounds / minutes : 0)
                    if effectiveRounds > 0 {
                        return .emom(everySeconds: minutes * 60, rounds: effectiveRounds)
                    }
                }
            }
            if let match = captures(#"\bevery\s+([0-9]+):([0-5][0-9])\s*[x×]\s*([0-9]+)\b"#, in: line),
               let minutes = Int(match[0]), let seconds = Int(match[1]), let rounds = Int(match[2]),
               minutes <= (Int.max - seconds) / 60, minutes + seconds > 0, rounds > 0 {
                return .emom(everySeconds: minutes * 60 + seconds, rounds: rounds)
            }
            if captures(#"\bfor\s+time\b|计时(?:完成|赛)"#, in: line) != nil {
                let cap = captures(capPattern, in: line)
                    ?? (index + 1 < lines.count ? captures(#"^\s*(?:time\s+)?"# + capPattern, in: lines[index + 1]) : nil)
                // 赛制只支持整分钟。非整分钟的关门时间保留在白板原文中。
                let minutes = cap.flatMap { $0[1].isEmpty || $0[1] == "00" ? Int($0[0]) : nil }
                return .forTime(capMinutes: minutes.flatMap { $0 > 0 ? $0 : nil })
            }
            if captures(#"\btabata\b"#, in: line) != nil {
                return .tabata(workSeconds: 20, restSeconds: 10, rounds: 8)
            }
        }
        return nil
    }

    private static func captures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}

public enum WorkoutStageKind: String, Codable, CaseIterable, Sendable {
    case warmup, strengthAndSkill, wod, cooldown, custom

    public var title: String {
        switch self {
        case .warmup: "热身"
        case .strengthAndSkill: "力量/技巧"
        case .wod: "WOD"
        case .cooldown: "放松"
        case .custom: "自定义分段"
        }
    }

    public var isReferenceByDefault: Bool { self == .warmup || self == .cooldown }

    public var defaultRole: TrainingPart {
        switch self {
        case .strengthAndSkill: .strengthAndSkill
        case .wod: .wod
        case .warmup, .cooldown, .custom: .conditioning
        }
    }

    static func referenceKind(in title: String) -> Self? {
        let title = title.lowercased()
        if title.range(of: #"放松|拉伸收尾|cool[ -]?down"#, options: .regularExpression) != nil { return .cooldown }
        if title.range(of: #"热身|warm[ -]?up"#, options: .regularExpression) != nil { return .warmup }
        return nil
    }
}

public struct WorkoutStage: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var title: String
    public var partRole: TrainingPart?
    public var text: String
    public var timer: StageTimerSpec?
    /// Legacy storage flag shared by all reference-only stages.
    public var isWarmup: Bool
    public var stageKind: WorkoutStageKind?
    public var hasManualTimer: Bool?

    public var resolvedKind: WorkoutStageKind {
        stageKind ?? (isWarmup ? .warmup : Self.kind(for: partRole))
    }

    static func kind(for role: TrainingPart?) -> WorkoutStageKind {
        switch role {
        case .strengthAndSkill: .strengthAndSkill
        case .wod: .wod
        case .conditioning, nil: .custom
        }
    }

    public init(id: String, title: String, partRole: TrainingPart? = nil, text: String,
                timer: StageTimerSpec? = nil, isWarmup: Bool = false, stageKind: WorkoutStageKind? = nil) {
        self.id = id
        self.title = title
        self.partRole = partRole
        self.text = text
        self.timer = timer
        self.isWarmup = isWarmup
        self.stageKind = stageKind
    }
}
/// 自由文本可以包含多种明确单位，不为整个部分推断单一单位。
public enum CourseUnitStatus: String, Codable, Sendable {
    case notApplicable, explicitInText, unspecified
}
public struct TrainingSection: Codable, Equatable, Sendable {
    public let text: String
    public let unitStatus: CourseUnitStatus
    /// nil 表示旧数据未记录确认时偏好，不能用当前设置追溯解释。
    public let defaultWeightUnit: WeightUnit?
    public var needsUnitClarification: Bool { defaultWeightUnit == nil && unitStatus == .unspecified }

    public init(text: String, unitStatus: CourseUnitStatus, defaultWeightUnit: WeightUnit? = nil) {
        self.text = text
        self.unitStatus = unitStatus
        self.defaultWeightUnit = defaultWeightUnit
    }
    /// 只匹配数字紧邻的重量单位；段落中的其他单位不传播到无单位数字。
    public static func explicitWeightUnit(in value: String) -> WeightUnit? {
        let pattern = #"(?i)[0-9０-９]+(?:[.．][0-9０-９]+)?\s*(kg|kgs|公斤|千克|lb|lbs|磅)(?![a-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        return ["lb", "lbs", "磅"].contains(value[range].lowercased()) ? .lb : .kg
    }
    /// 调用方传入单个重量操作数，不能传整段来为其他数字传播单位。
    public func weightUnit(forWeightText value: String) -> WeightUnit? {
        Self.explicitWeightUnit(in: value) ?? defaultWeightUnit
    }
    /// 新课表的默认单位已在核对页说明，各端不再逐段提示；只有旧数据保留“单位未明确”。
    public var weightUnitNote: String? { needsUnitClarification ? "单位未明确" : nil }
    public static func textUnitStatus(_ text: String) -> CourseUnitStatus {
        explicitWeightUnit(in: text) == nil ? .notApplicable : .explicitInText
    }
    public func frozen(defaultUnit: WeightUnit) -> TrainingSection {
        TrainingSection(text: text, unitStatus: Self.textUnitStatus(text), defaultWeightUnit: defaultUnit)
    }
}

public struct TrainingContent: Codable, Equatable, Sendable {
    public let strengthAndSkill: TrainingSection
    public let wod: TrainingSection
    public let conditioning: TrainingSection
    public let stages: [WorkoutStage]?

    public init(strengthAndSkill: TrainingSection, wod: TrainingSection, conditioning: TrainingSection) {
        self.init(strengthAndSkill: strengthAndSkill, wod: wod, conditioning: conditioning, stages: nil)
    }

    public init(strengthAndSkill: TrainingSection, wod: TrainingSection, conditioning: TrainingSection,
                stages: [WorkoutStage]? = nil) {
        self.strengthAndSkill = strengthAndSkill
        self.wod = wod
        self.conditioning = conditioning
        self.stages = stages
    }

    public static func fromStages(_ stages: [WorkoutStage], defaultWeightUnit: WeightUnit? = nil) -> TrainingContent {
        func section(for part: TrainingPart) -> TrainingSection {
            let text = stages.filter { !$0.isWarmup && $0.partRole == part }
                .map(\.text).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
            return TrainingSection(text: text, unitStatus: TrainingSection.textUnitStatus(text), defaultWeightUnit: defaultWeightUnit)
        }
        return TrainingContent(strengthAndSkill: section(for: .strengthAndSkill), wod: section(for: .wod),
            conditioning: section(for: .conditioning), stages: stages)
    }

    public var effectiveStages: [WorkoutStage] {
        if let stages, !stages.isEmpty { return stages }
        return TrainingPart.allCases.compactMap { part in
            let text = self[part].text
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return WorkoutStage(id: part.rawValue, title: part.captureTitle, partRole: part, text: text,
                timer: StageTimerSpec.infer(from: text))
        }
    }

    func replacing(_ part: TrainingPart, with section: TrainingSection) -> TrainingContent {
        TrainingContent(strengthAndSkill: part == .strengthAndSkill ? section : strengthAndSkill,
            wod: part == .wod ? section : wod, conditioning: part == .conditioning ? section : conditioning,
            stages: updatingStages(for: part, with: section.text))
    }

    private func updatingStages(for part: TrainingPart, with text: String) -> [WorkoutStage]? {
        guard var stages, !stages.isEmpty, text != self[part].text else { return self.stages }
        let indices = stages.indices.filter { !stages[$0].isWarmup && stages[$0].partRole == part }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for index in indices.reversed() { stages.remove(at: index) }
            return stages
        }
        func newStage(_ text: String) -> WorkoutStage {
            WorkoutStage(id: UUID().uuidString, title: part.captureTitle, partRole: part, text: text,
                timer: StageTimerSpec.infer(from: text))
        }
        guard let first = indices.first, let last = indices.last else { return stages + [newStage(text)] }
        let previousText = self[part].text
        if !previousText.isEmpty, text.hasPrefix(previousText + "\n") {
            let appendedText = text.dropFirst(previousText.count).trimmingCharacters(in: .newlines)
            if !appendedText.isEmpty { stages.insert(newStage(appendedText), at: last + 1) }
            return stages
        }
        // 旧三栏使用空行分隔多个阶段。边界仍明确时逐段修改，否则把这栏视为一次整体替换。
        let blocks = text.components(separatedBy: "\n\n")
        if blocks.count == indices.count, blocks.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            for (index, block) in zip(indices, blocks) { stages[index].updatingText(block) }
        } else {
            stages[first].updatingText(text)
            for index in indices.dropFirst().reversed() { stages.remove(at: index) }
        }
        return stages
    }
    public func freezingWeightUnit(_ unit: WeightUnit) -> TrainingContent {
        TrainingContent(strengthAndSkill: strengthAndSkill.frozen(defaultUnit: unit),
            wod: wod.frozen(defaultUnit: unit), conditioning: conditioning.frozen(defaultUnit: unit), stages: stages)
    }
    public func normalizingUnitStatus() -> TrainingContent {
        func section(_ value: TrainingSection) -> TrainingSection {
            TrainingSection(text: value.text, unitStatus: TrainingSection.textUnitStatus(value.text))
        }
        return TrainingContent(strengthAndSkill: section(strengthAndSkill), wod: section(wod),
            conditioning: section(conditioning), stages: stages)
    }
    public subscript(part: TrainingPart) -> TrainingSection {
        switch part {
        case .strengthAndSkill: strengthAndSkill
        case .wod: wod
        case .conditioning: conditioning
        }
    }
}

extension WorkoutStage {
    mutating func updatingText(_ newText: String) {
        if hasManualTimer != true && (timer == StageTimerSpec.infer(from: text) || timer == nil) {
            timer = StageTimerSpec.infer(from: newText)
        }
        text = newText
    }
}

public struct SelectedImages: Codable, Equatable, Sendable {
    public static let maxCount = 12
    public let references: [ImageID]

    public init(references: [ImageID]) throws {
        guard references.count <= Self.maxCount else { throw ContractError.invalidValue("at most 12 images") }
        self.references = references
    }

    private enum CodingKeys: String, CodingKey { case references }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            references: c.decode([ImageID].self, forKey: .references)
        )
    }
}

public enum ConfirmationStatus: String, Codable, Sendable { case draft, confirmed }
public enum PlanSyncStatus: Codable, Equatable, Sendable {
    case notRequested
    case awaitingAcknowledgement(MessageID)
    case backgroundPending(MessageID)
    case acknowledged(version: PlanVersionID)
    case failed(OperationFailure)
}
public struct TrainingDraft: Codable, Equatable, Sendable {
    public let id: PlanID
    public let version: PlanVersionID
    public let enteredOn: CalendarDay
    public let content: TrainingContent
    public let images: SelectedImages
    public let scheduledDay: CalendarDay?

    public init(id: PlanID, version: PlanVersionID, enteredOn: CalendarDay, content: TrainingContent, images: SelectedImages,
                scheduledDay: CalendarDay? = nil) {
        self.id = id
        self.version = version
        self.enteredOn = enteredOn
        self.content = content
        self.images = images
        self.scheduledDay = scheduledDay
    }
    public var confirmation: ConfirmationStatus { .draft }
}

public struct BoxPlanReference: Codable, Equatable, Sendable {
    public let boxID: String
    public let boxName: String
    public let trackName: String
    public let versionNumber: Int
    public let shareCode: String?
    public let revisionNote: String?

    public init(boxID: String, boxName: String, trackName: String, versionNumber: Int,
                shareCode: String? = nil, revisionNote: String? = nil) {
        self.boxID = boxID
        self.boxName = boxName
        self.trackName = trackName
        self.versionNumber = versionNumber
        self.shareCode = shareCode
        self.revisionNote = revisionNote
    }
}

public struct ConfirmedPlan: Codable, Equatable, Sendable {
    public let id: PlanID
    public let version: PlanVersionID
    public let enteredOn: CalendarDay
    public let content: TrainingContent
    public let watchSync: PlanSyncStatus
    public let recommendations: RecommendationSet
    public let subjects: [AdviceSubject]
    public let scheduledDay: CalendarDay?
    public let whiteboardImages: [ImageID]
    public let parseFallback: CaptureParseFallback?
    public let boxReference: BoxPlanReference?
    public let adjustedRecommendations: RecommendationSet?
    public let coursePlates: [StagePlates]?
    public let sessionCues: [TrainingPart: String]?
    public let scalingCues: [TrainingPart: String]?
    public let isFreeWorkout: Bool
    /// 只冻结已关联的自建动作，使跨设备和备份解码能复用同一校验。
    let linkedCustomMovements: [CustomMovementDefinition]?

    public init(id: PlanID, version: PlanVersionID, enteredOn: CalendarDay, content: TrainingContent,
                watchSync: PlanSyncStatus, recommendations: RecommendationSet, subjects: [AdviceSubject] = [],
                scheduledDay: CalendarDay? = nil, whiteboardImages: [ImageID] = [], boxReference: BoxPlanReference? = nil,
                adjustedRecommendations: RecommendationSet? = nil, sessionCues: [TrainingPart: String]? = nil,
                scalingCues: [TrainingPart: String]? = nil, customMovements: [CustomMovementDefinition] = [],
                parseFallback: CaptureParseFallback? = nil, isFreeWorkout: Bool = false, coursePlates: [StagePlates]? = nil) throws {
        if case .acknowledged(let acknowledgedVersion) = watchSync, acknowledgedVersion != version {
            throw ContractError.invalidValue("acknowledgement belongs to another plan version")
        }
        self.id = id
        self.version = version
        self.enteredOn = enteredOn
        self.content = content
        self.watchSync = watchSync
        self.recommendations = recommendations
        guard Set(subjects.map(\.id)).count == subjects.count,
              subjects.allSatisfy({ !$0.id.isEmpty && !$0.original.isEmpty && content[$0.part].text.contains($0.original) }) else {
            throw ContractError.invalidValue("invalid confirmed movement links")
        }
        let subjectMovements = Set(subjects.map(\.movement))
        let linkedCustomMovements = customMovements.filter { subjectMovements.contains($0.id) }
        if !subjects.isEmpty {
            let catalog = try MovementCatalog(customMovements: linkedCustomMovements)
            guard subjects.allSatisfy({ catalog.movement(id: $0.movement) != nil }) else {
                throw ContractError.invalidValue("unknown confirmed movement")
            }
        }
        self.subjects = subjects
        self.scheduledDay = scheduledDay
        self.whiteboardImages = whiteboardImages
        self.parseFallback = parseFallback
        self.boxReference = boxReference
        self.adjustedRecommendations = adjustedRecommendations
        let items = coursePlates ?? []
        guard Set(items.map(\.stageID)).count == items.count, items.allSatisfy({ item in
            content.effectiveStages.contains { item.matches($0) }
        }) else { throw ContractError.invalidValue("invalid stage plates") }
        self.coursePlates = items.isEmpty ? nil : items
        self.sessionCues = sessionCues
        self.scalingCues = scalingCues
        self.isFreeWorkout = isFreeWorkout
        self.linkedCustomMovements = linkedCustomMovements.isEmpty ? nil : linkedCustomMovements
    }
    private enum CodingKeys: String, CodingKey {
        case id, version, enteredOn, content, watchSync, recommendations, subjects
        case coursePlates, scheduledDay, whiteboardImages, boxReference, adjustedRecommendations, sessionCues, scalingCues, linkedCustomMovements, parseFallback, isFreeWorkout
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(PlanID.self, forKey: .id),
                      version: c.decode(PlanVersionID.self, forKey: .version),
                      enteredOn: c.decode(CalendarDay.self, forKey: .enteredOn),
                      content: c.decode(TrainingContent.self, forKey: .content),
                      watchSync: c.decode(PlanSyncStatus.self, forKey: .watchSync),
                      recommendations: c.decode(RecommendationSet.self, forKey: .recommendations),
                      subjects: c.decodeIfPresent([AdviceSubject].self, forKey: .subjects) ?? [],
                      scheduledDay: c.decodeIfPresent(CalendarDay.self, forKey: .scheduledDay),
                      whiteboardImages: c.decodeIfPresent([ImageID].self, forKey: .whiteboardImages) ?? [],
                      boxReference: c.decodeIfPresent(BoxPlanReference.self, forKey: .boxReference),
                      adjustedRecommendations: c.decodeIfPresent(RecommendationSet.self, forKey: .adjustedRecommendations),
                      sessionCues: c.decodeIfPresent([TrainingPart: String].self, forKey: .sessionCues),
                      scalingCues: c.decodeIfPresent([TrainingPart: String].self, forKey: .scalingCues),
                      customMovements: c.decodeIfPresent([CustomMovementDefinition].self, forKey: .linkedCustomMovements) ?? [],
                      parseFallback: c.decodeIfPresent(CaptureParseFallback.self, forKey: .parseFallback),
                      isFreeWorkout: c.decodeIfPresent(Bool.self, forKey: .isFreeWorkout) ?? false,
                      coursePlates: c.decodeIfPresent([StagePlates].self, forKey: .coursePlates))
    }
    public static func freeWorkout(on day: CalendarDay, id: PlanID = PlanID(UUID()),
                                   version: PlanVersionID = PlanVersionID(UUID()), mirrored: Bool = false) throws -> ConfirmedPlan {
        let first = WorkoutStage(id: "1", title: "Segment 1", partRole: .conditioning, text: "自由训练", timer: .free)
        return try ConfirmedPlan(id: id, version: version, enteredOn: day,
            content: .fromStages([first]), watchSync: mirrored ? .acknowledged(version: version) : .notRequested,
            recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .notRequested),
            isFreeWorkout: true)
    }
    public var confirmation: ConfirmationStatus { .confirmed }
    public var effectiveScheduledDay: CalendarDay { scheduledDay ?? enteredOn }

    func withSessionCue(_ text: String, for part: TrainingPart) throws -> ConfirmedPlan {
        var cues = sessionCues ?? [:]
        cues[part] = text
        return try updatingSessionCues(cues, scalingCues: scalingCues)
    }

    func withSessionScaling(_ cues: [TrainingPart: String]) throws -> ConfirmedPlan {
        try updatingSessionCues(sessionCues, scalingCues: cues)
    }

    public func replacingPlates(_ items: [StagePlates]) throws -> ConfirmedPlan {
        try ConfirmedPlan(id: id, version: PlanVersionID(UUID()), enteredOn: enteredOn, content: content,
            watchSync: .notRequested, recommendations: recommendations, subjects: subjects, scheduledDay: scheduledDay,
            whiteboardImages: whiteboardImages, boxReference: boxReference, adjustedRecommendations: adjustedRecommendations,
            sessionCues: sessionCues, scalingCues: scalingCues, customMovements: linkedCustomMovements ?? [],
            parseFallback: parseFallback, isFreeWorkout: isFreeWorkout, coursePlates: items)
    }

    private func updatingSessionCues(_ cues: [TrainingPart: String]?, scalingCues: [TrainingPart: String]?) throws -> ConfirmedPlan {
        try ConfirmedPlan(id: id, version: version, enteredOn: enteredOn, content: content,
            watchSync: watchSync, recommendations: recommendations, subjects: subjects, scheduledDay: scheduledDay,
            whiteboardImages: whiteboardImages, boxReference: boxReference, adjustedRecommendations: adjustedRecommendations,
            sessionCues: cues, scalingCues: scalingCues, customMovements: linkedCustomMovements ?? [], parseFallback: parseFallback,
            isFreeWorkout: isFreeWorkout, coursePlates: coursePlates)
    }

    public var sessionScaling: WorkoutScaling? {
        scalingCues?.isEmpty == false ? .scaled : nil
    }

    public func sessionCue(for part: TrainingPart) -> String? {
        let cues = [sessionCues?[part], scalingCues?[part]].compactMap { $0 }
        return cues.isEmpty ? nil : cues.joined(separator: "\n")
    }

    var watchRecommendations: RecommendationSet {
        guard sessionCues?.isEmpty == false || scalingCues?.isEmpty == false else { return recommendations }
        // 临场提示作为文字附在现有建议之前，训练依据与历史能力档案继续保留。
        func text(_ part: TrainingPart) -> String? {
            guard let cue = sessionCue(for: part) else { return recommendations.partTexts?[part] }
            return [cue, recommendations.partTexts?[part] ?? recommendations.introduction].compactMap { $0 }.joined(separator: "\n")
        }
        return RecommendationSet(items: recommendations.items, insufficient: recommendations.insufficient,
            freshness: recommendations.freshness, generation: recommendations.generation, introduction: recommendations.introduction,
            partTexts: .init(strengthAndSkill: text(.strengthAndSkill), wod: text(.wod), conditioning: text(.conditioning)))
    }

    public func cloudSyncCopy() throws -> ConfirmedPlan {
        try ConfirmedPlan(id: id, version: version, enteredOn: enteredOn, content: content,
            watchSync: .notRequested, recommendations: .personalDataOmitted, subjects: subjects,
            scheduledDay: scheduledDay, whiteboardImages: whiteboardImages, boxReference: boxReference,
            sessionCues: sessionCues, scalingCues: scalingCues, customMovements: linkedCustomMovements ?? [],
            parseFallback: parseFallback, isFreeWorkout: isFreeWorkout)
    }

    func withSyncStatus(_ status: PlanSyncStatus, recommendations: RecommendationSet? = nil) throws -> ConfirmedPlan {
        try ConfirmedPlan(id: id, version: version, enteredOn: enteredOn, content: content,
            watchSync: status, recommendations: recommendations ?? self.recommendations, subjects: subjects,
            scheduledDay: scheduledDay, whiteboardImages: whiteboardImages, boxReference: boxReference,
            adjustedRecommendations: adjustedRecommendations, sessionCues: sessionCues,
            scalingCues: scalingCues, customMovements: linkedCustomMovements ?? [], parseFallback: parseFallback,
            isFreeWorkout: isFreeWorkout, coursePlates: coursePlates)
    }
}

public struct TrainingPreparation: Codable, Equatable, Sendable {
    public let draft: TrainingDraft?
    public let pendingPlan: ConfirmedPlan?
    public let queuedPlans: [ConfirmedPlan]

    public init(draft: TrainingDraft?, pendingPlan: ConfirmedPlan?, queuedPlans: [ConfirmedPlan] = []) {
        self.draft = draft
        self.pendingPlan = pendingPlan
        self.queuedPlans = queuedPlans
    }

    private enum CodingKeys: String, CodingKey { case draft, pendingPlan, queuedPlans }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(draft: try c.decodeIfPresent(TrainingDraft.self, forKey: .draft),
            pendingPlan: try c.decodeIfPresent(ConfirmedPlan.self, forKey: .pendingPlan),
            queuedPlans: try c.decodeIfPresent([ConfirmedPlan].self, forKey: .queuedPlans) ?? [])
    }

    /// 切换到指定日期，保留其他未使用课表，便于之后切回。
    public func selectingPlan(for day: CalendarDay) -> TrainingPreparation {
        if pendingPlan?.effectiveScheduledDay == day { return self }
        var queue = queuedPlans
        let selected = queue.firstIndex { $0.effectiveScheduledDay == day }.map { queue.remove(at: $0) }
        if let pendingPlan { queue.append(pendingPlan) }
        return TrainingPreparation(draft: draft, pendingPlan: selected, queuedPlans: queue)
    }
}

/// 独立于待练槽持久保存，防止旧备份恢复已使用的课表。
public enum RetiredPlanReason: String, Codable, Sendable { case used, replaced, deleted }
public struct RetiredPlan: Codable, Equatable, Sendable {
    public let id: PlanID
    public let version: PlanVersionID
    public let reason: RetiredPlanReason

    public init(id: PlanID, version: PlanVersionID, reason: RetiredPlanReason) {
        self.id = id
        self.version = version
        self.reason = reason
    }
}

