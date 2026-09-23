# 032：Watch 启动闪退

- 状态：待验收
- 反馈：031 安装后用户点击 Watch App 闪退。
- 范围：读取崩溃堆栈定位并修复，保留本地训练数据，不卸载或清空。
- 证据：systemCrashLogs 列出 2026-09-21 20:56–20:57 的 6 份 SlashWODWatch 崩溃报告；devicectl 启动返回成功不能视为进程持续存活。
- 当前：提取最新报告首次设备 RSD 分配失败，正在重试。尚未确认根因。

## 根因证据

- 成功读取最新 20:57 报告与 iPhone 同步的 19:01 报告（仅临时目录保留，不提交）。均为后台 WatchConnectivity 回调进入 libswift_Concurrency/libdispatch 的 SIGTRAP。
- 19:01 报告 debug dylib UUID 5DFFF9C1-D085-3B5B-B324-82556676D7EB 与本机构建匹配；atos 将两帧精确还原为 `closure #1 in closure #1 in WatchConnectivityPlanTransport.sendHealthUpdate(_:)` 及 Data 回调 thunk。最新报告 UUID 不同，不对它使用错误符号文件；其调用链结构一致。
- `@MainActor` 类型内创建的未显式 Sendable 的 WCSession ObjC 回调继承主 actor，WCSession 后台调用触发 Swift 6 actor 检查。sendHealthUpdate 与 deleteOnOwner 的 reply/error 四个闭包均补 @Sendable；仅解码并恢复线程安全 continuation，不访问主 actor 状态。原 send 方法已正确声明。
- 用户确认无活动训练。无需卸载或清空数据。

## 验证

- 最小后台回调复现 `code/Tests/WatchConnectivityCallbackIsolation.swift`：开启 actor-data-race-checks，旧闭包进程退出 -5（SIGTRAP），显式 Sendable 输出 true、退出 0。不使用检查开关时该 macOS 最小样例未触发，不能用那次运行证明根因；已保留正确命令说明。此样例模拟回调线程，不等同真 WCSession 测试。
- iOS + watchOS 构建成功；Health/Delivery/Sync 筛选 77 项测试通过；`git diff --check` 通过。
- 两端覆盖安装成功、保留应用数据；新 Watch arm64 debug dylib UUID 29259F7F-A76E-3F99-AB54-D8F2C6930746。
- 当前正在检查启动后的真机进程存活；仍需用户从图标打开验收。

- 真机启动后查到修复版 Watch 进程 PID 744 存活；读取到的最新崩溃报告为 20:59:43（修复版安装之前）。iPhone 已安装，但远程前台启动因锁屏被系统拒绝，需要解锁打开以完成两端同步验收。
