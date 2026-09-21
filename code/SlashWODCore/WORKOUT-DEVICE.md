# T07 Watch 训练设备接线

入口为 [WorkoutController](Sources/SlashWODWorkout/WorkoutController.swift)、[设备协议](Sources/SlashWODWorkout/WorkoutSessionDevice.swift)、[HealthKit 实现](Sources/SlashWODHealthKit/HealthKitWorkoutDevice.swift) 和 [确定性假实现](Sources/SlashWODWorkoutTestSupport/FakeWorkoutDevice.swift)。T02 Domain、T03 Session、T04 Statistics、T06 Sync 均未修改。没有新增第三方依赖。

## 状态与设备边界

- `WorkoutController.state` 是唯一的 T03 状态；设备不维护另一套训练阶段／暂停时间线。`busy` 只防止异步副作用重入，`requiresRecovery` 只阻止未经核实的磁盘恢复状态继续接收控制。
- 开始只有 `start(id:at:)`。它自行检查必要授权，真实 adapter 再检查一次；没有接受调用方 `.ready` 的设备开始入口，没有计时降级。远端 `.start` 明确拒绝；未实现 `startWatchApp`。
- 先用 T03 检查动作是否合法，再原子写 pending，执行原生效果，等 delegate／API 确认后，以实际生效日期接纳 T03 输入。开始／暂停／继续等异步操作尚未确认时，不提前改变 UI 状态或返回 applied。设备错误或落盘结果不明时，T06 命令预留仍为未确认，不重放。
- 开始配置使用 `crossTraining + unknown location`；自由文本不足以断言整个阶段的运动类型／室内外。interval 活动与主会话使用同一 activityType（Apple API 要求）。初段和正式推进调用 `beginNewActivity`；推进和结束先 `endCurrentActivity`。显式采集心率／活动能量后，每次推进重新维持这两种采集类型。
- **撤销边界**：HKWorkoutBuilder 没有删除已添加 activity 的 API。当前实现修正当前 activity 的归属 metadata，并标明 correctedByUndo；App 合并后的边界严格来自 T03。原生活动仍保留误切痕迹，**不能直接用它们冒充撤销后的分段／统计**。T16 若要把最终分段写入健康，需先解决原生活动整理方式；是否对外写分段仍待确认，T07 不调用 `finishWorkout`。
- 正常结束以确认点击时刻停止记录；先 stopActivity／endCollection，T06 结束回执与最终快照提交后再 `completeEnd → endConfirmedSession → HKWorkoutSession.end`，避免提前关闭镜像通道。直接调用 `applyRemote` 的集成方必须在处理回执后调用 `completeEnd`，正式 `WorkoutMirrorBinding` 已接线；本地结束自动执行收尾。`endCollection` 错误作为独立 `collectionIssue` 留给 T16，不能让已停止的训练重新计时。不可恢复的记录沿用 T03 的 `.notApplicable`，不创建健康训练补存任务。

## 中断证据与持久化

中断事件**始终**选择 `.appLastKnownOnly`，不会拿发现时间、重开时间、错误回调时间或心率日期构造 `.deviceConfirmedThrough`，也不会先补 checkpoint 再中断。

正常 checkpoint／恢复的 `WorkoutEvidence` 来自同一原生 session 的：builder 中持久身份（sessionID、planVersion、startedAt）、session.startDate、当前 running/paused、当前 activity 归属以及 builder.workoutEvents 中不存在可靠截止后的未记账暂停／继续。全部匹配才准推进；这套 SDK 观测的真实时序、历史完整性与恢复连续性 **未验证**，必须故障注入实测。查询心率不参与这项证明。

`WorkoutJournal` v1 保存已接纳的 T03 输入、真实传感数据及 pending；解码后重新调用原 reducer 重建，不复制状态字段或修改 T03 Codable。连续 checkpoint 会压缩为最后一个。系统副作用前必须完成 pending 写入；崩溃后发现 pending 不重做该操作，而保守保存中断记录。只确认了开始请求、尚未确认成功的崩溃不制造成功训练记录。

恢复只从 `WKApplicationDelegate.handleActiveWorkoutRecovery()` 进入，调用系统恢复 API；非 nil 后重新取 builder、重建 datasource、重设两种 delegate，再核验身份／计时状态／阶段。nil、错误、不匹配或未决操作均保守中断，保留旧可靠截止。成功恢复保留原 ID、阶段、暂停和快照，传感空白写成 `HeartRateGap`。普通初始化只加载资料，**不会声称恢复**；非恢复启动的孤儿处理入口为 `finishUnrecoverableLaunch`，与系统回调的最终启动调度仍须 T14／T21 核验，不能按随意延迟猜“系统不会恢复”。

设备日志与镜像 inbox 使用独立 `WorkoutFileStore`（App 私有文件、原子替换、旧写入者比较、首解锁后可访问），不能写入 T05 的 SwiftData 文档槽；**实际 T05 SwiftData store 会检查 T02 编码**，并非通用字节容器。正常结束和中断完成后由注入的 T05 repository 保存，日志仍是额外恢复依据。App 入口使用独立的 `trainings.store`。保存错误明确暴露，用户重试入口 `preserveCompletion()` 不改变结束时刻。

文件方案仅承诺单进程主 actor 串行；真实锁定、断电、进程终止时落盘可靠性 **未验证**。每秒检查点是内部刷新安排，不是心率超时规则；长训练的能耗、磁盘增长及后台预算须测量。

## 传感与镜像

