import Foundation

public struct BoxChannel: Codable, Equatable, Identifiable, Sendable {
    public static let defaultTracks = ["常规团课 WOD", "举重专项", "Open Gym"]

    public let id: String
    public let name: String
    public let city: String
    public let defaultTracks: [String]
    public let memberCount: Int
    public let createdAt: Date
    public var isLocal: Bool { id.hasPrefix("local-") }

    enum CodingKeys: String, CodingKey {
        case id, name, city
        case defaultTracks = "default_tracks", memberCount = "member_count", createdAt = "created_at"
    }
}

public struct SubscribedBox: Codable, Equatable, Identifiable, Sendable {
    public var id: String { box.id }
    public let box: BoxChannel
    public let subscribedAt: Date
}

public struct BoxWorkoutVersion: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let boxID: String
    public let boxName: String
    public let workoutDate: String
    public let trackName: String
    public let versionNumber: Int
    public let shareCode: String
    public let sharePath: String
    public let content: TrainingContent
    public let stages: [WorkoutStage]
    public let authorNickname: String?
    public let revisionNote: String?
    public internal(set) var syncCount: Int
    public let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, content, stages
        case boxID = "box_id", boxName = "box_name", workoutDate = "workout_date", trackName = "track_name"
        case versionNumber = "version_number", shareCode = "share_code", sharePath = "share_path"
        case authorNickname = "author_nickname", revisionNote = "revision_note", syncCount = "sync_count", createdAt = "created_at"
    }

    public var trainingContent: TrainingContent {
        .init(strengthAndSkill: content.strengthAndSkill, wod: content.wod, conditioning: content.conditioning, stages: stages)
    }
    public var reference: BoxPlanReference {
        .init(boxID: boxID, boxName: boxName, trackName: trackName, versionNumber: versionNumber,
              shareCode: shareCode, revisionNote: revisionNote)
    }
}

public struct BoxDailyTrack: Codable, Equatable, Identifiable, Sendable {
    public var id: String { trackName }
    public let trackName: String
    public let latest: BoxWorkoutVersion?
    public let history: [BoxWorkoutVersion]

    enum CodingKeys: String, CodingKey { case latest, history, trackName = "track_name" }
}

public struct BoxDailySchedule: Codable, Equatable, Sendable {
    public let box: BoxChannel
    public let workoutDate: String
    public let tracks: [BoxDailyTrack]

    enum CodingKeys: String, CodingKey { case box, tracks, workoutDate = "workout_date" }

    static func grouping(_ versions: [BoxWorkoutVersion], for box: BoxChannel, date: String) -> BoxDailySchedule {
        let groups = Dictionary(grouping: versions, by: \.trackName)
        let order = box.defaultTracks + groups.keys.filter { !box.defaultTracks.contains($0) }.sorted()
        let tracks = order.map { name in
            let versions = (groups[name] ?? []).sorted { $0.versionNumber > $1.versionNumber }
            return BoxDailyTrack(trackName: name, latest: versions.first, history: Array(versions.dropFirst()))
        }
        return .init(box: box, workoutDate: date, tracks: tracks)
    }
}

public struct BoxChannelRead<Value: Sendable>: Sendable {
    public let value: Value
    public let isCached: Bool

    public init(_ value: Value, isCached: Bool = false) {
        self.value = value
        self.isCached = isCached
    }
}

public struct NewBoxChannel: Encodable, Sendable {
    let creationID: UUID
    let name: String
    let city: String
    let defaultTracks: [String]

    public init(id: UUID = UUID(), name: String, city: String, defaultTracks: [String] = BoxChannel.defaultTracks) throws {
        self.creationID = id
        self.name = try BoxChannelInput.text(name, limit: 80)
        self.city = try BoxChannelInput.text(city, limit: 60)
        let tracks = try defaultTracks.map { try BoxChannelInput.text($0, limit: 60) }
        guard (1...16).contains(tracks.count), Set(tracks).count == tracks.count else { throw BoxChannelError.invalidBox }
        self.defaultTracks = tracks
    }

    enum CodingKeys: String, CodingKey {
        case name, city, defaultTracks = "default_tracks", creationID = "creation_id"
    }
}

public struct BoxWorkoutPublication: Encodable, Sendable {
    let day: CalendarDay
    let publicationID: UUID
    let workoutDate: String
    let trackName: String
    let content: TrainingContent
    let stages: [WorkoutStage]
    let authorNickname: String?
    let revisionNote: String?
    let basedOnVersion: Int?

    public init(id: UUID = UUID(), day: CalendarDay, trackName: String, content: TrainingContent,
                authorNickname: String? = nil, revisionNote: String? = nil, basedOnVersion: Int? = nil) throws {
        self.day = day
        self.publicationID = id
        self.workoutDate = BoxChannelInput.date(day)
        self.trackName = try BoxChannelInput.text(trackName, limit: 60)
        let stages = content.effectiveStages.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard stages.contains(where: { !$0.isWarmup }),
              Set(stages.map(\.id)).count == stages.count else { throw BoxChannelError.invalidWorkout }
        for stage in stages {
            _ = try BoxChannelInput.text(stage.id, limit: 100)
            _ = try BoxChannelInput.text(stage.title, limit: 120)
            _ = try BoxChannelInput.text(stage.text, limit: 24_000)
        }
        self.stages = stages
        for part in TrainingPart.allCases {
            _ = try BoxChannelInput.text(content[part].text, limit: 24_000, allowEmpty: true)
        }
        self.content = .init(strengthAndSkill: content.strengthAndSkill, wod: content.wod, conditioning: content.conditioning)
        self.authorNickname = try BoxChannelInput.optionalText(authorNickname, limit: 40)
        self.revisionNote = try BoxChannelInput.optionalText(revisionNote, limit: 500)
        if let basedOnVersion, basedOnVersion <= 0 || self.revisionNote == nil { throw BoxChannelError.invalidRevision }
        self.basedOnVersion = basedOnVersion
        guard try JSONEncoder().encode(self).count <= 256 * 1024 else { throw BoxChannelError.payloadTooLarge }
    }

