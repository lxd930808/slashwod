# T03 训练会话状态机

入口：[TrainingSessionStateMachine.swift](Sources/SlashWODCore/Session/TrainingSessionStateMachine.swift)、[SessionTypes.swift](Sources/SlashWODCore/Session/SessionTypes.swift)。需求逐条测试见 [需求对照表](../Tests/需求对照表.md)；进度、真实检查结果及待确认事项见 [006](../../codingplan/006-训练会话状态机.md)。T02 `Domain/` 与 [冻结契约](DOMAIN-CONTRACTS.md) 原样保留。

## 调用与状态

`TrainingSessionStateMachine.reduce(state, event: event, at: timestamp)` 返回 `SessionTransition`；非法输入抛出具体 `SessionRejection`，原状态不变。调用方只在成功时接纳 `transition.state`。没有系统时钟、随机 ID、线程、全局状态、磁盘、网络或设备框架。所有身份和时刻都由调用方传入。

```swift
var state = TrainingSessionState(plan: confirmedPlan)
state = try TrainingSessionStateMachine.reduce(
    state,
    event: .command(.selectStart(.wod), source: .watch),
    at: selectionTime
).state
let started = try TrainingSessionStateMachine.reduce(
    state,
    event: .command(.start(id: sessionID, authorization: .ready), source: .watch),
    at: actualStartTime
)
state = started.state
```

- 生命周期：`ready → active → finished`；中断走 `active → awaitingRecovery → active / finished`。准备阶段只有已确认课表及起始选择，不含训练 ID、开始时间或分段。
- `SessionTiming.running / paused` 与 `endConfirmationPending` 分开。请求结束、取消结束都不切换计时状态；确认结束才按该次输入时刻收尾。
- 活动时间线由闭合的 `[TimedSegment]`、一个 `OpenSessionSegment`、闭合暂停及可选开放暂停组成。查询 `recordedSegments()` / `recordedPauses()` / `recordedDuration()` 只计算至 `reliableThrough`，不会读取当前系统时间。计时显示要更新时，由调用方发送可靠的 `checkpoint`。
- 正式切换闭合上一阶段、同一时刻开启下一阶段。`canUndoLastSwitch` 只授予一次最近切换撤销；撤销移除最近闭合边界，把开放阶段起点退回上一阶段的起点，暂停列表保持。撤销后若再次正式切换，新切换可再撤销，不会恢复更早的撤销权限。
- 浏览与心率缺失返回完全相同的状态，不更新时钟或确认状态。正常休息没有自动暂停事件；每段用冻结的 `TimedSegment.totalDuration(excluding:)` 扣除主动暂停。
- `SessionTransition.segments` 给出闭合列表尾部的 `removed / appended`，以及开放段的前后值。无需猜测撤销后的边界。普通 checkpoint 不修改闭合边界，其可计入区间由返回状态的 `reliableThrough` 给出。

## 开始与设备边界

`ConfirmedPlan` 是确认事实；nil 不能开始，草稿类型不能直接传入。开始要求当前版本 `.acknowledged`，区分未请求、等待回执和失败；推荐失败、依据过旧或单位未明确不阻断。全空课表不可开始，纯空白部分不可选。

`SessionStartAuthorization` 仅接收设备层已核实的必要授权结论，缺失原因随拒绝返回；不查询 HealthKit、不将缺少心率当作必要授权缺失。授权设置路径和提示文案由界面实现。

`SessionControlSource.phone(watchReachable:)` 是注入的可达性事实。不可达时拒绝操作，不存待发指令；可达时允许暂停、继续和两步结束。按 D-04，手机发起开始返回 `phoneStartNotEnabled`，当前只开放 Watch 开始。无实际消息发送、回执、连接检测或去重账本。

这里的 `SessionAction` 是应用逻辑动作，**没有改动** T02 的传输类型 `SessionCommand`。T06 仍负责消息身份／课表版本／重复与乱序检查、时间对齐、操作端两步确认的会话关联及动作映射；尤其不能将本地 `requestEnd` 当作已确认结束。此处验证的是逻辑状态，不代表两端界面或消息接线已经完成。

## 中断与恢复

`interruptionDetected(evidence:)` 必须显式选择 `SessionInterruptionEvidence`，不接受裸 `Date`：

- `.appLastKnownOnly`：只有 App 侧最后已知证据，不接收日期，直接保留状态里的 `reliableThrough`。即使事件在重新打开 App 时传入，也不推进可靠截止。
- `.deviceConfirmedThrough(confirmedAt)`：设备层已证实同一会话连续维持原运行／暂停状态至指定时刻，允许补入有证据的区间。必须保持 `cutoff >= known` 且 `cutoff <= now`，日期必须有限；不得截掉已确认的切换、暂停或 checkpoint。

