import Foundation
import Testing
import SlashWODCore
import SlashWODConnectivity
import SlashWODWorkout
import SlashWODPersistenceTestSupport

@MainActor private final class PlanSessionDouble: PlanConnectivitySession {
    var isActivated = true
    var isReachable = false
    var planAvailabilityIssue: String?
    var receivedPlanContext: Data?
    var context: Data?
    var messages: [Data] = []
    var receipts: [Data] = []
    var failContext = false
    var messageReply: Result<Data, Error> = .failure(SyncError.identityMismatch)
    func updatePlanContext(_ data: Data) throws {
        if failContext { throw SyncError.invalidInbox }
        context = data
    }
    func sendPlanData(_ data: Data, completion: @escaping @MainActor @Sendable (Result<Data, Error>) -> Void) {
        messages.append(data); completion(messageReply)
    }
    func enqueuePlanReceipt(_ data: Data) { receipts.append(data) }
}

@MainActor private final class BackgroundRig {
    let session = PlanSessionDouble()
    let order = try! PhonePlanConfirmationOrder(store: FaultInjectingDocumentStore(disk: .init()))
    let store = FaultInjectingDocumentStore(disk: .init())
    var inboxes: [UInt64: FaultInjectingDocumentStore] = [:]
    lazy var channel = BackgroundPlanChannel(session: session)
    lazy var watch = try! WatchPlanPreparation(store: store, inboxStore: { [unowned self] transfer in
        if let store = inboxes[transfer.revision] { return store }
        let store = FaultInjectingDocumentStore(disk: .init()); inboxes[transfer.revision] = store; return store
    })
    func fixture(_ label: String = "A", adviceRepeat: Int = 1) throws -> ConfirmedPlan {
        // 完全虚构的三部分课表，包含按部分建议和确认时单位；不使用个人记录或照片。
        func section(_ text: String) -> TrainingSection { TrainingSection(text: text, unitStatus: .explicitInText, defaultWeightUnit: .kg) }
        return try ConfirmedPlan(id: PlanID(UUID()), version: PlanVersionID(UUID()), enteredOn: CalendarDay(year: 2026, month: 10, day: 28),
            content: TrainingContent(strengthAndSkill: section("\(label) 前蹲 Front Squat 5 × 5 @ 50 kg；每组间休息 2 分钟\n技巧：倒立走 4 × 10 m"),
                wod: section("AMRAP 15 min\n10 Wall Balls 6 kg\n12 Box Jumps 50 cm\n200 m Run"),
                conditioning: section("3 轮：12 次俯身划船 20 kg、30 秒平板支撑；组间休息 60 秒")), watchSync: .notRequested,
            recommendations: RecommendationSet(items: [], insufficient: [], freshness: .current, generation: .completed,
                partTexts: PartAdviceTexts(strengthAndSkill: String(repeating: "虚构建议：先用轻重量检查动作，保持稳定节奏，仅供参考。", count: adviceRepeat),
                    wod: "虚构建议：保持均匀节奏；跳箱可改为踏箱。", conditioning: "虚构建议：保留动作质量，按需休息。")))
    }
    func transfer(_ plan: ConfirmedPlan) throws -> ConfirmedPlanTransfer {
        try order.transfer(SyncPacket(channel: .preparation, sequence: 1,
            message: DeviceMessage(id: MessageID(UUID()), sessionID: SessionID(UUID()), planVersion: plan.version, payload: .plan(plan))), currentPlan: plan)
    }
    func wire() { channel.receivePlan = { [unowned self] transfer in try await watch.receive(transfer) } }
}

