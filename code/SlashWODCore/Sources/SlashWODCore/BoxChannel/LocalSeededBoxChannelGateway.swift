import Foundation
import Observation

@MainActor public final class LocalSeededBoxChannelGateway: BoxChannelGateway {
    private static let sampleID = "local-crossfit-slash"
    static let legacySampleIDs: Set<String> = ["local-shanghai-jingan", "local-beijing-wangjing"]
    private static let samples: [BoxChannel] = [
        .init(id: sampleID, name: "CrossFit Slash", city: "示例",
              defaultTracks: BoxChannel.defaultTracks, memberCount: 0, createdAt: Date(timeIntervalSince1970: 0)),
    ]

    let store: BoxChannelStore

    public init(storageURL: URL? = nil) { store = BoxChannelStore(url: storageURL) }

    public var isCloudConfigured: Bool { false }
    public var subscriptions: [SubscribedBox] { store.state.subscriptions.filter { $0.box.isLocal } }
    public var currentBox: SubscribedBox? { subscriptions.first }

    public func canDeleteLocally(_ box: BoxChannel) -> Bool {
        box.isLocal && store.state.localBoxes.contains { $0.id == box.id }
    }

    public func subscribe(to box: BoxChannel) throws {
        if store.state.subscriptions.first?.box == box { return }
        try store.update { state in
            state.subscriptions.removeAll { $0.id == box.id }
            state.subscriptions.insert(.init(box: box, subscribedAt: Date()), at: 0)
        }
    }

    public func unsubscribe(boxID: String) throws {
        guard store.state.subscriptions.contains(where: { $0.id == boxID }) else { return }
        try store.update { state in
            state.subscriptions.removeAll { $0.id == boxID }
        }
    }

    public func deleteLocalBox(id: String) throws {
        guard store.state.localBoxes.contains(where: { $0.id == id }) else {
            throw BoxChannelError.notFound
        }
        try store.update { state in
            state.localBoxes.removeAll { $0.id == id }
            state.subscriptions.removeAll { $0.id == id }
            state.localVersions.removeAll { $0.boxID == id }
        }
    }

    public func search(_ query: String) async throws -> BoxChannelRead<[BoxChannel]> {
        .init(try localMatches(query))
    }

    func localMatches(_ query: String) throws -> [BoxChannel] {
        let query = try BoxChannelInput.text(query, limit: 120, allowEmpty: true)
        return (Self.samples + store.state.localBoxes).filter { BoxChannelInput.matches(query, box: $0) }
    }

    public func create(_ input: NewBoxChannel, locally: Bool) async throws -> BoxChannel {
        let id = "local-" + input.creationID.uuidString.lowercased()
        if let box = store.state.localBoxes.first(where: { $0.id == id }) {
            guard box.name == input.name, box.city == input.city, box.defaultTracks == input.defaultTracks else {
                throw BoxChannelError.conflict
            }
            return box
        }
        let box = BoxChannel(id: id, name: input.name, city: input.city, defaultTracks: input.defaultTracks,
                             memberCount: 0, createdAt: Date())
        try store.update { $0.localBoxes.append(box) }
        return box
    }

    public func box(id: String) async throws -> BoxChannel {
        let boxes = Self.samples + store.state.localBoxes
        guard let box = boxes.first(where: { $0.id == id }) else { throw BoxChannelError.notFound }
        return box
    }

    public func daily(boxID: String, day: CalendarDay) async throws -> BoxChannelRead<BoxDailySchedule> {
        let box = try await box(id: boxID)
        let date = BoxChannelInput.date(day)
        if box.id == Self.sampleID { try seedIfNeeded(box: box, day: day, date: date) }
        let versions = store.state.localVersions.filter { $0.boxID == boxID && $0.workoutDate == date }
        return .init(BoxDailySchedule.grouping(versions, for: box, date: date))
    }

    public func publish(boxID: String, publication: BoxWorkoutPublication) async throws -> BoxWorkoutVersion {
        let box = try await box(id: boxID)
        if box.id == Self.sampleID {
            try seedIfNeeded(box: box, day: publication.day, date: publication.workoutDate)
        }
        return try store.update { state in
            try Self.append(publication, box: box, to: &state.localVersions)
        }
    }

    public func preview(_ code: BoxShareCode) async throws -> BoxWorkoutVersion {
        guard let version = store.state.localVersions.first(where: { $0.shareCode == code.value }) else {
            throw BoxChannelError.notFound
        }
        return version
    }

    public func claim(_ code: BoxShareCode) async throws -> BoxWorkoutVersion {
        try store.update { state in
            guard let index = state.localVersions.firstIndex(where: { $0.shareCode == code.value }) else {
                throw BoxChannelError.notFound
            }
            state.localVersions[index].syncCount += 1
            return state.localVersions[index]
        }
    }

    public func shareURL(for link: BoxChannelLink) -> URL { link.appURL }
    public func parseLink(_ url: URL) -> BoxChannelLink? { BoxChannelLink(appURL: url) }

