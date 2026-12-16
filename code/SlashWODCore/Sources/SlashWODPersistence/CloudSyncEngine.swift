import Combine
import CryptoKit
import Foundation
import SlashWODCore

public enum CloudSyncStatus: Equatable, Sendable {
    case synced(lastAt: Date)
    case syncing
    case queuedOffline(pendingCount: Int)
    case unavailable(reason: String)
    case disabled
}

public enum CloudSyncError: Error, Equatable, Sendable {
    case offline
    case retryLater(seconds: Double)
    case conflict
    case unavailable(reason: String)
}

public struct CloudSyncRemote: Sendable {
    public let account: String
    public let revision: String?
    public let data: Data?

    public init(account: String, revision: String?, data: Data?) {
        self.account = account
        self.revision = revision
        self.data = data
    }
}

@MainActor public protocol CloudSyncTransport: AnyObject {
    func fetch() async throws -> CloudSyncRemote
    /// Save only if both the account and revision still match the fetch.
    func save(_ data: Data, replacing remote: CloudSyncRemote) async throws
}

@MainActor public final class CloudSyncCoordinator: ObservableObject {
    @Published public private(set) var status: CloudSyncStatus
    @Published public private(set) var pendingCount = 0
    @Published public private(set) var isEnabled: Bool

    private struct Checkpoint: Codable, Equatable {
        var account: String?
        var acknowledged: [String: String] = [:]
        var requiresUpload = false
        /// Equal on both ends at the last successful exchange. Divergent copies are kept locally.
        var sharedTrainings: [String: String]?
    }

    private let repository: LocalTrainingRepository
    private let transport: any CloudSyncTransport
    private let checkpointURL: URL
    private let clock: () -> Date
    private var checkpoint: Checkpoint
    private var online = true
    private var running = false
    private var needsAnotherPass = false
    private var generation = 0
    private var scheduled: Task<Void, Never>?
    private var retryDelay: Double = 2
    private let onMerge: (() -> Void)?