@MainActor struct BackgroundPlanTests {
    @Test("后台只保留最新课表，手机退出后 Watch 从 receivedApplicationContext 接收并排队回执")
    func latestContextAndQueuedReceipt() async throws {
        let r = BackgroundRig(); r.wire()
        let old = try r.transfer(r.fixture("旧版")), latest = try r.transfer(r.fixture("新版"))
        var queued = 0
        r.channel.send(old) { if case .backgroundQueued = $0 { queued += 1 } }
        r.channel.send(latest) { if case .backgroundQueued = $0 { queued += 1 } }
        #expect(queued == 2 && r.session.messages.isEmpty)
        #expect(try JSONDecoder().decode(ConfirmedPlanTransfer.self, from: #require(r.session.context)) == latest)
        r.session.receivedPlanContext = r.session.context
        await r.channel.activationCompleted()
        #expect(r.watch.current == latest)
        #expect(r.session.receipts.count == 1)
        let receipt = try JSONDecoder().decode(SyncPacket.self, from: #require(r.session.receipts.first))
        #expect(receipt.message.planVersion == latest.packet.message.planVersion)
        #expect(r.watch.acceptedPlan?.watchSync == .acknowledged(version: latest.packet.message.planVersion))
    }
    @Test("busy 保留上下文，训练结束后处理最新课表，重复投递不重复落盘")
    func busyDefersAndDuplicateIsIdempotent() async throws {
        let r = BackgroundRig(); r.wire()
        var busy = true
        r.channel.canReceivePlan = { !busy }
        let old = try r.transfer(r.fixture("旧版")), latest = try r.transfer(r.fixture("新版"))
        await r.channel.receiveContext(try JSONEncoder().encode(old))
        r.session.receivedPlanContext = try JSONEncoder().encode(latest)
        await r.channel.receiveContext(try #require(r.session.receivedPlanContext))
        #expect(r.watch.current == nil && r.session.receipts.isEmpty)
        busy = false
        await r.channel.retryReceivedContext()
        #expect(r.watch.current == latest)
        let writes = r.store.attempts.count
        let inboxWrites = r.inboxes[latest.revision]?.attempts.count
        await r.channel.retryReceivedContext()
        #expect(r.store.attempts.count == writes)
        #expect(r.inboxes[latest.revision]?.attempts.count == inboxWrites)
        #expect(r.session.receipts.count == 2) // 同一个领域回执，生产适配器会合并尚在队列中的重复项。
    }
    @Test("receivePlan 抛 busy 或落盘错误后不丢上下文，下一次可准备时重试")
    func throwingReceiverRetainsContext() async throws {
        let r = BackgroundRig()
        let transfer = try r.transfer(r.fixture())
        r.session.receivedPlanContext = try JSONEncoder().encode(transfer)
        var blocked = true
        r.channel.receivePlan = { transfer in
            if blocked { throw WorkoutDeviceError.busy }
            return try await r.watch.receive(transfer)
        }
        await r.channel.activationCompleted()
        #expect(r.watch.current == nil && r.session.receipts.isEmpty)
        blocked = false
        await r.channel.retryReceivedContext()
        #expect(r.watch.current == transfer && r.session.receipts.count == 1)
    }

    @Test("busy 期间进程终止，重新建立通道仍可读取系统持有的上下文")
    func restartWhileBusy() async throws {
        let r = BackgroundRig(); r.wire()
        r.channel.canReceivePlan = { false }
        let transfer = try r.transfer(r.fixture())
        r.session.receivedPlanContext = try JSONEncoder().encode(transfer)
        await r.channel.activationCompleted()
        let restarted = BackgroundPlanChannel(session: r.session)
        restarted.receivePlan = { try await r.watch.receive($0) }
        await restarted.activationCompleted()
        #expect(r.watch.current == transfer)
    }
    @Test("可达走即时回执；即时链路失败仍保留已提交的后台上下文")
    func reachableAndFailureFallback() throws {
        let r = BackgroundRig()
        let transfer = try r.transfer(r.fixture())
        r.session.isReachable = true
        let p = transfer.packet
        let receipt = SyncPacket(channel: p.channel, sequence: p.sequence,
            message: try DeviceMessage(id: p.message.id, sessionID: p.message.sessionID, planVersion: p.message.planVersion,
                payload: .receipt(replyTo: p.message.id, result: .applied)))
        r.session.messageReply = .success(try JSONEncoder().encode(receipt))
        var received: SyncPacket?
        r.channel.send(transfer) { if case .reply(let p) = $0 { received = p } }
        #expect(received == receipt && r.session.messages.count == 1)
        r.session.messageReply = .failure(SyncError.identityMismatch)
        var queued = false
        r.channel.send(transfer) { if case .backgroundQueued = $0 { queued = true } }
        #expect(queued && r.session.context != nil)
    }
    @Test("后台回执可达时即时发送；失败后回落排队", arguments: [false, true])
    func receiptRouting(fail: Bool) async throws {
        let r = BackgroundRig(); r.wire()
        let transfer = try r.transfer(r.fixture())
        let receipt = try #require(await r.watch.receive(transfer))
        let bytes = try JSONEncoder().encode(receipt)
        r.session.isReachable = true
        r.session.messageReply = fail ? .failure(SyncError.identityMismatch) : .success(bytes)
        await r.channel.receiveContext(try JSONEncoder().encode(transfer))
        #expect(r.session.messages.count == 1)
        #expect(r.session.receipts.count == (fail ? 1 : 0))
    }
    @Test("激活前只暂存最新请求；激活后才投递并显示已发出")
    func activationOrdering() async throws {
        let r = BackgroundRig()
        r.session.isActivated = false
        let old = try r.transfer(r.fixture("旧")), latest = try r.transfer(r.fixture("新"))
        var oldQueued = false, newQueued = false
        r.channel.send(old) { if case .backgroundQueued = $0 { oldQueued = true } }
        r.channel.send(latest) { if case .backgroundQueued = $0 { newQueued = true } }
        #expect(r.session.context == nil && !newQueued)
        r.session.isActivated = true
        await r.channel.activationCompleted()
        #expect(!oldQueued && newQueued)
        #expect(try JSONDecoder().decode(ConfirmedPlanTransfer.self, from: #require(r.session.context)) == latest)
    }
    @Test("未安装、未配对或上下文写入错误真实报告失败", arguments: ["未配对", "未安装", "超限"])
    func backgroundSendFailure(reason: String) throws {
        let r = BackgroundRig()
        if reason == "超限" { r.session.failContext = true } else { r.session.planAvailabilityIssue = reason }
        var failed = false
        r.channel.send(try r.transfer(r.fixture())) { if case .notSent = $0 { failed = true } }
        #expect(failed && r.session.context == nil && r.session.messages.isEmpty)
    }
    @Test("已使用／已删除训练所用课表及旧版本在重启后不会复活")
    func consumedAndReplacedDoNotReturn() async throws {
        let r = BackgroundRig(); r.wire()
        let old = try r.transfer(r.fixture("已开练"))
        _ = try await r.watch.receive(old)
        try r.watch.markConsumed(old.packet.message.planVersion)
        let reopened = try WatchPlanPreparation(store: FaultInjectingDocumentStore(disk: r.store.disk),
            inboxStore: { r.inboxes[$0.revision]! })
        #expect(try await reopened.receive(old) == nil)
        let new = try r.transfer(r.fixture("下一课表"))
        _ = try await r.watch.receive(new)
        #expect(try await r.watch.receive(old) == nil)
        #expect(r.watch.current == new)
    }
    @Test("真实结构虚构课表和建议测量 JSON／二进制 property list 字节数，不截断大文本")
    func payloadMeasurements() throws {
        let r = BackgroundRig()
        for repetitions in [1, 1000] {
            let transfer = try r.transfer(r.fixture(adviceRepeat: repetitions))
            let data = try JSONEncoder().encode(transfer)
            let plist = try PropertyListSerialization.data(fromPropertyList: ["slashwod.plan.v1": data], format: .binary, options: 0)
            print("061 fixture adviceRepeat=\(repetitions): JSON=\(data.count) bytes; binary plist=\(plist.count) bytes")
            #expect(try JSONDecoder().decode(ConfirmedPlanTransfer.self, from: data) == transfer)
            if repetitions == 1 { #expect(plist.count < 10_000) } else { #expect(plist.count > 65_536) }
        }
    }
}
