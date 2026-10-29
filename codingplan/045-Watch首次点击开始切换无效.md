# 045：Watch 首次点击开始／切换无效

- 状态：已完成
- 负责人 / agent：Claude Code 统筹，Codex（gpt-6-astra，high；gpt-6.1-sol 不支持 ChatGPT 账号）实现，根因由 Claude Code 真机日志定位修复
- 分支 / worktree：feat/044-047-wod-stats-watch-fixes
- 最后更新：2026-10-05

## 用户目标
在 Watch 点击“开始”或切换部分时，第一次点击就生效。

## 现象（用户反馈）
点击开始或切换时，第一次点击没有开始／切换，需要再点一次。

## 范围
- 定位并修复 Watch 开始按钮、屏幕切换按钮首次点击无效；检查 Action 按钮切换是否受同一问题影响。
- 操作进行中应给出可见反馈，避免重复点击造成 busy 拒绝。
- 不改变训练状态机规则与界面布局。

## 验收标准
- 真机上第一次点击“开始”即开始计时；第一次点击切换即切到下一部分。
- 操作处理期间重复点击不产生错误提示，也不重复执行。
- 回归测试覆盖定位出的根因。

## 已确认决定
- 2026-10-05 用户要求修复，交 Codex 开发。

## 待确认与假设
- 根因待代码与日志定位；模拟器无法完全复现时列入真机验收。

## 实现计划与进度
- [x] 定位可复现的异步反馈／重复输入缺陷
- [x] 修复与回归测试
- [x] 真机日志定位根因：开始后视图不重绘（见下）
- [ ] 真机复验

## 定位证据与边界
- 可重复命令：`swift test --package-path code/SlashWODCore --filter firstSwitchProvidesFeedbackAndCoalescesRepeatedInput`。修复前实跑失败：`changes > 0` 实际为 0；第二次 `.switchPart` 报 `.busy`。测试暂停 `FakeWorkoutDevice.perform(.advance)` 的回调，走实际 `WatchWorkoutCommand → WorkoutController` 调用链；释放首次回调后已经只切一次，证明此处是等待无反馈及重复输入报错，不是必须第二次才驱动状态机。
- 排查排序与可证伪预测：①异步等待无反馈（延迟设备回调即可观察，已复现）；②授权首读（同一次明确 available 应能直接开始，测试通过）；③ScrollView 吞点击（须实际触控命中日志，目前不能验证）；④每秒刷新重建（检查显式 identity 与结构，当前无 `.id(revision)`，仅内容刷新，未找到支持证据）。
- `WorkoutController.execute` 原来设置私有 busy 后未通知 UI，直到 `accept` 才通知；`WatchWorkoutRuntime` 的异步入口没有过滤重复输入。开始及切换都等待 HealthKit 回调；Action intent 与屏幕共用 runtime，受同一 busy 路径影响。
- `HealthKitWorkoutDevice.authorization()` 每次同步读取 workout 写入权限，没有首次读取缓存；保留未授权时说明与系统授权流程，不把读权限当作可检测授权。
- Apple 官方 [活动开始 API](https://developer.apple.com/documentation/healthkit/hkworkoutsession/beginnewactivity(configuration:date:metadata:)) 说明开始后调用 delegate；[authorizationStatus](https://developer.apple.com/documentation/healthkit/hkhealthstore/authorizationstatus(for:)) 仅报告写入权限。本机 WatchOS SDK 的 `HKWorkoutSession.h`（begin/end activity 与 delegate）、`HKHealthStore.h` 已核对。未改 HealthKit 时序及训练状态机。
- **真机“第一次触控未命中”的根因尚未确认**：本机 `xcrun simctl list runtimes` 只有 iOS／tvOS 26.5，无 watchOS runtime，也没有用户故障时的触控／系统回调日志。依用户要求继续修复已复现缺陷，将触控、首次亮屏与系统回调时序留作真机验收，不用包测试冒充原现象已完全复现。

## 根因（2026-10-05 真机日志确认）
- 用户真机：点开始后 Watch 停在开始页并提示 `planNotConfirmed`，iPhone 已显示训练计时。
- 临时日志（`[DEBUG-wst1]`，已删除）显示：第一次点击后约 1.5 秒控制器已进入 active，`presentation.screen == .live`，App 主体也在重算；用户 5 秒后再次点击仍命中开始按钮，`start` 因 `canStart == false`（训练已开始）抛出 `planNotConfirmed`。
- 结论：**第一次点击其实已开始训练，是 `WatchWorkoutView` 没有重绘**。`WatchWorkoutPresentation` 只持有不可观察的 `WorkoutController` 引用与 `hasPreparedIdentity`，状态变化前后视图输入看起来不变，SwiftUI 跳过子视图 body，开始页残留；“需要点第二次”是用户对未刷新页面的再次点击。切换同理。上一轮“处理中反馈”在这条路径同样无法显示。
- 修复：`WatchWorkoutPresentation` 在构造时记录状态快照（会话状态、处理中、恢复标记、待处理输入）作为变化标记并实现 `Equatable`；`WatchWorkoutView` 以显示数据实现 `Equatable`（忽略稳定闭包），Watch App 使用 `.equatable()`。读取仍走控制器，不缓存第二份训练状态。
- 回归：`startChangesViewInputs` 断言开始前后视图输入不相等；去掉变化标记（只比较控制器引用）时实跑失败，恢复后通过。

## 验证记录
- 2026-10-05（根因修复）：`swift test --package-path code/SlashWODCore` 共 497 项通过（含新增 1 项）；`SlashWOD`、`SlashWODWatch` 模拟器 Debug 构建成功。真机复验待用户执行。
- 2026-10-05：红灯回归修复后通过；新增 3 项覆盖首次开始、首次切换、重复输入、开始失败解锁、授权初次读取。原「处理中重复操作报 busy」断言按本任务确认行为调整为忽略，并继续断言原阶段及仅一次设备效果。
- `./code/scripts/check.sh`：487 项包测试通过，语义色检查、`SlashWOD`／`SlashWODWatch` 模拟器目标 Debug 构建均成功。首次全套检查只发现上述旧 busy 断言与新要求冲突，更新后重跑通过。
- Watch 实际触控、Action 按钮及系统回调：未执行；无 watchOS 模拟器 runtime，尚未进行真机操作。下一步按下方清单验收。

## 交接
- 核心改动：`WorkoutController` 发布设备操作进行中状态并在进入／退出时通知；`WatchWorkoutPresentation.start` 与 `WatchWorkoutCommand.perform` 对处理中重复输入直接忽略，不排队、无 busy 提示。runtime 的屏幕及 Action 开始共用同一入口。
- 界面：在原按钮位置显示「正在开始…／切换中…」，处理中禁用操作并叠加原生 `ProgressView`；不更改页面布局、训练状态规则或现有按钮样式。不提前假装开始／切换成功，实际结果仍由原控制器确认。
- 真机验收（未执行）：Ultra 2／watchOS 27 已授权状态下冷启动、抬腕首次亮屏、滚动停止后分别单击开始及切换；处理中连点、屏幕与 Action 同时切换；首次授权与拒绝后返回；暂停／继续／撤销／两步结束，确认不会重复分段。若仍须二次点击，记录操作时刻并对照 UI action 与系统 callback，继续定位触控或设备回调，不扩大修复范围。
- 相关提交以 `fix: Watch 操作等待时反馈并忽略重复输入` 查询；暂无新增产品决定。

- 2026-10-05 用户真机复验通过：开始／切换第一次点击即生效。已合并到本地 main，未推送。
