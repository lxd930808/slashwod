import Foundation

/// T11 私有恢复资料；不扩展 T02 契约，不进入备份／同步／训练历史。
public struct CaptureReviewState: Codable, Equatable, Sendable {
    public var candidates: [CaptureCandidate] = []
    public var subjects: [AdviceSubject] = []
    public var movementSuggestions: [MovementSuggestion]? = nil
    public var basePlan: ConfirmedPlan?
    public var editing = false
    public var reviewed = false
    public init(basePlan: ConfirmedPlan?, editing: Bool = false) {
        self.basePlan = basePlan; self.editing = editing
    }
}
public struct CaptureCandidate: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let part: TrainingPart
    public let sources: [WorkoutSource]
    public var resolved: Bool
    public init(part: TrainingPart, sources: [WorkoutSource]) {
        id = UUID(); self.part = part; self.sources = sources; resolved = false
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
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var excluded = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
    }
    private func directory(_ id: PlanID) -> URL { root.appendingPathComponent(id.rawValue.uuidString, isDirectory: true) }
    private func prepare(_ id: PlanID) throws {
        try fm.createDirectory(at: directory(id), withIntermediateDirectories: true)
    }
    public func putImage(_ data: Data, id: ImageID, draft: PlanID) throws {
        try prepare(draft)
        try data.write(to: directory(draft).appendingPathComponent(id.rawValue.uuidString + ".image"), options: .atomic)
    }
    public func image(id: ImageID, draft: PlanID) throws -> Data {
        try Data(contentsOf: directory(draft).appendingPathComponent(id.rawValue.uuidString + ".image"))
    }
    public func saveReview(_ review: CaptureReviewState, draft: TrainingDraft) throws {
        try prepare(draft.id)
        try JSONEncoder().encode(review).write(to: directory(draft.id)
            .appendingPathComponent(draft.version.rawValue.uuidString + ".json"), options: .atomic)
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
    func replacing(_ part: TrainingPart, with section: TrainingSection) -> Self {
        Self(strengthAndSkill: part == .strengthAndSkill ? section : strengthAndSkill,
             wod: part == .wod ? section : wod, conditioning: part == .conditioning ? section : conditioning)
    }
}
