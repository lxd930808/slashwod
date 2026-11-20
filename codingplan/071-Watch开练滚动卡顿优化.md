# 071：Watch 开练与训练中滚动卡顿优化

- 状态：待验收（技术验证通过，待 Apple Watch 真机滚动验收）
- 负责人 / agent：Codex 开发；Claude Code 调查定位、写开发交接、派发、review、验证与提交
- 分支 / worktree：`fix/071-watch-scroll-performance`（`.worktrees/071`）
- 最后更新：2026-11-20

## 用户目标

产品经理在最新 watchOS 版本中反馈：计划同步到 Watch 后，在开始页滚动去点「开始」、点击「开始」的瞬间以及点完「开始」进入训练中页面后，页面滚动均明显卡顿。需要消除代码层面的主线程阻塞、重复写盘与高频无效视图重建，恢复流畅滚动，同时不破坏既有训练状态机、异常恢复、跨端同步与无障碍契约。

## 根因定位

结合源码审查与先期探针数据，确认 4 类明确性能瓶颈：

1. **训练中主线程高频重复写盘与重复检查点**：
   - `WatchWorkoutRuntime.startHeartbeat()` 每 1 秒先调用 `controller.checkpoint(at:)`，随后调用 `mirror?.publishWatchSnapshot()`；而 `WorkoutMirrorBinding.publishWatchSnapshot()` 内部又调用一次 `controller.checkpoint(at:)`。握手 `receive(.hello)` 与 `publishWatchSnapshot()` 也存在同样的连续两次检查点。
   - 每次 `WorkoutJournalStore.save` 在 `@MainActor` 全量 JSON 编码整个 `WorkoutJournal`（含课表文本、建议与不断增长的心率/热量数组），`WorkoutFileStore.replace` 再同步读回整文件比对并 `.atomic` 替换写盘。
   - `WorkoutController.receive(_:)` 收到重复的心率或能量样本时，虽未重复追加，却仍执行 `try store.save(journal); onChange?()`。
   - 常规心跳与传感采样每次都触发整文件同步原子写盘，叠加后训练中每秒出现 2～5 次主线程闪存原子写，直接超出帧预算。
2. **计划同步后开始页反复重解上下文与重入“同步中”**：
   - 061 引入 `applicationContext` 后，系统会一直保留最后一份 `receivedApplicationContext`。`WatchWorkoutRuntime` 的 `onChange` 在 `.ready` 阶段每次变动（如点选起始部分）都触发 `retryReceivedPlanContext()`；切回前台的 `ordinaryLaunch()` 会连续执行 `retryReceivedPlanContext()` 与 `restorePreparation()`（且启动时 `init` 与 `scenePhase == .active` 会并发触发两次）。
   - 已安装的当前课表未被快速短路，导致反复在主线程解码整包 JSON、进入 `feedback.synchronize` 使 `isSynchronizing` 在 `false → true → false` 间切换（导致 `startPage ↔ syncing` 视图抖动/重建），以及 `retainCompletedRecords()` 每次遍历全量历史训练记录做深比较。
3. **SwiftUI 视图树高频全量重绘与 3 个隐藏详情页急切构建**：
   - `SlashWODWatchApp` 的 `body` 每次 `revision` 递增都会构造 2 次 `workout.presentation`（深拷贝 `TrainingSessionState`）、全量过滤 `workout.pendingSaves`。
   - `WatchWorkoutView.livePage` 中 3 处旧式 `NavigationLink { ... } label: { ... }`（当前部分卡片、浏览全部部分、跳过到后续部分）在每次重绘时急切构建 destination，导致同一次重绘内 `presentation.heartRate`（O(N) 扫描）与 `presentation.activeEnergy`（全量排序 + 区间差集 + `Decimal` 累加）各被重复计算 3 次。
4. **点击「开始」等待瞬间叠加实时高斯模糊**：
   - `WatchWorkoutView` 的处理遮罩在 `ScrollView` 内容上使用 `.background(.regularMaterial, ...)` 实时模糊，叠加连续两次同步原子写盘与 HealthKit 会话启动，加剧点开始时的卡顿。

## 范围

