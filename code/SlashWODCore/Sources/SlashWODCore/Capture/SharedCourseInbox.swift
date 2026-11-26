import Foundation

public enum SharedCourseDestination: String, Codable, CaseIterable, Sendable {
    case tomorrow, today

    public var title: String {
        switch self {
        case .today: "设为今日待练"
        case .tomorrow: "排入明日待练"
        }
    }

    public func targetDay(at date: Date = Date(), calendar: Calendar? = nil) throws -> CalendarDay {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar?.timeZone ?? .current
        guard let scheduled = gregorian.date(byAdding: .day, value: self == .tomorrow ? 1 : 0, to: date) else {
            throw CaptureError.invalidMode
        }
        return try CalendarDay(date: scheduled, calendar: gregorian)
    }
}

public struct SharedCourseEntry: Codable, Sendable {
    public struct Image: Codable, Sendable {
        public let id: ImageID
        public let data: Data

        public init(data: Data) throws {
            self.id = ImageID(UUID())
            self.data = try WhiteboardImage.jpeg(from: data, maximumEdge: 1280, quality: 0.65)
        }
    }

    public let id: PlanID
    public let destination: SharedCourseDestination
    public let enteredOn: CalendarDay
    public let scheduledDay: CalendarDay
    public let content: TrainingContent
    public let images: [Image]
    public let savedAt: Date

    public init(destination: SharedCourseDestination, content: TrainingContent, images: [Image] = [],
                at date: Date = Date(), calendar: Calendar? = nil) throws {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar?.timeZone ?? .current
        id = PlanID(UUID())
        self.destination = destination
        enteredOn = try CalendarDay(date: date, calendar: gregorian)
        guard let scheduled = gregorian.date(byAdding: .day, value: destination == .tomorrow ? 1 : 0, to: date) else {
            throw CaptureError.invalidMode
        }
        scheduledDay = try CalendarDay(date: scheduled, calendar: gregorian)
        self.content = content
        self.images = images
        savedAt = date
        try validate()
    }

    fileprivate func validate() throws {
        guard content.effectiveStages.contains(where: { !$0.isWarmup && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              content.effectiveStages.count <= 100,
              content.effectiveStages.reduce(0, { $0 + $1.text.utf8.count }) <= 120_000 else {
            throw CaptureError.emptyContent
        }
        guard images.count <= WhiteboardThumbnails.limit, Set(images.map(\.id)).count == images.count,
              images.allSatisfy({ $0.data.count <= 2_097_152 && $0.data.starts(with: [0xFF, 0xD8, 0xFF]) }) else {
            throw CaptureError.invalidImage
        }
    }
}

/// 每份分享以独立 UUID 文件原子发布。主 App 仅在课表持久化后移除对应条目。
public struct SharedCourseInbox: Sendable {
    public static let appGroup = "group.com.slashwod.SlashWOD"
    public let directory: URL
    public let canDeliverFromExtension: Bool

    public init(directory: URL, canDeliverFromExtension: Bool = true) {
        self.directory = directory
        self.canDeliverFromExtension = canDeliverFromExtension
    }

    public static func system() throws -> Self {
        try systemInboxes().first ?? localInbox()
    }

    public static func systemInboxes() throws -> [Self] {
        var inboxes: [Self] = []
        #if os(iOS)
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            let folder = group.appendingPathComponent("Library/Application Support/SharedInbox", isDirectory: true)
            if (try? prepare(folder)) != nil { inboxes.append(Self(directory: folder)) }
        }
        #if targetEnvironment(simulator)
        // 两个无签名进程可使用同一模拟设备的 Application Support。
        if let shared = ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"], !shared.isEmpty {
            let folder = URL(fileURLWithPath: shared, isDirectory: true)
                .appendingPathComponent("Library/Application Support/SharedInbox/com.slashwod.SlashWOD", isDirectory: true)
            if (try? prepare(folder)) != nil { inboxes.append(Self(directory: folder)) }
        }
        #endif
        #endif
        return try inboxes + [localInbox()]
    }

    private static func localInbox() throws -> Self {
        let local = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true).appendingPathComponent("SharedInbox", isDirectory: true)
        return Self(directory: local, canDeliverFromExtension: false)
    }

    public func enqueue(_ entry: SharedCourseEntry) throws {
        try entry.validate()
        try Self.prepare(directory)
        let data = try JSONEncoder().encode(entry)
        #if os(iOS)
        try data.write(to: url(for: entry.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url(for: entry.id), options: .atomic)
        #endif
    }

    public func pending() throws -> (entries: [SharedCourseEntry], unreadable: Int) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return ([], 0) }
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        var entries: [SharedCourseEntry] = []
        var unreadable = 0
        for file in files where file.pathExtension == "json" {
            do {
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard let size, size <= 9_000_000 else { throw CaptureError.invalidImage }
                let entry = try JSONDecoder().decode(SharedCourseEntry.self, from: Data(contentsOf: file))
                guard url(for: entry.id).lastPathComponent == file.lastPathComponent else { throw CaptureError.invalidMode }
                try entry.validate()
                entries.append(entry)
            } catch { unreadable += 1 }
        }
        entries.sort { ($0.savedAt, $0.id.rawValue.uuidString) < ($1.savedAt, $1.id.rawValue.uuidString) }
        return (entries, unreadable)
    }

    public func acknowledge(_ id: PlanID) throws {
        do { try FileManager.default.removeItem(at: url(for: id)) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {}
    }

    private func url(for id: PlanID) -> URL {
        directory.appendingPathComponent(id.rawValue.uuidString + ".json")
    }

    private static func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }
}
