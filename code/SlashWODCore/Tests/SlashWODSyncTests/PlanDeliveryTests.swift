import Foundation
import Testing
import SlashWODCore
import SlashWODPersistenceTestSupport

@MainActor private final class QueuedPlanTransport: DeviceSyncTransport {
    let channel = SyncChannel.preparation
    var isReachable = false
    var supportsBackgroundPlans = true
    var packets: [SyncPacket] = []
    func send(_ packet: SyncPacket, completion: @escaping @MainActor @Sendable (SyncTransportResult) -> Void) {
        packets.append(packet); completion(.backgroundQueued)
    }
}

@MainActor struct PlanDeliveryTests {
    @Test("不可达课表交给后台且不记失败；重建手机账本后能核对迟到回执")
    func restartAcceptsLateReceipt() throws {
        let store = FaultInjectingDocumentStore(disk: .init())
        let transport = QueuedPlanTransport(), plan = try SyncFixture.plan()
        var ledger = try PlanDeliveryLedger(store: store)
        var sender = try SyncCoordinator(plan: plan, sessionID: SyncFixture.session, preparation: transport, planDelivery: ledger)
        let id = SyncFixture.id(100)
        #expect(try sender.sendPlan(id: id) == .awaitingAcknowledgement(id))
        #expect(sender.plan.watchSync == .backgroundPending(id))
        let packet = try #require(transport.packets.first)
        ledger = try PlanDeliveryLedger(store: FaultInjectingDocumentStore(disk: store.disk))
        #expect(ledger.session(for: plan) == SyncFixture.session)
        sender = try SyncCoordinator(plan: plan, sessionID: SyncFixture.session, preparation: transport, planDelivery: ledger)
        #expect(sender.plan.watchSync == .backgroundPending(id))
        sender.receivePlanReceipt(try SyncFixture.reply(packet))
        #expect(sender.plan.watchSync == .acknowledged(version: plan.version))
        let restarted = try SyncCoordinator(plan: plan, sessionID: SyncFixture.session, preparation: transport,
            planDelivery: PlanDeliveryLedger(store: FaultInjectingDocumentStore(disk: store.disk)))
        #expect(restarted.plan.watchSync == .acknowledged(version: plan.version))
        try restarted.sendPlan(id: SyncFixture.id(101))
        #expect(transport.packets.last?.sequence == 2)
    }
    @Test("版本、会话、序号、消息身份任一不符都不能确认", arguments: 0..<4)
    func mismatchedReceiptIsIgnored(field: Int) throws {
        let transport = QueuedPlanTransport(), plan = try SyncFixture.plan()
        let sender = try SyncCoordinator(plan: plan, sessionID: SyncFixture.session, preparation: transport,
            planDelivery: PlanDeliveryLedger(store: FaultInjectingDocumentStore(disk: .init())))
        try sender.sendPlan(id: SyncFixture.id(100))
        let p = try #require(transport.packets.first)
        let reply = try SyncFixture.reply(p, replyTo: field == 0 ? SyncFixture.id(999) : nil,
            version: field == 1 ? PlanVersionID(UUID()) : nil, session: field == 2 ? SessionID(UUID()) : nil,
            sequence: field == 3 ? 999 : nil)
        sender.receivePlanReceipt(reply)
        #expect(sender.plan.watchSync == .backgroundPending(SyncFixture.id(100)))
    }
    @Test("旧版回执不能确认新版本，重启也不会恢复旧版本证据")
    func replacedVersion() throws {
        let store = FaultInjectingDocumentStore(disk: .init()), transport = QueuedPlanTransport()
        let old = try SyncFixture.plan(), new = try SyncFixture.plan(version: PlanVersionID(UUID()))
        let ledger = try PlanDeliveryLedger(store: store)
        let sender = try SyncCoordinator(plan: old, sessionID: SyncFixture.session, preparation: transport, planDelivery: ledger)
        try sender.sendPlan(id: SyncFixture.id(100))
        let reply = try SyncFixture.reply(#require(transport.packets.first))
        try sender.replacePlan(new)
        try sender.sendPlan(id: SyncFixture.id(101))
        sender.receivePlanReceipt(reply)
        #expect(sender.plan.watchSync == .backgroundPending(SyncFixture.id(101)))
        #expect(ledger.session(for: old) == nil)
        let resumed = try SyncCoordinator(plan: new, sessionID: SyncFixture.session, preparation: transport,
            planDelivery: PlanDeliveryLedger(store: FaultInjectingDocumentStore(disk: store.disk)))
        resumed.receivePlanReceipt(reply)
        #expect(resumed.plan.watchSync == .backgroundPending(SyncFixture.id(101)))
    }
    @Test("即使课表身份错误复用了版本 UUID，旧回执也不能确认另一课表")
    func anotherPlanWithSameVersionCannotUseReceipt() throws {
        let transport = QueuedPlanTransport(), old = try SyncFixture.plan()
        let sender = try SyncCoordinator(plan: old, sessionID: SyncFixture.session, preparation: transport)
        try sender.sendPlan(id: SyncFixture.id(100))
        let reply = try SyncFixture.reply(#require(transport.packets.first))
        let other = try ConfirmedPlan(id: PlanID(UUID()), version: old.version, enteredOn: old.enteredOn,
            content: old.content, watchSync: .notRequested, recommendations: old.recommendations)
        try sender.replacePlan(other)
        sender.receivePlanReceipt(reply)
        #expect(sender.plan.watchSync == .notRequested)
    }

    @Test("课表回执可确认内容，但旧附件回执不能确认最新版建议")
    func attachmentReceiptAfterRestart() throws {
        let store = FaultInjectingDocumentStore(disk: .init()), transport = QueuedPlanTransport()
        let plan = try SyncFixture.plan()
        let sender = try SyncCoordinator(plan: plan, sessionID: SyncFixture.session, preparation: transport,
            planDelivery: PlanDeliveryLedger(store: store))
        try sender.sendPlan(id: SyncFixture.id(100))
        try sender.updateRecommendations(RecommendationSet(items: [], insufficient: [], freshness: .current,
            generation: .completed, partTexts: PartAdviceTexts(wod: "虚构建议：按稳定节奏完成。")), id: SyncFixture.id(101))
        let restored = try SyncCoordinator(plan: sender.plan, sessionID: SyncFixture.session, preparation: transport,
            planDelivery: PlanDeliveryLedger(store: FaultInjectingDocumentStore(disk: store.disk)))
        restored.receivePlanReceipt(try SyncFixture.reply(transport.packets[0]))
        #expect(restored.plan.watchSync == .acknowledged(version: plan.version))
        #expect(restored.recommendationsSync == .backgroundPending(SyncFixture.id(101)))
        restored.receivePlanReceipt(try SyncFixture.reply(transport.packets[1]))
        #expect(restored.recommendationsSync == .acknowledged(version: plan.version))
    }
    @Test("出站落盘失败不发送，回执落盘失败不冒报已同步，重试可核对")
    func persistenceFailure() throws {
        let store = FaultInjectingDocumentStore(disk: .init(), writes: [.fail]), transport = QueuedPlanTransport()
        let plan = try SyncFixture.plan()
        let sender = try SyncCoordinator(plan: plan, sessionID: SyncFixture.session, preparation: transport,
            planDelivery: PlanDeliveryLedger(store: store))
        #expect(throws: PersistenceError.storageUnavailable) { try sender.sendPlan(id: SyncFixture.id(100)) }
        #expect(transport.packets.isEmpty)
        try sender.sendPlan(id: SyncFixture.id(101))
        let reply = try SyncFixture.reply(#require(transport.packets.first))
        store.writes = [.fail]
        sender.receivePlanReceipt(reply)
        #expect(sender.plan.watchSync == .backgroundPending(SyncFixture.id(101)))
        sender.receivePlanReceipt(reply)
        #expect(sender.plan.watchSync == .acknowledged(version: plan.version))
    }
    @Test("新增状态仍能读取旧持久化枚举编码")
    func legacyStatusDecoding() throws {
        let id = "00000000-0000-0000-0000-000000000100"
        let cases: [(String, PlanSyncStatus)] = [
            (#"{"notRequested":{}}"#, .notRequested),
            ("{\"awaitingAcknowledgement\":{\"_0\":\"\(id)\"}}", .awaitingAcknowledgement(SyncFixture.id(100))),
            ("{\"acknowledged\":{\"version\":\"\(id)\"}}", .acknowledged(version: PlanVersionID(SyncFixture.uuid(100)))),
            (#"{"failed":{"_0":{"unknown":{}}}}"#, .failed(.unknown))
        ]
        for (json, expected) in cases {
            #expect(try JSONDecoder().decode(PlanSyncStatus.self, from: Data(json.utf8)) == expected)
        }
        let pending = PlanSyncStatus.backgroundPending(SyncFixture.id(100))
        #expect(try JSONDecoder().decode(PlanSyncStatus.self, from: JSONEncoder().encode(pending)) == pending)
    }
}
