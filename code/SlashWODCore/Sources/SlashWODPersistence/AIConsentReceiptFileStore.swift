import Foundation
import SlashWODCore

/// 服务授权收据独立保存，不修改冻结训练文档，也不纳入备份。
@MainActor public final class AIConsentReceiptFileStore: PersistenceDocumentStore {
    private let url: URL
    public init(url: URL) { self.url = url }
    public func read() throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }
    public func replace(with data: Data, expecting expected: Data?) throws {
        guard try read() == expected else { throw PersistenceError.concurrentModification }
        _ = try JSONDecoder().decode(AIConsentReceipt.self, from: data)
        try data.write(to: url, options: .atomic)
    }
}
