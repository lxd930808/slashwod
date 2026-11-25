import SlashWODCore
import SlashWODPersistence

@MainActor
public final class InMemoryHeartRateSampleShardStore: HeartRateSampleShardStore {
    private var samplesByID: [SessionID: [HeartRateSample]] = [:]
    public var failReads = false
    public var failWrites = false

    public init() {}

    public func readSamples(for id: SessionID) throws -> [HeartRateSample]? {
        guard !failReads else { throw PersistenceError.storageUnavailable }
        return samplesByID[id]
    }

    public func writeSamples(_ samples: [HeartRateSample], for id: SessionID) throws {
        guard !failWrites else { throw PersistenceError.storageUnavailable }
        samplesByID[id] = samples
    }

    public func deleteSamples(for id: SessionID) throws {
        samplesByID.removeValue(forKey: id)
    }
}
