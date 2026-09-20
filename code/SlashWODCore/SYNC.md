# T06 同步协调与接线

入口：Core 的 [Sync](Sources/SlashWODCore/Sync/)、独立 [WatchConnectivity 适配器](Sources/SlashWODConnectivity/WatchConnectivityPlanTransport.swift)、[确定性假传输](Sources/SlashWODSyncTestSupport/DeterministicSyncTransport.swift)。T02 `Domain/`、T03 `Session/` 均未修改。任务与真实输出见 [009](../../codingplan/009-跨设备同步.md)，逐条测试见 [需求对照表](../Tests/需求对照表.md#t06-跨设备同步)。

## 协议与确认

`DeviceSyncTransport` 定义在 Core，仅依赖 Foundation，运行在 MainActor。`SyncPacket` 包装原有 `DeviceMessage`，增加准备／镜像通道、镜像连接代次 UUID 和单发送方向递增序号。消息内容、会话 ID、版本、回执和 delivery 完全复用 T02；没有第二套“同步成功”枚举。课表版本 UUID 只比较是否相等，不排序。

`SyncCoordinator` 先记录 `awaitingAcknowledgement` 再调用传输。只有回执的通道、实例、序号、sessionID、planVersion 和 replyTo 全部匹配时，才变为 `confirmed(receipt:)`。**confirmed 中的 rejected 表示已确认拒绝，不是操作成功**；上层须检查 receipt。匹配的 applied 才能证明操作成功，更新课表仍经过 `ConfirmedPlan` 构造校验。回执不会自行修改手机的运行／暂停状态，实际状态由镜像数据对齐。

- 发送前明确不可达：返回 `failed` 与到手表操作提示，不调用传输、不保留 payload、不建立 pending。确定尚未提交的 `notSent` 同样不重试。
- 调用系统发送 API 后无法证明结果：`unconfirmed` 只记录诊断，不改 awaiting。没有超时转失败、自动重试、离线控制队列或重连 drain。
- sender 的 pending 只保留回执关联元数据和提示，不持有可重放的 SessionCommand。命令类型只存在于本次传输及接收端去重证据中。
- 新建 sender 会把传入课表的历史同步标记重置为 notRequested；恢复／备份不能直接授予开练资格。发送方未决操作没有跨进程自动恢复／重试，重启后的核对呈现仍由 T07／T11 衔接，不能宣称之前成功或失败。

## 接收、顺序与持久化

`SyncReceiver` 使用 T05 的 `PersistenceDocumentStore` 原子比较／替换接口，**必须分配单独的 store／SwiftData URL**。其同步账本 v1 与 T02 `PersistenceDocument` 分开，不能将它写入训练库所在的同一文档槽。一个本机 store 由一个接收器串行持有；版本未知、读取错误、损坏、旧写入者冲突均抛错，不删库或伪造回执。

每包先调用原有 `DeviceMessage.disposition`，检查预期会话、课表版本、已处理 ID。相同 ID 不同包明确拒绝；相同包返回已存结果，不再产生效果。镜像通道每个实例维护已见最大序号，晚到的较旧命令拒绝执行，不缓存等待重排；较新的命令是否合法交给执行器／T03 核对。

课表内容与 applied 回执同一原子写入后才可返回；`acceptedPlan` 只暴露当前预期 session/version 的已存课表。因此收到课表前 Watch 无可开始的内容；Watch 已实际收到并存妥、但手机丢回执时，Watch 可独立使用本地已确认内容，手机仍待确认。

命令先原子预留 ID，随后异步调用注入的执行器一次，再原子保存 ID＋最终结果才回执。执行器返回 nil、执行中退出或结果写失败，留下未决预留；重建 receiver、再次投递也不重做。这里保障 **at-most-once 及不冒报成功**，不承诺系统副作用与磁盘事务能原子提交。T07 必须根据实际系统状态核验未决结果；不能简单“重试一次”填补未知。异步重入时同消息仍未决，另一命令明确拒绝、不排队。已经交给设备执行器的操作可能在断连后完成，本层不会假装将它撤销。

## T07／T11 接入次序

1. 准备阶段：为本次待练分配拟用 sessionID，建立当前已确认 planVersion 关联，构造 sender 和 preparation receiver；版本更新时显式调用 `replacePlan`／`expectPreparation`。后者必须来自业务确认的当前关联，不能从任意晚到消息反推。当前版本在 Watch 的初始协商、并发编辑与 Watch 开始的整条设备接线需由 T11／T07 完成；未接线前不能宣称真实两端已实现此并发保障。
2. WatchConnectivity adapter 的 `receivePlan` 转交 `SyncReceiver.receive`。在独立同步 store 中成功落课表才回 applied。T11 可将 `acceptedPlan` 作为准备入口；同步库与训练库之间的业务投影不应先行伪造确认。设置 receiver 后显式 `activate()`，sender 显式 `sendPlan(id:)`。
3. 每次 HK 镜像 handler 得到新实例，双方重新握手一个连接代次 UUID。创建只绑定本次 HK 实例的 transport，调用 sender `attachMirror`、receiver `replaceMirror`（首次构造后无需 replace）。先验证同一会话／课表版本与 Watch 实际状态，再调用两侧 `alignMirror`。T07 必须核实证据，不能传入手机猜测状态或复用旧实例快照。
4. 断连必须通知 `disconnectMirror(instance:)`。sender 将旧未决状态移至 `retiredDeliveries`（仍 awaiting），移除可用远端状态；新实例不继承待确认操作，旧回调被代次过滤。receiver 在旧实例失效后拒绝重新 align，必须换新代次。实际镜像传输不能排队或重放遥控指令；系统“已发送”回调只能是传输事实。
5. 接收端注入的 `apply` 由 T07 负责：把 SessionCommand 映射到 T03 动作，核实 HealthKit 实际结果后才返回 applied；不能把 reducer 成功或 HK send 成功当设备控制成功。`confirmEnd` 已表示用户在操作端两步确认，T07 映射到 T03 的 requestEnd／confirmEnd；手机 start 仍受 D-04 门禁，不在 T06 开放。测试执行器用真实 T03 reducer 模拟设备结果，不是 HealthKit 实现。
6. `MirrorDataStatus.aligned` 只表示会话状态已对齐，**不证明当前心率有效**；断连或上层明确报告未更新分别暴露 disconnected／notUpdated。实际读数、更新时间、未更新检测阈值及镜像序列化属于 T07，不在这里虚构心率或设定秒数。

## 真实适配器边界与依据

适配器只允许 `.preparation + .plan`，使用 `WCSession.sendMessageData` 的 reply handler 返回领域回执；没有后台转移 API 或训练控制后备通道。Apple 文档与 Xcode 27 SDK `WCSession.h` 指出发送错误回调也可用于回执收不到，所以调用 API 后的错误一律保留未确认。delegate 为非主串行队列；实现显式切 MainActor，发送 completion 使用 `@Sendable`，ObjC reply block 用不可变封装跨 actor。

依据：[Apple sendMessageData](https://developer.apple.com/documentation/watchconnectivity/wcsession/sendmessagedata(_:replyhandler:errorhandler:))、[Apple isReachable](https://developer.apple.com/documentation/watchconnectivity/wcsession/isreachable)、[Apple 镜像 handler](https://developer.apple.com/documentation/healthkit/hkhealthstore/workoutsessionmirroringstarthandler)。本机实际检查 iPhoneOS 27 SDK `WatchConnectivity.framework/Headers/WCSession.h` 的 sendMessage/errorHandler 语义、delegate 队列与激活接口；镜像新实例规则也沿用已有 [HealthKit 核查第四节](../../docs/healthkit-权限与会话核查.md#四-镜像与两端操作对需求的正面发现)。

两端 App target 已依赖 `SlashWODConnectivity`，标准 `check.sh` 的包测试自动包含新测试 target，iOS/watchOS 构建会编译真实 adapter（macOS 不提供 WC，文件按平台条件编译）。**未做真实 WatchConnectivity 真机验证，未实现 HK 镜像适配器、App 业务接线或界面。** SDK 独立编译不能替代真机收发、配对切换、激活和后台验收。

## 确定性故障注入

`DeterministicSyncTransport.faults` 按顺序选择 deliver、notDelivered、replyLost、duplicate、hold；全部由 `deliver(at:)` 手动推进。选择索引可复现乱序，传旧版本 payload 可复现过期；`disconnect()` 丢弃尚未交付的包并报告未知，`reconnect()` 只恢复可达性，不发送任何包。`injectReply` 用于旧代次／错误身份／重复回调。submitted、delivered、inFlightCount、queuedForReconnectCount 与执行器效果都可断言；测试不只检查返回了失败。

没有新增依赖、自动重试规则或超时值。待确认的是用户如何处置长期待确认（核对入口／主动再次操作的提示）、心率未更新阈值；时间对齐和并发编辑／开练的设备证据由 T07 真机验证后落实。本层保持未知，不将缺省参数当产品决定。