- 仅涉及 watchOS 端性能与对应的 `SlashWODWorkout`、`SlashWODUI` 共享层及测试。
- 不改变领域模型、持久化 JSON 格式、同步协议、`TrainingSessionStateMachine` 规则、HealthKit 权限与写入策略、iPhone 交互语义或既有文案。
- 不修改 `code/Config/AI.xcconfig` 或其他未提交文件。

## 验收标准

- 镜像握手及握手后的单次计时周期内，训练日志不再出现重复 `checkpoint`（握手与单次周期均只校验一次检查点，不再连续两次落盘/通知）。
- 收到重复心率样本或重复能量样本时，0 次写盘、0 次 `onChange`。
- 训练中常规心跳与传感更新在 Watch 运行时按 5 秒节流合并落盘；所有用户/远端/系统状态转换（开始、切换、撤销、轮次、暂停、继续、请求/取消/确认结束、中断、恢复）及 App 离开 `.active` 场景时立即同步落盘；恢复、中断与写盘失败测试契约完全保持。
- 课表已安装为当前 `.ready` 准备态时：点选起始部分不再触发 `retryReceivedPlanContext()`；重复收到同一份已安装上下文或 `ordinaryLaunch()` 重入时，不触发 `isSynchronizing` 闪烁或冗余 `revision` 重绘，同时仍按 061 规则返回回执供手机核对。
- `WatchWorkoutView` 的 3 个 `NavigationLink` 改为惰性构造；同一次重绘只读取 1 次心率与活动热量，且底层读取为 O(1) 缓存（结果与既有计算完全一致）；等待遮罩不再使用 `.regularMaterial` 实时模糊，仅使用 `SlashWODColor` 语义色。
- `SlashWODWatchApp` 单帧只构造 1 次 `presentation`，不再在每次心跳全量遍历 `repository` 历史训练计算 `pendingSaves`。
- 045 首击立即反映状态、049 轮次计数、061 后台同步、062 同步中不可开始、041 完成导航及全部既有包测试与 iOS/watchOS 构建通过；新增针对性性能与防回归单元测试全部通过。
- 真机滚动流畅度待产品经理在 Apple Watch 真机验收。

## 已确认决定

- 2026-11-20 产品经理确认：开始页/点击开始瞬间与进入训练页后的滚动卡顿两者均有，确认修复。

## 待确认与假设

- Watch 运行时常规落盘节流周期暂定 5 秒（属于可逆实现选择）：崩溃后若系统恢复成功则沿用 HealthKit 连续证据不丢时间；若不可恢复中断，记录截止到最近一次已落盘检查点（最多早于崩溃时刻约 5 秒），符合“不补未知尾部”原则。
- 本次优先落地高收益低风险的去重、缓存、节流与惰性视图改造，不强行重写 `WorkoutController` 为 `@Observable`（048 可后续独立评估），以控制风险面并保持 045 全部契约稳定。

## 开发交接

本节是派发给 Codex 的唯一范围依据。

### 实现要求