    private static func append(_ input: BoxWorkoutPublication, box: BoxChannel,
                               to versions: inout [BoxWorkoutVersion]) throws -> BoxWorkoutVersion {
        if let prior = versions.first(where: { $0.id == input.publicationID }) {
            guard prior.boxID == box.id, prior.workoutDate == input.workoutDate, prior.trackName == input.trackName,
                  prior.content == input.content, prior.stages == input.stages,
                  prior.authorNickname == input.authorNickname, prior.revisionNote == input.revisionNote else {
                throw BoxChannelError.conflict
            }
            return prior
        }
        let latest = versions.lazy
            .filter { $0.boxID == box.id && $0.workoutDate == input.workoutDate && $0.trackName == input.trackName }
            .map(\.versionNumber).max() ?? 0
        if let base = input.basedOnVersion, base != latest { throw BoxChannelError.conflict }
        let usedCodes = Set(versions.map(\.shareCode))
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<32 {
            let code = "L0" + String((0..<4).map { _ in alphabet.randomElement(using: &generator)! })
            guard !usedCodes.contains(code) else { continue }
            let version = BoxWorkoutVersion(id: input.publicationID, boxID: box.id, boxName: box.name,
                workoutDate: input.workoutDate, trackName: input.trackName, versionNumber: latest + 1,
                shareCode: code, sharePath: "/s/" + code, content: input.content, stages: input.stages,
                authorNickname: input.authorNickname, revisionNote: input.revisionNote, syncCount: 0, createdAt: Date())
            versions.append(version)
            return version
        }
        throw BoxChannelError.storageUnavailable
    }

    private func seedIfNeeded(box: BoxChannel, day: CalendarDay, date: String) throws {
        guard !store.state.localVersions.contains(where: { $0.boxID == box.id && $0.workoutDate == date }) else { return }
        let templates: [(Int, String, String?, Int?)] = [
            (0, "Part A: E2MOM × 6 · 1 高翻 + 2 前蹲\nPart B: 12min AMRAP · 划船 / 悬垂举腿 / 25kg 火箭推", nil, nil),
            (0, "Part A: E2MOM × 6 · 1 高翻 + 2 前蹲\nPart B: 12min AMRAP · 划船 / 悬垂举腿 / 30kg 火箭推", "女子火箭推重量由 25kg 修正为 30kg。", 1),
            (1, "Part A: 抓举拉 + 下蹲抓举，85% × 5 组", nil, nil),
            (2, "Part B: EMOM × 12 · 双力臂与风阻车间歇", nil, nil),
        ]
        try store.update { state in
            for (track, text, note, base) in templates {
                let input = try BoxWorkoutPublication(day: day, trackName: box.defaultTracks[track],
                    content: .fromStages(CourseStageParser.stages(in: text)), authorNickname: "示例馆友",
                    revisionNote: note, basedOnVersion: base)
                _ = try Self.append(input, box: box, to: &state.localVersions)
            }
        }
    }
}

@MainActor @Observable final class BoxChannelStore {
    struct State: Codable {
        var subscriptions: [SubscribedBox] = []
        var localBoxes: [BoxChannel] = []
        var localVersions: [BoxWorkoutVersion] = []
        var remoteOrigin: URL?
        var remoteBoxes: [String: BoxChannel] = [:]
        var remoteSchedules: [String: BoxDailySchedule] = [:]
        var remoteVersions: [String: BoxWorkoutVersion] = [:]
    }

    @ObservationIgnored private let url: URL?
    private(set) var state = State()
    @ObservationIgnored private var unreadable = false

    init(url: URL?) {
        self.url = url
        if let url {
            do {
                state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
                state.subscriptions.removeAll { LocalSeededBoxChannelGateway.legacySampleIDs.contains($0.id) }
            }
            catch CocoaError.fileReadNoSuchFile {}
            catch { unreadable = true }
        }
    }

    @discardableResult func update<T>(_ change: (inout State) throws -> T) throws -> T {
        guard !unreadable else { throw BoxChannelError.storageUnavailable }
        var next = state
        let result = try change(&next)
        if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(next).write(to: url, options: .atomic)
            } catch { throw BoxChannelError.storageUnavailable }
        }
        state = next
        return result
    }

    func selectOrigin(_ url: URL) throws {
        if state.remoteOrigin == url { return }
        try update {
            $0.remoteOrigin = url
            $0.remoteBoxes = [:]
            $0.remoteSchedules = [:]
            $0.remoteVersions = [:]
            $0.subscriptions.removeAll { !$0.box.isLocal }
        }
    }

    func cache(_ versions: [BoxWorkoutVersion], in state: inout State) {
        for version in versions where (state.remoteVersions[version.shareCode]?.syncCount ?? 0) <= version.syncCount {
            state.remoteVersions[version.shareCode] = version
        }
    }
}
