import Foundation
import Testing
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODHealthTestSupport

enum BFixture {
    static func ability(id: AbilityRecordID = AbilityRecordID(UUID()), weight: Decimal = 70) throws -> AbilityRecord {
        let movement = try #require(MovementCatalog().movements.first { $0.chineseName == "前蹲" })
        return try AbilityRecord(id: id, movement: movement.definition,
            performance: .strength(.repetitions(weight: Weight(value: weight, unit: .kg), count: RepetitionCount(5))),
            performedOn: nil, enteredOn: PFixture.day)
    }
    static func profile(_ records: [AbilityRecord], current: CurrentAbility, deleted: Set<AbilityRecordID> = [], key: AbilityKey? = nil) throws -> AbilityProfile {
        try AbilityProfile(records: records, selections: [AbilitySelection(key: key ?? records[0].key, current: current)], deletedRecordIDs: deleted)
    }
    static func data(trainings: [TrainingRecord] = [], deleted: [DeletedTraining] = [], abilities: AbilityProfile? = nil,
                     pending: ConfirmedPlan? = nil, queued: [ConfirmedPlan] = [], retired: [RetiredPlan] = [],
                     draft: TrainingDraft? = nil) -> LocalData {
        LocalData(trainings: trainings, deletedTrainings: deleted, abilities: abilities ?? PFixture.initial.abilities,
            personalProfile: PFixture.initial.personalProfile,
            preparation: TrainingPreparation(draft: draft, pendingPlan: pending, queuedPlans: queued),
            retiredPlans: retired, aiConsent: PFixture.initial.aiConsent, displayPreferences: PFixture.initial.displayPreferences)
    }
    static func file(_ data: LocalData) throws -> BackupFile { try BackupService.decode(BackupService.export(data)) }
}