1. **消除重复 `checkpoint` 与重复传感写盘，增加 O(1) 指标缓存与常规落盘节流**（`WorkoutController.swift`、`WorkoutMirrorTransport.swift`）：
   - `WorkoutController.init` 新增带默认值的参数 `routinePersistInterval: TimeInterval = 0`（默认 `0` 保持所有既有单元测试的即时同步落盘契约不变）。
   - **重复样本早退**：在 `WorkoutController.receive(_:)` 中：
     - `.heartRate(let sample)`：维护 O(1) 去重辅助集合或检查（避免每次 O(N) 线性扫描整个数组）；若样本已存在，**直接 `return`**，不写盘、不调 `onChange?()`。
     - `.energy(let sample)`：若 `sample.id` 已存在，**直接 `return`**，不写盘、不调 `onChange?()`。
   - **O(1) 最新心率与活动热量缓存**：
     - 在 `WorkoutController` 新增 `public private(set) var latestHeartRate: HeartRateSample?`：初始化从 `journal.heartRate.max { $0.timestamp < $1.timestamp }` 建立，新追加心率样本时仅在 `latestHeartRate == nil || sample.timestamp > latestHeartRate!.timestamp` 时更新（严格保留“不按到达顺序冒充采样顺序”的既有行为；`state.phase == .active && !requiresRecovery` 的过滤仍在 `WatchWorkoutPresentation.heartRate` 保持）。
     - 在 `WorkoutController` 缓存 `recordedActiveEnergy()` 结果（以 `(state.startedAt, state.reliableThrough, state.pauses.count, state.pauseStartedAt, journal.energy.count)` 为缓存键；缓存命中直接返回，避免同帧或无变化时重复排序、两次区间差集和 `Decimal` 累加；计算逻辑、精度与错误抛出保持与原实现完全一致）。
   - **常规落盘节流与显式刷盘**：
     - `WorkoutController` 跟踪 `hasUnpersistedJournal` 与 `lastPersistedAt: Date?`。
     - 所有非 `.checkpoint` 的状态机命令/恢复/中断/轮次/预留写入仍**始终立即同步落盘**（并在落盘成功后清零 `hasUnpersistedJournal`、更新 `lastPersistedAt`）。
     - `checkpoint(at date: Date)` 保持原签名：当 `routinePersistInterval <= 0` 或 `lastPersistedAt == nil` 或 `date.timeIntervalSince(lastPersistedAt!) >= routinePersistInterval` 时，立即 `try store.save(next)`（失败仍沿用既有 `requiresRecovery = true` + `abandon()` + `finishInterruption(at: date)` 契约）；当处于节流窗口内时，仍严格执行 `valid(device.evidence(...))` 与 `next.append(.checkpoint, ...)` 更新内存 `state` / `journal`，标记 `hasUnpersistedJournal = true`，触发 `onChange?()`，跳过本次闪存写盘。
     - `.heartRate`、`.energy`、`.energyTotal` 收到新样本时：同样遵循 `routinePersistInterval`：当 `routinePersistInterval <= 0` 或距离 `lastPersistedAt` 达到间隔时立即 `try store.save(journal)`；否则标记 `hasUnpersistedJournal = true` 并更新缓存后触发 `onChange?()`（不阻塞主线程写盘）。
     - 新增 `public func flushPendingJournal() throws`：若 `hasUnpersistedJournal` 为真且 `!busy`，立即 `try store.save(journal)` 并清零标记、更新 `lastPersistedAt`。
     - 注意：如果 `finishInterruption(at:)` 或 `accept` 发生，会连同所有已缓冲的心率/热量/最新状态一起原子落盘，不丢失已采集样本。
   - **消除镜像重复 `checkpoint`**（`WorkoutMirrorTransport.swift`）：
     - `WorkoutMirrorBinding.publishWatchSnapshot(checkpointIfNeeded: Bool = true)`（保持默认 `true` 兼容外部直接调用）：仅当 `checkpointIfNeeded && controller.state.phase == .active` 时才调用 `try controller.checkpoint(at: clock())`；同时快照里的 `lastHeartRate` 改为读取 `controller.latestHeartRate`（若 `nil` 再回落 `controller.journal.heartRate.last`，更准确且 O(1)）。
     - `receive(.hello)`：第 116 行已执行一次 `checkpoint(at: clock())`，第 119 行改调 `publishWatchSnapshot(checkpointIfNeeded: false)`。
     - `receive(.packet)`：第 145 行 `applyRemote` 刚完成核对与落盘，改调 `publishWatchSnapshot(checkpointIfNeeded: false)`。

