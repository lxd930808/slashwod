import Foundation
import SlashWODCore
import SlashWODPersistence
import SlashWODPersistenceTestSupport
import SlashWODSyncTestSupport
import Testing

@Suite("060 心率负荷冻结与备份") @MainActor struct HeartRateLoadPersistenceTests {
    func manual(_ value: Double) throws -> PersonalProfile {
        PersonalProfile(nickname: nil, birthMonth: nil, sex: nil, height: nil, bodyWeight: nil,
            manualMaximumHeartRate: try HeartRateValue(value))
    }
    func phone(_ store: any PersistenceDocumentStore) throws -> LocalTrainingRepository {
        try LocalTrainingRepository(store: store, initialData: PFixture.initial, heartRateLoadCalendar: Calendar(identifier: .gregorian))
    }
    @Test("冻结不随资料变化；所有编辑复制、重启和备份恢复保留；旧记录不主动迁移")
    func freezing() throws {
        let store = PFixture.fake(), repository = try phone(store)
        let original = try PFixture.record(part: .strengthAndSkill)
        try repository.savePersonalProfile(manual(200), expecting: PFixture.initial.personalProfile)
        try repository.stage(original); try repository.retry(id: original.id)
        let frozen = try #require(repository.snapshot().contents.trainings.first?.heartRateLoad)
        #expect(frozen.hrMaxUsed?.value.value == 200 && frozen.hrMaxUsed?.source == .manual)
        try repository.savePersonalProfile(manual(180), expecting: manual(200))
        try repository.stage(original)
        try repository.saveNotes(.init(strengthAndSkill: "虚构更改", wod: nil, conditioning: nil), for: original.id, expecting: original.notes)
        try repository.updateHealth(.needsAuthorization, for: original.id)
        try repository.confirmPhoneDelivery(original.id)
        try repository.saveStrengthLog(nil, for: original.id, expecting: nil)
        #expect(try repository.durableRecord(id: original.id)?.heartRateLoad == frozen)
        let reopened = try PFixture.repository(FaultInjectingDocumentStore(disk: store.disk))
        #expect(reopened.snapshot().contents.trainings.first?.heartRateLoad == frozen)
        let restored = try PFixture.repository(PFixture.fake())
        _ = try restored.importBackup(repository.exportBackup())
        #expect(restored.snapshot().contents.trainings.first?.heartRateLoad == frozen)
        #expect(restored.snapshot().contents.personalProfile.manualMaximumHeartRate?.value == 180)
        // 新库导入旧备份，缺省字段仍然可读。
        let legacy = try PFixture.repository(PFixture.fake())
        try legacy.stage(PFixture.record()); try legacy.retry(id: original.id)
        let target = try PFixture.repository(PFixture.fake())
        _ = try target.importBackup(legacy.exportBackup())
        #expect(target.snapshot().contents.trainings.first?.heartRateLoad == nil)
        #expect(target.snapshot().contents.personalProfile.manualMaximumHeartRate == nil)
    }
    @Test("缺资料与首次保存失败也冻结；重试不读取修改后的设置", arguments: [FaultInjectingDocumentStore.WriteOutcome.fail, .partialWrite])
    func missingAndFailure(_ outcome: FaultInjectingDocumentStore.WriteOutcome) throws {
        let store = PFixture.fake(), repository = try phone(store)
        store.writes = [outcome]
        #expect(throws: TrainingSaveError.self) { try repository.stage(PFixture.record()) }
        let snapshot = try #require(repository.snapshot().contents.trainings.first?.heartRateLoad)
        #expect(snapshot.hrMaxUsed == nil && snapshot.result == nil)
        #expect(try repository.durableRecord(id: PFixture.id)?.heartRateLoad == snapshot)
        try repository.savePersonalProfile(manual(190), expecting: PFixture.initial.personalProfile)
        try repository.stage(PFixture.record()); try repository.retry(id: PFixture.id)
        #expect(repository.snapshot().contents.trainings.first?.heartRateLoad == snapshot)
    }
    @Test("回执账本提交失败后重交付保留手机冻结值，不发生身份冲突")
    func redelivery() throws {
        let repository = try phone(PFixture.fake())
        try repository.savePersonalProfile(manual(190), expecting: PFixture.initial.personalProfile)
        let inbox = PFixture.fake()
        let receiver = try SyncReceiver(channel: .preparation, sessionID: PFixture.id, planVersion: PFixture.version, store: inbox)
        let record = try PFixture.record(status: .saved)
        func packet() throws -> SyncPacket {
            SyncPacket(channel: .preparation, sequence: 1, message: try DeviceMessage(id: MessageID(UUID()), sessionID: record.id,
                planVersion: PFixture.version, payload: .record(record)))
        }
        inbox.writes = [.succeed, .fail]
        #expect(throws: PersistenceError.self) { try receiver.receiveRecord(packet(), repository: repository) }
        let frozen = repository.snapshot().contents.trainings.first?.heartRateLoad
        let reply = try receiver.receiveRecord(packet(), repository: repository)
        if case .receipt(_, .applied) = reply?.message.payload {} else { Issue.record("重交付未获成功回执") }
        #expect(repository.snapshot().contents.trainings.first?.heartRateLoad == frozen)
        try repository.deleteTraining(id: record.id, status: .notApplicable)
        let deletedReply = try receiver.receiveRecord(packet(), repository: repository)
        if case .receipt(_, .applied) = deletedReply?.message.payload {} else { Issue.record("删除后重交付未获成功回执") }
        #expect(repository.snapshot().contents.trainings.isEmpty)
    }

