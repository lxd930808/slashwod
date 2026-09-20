import Foundation
import SlashWODCore

/// 可供 T07／T11／T14 注入 LocalTrainingRepository；不访问磁盘或使用概率故障。
@MainActor
public final class FaultInjectingDocumentStore: PersistenceDocumentStore {
    public enum WriteOutcome: Sendable { case succeed, fail, partialWrite }

    /// 多个新 store 实例共享的模拟磁盘。重建 store/repository 不保留内存副本。
    @MainActor
    public final class Disk {
        public var bytes: Data?
        public init(bytes: Data? = nil) { self.bytes = bytes }
    }

    public let disk: Disk
    public var writes: [WriteOutcome]
    public var failReads = false
    public private(set) var attempts: [Data] = []
    public private(set) var discardedPartialWrite: Data?

    public init(disk: Disk, writes: [WriteOutcome] = []) {
        self.disk = disk
        self.writes = writes
    }

    public func read() throws -> Data? {
        guard !failReads else { throw PersistenceError.storageUnavailable }
        return disk.bytes
    }

    public func replace(with data: Data, expecting expected: Data?) throws {
        attempts.append(data)
        guard disk.bytes == expected else { throw PersistenceError.concurrentModification }
        let outcome = writes.isEmpty ? .succeed : writes.removeFirst()
        switch outcome {
        case .succeed: disk.bytes = data
        case .fail: throw PersistenceError.storageUnavailable
        case .partialWrite:
            // 模拟事务只写了一部分暂存字节便失败；不把半份记录公开为可读版本。
            discardedPartialWrite = Data(data.prefix(max(1, data.count / 2)))
            throw PersistenceError.storageUnavailable
        }
    }
}
