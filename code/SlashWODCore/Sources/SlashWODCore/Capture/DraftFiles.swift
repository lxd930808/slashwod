import Foundation

/// T11 私有恢复资料；不扩展 T02 契约，不进入备份／同步／训练历史。
public struct CaptureReviewState: Codable, Equatable, Sendable {
    public var candidates: [CaptureCandidate] = []
    public var subjects: [AdviceSubject] = []
    public var movementSuggestions: [MovementSuggestion]? = nil
    public var basePlan: ConfirmedPlan?
    public var editing = false
    public var supplementing = false
    public var supplementalParsedStages: [TrainingPart: [WorkoutStage]]?
    public var supplementalParsedText: [TrainingPart: String] = [:]
    var importedImageIDs: [ImageID]?
    public var recognizedSources: [WorkoutSource]?
    public var reviewedUsingLocalOCR: Bool?
    public var parseFallback: CaptureParseFallback?
    public var parseDiagnosticCode: AIDiagnosticCode?
    public var reviewedUsingVision: Bool?
    public var reviewed = false
    public init(basePlan: ConfirmedPlan?, editing: Bool = false, supplementing: Bool = false) {
        self.basePlan = basePlan
        self.editing = editing
        self.supplementing = supplementing
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        candidates = try values.decode([CaptureCandidate].self, forKey: .candidates)
        subjects = try values.decode([AdviceSubject].self, forKey: .subjects)
        movementSuggestions = try values.decodeIfPresent([MovementSuggestion].self, forKey: .movementSuggestions)
        basePlan = try values.decodeIfPresent(ConfirmedPlan.self, forKey: .basePlan)
        editing = try values.decode(Bool.self, forKey: .editing)
        reviewed = try values.decode(Bool.self, forKey: .reviewed)
        supplementing = try values.decodeIfPresent(Bool.self, forKey: .supplementing) ?? false
        supplementalParsedStages = try values.decodeIfPresent([TrainingPart: [WorkoutStage]].self, forKey: .supplementalParsedStages)
        supplementalParsedText = try values.decodeIfPresent([TrainingPart: String].self, forKey: .supplementalParsedText) ?? [:]
        importedImageIDs = try values.decodeIfPresent([ImageID].self, forKey: .importedImageIDs)
        recognizedSources = try values.decodeIfPresent([WorkoutSource].self, forKey: .recognizedSources)
        parseFallback = try values.decodeIfPresent(CaptureParseFallback.self, forKey: .parseFallback)
        parseDiagnosticCode = try values.decodeIfPresent(AIDiagnosticCode.self, forKey: .parseDiagnosticCode)
        reviewedUsingVision = try values.decodeIfPresent(Bool.self, forKey: .reviewedUsingVision)
        reviewedUsingLocalOCR = try values.decodeIfPresent(Bool.self, forKey: .reviewedUsingLocalOCR)
    }
}
public enum CaptureParseFallback: String, Codable, Sendable {
    case offline, timeout, unavailable

    init(_ error: AIGatewayFailure) {
        switch error {
        case .offline: self = .offline
        case .timeout: self = .timeout
        default: self = .unavailable
        }
    }

    public func notice(images: Bool, code: AIDiagnosticCode? = nil) -> String {
        let reason = switch self {
        case .offline: "网络不可用"
        case .timeout: "AI 解析超时"
        case .unavailable: "AI 暂未完成解析"
        }
        let fallback = images ? "，已自动切换本机离线 OCR。" : "，已在本机拆分课表。"
        return reason + fallback + (code.map { "（\($0.rawValue)）" } ?? "")
    }
}