**T07 的义务**：依据[需求「异常中断与恢复（已确认）」](../../需求文档/slashwod.md#异常中断与恢复已确认)“中断训练只计到最后能可靠确认的训练时点”及“不把重新打开 App 的时刻当作实际结束时间”，没有额外设备证据时必须选择 `.appLastKnownOnly`。选择 `.deviceConfirmedThrough` 前，T07 必须核验同一会话的关联、连续性与原运行／暂停状态，并在接入实现和测试中说明证据来源。发现中断、重开 App、收到回调或最后一条心率均不能单独充当该断言的证据；不得先用发现时刻发送 `.checkpoint` 再选择 App 最后已知分支。此类型强制调用方表态，纯逻辑层不能自行验证设备证据真假，核验与真机故障测试仍由 T07 负责。

例如 App 已确认至 18:30、18:40 才发现中断：发送 `.interruptionDetected(evidence: .appLastKnownOnly)`，事件时刻传 18:40，记录仍截至 18:30。需要从更早检查点恢复时，T05 应提供那个可靠快照，而非让 reducer 悄悄删掉已确认的后续数据。

`awaitingRecovery` 期间计时查询固定在可靠截止，训练动作拒绝执行。`recover(id:planVersion:timing:)` 只接收设备层已经确认同一系统会话、课表版本、原计时状态且期间仍连续可恢复的证据：核验相符后恢复原阶段、快照、暂停及分段，可靠时间推进至恢复事件时刻；暂停不解除。恢复不会自动发出任何历史控制动作。单纯打开 App 不能发送成功恢复事件。暂停状态冲突返回 `recoveryTimingMismatch`，交上层核验，不猜测哪个状态正确。

`recoveryFailed` 立即产出不可变 `SessionCompletion`，结论为 T02 `.interrupted(recordedThrough:)`，不使用失败通知时刻延长计时；正常结束时刻为 nil，健康状态固定 `.notApplicable`；若状态缺少可靠截止则明确拒绝为 `missingReliableTime`，不强制解包或回退到当前时刻。这里没有持久化；T05 必须接纳这个结论并保存已有数据，不能把 reducer 返回成功当作已经保存。

立即续练只能从刚才的中断结论发出 `prepareContinuation(watchSync:)`。沿用原课表与建议，要求调用方明确传入重新核实的同步状态，返回准备状态和 `retainedInterruption`。调用方须保留旧结论为独立记录；新准备状态不含旧分段或暂停。分段变更在此表示**当前状态槽重置**，不能用于删除旧记录的分段。新记录还需选择起始部分、显式 start，并提供新的 ID；同一状态演进链中已使用的 ID 不能重用。此入口没有任意历史课表输入。T05 / T06 负责跨进程身份唯一性与可靠状态的保存／加载，本任务不实现序列化恢复协议。

## 完成结果及边界

`SessionCompletion` 只持有会话身份、课表快照、时间线及结论。`makeRecord` 要求调用方显式提供心率序列、活动热量、补记、本地保存和手机同步状态，复用 T02 构造器，不默认保存成功；没有心率／热量计算或采集。调用方提供的数据必须属于该条记录的可靠范围，不能用未知尾部补算。保存失败、稍后处理、重试不能改变这里的结束时刻或生成新身份。

目前只保留需求明确的行为，以下没有擅自定稿：

1. 暂停期间正式切换阶段：返回 `policyNotDefined(.advanceWhilePaused)`，保留暂停与原阶段。撤销误切仍可在暂停时执行，期间暂停照常扣除。
2. 结束确认期间再切换、撤销、暂停或继续：返回 `policyNotDefined(.controlsDuringEndConfirmation)`；浏览、取消、确认、可靠 checkpoint 仍可表达。取消后的主动继续使用独立 `.resume`。
3. T02 只允许正时长闭合区间。开始／切换后同一时刻再次正式切换返回 `zeroLengthStage`，不人为加一秒。开放阶段尚无时长就在该时刻结束时，不输出零长度段；同刻暂停与继续不输出零长度暂停。产品如何提示瞬时误操作未定，这些是保护冻结区间约束的技术处理，未设任意防误触秒数。
4. P-04 空中断记录可表达，不决定其显示或计数；其他启动失败、可靠检查点来源、系统状态冲突和真机恢复证据仍由相应任务细化。

验证入口仍为 `./code/scripts/check.sh`。本任务没有界面可操作；本地源码测试不是 HealthKit、跨设备或真机验收。