    @Test("升级前已有nil记录，重交付不补算；初次保存即携带数值")
    func legacyRedelivery() throws {
        let store = PFixture.fake()
        let legacy = try PFixture.repository(store)
        let record = try PFixture.record(status: .saved)
        try legacy.stage(record.deliveryCopy(localSave: .notSaved, phoneSync: .acknowledged))
        try legacy.retry(id: record.id)
        let repository = try phone(store)
        try repository.savePersonalProfile(manual(200), expecting: PFixture.initial.personalProfile)
        let receiver = try SyncReceiver(channel: .preparation, sessionID: PFixture.id, planVersion: PFixture.version, store: PFixture.fake())
        let packet = SyncPacket(channel: .preparation, sequence: 1, message: try DeviceMessage(id: MessageID(UUID()), sessionID: record.id,
            planVersion: PFixture.version, payload: .record(record)))
        _ = try receiver.receiveRecord(packet, repository: repository)
        #expect(repository.snapshot().contents.trainings.first?.heartRateLoad == nil)
        let fresh = try phone(PFixture.fake())
        try fresh.savePersonalProfile(manual(200), expecting: PFixture.initial.personalProfile)
        let staged = try fresh.stage(PFixture.record())
        #expect(staged.localSave == .notSaved && staged.heartRateLoad?.hrMaxUsed?.value.value == 200)
        #expect(try fresh.durableRecord(id: staged.id)?.heartRateLoad == staged.heartRateLoad)
    }

    @Test("资料输入允许清空、拒绝非数字；最大心率不进入AI输入")
    func draftAndPrivacy() throws {
        var draft = try PersonalProfileDraft(profile: manual(190), preferences: .init(weightUnit: .kg))
        draft.manualMaximumHeartRate = "200"
        #expect(try draft.confirmed().manualMaximumHeartRate?.value == 200)
        draft.manualMaximumHeartRate = ""
        #expect(try draft.confirmed().manualMaximumHeartRate == nil)
        draft.manualMaximumHeartRate = "NaN"
        #expect(throws: ProfileInputError.self) { try draft.confirmed() }
        draft.manualMaximumHeartRate = "0"
        #expect(throws: ProfileInputError.self) { try draft.confirmed() }
        let request = try AdviceRequest(version: PFixture.version, content: PFixture.content, subjects: [],
            currentAbilities: [], profile: manual(190), aiEnabled: true,
            consent: AIConsent(courseParsing: true, abilityRecommendations: true, bodyInformation: true, providerModelTraining: true))
        #expect(request.body.isEmpty)
        #expect(!String(decoding: try JSONEncoder().encode(request), as: UTF8.self).contains("manualMaximumHeartRate"))
        // 旧个人资料JSON无新增字段仍解码。
        let profile = try JSONDecoder().decode(PersonalProfile.self, from: Data("{}".utf8))
        #expect(profile.manualMaximumHeartRate == nil)
    }
}