- builder 给出有时间戳的真实心率，T02 拒绝非正值；无值不填 0、不猜权限原因。现阶段镜像暴露“最近读数 + 原采样时间”，**没有凭空定义实时有效期**。`markDataNotUpdated` 可向 T06 明确报告未更新，最终检测阈值待真机与产品确认。
- 活动能量用仅限本 App 来源、训练开始后的 HK 样本查询，保存样本 UUID 并去重；不把累积表头当增量、不混入静息能量或器械 cal。实际收到的增量交 T04 汇总，覆盖始终保守声明 incomplete；跨暂停的不可分割增量不按比例估算，标 `cannotSeparateActivePauses`。锁定查询失败只报告缺失，不暂停、不结束，仍可执行正常结束／本地保存。真实 HealthKit 锁定保存 **未验证**，健康写入本身属 T16。
- `HealthKitMirrorChannel` 只绑定一个 HK 实例；`WorkoutMirrorTransport` 实现原 `DeviceSyncTransport`，只保留回执回调，不存重连指令队列。系统 send 成功不返回 applied。
- iPhone 在 `App` 初始化时安装 `PhoneWorkoutMirrorService`，覆盖前台／后台每次启动。**每次 handler 调用创建新 channel**。T11 调 `configure(coordinator:receiver:)` 提供已确认的会话／版本关联，随后握手新 UUID；不会从任意入站包反推本机当前课表。
- `WorkoutMirrorBinding` 直接调用 T06 `attachMirror`、`alignMirror`、`disconnectMirror` 和 receiver 的对应接口。Watch 先核验原生连续性再对齐；phone 校验重放状态的 ID／版本。每代快照带递增 revision，旧代和乱序快照丢弃；旧未决不升级为成功。watch 主 session 断连后收到新握手时重建连接绑定。握手可显式重试，控制永不自动重试。
- 状态镜像只传用于 reducer 重建的输入，传感字段仅最近心率及当前可靠活动热量，不每秒复制完整曲线。传输大小、延迟、背景唤醒和锁屏均 **未验证**。

## App／后续任务接入

Watch `WatchWorkoutRuntime.prepare(from:)` 接受 T11 当前 preparation receiver 的 `acceptedPlan` 与预分配会话 ID；本任务不制造默认课表、不伪造已同步状态。`WorkoutApplicationDelegate` 接恢复，`StartSlashWODWorkoutIntent` 接必要授权门禁，`NextTrainingPartIntent` 与屏幕按钮共同调用 `switchPart → switchToNextPart → T03.advance`。

业务页面仍属于 T11／T14。目前 App 保留占位页面，仅有活动状态下的屏幕切换入口；**不能把本任务当成可在占位 App 中完成真实训练的 UI 交付**。后续需接准备同步身份、授权设置页、完整训练页、保存失败页、普通重启分类，以及完成后／中断续练的准备槽轮换。核心 controller 可用新的专属 journal 创建下一次独立训练，不将旧曲线复制到新记录。

## 依据与验证入口

- [仓库 SDK 事实核查](../../docs/healthkit-权限与会话核查.md)及 Xcode 27 SDK 的 HKWorkoutSession／Builder／DataSource／AppIntents 头文件与 swiftinterface。
- [Apple beginNewActivity](https://developer.apple.com/documentation/healthkit/hkworkoutsession/beginnewactivity(configuration:date:metadata:))：interval activityType 约束与异步确认。
- [Apple Action button](https://developer.apple.com/documentation/appintents/actionbuttonarticle)：StartWorkoutIntent 注册、活动训练的下一动作 donation，需用户配置，真机效果未验证。

标准入口仍为 `./code/scripts/check.sh`，真实结果见 [010](../../codingplan/010-watchOS训练记录.md)。所有真机项逐条列在该任务；源码编译、假设备测试和 Mac 文件／SwiftData 测试都不替代真机结果。

## 024 手机控制与 Watch 补齐（G02／G04）

- App 生命周期服务注册镜像 handler，在当前课表发送前持久保存手机已确认的 session／plan 关联并调用 `PhoneWorkoutMirrorService.configure`；启动恢复该关联，不从陌生镜像包猜会话身份。每个 HK handler 新建绑定，`PhoneLiveWorkout` 观察校验后的快照、连接状态与命令回执。
- 手机今日页可进入 Live／LivePaused，显示当前阶段、最近核实计时、带采样时间及距今秒数的心率、活动热量估算和开练时建议。心率不标成持续实时值；快照重复读数显示未更新，断连显示连接与心率未更新。尚未设定未经真机确认的固定心率超时秒数。
- 手机操作类型仅 pause／resume／requestEnd；结束确认在手机本地完成，第二步才发 T06 confirmEnd。取消不发消息，不解除暂停。断连保留最近投影并提示到 Watch 操作，不排队；新实例不重放。没有手机阶段切换入口。
- Watch 可从屏幕直接选择后续非空部分；单次 `advance(to:)`，不调用连续 next。Action 按钮仍仅进入下一非空部分。
- `deferCompletion` 仅 stage 完整结论并提交 `.deferred`，不 retry、不改结束时刻。Watch 根页从仓储列出持久待处理记录，独立详情可按 ID 重试；换准备槽后旧记录仍在。稍后处理落盘失败明确提示，不保证重启恢复。
- 已核查 Xcode 27 `HKHealthStore.h` 的 handler 必须及时注册及后台回调语义；[Apple handler 文档](https://developer.apple.com/documentation/healthkit/hkhealthstore/workoutsessionmirroringstarthandler)。实际后台镜像、连接恢复、心率及健康状态时序仍转 T21。

新增待接线边界：Watch `continueInterrupted()` 会产生新 sessionID，现有配对准备仍绑定原 preparationSession；手机仅接受已持久确认身份，因此该续练的新身份不会被自动接受。需要独立的配对会话关联通知／核验，再调用 configure；不能放宽 T06 身份校验或从任意入站快照反推。常规首次开练／同会话恢复不受此新身份边界影响。见 024 交接。