public struct CaptureCandidate: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let part: TrainingPart
    public let sources: [WorkoutSource]
    public var resolved: Bool
    public var selectedSourceIDs: Set<String>
    public var appliedText: String
    public var dismissedByManualEdit = false
    let stageID: String?
    var stageLine: Int?
    public init(part: TrainingPart, sources: [WorkoutSource]) {
        self.init(part: part, sources: sources, stageID: nil, stageLine: nil)
    }

    init(part: TrainingPart, sources: [WorkoutSource], stageID: String?, stageLine: Int?) {
        id = UUID()
        self.part = part
        self.sources = sources
        self.stageID = stageID
        self.stageLine = stageLine
        resolved = false
        let selected = Self.defaultSelectedSourceIDs(from: sources)
        selectedSourceIDs = selected
        appliedText = sources.filter { selected.contains($0.id) }.map(\.text).joined(separator: "\n")
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        part = try values.decode(TrainingPart.self, forKey: .part)
        sources = try values.decode([WorkoutSource].self, forKey: .sources)
        resolved = try values.decode(Bool.self, forKey: .resolved)
        stageID = try values.decodeIfPresent(String.self, forKey: .stageID)
        stageLine = try values.decodeIfPresent(Int.self, forKey: .stageLine)
        selectedSourceIDs = try values.decodeIfPresent(Set<String>.self, forKey: .selectedSourceIDs) ?? []
        appliedText = try values.decodeIfPresent(String.self, forKey: .appliedText) ?? ""
        // 旧版已处理候选没有记录所选段落，保留当时已经写入的正文。
        dismissedByManualEdit = try values.decodeIfPresent(Bool.self, forKey: .dismissedByManualEdit)
            ?? (resolved && selectedSourceIDs.isEmpty)
    }
    public static func defaultSelectedSourceIDs(from sources: [WorkoutSource]) -> Set<String> {
        let weighted = sources.filter { TrainingSection.explicitWeightUnit(in: $0.text) != nil }
        if let firstWithUnit = weighted.first, weighted.count < sources.count { return [firstWithUnit.id] }
        let firstLongest = sources.max {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).count
                < $1.text.trimmingCharacters(in: .whitespacesAndNewlines).count
        }
        return firstLongest.map { [$0.id] } ?? []
    }
}

@MainActor public protocol DraftFiles: AnyObject {
    func putImage(_ data: Data, id: ImageID, draft: PlanID) throws
    func image(id: ImageID, draft: PlanID) throws -> Data
    func saveReview(_ review: CaptureReviewState, draft: TrainingDraft) throws
    func loadReview(draft: TrainingDraft) throws -> CaptureReviewState
    func removeDraft(_ id: PlanID) throws
    func cleanCompletedDrafts(keeping id: PlanID?) throws
}

/// 只接受 UUID，所有读写限定于应用私有目录，从未持有相册 asset 标识或删除权限。
/// 每个草稿版本的恢复资料先写成不可变文件，随后 T05 原子更新版本指针。
@MainActor public final class LocalDraftFiles: DraftFiles {
    private let root: URL
    private let fm = FileManager.default
    public init(root: URL) throws {
        self.root = root
        try prepareDirectory(root)
        var excluded = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
    }
    private func directory(_ id: PlanID) -> URL { root.appendingPathComponent(id.rawValue.uuidString, isDirectory: true) }
    private func prepareDirectory(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }
    private var writeOptions: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        .atomic
        #endif
    }
    public func putImage(_ data: Data, id: ImageID, draft: PlanID) throws {
        try prepareDirectory(directory(draft))
        try data.write(to: directory(draft).appendingPathComponent(id.rawValue.uuidString + ".image"), options: writeOptions)
    }
    public func image(id: ImageID, draft: PlanID) throws -> Data {
        try Data(contentsOf: directory(draft).appendingPathComponent(id.rawValue.uuidString + ".image"))
    }
    public func saveReview(_ review: CaptureReviewState, draft: TrainingDraft) throws {
        try prepareDirectory(directory(draft.id))
        try JSONEncoder().encode(review).write(to: directory(draft.id)
            .appendingPathComponent(draft.version.rawValue.uuidString + ".json"), options: writeOptions)
    }
    public func loadReview(draft: TrainingDraft) throws -> CaptureReviewState {
        // 缺少／损坏不能当作没有候选，否则重启后会绕过核对。
        try JSONDecoder().decode(CaptureReviewState.self, from: Data(contentsOf: directory(draft.id)
            .appendingPathComponent(draft.version.rawValue.uuidString + ".json")))
    }
    public func removeDraft(_ id: PlanID) throws {
        let url = directory(id)
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
    }
    public func cleanCompletedDrafts(keeping id: PlanID?) throws {
        for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let uuid = UUID(uuidString: url.lastPathComponent), uuid != id?.rawValue else { continue }
            try removeDraft(PlanID(uuid))
        }
    }
}

public extension TrainingPart {
    var captureTitle: String {
        switch self {
        case .strengthAndSkill: "力量／技巧"
        case .wod: "WOD"
        case .conditioning: "素质"
        }
    }
}

extension TrainingContent {
    static var emptyCapture: Self {
        let empty = TrainingSection(text: "", unitStatus: .notApplicable)
        return Self(strengthAndSkill: empty, wod: empty, conditioning: empty)
    }
}
