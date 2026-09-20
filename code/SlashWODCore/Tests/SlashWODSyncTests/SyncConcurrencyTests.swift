import Foundation
import SlashWODCore
import Testing

@MainActor
private final class ApplyGate {
    private var entered = false
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    func suspend() async {
        entered = true
        entryWaiter?.resume()
        entryWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
    }
    func waitForEntry() async {
        if entered { return }
        await withCheckedContinuation { entryWaiter = $0 }
    }
    func release() { releaseWaiter?.resume(); releaseWaiter = nil }
}

@Suite("T06 异步接收与实例失效") @MainActor
struct SyncConcurrencyTests {
    @Test("执行等待期间重复投递不二次执行，新命令明确拒绝且不排队")
    func reentrantDeliveryCannotApplyTwiceOrQueueAnotherCommand() async throws {
        let r = try SyncRig(); try r.connect()
        let gate = ApplyGate()
        let packet = try SyncFixture.packet(id: 50)
        let task = Task { @MainActor in
            try await r.commandReceiver.receive(packet) { command in
                await gate.suspend()
                return r.apply(command)
            }
        }
        await gate.waitForEntry()
        let duplicate = try await r.commandReceiver.receive(packet) { r.apply($0) }
        #expect(duplicate == nil && r.applied.isEmpty)
        let next = try SyncFixture.packet(id: 51, command: .confirmEnd, sequence: 2)
        let rejected = try await r.commandReceiver.receive(next) { r.apply($0) }
        #expect(rejected?.message.payload == .receipt(replyTo: next.message.id,
            result: .rejected(.explained("前一操作尚未完成，请核对手表状态"))))
        gate.release()
        _ = try await task.value
        #expect(r.applied == [.pause] && r.state.phase == .active)
        let repeated = try await r.commandReceiver.receive(next) { r.apply($0) }
        #expect(repeated == rejected && r.applied == [.pause])
    }

    @Test("处理期间换镜像实例：旧操作结果只留账本，不回到新连接")
    func reconnectDuringApplicationCannotDeliverOldResultToNewInstance() async throws {
        let r = try SyncRig(); try r.connect()
        let gate = ApplyGate()
        let packet = try SyncFixture.packet(id: 52)
        let task = Task { @MainActor in
            try await r.commandReceiver.receive(packet) { command in
                await gate.suspend()
                return r.apply(command)
            }
        }
        await gate.waitForEntry()
        r.commandReceiver.disconnectMirror(instance: SyncFixture.instance)
        #expect(throws: SyncError.identityMismatch) {
            try r.commandReceiver.alignMirror(instance: SyncFixture.instance,
                sessionID: SyncFixture.session, planVersion: SyncFixture.version)
        }
        try r.commandReceiver.replaceMirror(instance: SyncFixture.secondInstance)
        try r.commandReceiver.alignMirror(instance: SyncFixture.secondInstance,
            sessionID: SyncFixture.session, planVersion: SyncFixture.version)
        gate.release()
        #expect(try await task.value == nil)
        #expect(r.applied == [.pause]) // 换实例前已经交给执行器的操作，不谎称被撤销。
        let stale = try await r.commandReceiver.receive(packet) { r.apply($0) }
        #expect(stale == nil && r.applied.count == 1)
    }
}