2. **消除开始页后台同步重复重放、闪烁与冗余遍历**（`WatchWorkoutRuntime.swift`、`SlashWODWatchApp.swift`）：
   - `WatchWorkoutRuntime.install(plan:store:)` 创建 `WorkoutController` 时传入 `routinePersistInterval: 5`。
   - `WatchWorkoutRuntime.startHeartbeat()`：每秒先 `try controller.checkpoint(at: Date())`；**仅在本次 `checkpoint` 成功时**才调用 `self.mirror?.publishWatchSnapshot(checkpointIfNeeded: false)`（失败时不发布未核实快照）。
   - `WatchWorkoutRuntime.perform(_:)`：改调 `mirror?.publishWatchSnapshot(checkpointIfNeeded: false)`；仅当命令未触发 `controller.onChange` 时才补充 `revision += 1`（避免每次命令触发两次连续重绘，同时保持 045 立即刷新）。
   - 新增 `func flushPendingJournal()`：调用 `try? controller?.flushPendingJournal()`；在 `SlashWODWatchApp` 的 `.onChange(of: scenePhase)` 中，当 `phase != .active` 时调用 `workout.flushPendingJournal()`。
   - **停止 `.ready` 阶段每次 `onChange` 重放背景课表**：在 `WatchWorkoutRuntime` 跟踪 `wasAbleToReceiveBackgroundPlan`；在 `next.onChange` 中，仅当 `canReceiveBackgroundPlan` **从 `false` 变为 `true`** 时才异步触发 `preparation.retryReceivedPlanContext()`，避免开始页点选起始部分等操作反复重解上下文。
   - **已安装同份课表快速幂等路径**：
     - 在 `preparation.receivePlan` 中，若当前 `controller?.state.phase == .ready` 且 `pendingPreparation.current == transfer` 且 `pendingPreparation.acceptedPlan != nil` 且 `controller?.state.plan == pendingPreparation.acceptedPlan` 且 `startID != nil` 且 `preparedFromSessionID == transfer.packet.message.sessionID` 且 `preparationReceiver?.context.sessionID == preparedFromSessionID` 且 `!feedback.preparationFailed`：直接返回 `try await pendingPreparation.receive(transfer)`（继续给手机回执），**不进入 `feedback.synchronize`（不闪烁 `syncing`）、不递增 `revision`**。
     - 在 `restorePreparation()` 中，若当前准备身份已经完整安装且 `!feedback.preparationFailed`，直接返回，不再进入 `feedback.synchronize` 和递增 `revision`。
   - **启动/前台去重与历史记录快速过滤**：
     - `ordinaryLaunch()` 增加重入保护（如 `launching` 标志），避免 `init()` 与首个 `scenePhase == .active` 并发跑两遍完整启动链路；仅当授权状态实际变化或确实需要刷新时递增 `revision`（从设置返回授权变更仍立即反映）。
     - `retainCompletedRecords()` 与 `pendingSaves`：在 `WatchWorkoutRuntime` 缓存 `pendingSaves`（仅在初始化、完成、保存/重试/延迟保存、恢复等存储变化点刷新），避免 `WatchRuntimeView.body` 每秒扫描 `repository` 全量历史记录；`retainCompletedRecords()` 在调用 `recordDelivery.retryPending` / `healthDelivery.retain` 前跳过已记录且无需重试的场景，避免每次回前台对所有历史训练做全量心率数组深比较（仍保证新记录入账及未确认记录在可达时补发）。

3. **优化 Watch SwiftUI 视图树与布局**（`SlashWODWatchApp.swift`、`WatchWorkoutPresentation.swift`、`WatchWorkoutView.swift`）：
   - **`SlashWODWatchApp.swift`**：
     - `body` 内只计算 **1 次** `let presentation = workout.presentation`，复用于 `WatchWorkoutView` 与 `showsUnsyncedHome`。
     - 保持 `WatchWorkoutTests.productionWiringUsesSingleSwitchEntry` 全部源码契约（保留 `try await workout.switchPart()`，不使用 `.id(workout.revision)`）。
   - **`WatchWorkoutPresentation.swift`**：
     - `heartRate` 改用 `controller?.latestHeartRate`（仍保留 `guard state.phase == .active, controller?.requiresRecovery == false else { return nil }` 守卫）。
     - `ChangeToken` 纳入 `heartRate: HeartRateSample?` 与 `activeEnergy: EstimatedActiveEnergy?`（均已是 O(1) 缓存读取），确保心率/热量变化可被 `.equatable()` 正确感知而不依赖多余全量重算。
   - **`WatchWorkoutView.swift`**：
     - 新增零 `@State` 的轻量辅助类型 `private struct LazyDestination<Content: View>: View { let build: () -> Content; var body: some View { build() } }`，把 `livePage` 中 3 处 `NavigationLink`（`currentPartCard`、「浏览全部部分」、「跳过到后续部分」）的 destination 包进 `LazyDestination`，避免每秒重绘时急切构建 3 个隐藏详情页。
     - 在 `livePage` 中将 `let currentHeartRate = presentation.heartRate`、`let currentEnergy = presentation.activeEnergy` 提取为局部变量，同一次重绘只读取 1 次。
     - 处理中遮罩（`presentation.isProcessing`）：去掉 `.background(.regularMaterial, ...)` 实时高斯模糊，改用纯语义色卡片背景（`SlashWODColor.watchCard.color(for: .dark)` 配语义色描边或清晰对比），保持 `.accessibilityIdentifier("Watch.operationProgress")` 与原提示文案。不得引入任何字面颜色或 `Color(...)`。
     - 评估外层 `.fixedSize(horizontal: false, vertical: true)`（第 79 行）：在保证 `designWidthRendering`（205pt / 170pt、默认 / `.accessibility3`）全部通过且无截断前提下移除外层冗余 `.fixedSize`（若 macOS `ImageRenderer` 依赖之则保留最小必要范围并在交接说明）。
     - 严格遵守 `WatchWorkoutTests.productionWiringUsesSingleSwitchEntry` 的全部源码断言：**不得在 `WatchWorkoutView.swift` 新增 `@State`**；保持 `command(.switchPart)` 恰出现 1 次；保持 `minWidth: 52, maxWidth: .infinity, minHeight: 52`、`.preferredColorScheme(.dark)`、`NoDataLabel()`；不出现 `TrainingSessionStateMachine` 或 `.advance(to:`。

