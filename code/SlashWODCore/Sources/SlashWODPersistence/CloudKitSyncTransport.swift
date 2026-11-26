import CloudKit
import Foundation
import SlashWODCloudKitGuard

@MainActor public final class CloudKitSyncTransport: CloudSyncTransport {
    private let identifier: String?
    private var container: CKContainer?
    private let recordID = CKRecord.ID(recordName: "slashwod-library-v1")
    private var fetchedRecord: CKRecord?

    public init(containerIdentifier: String?) { identifier = containerIdentifier }

    public func fetch() async throws -> CloudSyncRemote {
        do {
            let container = try openContainer()
            let account = try await accountName(in: container)
            let record: CKRecord
            do { record = try await container.privateCloudDatabase.record(for: recordID) }
            catch let error as CKError where error.code == .unknownItem {
                fetchedRecord = nil
                return CloudSyncRemote(account: account, revision: nil, data: nil)
            }
            guard let asset = record["backup"] as? CKAsset, let url = asset.fileURL else {
                throw CloudSyncError.unavailable(reason: "iCloud 资料无法读取，本机资料已保留。")
            }
            let data = try Data(contentsOf: url)
            fetchedRecord = record
            return CloudSyncRemote(account: account, revision: record.recordChangeTag, data: data)
        } catch { throw Self.translate(error) }
    }

    public func save(_ data: Data, replacing remote: CloudSyncRemote) async throws {
        do {
            let container = try openContainer()
            guard try await accountName(in: container) == remote.account else {
                throw CloudSyncError.unavailable(reason: "iCloud 帐号已切换，本机资料已保留。")
            }
            guard fetchedRecord?.recordChangeTag == remote.revision else { throw CloudSyncError.conflict }
            let record = fetchedRecord ?? CKRecord(recordType: "SlashWODLibrary", recordID: recordID)
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            record["backup"] = CKAsset(fileURL: url)
            let result = try await container.privateCloudDatabase.modifyRecords(saving: [record], deleting: [],
                savePolicy: .ifServerRecordUnchanged)
            guard let saved = result.saveResults[recordID] else { throw CloudSyncError.conflict }
            _ = try saved.get()
        } catch { throw Self.translate(error) }
    }

    private func openContainer() throws -> CKContainer {
        if let container { return container }
        guard let identifier, !identifier.isEmpty, let open = SlashWODOpenCloudContainer(identifier) else {
            throw CloudSyncError.unavailable(reason: "此构建未配置 iCloud 同步容器。")
        }
        container = open
        return open
    }

    private func accountName(in container: CKContainer) async throws -> String {
        switch try await container.accountStatus() {
        case .available: return try await container.userRecordID().recordName
        case .noAccount: throw CloudSyncError.unavailable(reason: "请在系统设置登录 iCloud 帐号。")
        case .restricted: throw CloudSyncError.unavailable(reason: "当前帐号或设备限制了 iCloud 同步。")
        case .couldNotDetermine, .temporarilyUnavailable: throw CloudSyncError.offline
        @unknown default: throw CloudSyncError.unavailable(reason: "当前 iCloud 帐号不可用。")
        }
    }

    private static func translate(_ error: any Error) -> any Error {
        guard let cloud = error as? CKError else { return error }
        switch cloud.code {
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .zoneBusy, .requestRateLimited:
            return cloud.retryAfterSeconds.map(CloudSyncError.retryLater(seconds:)) ?? .offline
        case .serverRecordChanged, .batchRequestFailed:
            return CloudSyncError.conflict
        case .partialFailure:
            return cloud.partialErrorsByItemID?.values.first.map(translate) ?? error
        case .notAuthenticated:
            return CloudSyncError.unavailable(reason: "请在系统设置登录 iCloud 帐号。")
        case .missingEntitlement, .badContainer, .permissionFailure:
            return CloudSyncError.unavailable(reason: "此构建或帐号未获 iCloud 私有库访问权限。")
        case .quotaExceeded:
            return CloudSyncError.unavailable(reason: "iCloud 储存空间已满，本机待传资料已保留。")
        default: return error
        }
    }
}
