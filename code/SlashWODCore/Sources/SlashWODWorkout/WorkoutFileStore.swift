import Foundation
import SlashWODCore

/// 设备日志／收件箱使用独立文件，不属于 T02 文档；单进程由 MainActor 写入。
/// SwiftDataDocumentStore 校验 T02 编码格式，不得接收这些独立格式。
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