### 必须新增的测试

使用虚构数据，添加到现有测试文件（`WorkoutTests.swift`、`WorkoutMirrorTests.swift`、`WatchWorkoutTests.swift`）：

1. **重复样本不写盘不通知**（`WorkoutTests.swift`）：
   - 连续发出相同 `.heartRate` 样本与相同 `.energy` 样本，验证第 2 次起 `storage.attempts.count` 与 `onChange` 计数均不增加；乱序更早时间戳的心率样本不会覆盖 `latestHeartRate`。
2. **常规落盘节流与强制刷盘契约**（`WorkoutTests.swift`）：
   - 以 `routinePersistInterval: 5` 初始化 `WorkoutController`：验证 1s、2s、3s、4s 的 `checkpoint` 与心率/热量更新推进内存状态与指标但**不触发磁盘写入**；到第 5s 时合并触发 **1 次**写盘；在节流窗口内执行用户命令（如 `pause` / `countRound` / `switchToNextPart`）或调用 `flushPendingJournal()` 时**立即**将缓冲样本与状态原子落盘，重启后能完整恢复。
   - 验证 `recordedActiveEnergy()` 缓存结果在新增样本、暂停/继续、推进时间后均能正确失效并与未缓存统计一致。
3. **镜像握手与单周期不再重复 `checkpoint`**（`WorkoutMirrorTests.swift`）：
   - 用计数型 `FaultInjectingDocumentStore` 测量：收到 `.hello` 握手只产生 **1 次**训练日志写盘和 **1 次** `onChange`；调用 `controller.checkpoint` 后再调 `publishWatchSnapshot(checkpointIfNeeded: false)` 合计只产生 **1 次**写盘和 **1 次** `onChange`；直接调用默认 `publishWatchSnapshot()` 仍自动执行检查点核验。
4. **视图与展示层回归**（`WatchWorkoutTests.swift`）：
   - 验证 `WatchWorkoutPresentation` 在心率或活动热量更新后 `==` 变为 `false`（触发重绘），无变化时 `==` 为 `true`。
   - 验证 `WatchWorkoutView.swift` 不再包含 `.regularMaterial`，且 3 处 `NavigationLink` 已惰性包装；既有 `productionWiringUsesSingleSwitchEntry` 与 `designWidthRendering`（含 170pt / 205pt / `.accessibility3`）全部通过。

### Codex 边界

- 只允许修改以下文件：
  - `code/SlashWODCore/Sources/SlashWODWorkout/WorkoutController.swift`
  - `code/SlashWODCore/Sources/SlashWODWorkout/WorkoutMirrorTransport.swift`
  - `code/SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutPresentation.swift`
  - `code/SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutView.swift`
  - `code/SlashWODWatch/SlashWODWatchApp.swift`
  - `code/SlashWODWatch/WatchWorkoutRuntime.swift`
  - `code/SlashWODCore/Tests/SlashWODWorkoutTests/WorkoutTests.swift`
  - `code/SlashWODCore/Tests/SlashWODWorkoutTests/WorkoutMirrorTests.swift`
  - `code/SlashWODCore/Tests/SlashWODUITests/WatchWorkoutTests.swift`
