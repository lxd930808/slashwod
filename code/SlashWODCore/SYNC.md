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

## T20 完整记录交付（2026-09-21）

前文“适配器只允许 plan”是 T06 交付时的边界；本任务沿用现有 `preparation` WC 通道扩展接纳 T02 已预留的 `DevicePayload.record`。`SyncCoordinator.sendRecord` 仍通过原 `submit/receive` 校验通道、序号、消息、会话与版本；`confirmed(rejected)` 不是同步成功。没有新传输协议、遥控队列或 T02 schema 变更。

- `TrainingRecordDelivery` 是 T06 的业务接线，使用独立 `record-delivery.json` 保存完整已本地保存的快照与原 `WatchToPhoneSyncStatus`。先持久保存待确认状态才发送，只有匹配 applied 回执且本机确认状态提交成功后展示已同步。首次快照冻结，后续健康补存不改写在途 payload；不承诺本次快照之后的健康状态增量同步。
- 047（2026-10-05）接续：出站箱初始化仍只读取；Watch runtime 在启动／回到前台／WC 激活完成且可达／恢复可达时调用 `retryPending(retaining:)`，补齐本地已保存记录，并重发全部未确认条目。完成回调在健康写入之前交付，不依赖完成页按钮。相同记录的重叠发送合并，回调结束后允许再次重试；旧尝试回调不能改变新尝试。当前 journal 或待练课表更换不影响历史待交付快照。首页始终保留待同步记录入口，使用原生导航／列表。
- 手机每条历史记录使用独立的 T06 `SyncReceiver` 和 `record-inbox-<session>.json`，不修改当前待练/控制会话的预期身份。这里从完整 record 信封建立的是历史数据的接收上下文，不授予开练/控制资格。
- `receiveRecord` 先保存原始快照身份证据，再调用 T05 `stage` 与 `retry`；持久库确认 `.saved` 后才保存 applied 回执。记录是可幂等重复提交的数据，设备控制仍保持 T06 原来的 at-most-once 规则。训练库提交、回执账本提交之间失败后可再次核验落盘事实；不重复建立记录、不覆盖手机后续补记、不复活已删除记录，同身份不同 payload 明确拒绝。
- Watch 库和交付账本的确认提交失败时保留待确认和重试入口。手机入库的同步状态代表本机已收妥，不代表 Watch 已收到回执。中断的 `TrainingConclusion` 原样交付，健康状态仍为 `.notApplicable`。
- `CaptureServices` 配置接收器，iPhone App 初始化即创建这一份服务，覆盖后台启动注册；Watch 仍使用原有 `WatchConnectivityPlanTransport`。真实激活时序、后台唤起、长训练消息体大小上限、锁定落盘与收发延迟转 T21，不能由通用模拟器构建证明。

Apple 依据仍为上文 `sendMessageData` 文档；本次重查 iPhoneOS 27 SDK 的 `WCSession.h:93-97`：errorHandler 同时可能表示发送失败或回执失败，因此提交后的错误继续保持 awaiting，不推断未送达。仅用当前 sendMessageData 接口，无后台文件转移或分包后备机制；若系统拒绝大消息则完整保留并显示可重试，最大可交付训练规模须真机测量。

具名故障注入测试见 `RecordDeliveryTests.swift`，实际检查记录见任务 [019](../../codingplan/019-端到端接线与无障碍.md)。本链路已接线并通过假设备/磁盘验证；当前 Watch App 尚有占位页、准备接收及完整训练 UI 的既有缺口，不能据此宣称整套 AC-24 已打通。

## 024 健康已确认状态增量（G07）

首次完整记录快照仍冻结。新增 `ConfirmedHealthUpdate` 只携带 session、planVersion、startedAt 与已确认的 HealthWorkoutID；只有本地 saved 且健康 `.saved` 的记录可构造。它是健康数据回传，不是 SessionCommand，也不复用遥控队列。

Watch `HealthStatusDelivery` 将增量写入独立原子出站箱；首次完整交付回执、健康补存／前台核对、WC 激活／恢复可达、用户主动重试触发发送。`sendMessageData` 回执必须回显完整增量且手机已确认落盘；缺记录、写失败或回执丢失保留待处理。手机只改健康字段，不覆盖补记、曲线或课表；重复幂等，已删除身份消费消息但不复活记录，已有其他健康 ID 则拒绝。未确认状态从不发送成已保存。

G02 所有暂停、继续、结束继续走原 T06 镜像协调器。上述数据重试不能发送任何控制命令；既有不排队、不重放规则未变。

