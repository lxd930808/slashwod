import Foundation
import SlashWODCore

@MainActor
public protocol HeartRateSampleShardStore: AnyObject {
    func readSamples(for id: SessionID) throws -> [HeartRateSample]?
    func writeSamples(_ samples: [HeartRateSample], for id: SessionID) throws
    func deleteSamples(for id: SessionID) throws
}

/// 放在主库同级目录，沿用主库所在的系统备份范围。
@MainActor
public final class FileHeartRateSampleShardStore: HeartRateSampleShardStore {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func readSamples(for id: SessionID) throws -> [HeartRateSample]? {
        do {
            let data = try Data(contentsOf: file(for: id))
            return try JSONDecoder().decode([HeartRateSample].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    public func writeSamples(_ samples: [HeartRateSample], for id: SessionID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(samples)
        #if os(iOS)
        try data.write(to: file(for: id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file(for: id), options: .atomic)
        #endif
    }

    public func deleteSamples(for id: SessionID) throws {
        do {
            try FileManager.default.removeItem(at: file(for: id))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    private func file(for id: SessionID) -> URL {
        directory.appendingPathComponent(id.rawValue.uuidString).appendingPathExtension("json")
    }
}