@MainActor @Suite("T17 备份与防复活合并") struct BackupMergeTests {
    @Test("无密码备份往返等价，保留曲线阶段暂停缺失能力资料及待练建议") func backupRoundTripEquivalent() throws {
        let record = try PFixture.record(status: .saved), ability = try BFixture.ability()
        let source = BFixture.data(trainings: [record], abilities: try BFixture.profile([ability], current: .selected(ability.id)))
        let personal = PersonalProfile(nickname: "虚构资料", birthMonth: try YearMonth(year: 1990, month: 1), sex: nil, height: nil, bodyWeight: try Weight(value: 70, unit: .kg))
        let pending = try ConfirmedPlan(id: PlanID(UUID()), version: PFixture.plan.version, enteredOn: PFixture.day,
            content: PFixture.content, watchSync: .notRequested, recommendations: PFixture.recommendation)
        let retired = RetiredPlan(id: PFixture.plan.id, version: PFixture.plan.version, reason: .used)
        let withProfile = LocalData(trainings: source.trainings, deletedTrainings: [], abilities: source.abilities,
            personalProfile: personal, preparation: TrainingPreparation(draft: nil, pendingPlan: pending), retiredPlans: [retired],
            aiConsent: source.aiConsent, displayPreferences: source.displayPreferences)
        let bytes = try BackupService.export(withProfile)
        let decoded = try BackupService.decode(bytes)
        #expect(try decoded == BackupService.decode(JSONEncoder().encode(decoded)))
        #expect(decoded.contents.trainings == [record])
        #expect(decoded.contents.abilities == source.abilities && decoded.contents.personalProfile == personal)
        #expect(decoded.contents.pendingPlan == pending)
        let restored = try BackupService.merge(decoded, into: PFixture.initial, isNewLibrary: true).data
        #expect(restored == withProfile)
        #expect(try BackupService.decode(BackupService.export(restored)) == decoded)
    }
    @Test("备份排除未保存记录、草稿和临时图片，不删除源草稿") func backupWhitelistExcludesDraftImagesAndUnsaved() throws {
        let image = ImageID(UUID())
        let draft = TrainingDraft(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: PFixture.day,
            content: PFixture.content, images: try SelectedImages(references: [image]))
        let source = BFixture.data(trainings: [try PFixture.record()], draft: draft)
        let bytes = try BackupService.export(source)
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(!text.contains(image.rawValue.uuidString) && !text.contains("draft") && !text.contains("images"))
        #expect(try BackupService.decode(bytes).contents.trainings.isEmpty)
        #expect(source.preparation.draft == draft)
    }
    @Test("无密码仍拒绝损坏、不兼容与非法备份，原库不变") func invalidBackupAtomicFailure() throws {
        let store = PFixture.fake(), repo = try PFixture.repository(store)
        try repo.stage(PFixture.record()); try repo.retry(id: PFixture.id)
        let before = repo.snapshot(), bytes = store.disk.bytes
        for input in [Data("{broken".utf8), Data("{\"version\":999,\"contents\":{}}".utf8), Data("{\"version\":1,\"contents\":{}}".utf8)] {
            #expect(throws: (any Error).self) { try repo.importBackup(input) }
            #expect(repo.snapshot() == before && store.disk.bytes == bytes)
        }
        store.writes = [.fail]
        #expect(throws: PersistenceError.storageUnavailable) { try repo.importBackup(BackupService.export(PFixture.initial)) }
        #expect(repo.snapshot() == before && store.disk.bytes == bytes)
    }
    @Test("重复导入幂等，同日不同身份保留两次") func repeatedImportIdempotent() throws {
        let first = try PFixture.record(status: .saved), second = try PFixture.record(id: SessionID(UUID()), status: .saved)
        let file = try BFixture.file(BFixture.data(trainings: [first, second]))
        let once = try BackupService.merge(file, into: PFixture.initial).data
        let twice = try BackupService.merge(file, into: once).data
        #expect(once == twice && twice.trainings.count == 2)
        #expect(twice.trainings == [first, second])
    }
    @Test("训练和能力同记录冲突保留本机，结果逐项说明") func sameIdentityConflictKeepsLocal() throws {
        let record = try PFixture.record(status: .saved)
        let changed = try PFixture.record(status: .saved, conclusion: .ended(at: PFixture.end, health: .needsAuthorization))
        let ability = try BFixture.ability(), corrected = try BFixture.ability(id: ability.id, weight: 80)
        let local = BFixture.data(trainings: [changed], abilities: try BFixture.profile([corrected], current: .selected(corrected.id)))
        let backup = try BFixture.file(BFixture.data(trainings: [record], abilities: BFixture.profile([ability], current: .selected(ability.id))))
        let result = try BackupService.merge(backup, into: local)
        #expect(result.data.trainings == [changed] && result.data.abilities.records == [corrected])
        #expect(result.notices.filter { $0.contains("冲突") }.count == 2)
    }
    @Test("当前能力冲突保留本机，另一有效记录进入历史") func currentSelectionConflictAddsHistory() throws {
        let first = try BFixture.ability(), second = try BFixture.ability(weight: 80)
        let local = BFixture.data(abilities: try BFixture.profile([first], current: .selected(first.id)))
        let file = try BFixture.file(BFixture.data(abilities: BFixture.profile([second], current: .selected(second.id))))
        let result = try BackupService.merge(file, into: local)
        #expect(result.data.abilities.records == [first, second])
        #expect(result.data.abilities.selections[0].current == .selected(first.id))
        #expect(result.notices.contains { $0.contains("保留本机选择") })
    }
    @Test("本机主动删除造成的未设置保持，旧值与历史均不提升") func clearedRemainsUnset() throws {
        let deleted = try BFixture.ability(), history = try BFixture.ability(weight: 50)
        let local = BFixture.data(abilities: try BFixture.profile([history], current: .cleared, deleted: [deleted.id]))
        let file = try BFixture.file(BFixture.data(abilities: BFixture.profile([deleted], current: .selected(deleted.id))))
        let result = try BackupService.merge(file, into: local)
        #expect(result.data.abilities.selections[0].current == .cleared)
        #expect(result.data.abilities.records == [history])
    }
    @Test("从未设置仅恢复明确有效当前选择，不从历史自动挑选") func neverSetRestoresOnlyExplicitCurrent() throws {
        let ability = try BFixture.ability()
        let selected = try BFixture.file(BFixture.data(abilities: BFixture.profile([ability], current: .selected(ability.id))))
        let local = BFixture.data(abilities: try BFixture.profile([], current: .neverSet, key: ability.key))
        #expect(try BackupService.merge(selected, into: local).data.abilities.selections[0].current == .selected(ability.id))
        let historyOnly = try BFixture.file(BFixture.data(abilities: BFixture.profile([ability], current: .neverSet)))
        #expect(try BackupService.merge(historyOnly, into: local).data.abilities.selections[0].current == .neverSet)
    }
    @Test("已删除训练不复活，墓碑与能力清空状态随备份迁移") func tombstonesMigrateAndPreventResurrection() throws {
        let record = try PFixture.record(status: .saved), ability = try BFixture.ability()
        let deleted = BFixture.data(deleted: [DeletedTraining(id: record.id, healthDeletion: .awaitingConfirmation(workout: nil))],
            abilities: try BFixture.profile([], current: .cleared, deleted: [ability.id], key: ability.key))
        let restored = try BackupService.merge(BFixture.file(deleted), into: PFixture.initial).data
        let old = try BFixture.file(BFixture.data(trainings: [record], abilities: BFixture.profile([ability], current: .selected(ability.id))))
        let result = try BackupService.merge(old, into: restored)
        #expect(result.data.trainings.isEmpty && result.data.abilities.records.isEmpty)
        #expect(result.data.abilities.selections[0].current == .cleared)
        #expect(!result.notices.isEmpty)
    }
    @Test("已使用、已替换及已删除课表在空首页和排期队列都不复活", arguments: [RetiredPlanReason.used, .replaced, .deleted])
    func retiredPlanNeverReturns(reason: RetiredPlanReason) throws {
        let retired = RetiredPlan(id: PFixture.plan.id, version: PFixture.plan.version, reason: reason)
        let pendingResult = try BackupService.merge(BFixture.file(BFixture.data(pending: PFixture.plan)),
            into: BFixture.data(retired: [retired]))
        #expect(pendingResult.data.preparation.pendingPlan == nil)
        let expected: String = switch reason {
        case .used: "已使用"
        case .replaced: "已替换"
        case .deleted: "已删除"
        }
        #expect(pendingResult.notices.contains { $0.contains(expected) })
        let queuedResult = try BackupService.merge(BFixture.file(BFixture.data(queued: [PFixture.plan])),
            into: BFixture.data(retired: [retired]))
        #expect(queuedResult.data.preparation.queuedPlans.isEmpty)
    }
    @Test("已有待练保留本机，跳过另一份并说明") func existingPendingPlanWins() throws {
        let other = try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: PFixture.day,
            content: PFixture.content, watchSync: .notRequested, recommendations: PFixture.recommendation)
        let result = try BackupService.merge(BFixture.file(BFixture.data(pending: other)), into: BFixture.data(pending: PFixture.plan))
        #expect(result.data.preparation.pendingPlan == PFixture.plan)
        #expect(result.notices.contains { $0.contains("已有本机待练") })
    }
    @Test("新设备仅知备份时状态，恢复待练必须重新同步且不自动开练") func restoredPendingRequiresSyncWithoutInventedDeletion() throws {
        let result = try BackupService.merge(BFixture.file(BFixture.data(pending: PFixture.plan)), into: PFixture.initial)
        let plan = try #require(result.data.preparation.pendingPlan)
        #expect(plan.watchSync == .notRequested && plan.recommendations == PFixture.plan.recommendations)
        #expect(result.data.trainings.isEmpty)
    }
    @Test("导入不补写健康或重建任务；本机已有任务继续有效") func importNeverWritesHealthOrRebuildsJobs() async throws {
        let repo = try PFixture.repository(PFixture.fake()), health = FakeHealthService(), journal = PFixture.fake()
        let coordinator = try HealthCoordinator(repository: repo, service: health, journalStore: journal)
        let bytes = try BackupService.export(BFixture.data(trainings: [PFixture.record(status: .saved)]))
        _ = try repo.importBackup(bytes); _ = try repo.importBackup(bytes)
        try await coordinator.retryRecoverableWrites()
        #expect(health.saveCalls == 0 && journal.disk.bytes == nil)
        let localID = SessionID(UUID())
        try repo.stage(PFixture.record(id: localID)); try repo.retry(id: localID)
        health.saveOutcomes = [.failure, .success]
        try await coordinator.localTrainingEnded(localID)
        _ = try repo.importBackup(bytes)
        try await coordinator.retryRecoverableWrites()
        #expect(health.workouts.count == 1 && health.workouts[localID] != nil && health.workouts[PFixture.id] == nil)
    }
    @Test("既有库全空个人资料仍保留本机；只有新库恢复整份资料") func existingEmptyPersonalProfileIsNotAssumedNew() throws {
        let incoming = BackupFile(contents: try BackupContents(trainings: [], deletedTrainings: [], abilities: PFixture.initial.abilities,
            personalProfile: PersonalProfile(nickname: "虚构用户", birthMonth: nil, sex: nil, height: nil, bodyWeight: nil),
            pendingPlan: nil, retiredPlans: []))
        #expect(try BackupService.merge(incoming, into: PFixture.initial).data.personalProfile == PFixture.initial.personalProfile)
        #expect(try BackupService.merge(incoming, into: PFixture.initial, isNewLibrary: true).data.personalProfile == incoming.contents.personalProfile)
    }

}
