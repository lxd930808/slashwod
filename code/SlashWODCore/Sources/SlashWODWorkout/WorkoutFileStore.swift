import Foundation
import SlashWODCore

/// Dedicated device journal/inbox files, not T02 documents. Single process, MainActor writer.
/// SwiftDataDocumentStore validates T02's codec and must NOT receive these formats.
@MainActor
public final class WorkoutFileStore: PersistenceDocumentStore {
    private let url: URL
    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    public func read() throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return nil }
    }
    public func replace(with data: Data, expecting expected: Data?) throws {
        guard try read() == expected else { throw PersistenceError.concurrentModification }
        #if os(iOS) || os(watchOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