    enum CodingKeys: String, CodingKey {
        case content, stages
        case publicationID = "publication_id", workoutDate = "workout_date", trackName = "track_name"
        case authorNickname = "author_nickname", revisionNote = "revision_note", basedOnVersion = "based_on_version"
    }
}

public struct BoxShareCode: Equatable, Sendable {
    public let value: String
    public var isLocal: Bool { value.hasPrefix("L0") }

    public init(_ input: String) throws {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.count == 6, input.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else { throw BoxChannelError.invalidCode }
        value = input.uppercased()
    }
}

public enum BoxChannelLink: Equatable, Sendable {
    case share(BoxShareCode)
    case invitation(String)

    public var appURL: URL {
        var components = URLComponents()
        components.scheme = "slashwod"
        switch self {
        case .share(let code):
            components.host = "share"
            components.queryItems = [.init(name: "code", value: code.value)]
        case .invitation(let id):
            components.host = "box"
            components.queryItems = [.init(name: "id", value: id)]
        }
        // The scheme, host and query names are fixed and URLComponents escapes query values.
        return components.url!
    }

    public init?(appURL: URL) {
        guard let url = URLComponents(url: appURL, resolvingAgainstBaseURL: false), url.scheme?.lowercased() == "slashwod",
              url.user == nil, url.password == nil, url.port == nil, url.path.isEmpty, url.fragment == nil,
              let items = url.queryItems, items.count == 1, let value = items[0].value else { return nil }
        switch (url.host?.lowercased(), items[0].name) {
        case ("share", "code"):
            guard let code = try? BoxShareCode(value) else { return nil }
            self = .share(code)
        case ("box", "id"):
            guard BoxChannelInput.validID(value) else { return nil }
            self = .invitation(value.lowercased())
        default: return nil
        }
    }
}

public enum BoxChannelError: LocalizedError, Equatable, Sendable {
    case invalidCode, invalidBox, invalidText, invalidWorkout, invalidRevision, invalidLink
    case notFound, conflict, unavailable, invalidResponse, storageUnavailable, payloadTooLarge

    public var errorDescription: String? {
        switch self {
        case .invalidCode: "请输入 6 位英文字母或数字口令。"
        case .invalidBox: "请输入 1 至 16 个不同的班次名称。"
        case .invalidText: "有必填内容为空或字数超限，请检查后重试。"
        case .invalidWorkout: "课表需要 1 至 32 个不同阶段，至少一段为正式训练。"
        case .invalidRevision: "请填写修订说明。"
        case .invalidLink: "无法识别该场馆链接或二维码。"
        case .notFound: "未找到对应的场馆或课表口令。"
        case .conflict: "频道已有更新。请刷新后再试。"
        case .unavailable: "暂时无法连接云频道，请联网后重试。"
        case .invalidResponse: "云频道返回的数据无法读取。"
        case .storageUnavailable: "场馆资料未能保存到本机，请重试。"
        case .payloadTooLarge: "课表超过 256 KiB，请缩短后再发布。"
        }
    }
}

@MainActor public protocol BoxChannelGateway: AnyObject {
    var isCloudConfigured: Bool { get }
    var subscriptions: [SubscribedBox] { get }
    var currentBox: SubscribedBox? { get }
    func canDeleteLocally(_ box: BoxChannel) -> Bool
    func search(_ query: String) async throws -> BoxChannelRead<[BoxChannel]>
    func create(_ input: NewBoxChannel, locally: Bool) async throws -> BoxChannel
    func box(id: String) async throws -> BoxChannel
    func subscribe(to box: BoxChannel) throws
    func unsubscribe(boxID: String) throws
    func deleteLocalBox(id: String) throws
    func daily(boxID: String, day: CalendarDay) async throws -> BoxChannelRead<BoxDailySchedule>
    func publish(boxID: String, publication: BoxWorkoutPublication) async throws -> BoxWorkoutVersion
    func preview(_ code: BoxShareCode) async throws -> BoxWorkoutVersion
    func claim(_ code: BoxShareCode) async throws -> BoxWorkoutVersion
    func shareURL(for link: BoxChannelLink) -> URL
    func parseLink(_ url: URL) -> BoxChannelLink?
}

public extension BoxChannelGateway {
    func create(_ input: NewBoxChannel) async throws -> BoxChannel {
        try await create(input, locally: false)
    }
}

enum BoxChannelInput {
    static func text(_ value: String, limit: Int, allowEmpty: Bool = false) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.unicodeScalars.count <= limit, !value.utf8.contains(0), allowEmpty || !trimmed.isEmpty else {
            throw BoxChannelError.invalidText
        }
        return trimmed
    }

    static func optionalText(_ value: String?, limit: Int) throws -> String? {
        guard let value else { return nil }
        let trimmed = try text(value, limit: limit, allowEmpty: true)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func date(_ day: CalendarDay) -> String {
        String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
    }

    static func validID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil || (id.hasPrefix("local-") && id.count <= 60 &&
            id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
    }

    static func matches(_ query: String, box: BoxChannel) -> Bool {
        let target = "\(box.name) \(box.city)"
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            target.range(of: $0, options: .caseInsensitive) != nil
        }
    }
}