    public init(repository: LocalTrainingRepository, transport: any CloudSyncTransport, checkpointURL: URL,
                enabled: Bool, clock: @escaping () -> Date = { .now }, onMerge: (() -> Void)? = nil) {
        self.repository = repository
        self.transport = transport
        self.checkpointURL = checkpointURL
        self.clock = clock
        self.onMerge = onMerge
        self.checkpoint = (try? JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: checkpointURL))) ?? Checkpoint()
        isEnabled = enabled
        status = enabled ? .queuedOffline(pendingCount: 0) : .disabled
        if enabled {
            updatePendingCount()
            status = .queuedOffline(pendingCount: pendingCount)
        }
    }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        generation += 1
        isEnabled = enabled
        scheduled?.cancel()
        if enabled {
            updatePendingCount()
            status = .queuedOffline(pendingCount: pendingCount)
            schedule(after: 0)
        } else {
            status = .disabled
        }
    }

    public func networkDidChange(isOnline: Bool) {
        guard online != isOnline else { return }
        online = isOnline
        guard isEnabled else { return }
        if isOnline { schedule(after: 0) }
        else {
            scheduled?.cancel()
            updatePendingCount()
            status = .queuedOffline(pendingCount: pendingCount)
        }
    }

    public func localDataDidChange() {
        guard isEnabled else { return }
        let previous = pendingCount
        updatePendingCount()
        if !online {
            status = .queuedOffline(pendingCount: pendingCount)
        } else if pendingCount > 0 || previous != pendingCount {
            schedule(after: 0.4)
        }
    }

    public func syncNow() async {
        scheduled?.cancel()
        scheduled = nil
        guard isEnabled else { return }
        updatePendingCount()
        guard online else { status = .queuedOffline(pendingCount: pendingCount); return }
        guard !running else { needsAnotherPass = true; return }
        let currentGeneration = generation
        running = true
        status = .syncing
        defer {
            running = false
            if needsAnotherPass {
                needsAnotherPass = false
                if isEnabled && online { schedule(after: 0.4) }
            }
        }
        do {
            for attempt in 0..<3 {
                do {
                    try await reconcile(generation: currentGeneration)
                    return
                } catch CloudSyncError.conflict where attempt < 2 {
                    continue
                }
            }
        } catch {
            guard isEnabled, generation == currentGeneration else { return }
            updatePendingCount()
            switch error {
            case CloudSyncError.unavailable(let reason):
                status = .unavailable(reason: reason)
            case CloudSyncError.offline, CloudSyncError.conflict, CloudSyncError.retryLater:
                status = .queuedOffline(pendingCount: pendingCount)
                let delay: Double
                if case CloudSyncError.retryLater(let seconds) = error, seconds.isFinite { delay = max(1, min(seconds, 3600)) }
                else { delay = retryDelay }
                retryDelay = min(300, retryDelay * 2)
                if online { schedule(after: delay) }
            default:
                status = .unavailable(reason: "同步未完成，本机资料已保留。请稍后重试。")
            }
        }
    }

    private func reconcile(generation expected: Int) async throws {
        let remote = try await transport.fetch()
        guard isEnabled, online, generation == expected else { return }
        if let account = checkpoint.account, account != remote.account {
            throw CloudSyncError.unavailable(reason: "iCloud 帐号已切换。请切回原帐号继续同步。")
        }
        let before = try repository.cloudSyncBackup()
        let beforeIndex = try Self.index(before)
        let hasLocalChanges = beforeIndex != checkpoint.acknowledged || checkpoint.requiresUpload
        let remoteFile = try remote.data.map(BackupService.decode)
        let remoteIndex = try remoteFile.map(Self.index) ?? [:]
        if let remoteFile {
            // Persist the upload obligation before applying a pull. A restart between pull
            // and push must not acknowledge local changes that never reached CloudKit.
            if hasLocalChanges && !checkpoint.requiresUpload {
                var journal = checkpoint
                journal.account = remote.account
                journal.requiresUpload = true
                try persist(journal)
            }
            let downloadUpdates = Set(remoteFile.contents.trainings.compactMap { record -> SessionID? in
                let key = Self.trainingKey(record.id)
                guard let shared = checkpoint.sharedTrainings?[key], beforeIndex[key] == shared,
                      remoteIndex[key] != shared else { return nil }
                return record.id
            })
            if try repository.mergeCloudSyncBackup(remoteFile, updating: downloadUpdates) { onMerge?() }
        }
        let merged = try repository.cloudSyncBackup()
        let mergedIndex = try Self.index(merged)
        let upload = try remoteFile.map {
            try outgoing(merged, from: $0, before: beforeIndex, remoteIndex: remoteIndex)
        } ?? merged
        let shouldUpload = hasLocalChanges && remoteFile != upload
        if shouldUpload {
            // Record pulled items/updates that had no local edits before saving, so a save
            // conflict or crash never mistakes a pulled intermediate version for a local edit.
            var nextAck = checkpoint.acknowledged
            for key in Set(beforeIndex.keys).union(mergedIndex.keys).union(nextAck.keys)
            where beforeIndex[key] == checkpoint.acknowledged[key] && mergedIndex[key] == remoteIndex[key] {
                nextAck[key] = mergedIndex[key]
            }
            var nextShared = checkpoint.sharedTrainings ?? [:]
            for (key, value) in mergedIndex
            where key.hasPrefix("training-") && remoteIndex[key] == value && beforeIndex[key] == checkpoint.acknowledged[key] {
                nextShared[key] = value
            }
            let journal = Checkpoint(
                account: remote.account,
                acknowledged: nextAck,
                requiresUpload: true,
                sharedTrainings: checkpoint.sharedTrainings == nil && nextShared.isEmpty ? nil : nextShared
            )
            if journal != checkpoint {
                try persist(journal)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            try await transport.save(encoder.encode(upload), replacing: remote)
        }
        let cloudIndex = shouldUpload ? try Self.index(upload) : remoteIndex
        let shared = mergedIndex.filter { $0.key.hasPrefix("training-") && cloudIndex[$0.key] == $0.value }
        try persist(Checkpoint(account: remote.account, acknowledged: mergedIndex, sharedTrainings: shared))
        retryDelay = 2
        updatePendingCount()
        guard isEnabled, generation == expected else { return }
        if online {
            status = .synced(lastAt: clock())
            if pendingCount > 0 { needsAnotherPass = true }
        } else {
            status = .queuedOffline(pendingCount: pendingCount)
        }
    }

    /// A local edit can replace the shared cloud copy if the server still has that version.
    /// This also keeps an unrelated upload from overwriting a previously conflicting edit.
    private func outgoing(_ merged: BackupFile, from remote: BackupFile, before: [String: String],
                          remoteIndex: [String: String]) throws -> BackupFile {
        let local = merged.contents
        let server = remote.contents
        func mayReplace(_ id: SessionID) -> Bool {
            let key = Self.trainingKey(id)
            guard let shared = checkpoint.sharedTrainings?[key] else { return false }
            return before[key] != checkpoint.acknowledged[key] && remoteIndex[key] == shared
        }
        let localIDs = Set(local.trainings.map(\.id) + local.deletedTrainings.map(\.id))
        let keptServer = try server.trainings.filter { !localIDs.contains($0.id) || !mayReplace($0.id) }.map { record in
            guard record.startSnapshot.preWorkoutCheckIn != nil else { return record }
            return try record.deliveryCopy(localSave: record.localSave, phoneSync: record.phoneSync,
                snapshot: record.startSnapshot.withCheckIn(nil))
        }
        let keptTombstones = server.deletedTrainings
        let serverIDs = Set(keptServer.map(\.id) + keptTombstones.map(\.id))
        return BackupFile(contents: try BackupContents(
            trainings: keptServer + local.trainings.filter { !serverIDs.contains($0.id) },
            deletedTrainings: keptTombstones + local.deletedTrainings.filter { !serverIDs.contains($0.id) },
            abilities: local.abilities, personalProfile: local.personalProfile, pendingPlan: local.pendingPlan,
            retiredPlans: local.retiredPlans, queuedPlans: local.queuedPlans))
    }

    private func persist(_ next: Checkpoint) throws {
        try JSONEncoder().encode(next).write(to: checkpointURL, options: .atomic)
        checkpoint = next
    }

    private func updatePendingCount() {
        guard let file = try? repository.cloudSyncBackup(), let index = try? Self.index(file) else { return }
        let keys = Set(index.keys).union(checkpoint.acknowledged.keys)
        pendingCount = max(checkpoint.requiresUpload ? 1 : 0, keys.count(where: { index[$0] != checkpoint.acknowledged[$0] }))
    }

    private func schedule(after seconds: Double) {
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            if seconds > 0 {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            // The task must not cancel its own network request on entry to syncNow.
            self?.scheduled = nil
            await self?.syncNow()
        }
    }

    private static func trainingKey(_ id: SessionID) -> String { "training-\(id.rawValue)" }

    private static func index(_ file: BackupFile) throws -> [String: String] {
        let contents = file.contents
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var result: [String: String] = [:]
        func add(_ key: String, _ value: some Encodable) throws {
            result[key] = SHA256.hash(data: try encoder.encode(value)).description
        }
        for record in contents.trainings { try add(trainingKey(record.id), record) }
        for record in contents.deletedTrainings { try add(trainingKey(record.id), record) }
        for record in contents.abilities.records { try add("ability-\(record.id.rawValue)", record) }
        for id in contents.abilities.deletedRecordIDs { try add("ability-\(id.rawValue)", id) }
        for choice in contents.abilities.selections {
            let key = SHA256.hash(data: try encoder.encode(choice.key)).description
            try add("selection-\(key)", choice)
        }
        for movement in contents.abilities.customMovements { try add("movement-\(movement.id.rawValue)", movement) }
        let emptyProfile = PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil)
        if contents.personalProfile != emptyProfile {
            try add("profile", contents.personalProfile)
        }
        func addPlan(_ key: String, _ plan: ConfirmedPlan) throws {
            let bytes = try encoder.encode(plan)
            guard var fields = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                throw PersistenceError.invalidDocument
            }
            for field in ["sessionCues", "scalingCues"] {
                if let cues = fields[field] as? [String] {
                    var keyed: [String: String] = [:]
                    for index in stride(from: 0, to: cues.count - 1, by: 2) {
                        keyed[cues[index]] = cues[index + 1]
                    }
                    fields[field] = keyed
                }
            }
            let canonical = try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
            result[key] = SHA256.hash(data: canonical).description
        }
        for plan in contents.queuedPlans { try addPlan("plan-\(plan.id.rawValue)", plan) }
        if let plan = contents.pendingPlan { try addPlan("pending-\(plan.id.rawValue)", plan) }
        for plan in contents.retiredPlans { try add("retired-\(plan.id.rawValue)", plan) }
        return result
    }
}
