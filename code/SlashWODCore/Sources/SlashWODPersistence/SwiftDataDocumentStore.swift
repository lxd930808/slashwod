import Foundation
import SwiftData
import SlashWODCore

// 外层仅承担本机事务；领域 schema 由 payload 内 PersistenceDocument.version 定义。
enum LocalStoreSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    static var models: [any PersistentModel.Type] { [Document.self] }

    @Model
    final class Document {
        @Attribute(.unique) var key: String
        var payload: Data
        init(payload: Data) {
            key = "local-document"
            self.payload = payload
        }
    }
}

enum LocalStoreMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [LocalStoreSchemaV1.self] }
    // T02 只有 v1，没有虚构的 v0 转换。将来发布 v2 时必须追加显式迁移及测试。
    static var stages: [MigrationStage] { [] }
}

/// 单进程主 actor 串行事务；不暴露 context，不启用自动保存、App Group 或云同步。
@MainActor
public final class SwiftDataDocumentStore: PersistenceDocumentStore {
    private let container: ModelContainer

    /// 生产调用方提供 App 私有目录内的库 URL；打开失败直接抛错，不删库重建。
    public init(url: URL) throws {
        let schema = Schema(versionedSchema: LocalStoreSchemaV1.self)
        let configuration = ModelConfiguration("SlashWODLocal", schema: schema, url: url, cloudKitDatabase: .none)
        container = try ModelContainer(for: schema, migrationPlan: LocalStoreMigrationPlan.self,
                                       configurations: [configuration])
    }

    /// 仅供测试；内存容器不能承诺真实进程重启后恢复。
    public static func inMemory() throws -> SwiftDataDocumentStore {
        let schema = Schema(versionedSchema: LocalStoreSchemaV1.self)
        let configuration = ModelConfiguration("SlashWODTest", schema: schema, isStoredInMemoryOnly: true,
                                               groupContainer: .none, cloudKitDatabase: .none)
        return try SwiftDataDocumentStore(container: ModelContainer(for: schema,
            migrationPlan: LocalStoreMigrationPlan.self, configurations: [configuration]))
    }

    private init(container: ModelContainer) { self.container = container }

    public func read() throws -> Data? {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return try row(in: context)?.payload
    }

    public func replace(with data: Data, expecting expected: Data?) throws {
        // 新旧内容均先解码：不把未知高版本覆盖成当前版本。
        _ = try DocumentCodec.decode(data)
        let context = ModelContext(container)
        context.autosaveEnabled = false
        do {
            let existing = try row(in: context)
            if let bytes = existing?.payload { _ = try DocumentCodec.decode(bytes) }
            guard existing?.payload == expected else { throw PersistenceError.concurrentModification }
            if let existing { existing.payload = data }
            else { context.insert(LocalStoreSchemaV1.Document(payload: data)) }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func row(in context: ModelContext) throws -> LocalStoreSchemaV1.Document? {
        let rows = try context.fetch(FetchDescriptor<LocalStoreSchemaV1.Document>())
        guard rows.count <= 1, rows.first.map({ $0.key == "local-document" }) ?? true else {
            throw PersistenceError.invalidDocument
        }
        return rows.first
    }
}