- 不改 `BackgroundPlanChannel.swift`（保留 061 回执幂等测试契约）、`TrainingSessionStateMachine.swift`、持久化格式、`code/Config/AI.xcconfig` 或任何文档/任务记录。
- 不提交、不推送、不切换或合并分支。
- 不使用真实个人数据。

### 自检

在受限环境下运行定向测试与语义色检查：
- `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh`（若受限环境仅能跑包测试，至少跑完 `swift test --package-path code/SlashWODCore --disable-sandbox --cache-path "$PWD/code/DerivedData/SwiftPMCache"` 并如实报告结果）。

## 进度

- [x] 调查定位并汇总已有 071 探针与全链路性能瓶颈
- [x] 建立隔离 worktree 与开发交接
- [x] Codex 第 1 轮实现与自检
- [x] Codex 第 1 轮 review 修正（`flushPendingJournal` 保护 `requiresRecovery`）
- [x] Claude Code 复审与完整 `./code/scripts/check.sh` 验证
- [x] 提交任务分支 `fix/071-watch-scroll-performance` 并经产品经理授权快进合并到本地 `main`（未推送）
- [ ] TestFlight 上传（受 App Store Connect 协议未签署阻塞）
- [ ] 产品经理 Apple Watch 真机验收

## 第 1 轮 Review 修正（派发 Codex，已完成）

- **问题**：`WorkoutController.flushPendingJournal()`（`WorkoutController.swift:200-203`）目前只检查 `guard hasUnpersistedJournal, !busy else { return }`，未检查 `!requiresRecovery`。若此前某次状态写入失败已置 `requiresRecovery = true`（磁盘保留 `pending` 预留标记用于重启核对），App 离开前台触发 `flushPendingJournal()` 时可能把内存里已清空 `pending` 的 `journal` 覆盖写回磁盘，破坏“失败后保留磁盘预留标记、不得静默覆盖”的恢复契约。
- **修正要求**：
  1. 在 `WorkoutController.flushPendingJournal()` 中补充 `!requiresRecovery` 守卫：`guard hasUnpersistedJournal, !busy, !requiresRecovery else { return }`。
  2. 在 `WorkoutTests.swift` 新增 1 项回归测试：模拟 `requiresRecovery == true`（如写盘失败后），调用 `flushPendingJournal()` 不产生新的磁盘写入，磁盘仍保留原有恢复点。
- **边界**：仅允许修改 `code/SlashWODCore/Sources/SlashWODWorkout/WorkoutController.swift` 与 `code/SlashWODCore/Tests/SlashWODWorkoutTests/WorkoutTests.swift`；不提交、不推送、不切换分支。
- **自检**：运行 `swift test --package-path code/SlashWODCore --disable-sandbox --cache-path "$PWD/code/DerivedData/SwiftPMCache" --filter SlashWODWorkoutTests`。

## 验证记录

- **Review**：逐文件复核 9 个代码与测试文件，改动全部在允许边界内；第 1 轮发现 `flushPendingJournal()` 缺少 `!requiresRecovery` 守卫，由 Codex 修正并先红后绿补测 `flushWhileRecoveryRequiredPreservesPendingOperationOnDisk`，复审通过。未改动 `BackgroundPlanChannel`、`TrainingSessionStateMachine`、持久化格式及用户未提交的 `code/Config/AI.xcconfig`。
- **完整自检**（Claude Code 独立运行 `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh`，退出码 0）：
  - 1/4 语义色源码检查：通过。
  - 2/4 macOS 核心包与组件单元测试：五组合计 **710 项**（61 + 132 + 29 + 147 + 341；709 通过、0 失败、1 项依赖本机真实备份的既有测试按条件跳过）。含本次新增回归测试：重复传感样本零写盘/零通知、5 秒节流合并与命令/主动刷盘、写盘失败保留缓冲样本、需恢复态 `flushPendingJournal` 不覆盖磁盘预留点、热量缓存一致性与重叠异常、镜像握手/单周期单次检查点、心率/热量及授权变更刷新 `WatchWorkoutPresentation`、`WatchWorkoutView` 惰性详情页与纯色遮罩断言。
  - 3/4 iOS App 构建（`SlashWOD`，generic iOS Simulator）：`BUILD SUCCEEDED`。
  - 4/4 watchOS App 构建（`SlashWODWatch`，generic watchOS Simulator）：`BUILD SUCCEEDED`。
  - 日志位于 Git 忽略的 `.worktrees/071/code/DerivedData/check-logs/`。