本机重查 Xcode 27 iPhoneOS SDK `WCSession.h` 的 sendMessageData／replyHandler／errorHandler 和 isReachable（93–97 行附近），沿用 [Apple sendMessageData](https://developer.apple.com/documentation/watchconnectivity/wcsession/sendmessagedata(_:replyhandler:errorhandler:))。当前仍是可达时交互发送，后台投递时机及配对设备行为转 T21，不承诺离线立即同步。

## AC-12：当前中断的直接续练身份

新增 `DevicePayload.continuation`，沿用 `SyncPacket`、`SyncCoordinator` 的 preparation 通道和关联回执；WC 只适配编码及路由，没有第二套传输或训练控制队列。旧 payload 编码不变，两端须使用同一版本；旧 App 无法解码新类型时保持未确认。

Watch 仅从当前 Slot 对应的中断控制器调用 `WorkoutContinuation.prepare`，核实当前接收课表、保存旧记录，然后用空 `WorkoutJournal(plan:)` 创建新准备会话。新 ID 与通知一起提交到 Slot，出站写入失败可重建；通知数据通过 `ContinuationDelivery` 调用 T06 发送。可达回调与手动重试只重发身份数据，不重放开始／暂停／结束。通知没获匹配回执、或回执没落盘时显示“续练身份尚未同步到手机”；课表此前已在 Watch 持久接收的事实与手机身份通知的送达事实分开，离线仍可经用户确认开始独立训练。

手机 `PhoneSessionAssociation` 从原镜像身份文件迁移，要求来源是当前身份、课表及冻结建议完全相符、来源记录确为中断；先经原 `receiveRecord` 幂等保存旧记录，再原子保存新镜像身份及已消费来源，配置镜像后由 T06 返回回执。通知中的旧过程数据仅用于独立旧记录归档，不进入新日志。新完整记录继续走原记录接收器。重复通知可补回执，不能再次消费来源或回退当前镜像；历史页面不提供此入口。

SDK 核对：Xcode 27 `WCSession.h` 的发送／回执失败均可进入 errorHandler，故沿用 `.unconfirmed`；本次未新增 Apple API。真实消息尺寸、后台唤醒、镜像与 WC 到达先后仍在 T21 配对设备验证；包测试覆盖新镜像握手、记录回传、断连与回执故障。

## 024：同一内容版本的建议更新与开练通知

`PlanVersionID` 仍标识已确认的课表内容；建议附件改变不生成新内容版本，也不撤销该版本已有的真实内容回执。`SyncCoordinator.updateRecommendations` 更新实际发送的 plan，经原 preparation 通道发出完整课表；`recommendationsSync` 只接受最新附件消息匹配的回执（session、version、channel、sequence、replyTo），页面分别显示内容和建议状态。首包回执即使晚于附件请求，仍可确认同一内容版本；它不能确认新附件。确认编辑内容仍创建新版本，旧回执无效。

配对信封允许同一 session／内容版本／传输批次的建议更新，T06 收件箱按序号拒绝乱序覆盖。Watch 只更新 ready 且没有在途设备操作的日志，保留已选择的起始部分。实际开练资格依据当前准备身份和已确认内容；附件安装或回执失败不撤销原课表资格。开始后拒绝修改日志，镜像／历史／续练均采用 Watch 的实际开练建议。

手机在 T06 核验实际 active／finished 快照后调用 `CaptureCoordinator.trainingDidStart` → 原 T12 `AdviceCoordinator.trainingDidStart`；同一事务中冻结请求，持久清待练并记 used。冻结先于保存，保存失败也不允许晚到结果写回，后续快照可重试保存。离线未收到镜像时，完整记录或直接续练通知补上同一生命周期，不新增通道，也不排队训练控制命令。手机获知之前无法声称已经取消远端发生之后的本地请求；历史始终取 Watch 冻结快照。

重建手机进程时，同一待练课表复用持久镜像关联中的 session；`PhonePlanConfirmationOrder.resumePreparation` 递增现有 revision，隔离旧进程的数据包并允许新 sender 的序号从 1 开始。没有自动发送、重新确认课表或自动开练。旧文件无需增加必填字段即可读取。恢复其他备份课表仍建立其自己的身份。

## 047 后备通道评估与设备边界

已核查 [Apple WCSession](https://developer.apple.com/documentation/watchconnectivity/wcsession) 及本机 WatchOS SDK `WCSession.h`：`sendMessageData` 要求当前可达；`transferUserInfo` 可排队后台交付，但交付时刻由系统调度，其发送完成不代表 App 仓储已提交，仍须独立应用回执。

本次保留现有持久出站箱与直达回执通道，未采用 `transferUserInfo`。采用它还需要跨进程回执队列、在途去重／过期队列清理及完整记录体量验证；用排队成功冒充落盘成功不可接受。本次已实现用户指定的生命周期和可达事件补发，训练控制仍不排队。应用被终止／挂起且未获运行机会时不保证立即补发；启动／回到前台会再次扫描。长训练消息体上限沿用既有未验证限制，若拒绝则保留记录及手动入口，不删数据、不谎报同步。配对设备的后台行为、10/4 旧记录实际体量须按 [047](../../codingplan/047-Watch训练记录补同步.md) 验收。

## 061 课表后台上下文（2026-10-28）

课表现在可在不可达时交给 `updateApplicationContext`，只保留最新快照；可达仍即时请求／回执，同时更新上下文以覆盖此前未送达版本。激活前不调用传输 API。系统提交成功只记 `backgroundPending`，文案“已发出，打开手表即可查看”，有匹配领域回执才记 acknowledged。超限等实际提交错误仍失败，不截断。

手机独立 `PlanDeliveryLedger` 保存完整请求及状态，恢复 session、sequence 和回执匹配证据；此证据不来自备份。上文“新 sender 总是重置／未决不跨重启”的旧说明对课表由此替代，对镜像控制仍成立。`resumePreparation` 只用于没有新账本证据的旧数据迁移；已有账本沿用序号。内容与建议回执分别核对，旧版本／旧附件回执不能确认新版本／新附件。

Watch 启动、激活、收到上下文及结束忙碌后读取 `receivedApplicationContext`，调用原 `receivePlan`；持久 source/revision、sequence、消息去重及已使用版本冻结阻止旧内容复活。回执可达时 sendMessageData，失败或不可达时 transferUserInfo；只扩展课表回执，047 的完整记录、续练与健康通道不变。

系统后台调度没有时限保证。Apple 文档未给出可依赖的固定大小上限，真实 payload 错误必须显示；Simulator 不支持 transferUserInfo／didReceiveUserInfo。fixture 尺寸、官方依据和配对真机清单见 [061](../../codingplan/061-课表后台同步到Watch.md)。
