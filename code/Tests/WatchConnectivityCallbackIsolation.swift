// 032 最小复现：模拟 ObjC 非 Sendable 回调从后台执行；不访问真实 WCSession。
// swiftc -swift-version 6 -Xfrontend -enable-actor-data-race-checks -parse-as-library
// 不带 -D FIXED 应 SIGTRAP；带 -D FIXED 应输出 true 并正常退出。
import Foundation
final class CallbackBox: @unchecked Sendable {
    let callback: (Data) -> Void
    init(_ callback: @escaping (Data) -> Void) { self.callback = callback }
    func fire() { callback(Data()) }
}
@MainActor func healthReply() async -> Bool {
    await withCheckedContinuation { continuation in
#if FIXED
        let box = CallbackBox { @Sendable data in continuation.resume(returning: data.isEmpty) }
#else
        let box = CallbackBox { data in continuation.resume(returning: data.isEmpty) }
#endif
        Task.detached { box.fire() }
    }
}
@main struct Repro {
    static func main() async { print(await healthReply()) }
}