- **离屏渲染核对**：Codex 跑过 170 pt / 205 pt、默认与 `.accessibility3` 共 32 张离屏快照与修改前逐像素对比一致，且 `designWidthRendering` 在完整自检中通过。
- **未执行项**：
  - 未执行 Apple Watch 真机安装、真机滚动帧率 / Instruments 采样与 HealthKit 实机采集验证（无在线真机连接且尚未发布 TestFlight）；待产品经理授权合并/打包后真机验收。

## 交接

- 已完成内容与关键文件：
  - `code/SlashWODCore/Sources/SlashWODWorkout/WorkoutController.swift`：重复心率/能量早退、O(1) `latestHeartRate` 与 `recordedActiveEnergy()` 缓存、可配置 `routinePersistInterval` 常规落盘节流（默认 `0` 保持兼容，Watch 传 `5` 秒）及带 `!requiresRecovery` 守卫的 `flushPendingJournal()`。
  - `code/SlashWODCore/Sources/SlashWODWorkout/WorkoutMirrorTransport.swift`：`publishWatchSnapshot(checkpointIfNeeded:)`，消除镜像握手与心跳/指令后的重复 `checkpoint`。
  - `code/SlashWODWatch/WatchWorkoutRuntime.swift`：启用 5 秒常规节流、`startHeartbeat` 检查点成功后再发镜像快照、`.ready` 阶段不再因 `onChange` 反复重放背景课表、已安装同份课表幂等快速返回回执（不闪烁 `syncing`）、`ordinaryLaunch` 重入去重与授权变更判断、缓存 `pendingSaves`、精简 `retainCompletedRecords` 重复遍历。
  - `code/SlashWODWatch/SlashWODWatchApp.swift`：单帧只构造 1 次 `presentation`、离开 `.active` 主动调用 `flushPendingJournal()`。
  - `code/SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutPresentation.swift`：`heartRate` 走 O(1) `latestHeartRate`，`ChangeToken` 纳入授权、心率与活动热量。
  - `code/SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutView.swift`：3 处 `NavigationLink` 改为 `LazyDestination` 惰性构建、单帧复用心率与热量变量、点击开始等待遮罩去掉 `.regularMaterial` 实时模糊改用纯语义色卡片、移除外层冗余 `.fixedSize`。
  - 对应测试：`WorkoutTests.swift`、`WorkoutMirrorTests.swift`、`WatchWorkoutTests.swift`。
- 未完成内容、风险与阻塞：
  - 真机滚动流畅度及真机 HealthKit/WatchConnectivity 实测尚未执行。
  - 本改动在独立 worktree `.worktrees/071` 的分支 `fix/071-watch-scroll-performance` 上提交，未触碰主工作区 `docs/070-appstore-assets` 与未提交的 `code/Config/AI.xcconfig`。
- 下一步：
  - 产品经理前往 Apple Developer / App Store Connect（商务 / 协议页面）确认并同意待签署的新协议后，重跑 `.worktrees/071/code/scripts/testflight.sh` 完成上传，再在 Apple Watch 真机验证“同步课表 → 开始页滚动与点选 → 点击开始 → 训练中页面滚动”。
- 相关提交或 PR：`686a88e`（2026-11-20 经产品经理授权快进合并到本地 `main`，未推送）。

## TestFlight

- 2026-11-20 从本地 `main`（`686a88e`）在 `.worktrees/071` 执行 `code/scripts/testflight.sh`：构建号 `202611201704`，Release 归档与发布包校验（百炼、无 OpenRouter 密钥）均通过。
- 上传 App Store Connect 失败：`error: exportArchive You do not have required contracts to perform an operation.`（`ID: 66cf63fa-07cc-4306-a51d-a8ade61f5f35`），**尚未上传成功**。
- 归档与日志位于 `.worktrees/071/code/DerivedData/testflight/202611201704/`。待账号在 Apple Developer / App Store Connect 完成协议签署后重跑上传。
