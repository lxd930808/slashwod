# 062：Watch 开始时同步中报错

- 原编号：044（与 `044-WOD类型统计` 重号，2026-10-29 合并 main 时改为 062）
- 状态：验收通过（产品经理此前真机验收）
- 负责人 / agent：开发 Codex；诊断与 review Claude Code
- 分支 / worktree：`fix/watch-start-sync`，worktree `../slashwod-044`
- 最后更新：2026-10-29

## 用户问题

2026-09-29 17:12，用户在 Watch 开始页点击“开始”，页面下方显示 `planNotConfirmed`（截图由用户提供）。

## 诊断（Claude Code，只读 Watch 应用容器中的同步元数据，未保存或提交个人数据）

- 17:10 手机同步修订 24（课表版本 F8D4…，准备身份 AF39…）；约 17:12 同步修订 25：新课表版本 4A85…，分两包到达（建议生成中 → 建议完成）。
- 17:12:47 使用修订 25 的身份成功开始训练，约 27 秒后用户结束。
- 推断：用户第一次点击发生在修订 25 到达、Watch 尚未完成新准备身份的窗口内；`WatchWorkoutRuntime.start()` 的 `presentation.canStart` 守卫正确拒绝，抛出 `SessionRejection.planNotConfirmed`。问题在于：
  1. Watch `report(_:)` 直接显示 `String(describing: error)`，用户看到内部枚举名。
  2. `issue` 在新准备身份安装成功（`receivePlan` → `prepare`）或训练成功开始后都不清除，同步完成后开始页已可用，旧错误仍停留，看起来像开始失败。
  3. `receivePlan` 中 `await pendingPreparation.receive(transfer)` 与 `prepare(from:)` 之间存在可见窗口：开始页仍可点击，但身份已不一致。
- 与 043 按部分建议无直接关系；建议重新生成导致课表新版本与重新同步是既有设计。

## 已确认决定

- 2026-09-29 用户确认按以下方案修复，交给 Codex 开发，Claude Code review。

## 范围与验收

- Watch 错误提示使用中文可理解文字，不显示内部枚举／类型名；开始被同步中拒绝时显示“iPhone 正在更新训练内容，请等同步完成后再开始”。
- 新准备身份安装成功、训练成功开始后，清除与开始/同步相关的旧提示；其他真实问题（保存失败、健康、恢复等）不能被误清除。
- 接收新修订期间（已落盘新准备但尚未完成 prepare），开始页不提供可点击的“开始”，显示“正在同步最新训练内容…”；完成后自动回到可开始状态，失败时给出可重试提示。
- 不改变开始的安全条件：身份不一致时仍拒绝开始；不改同步协议与数据格式。
- 补测试；两端构建与全部测试通过。Watch 真机交互待用户验收。

## 实现计划与进度

- [x] 诊断
- [x] Codex 实现与测试
- [x] Claude Code 第 1 轮 review（3 项修正意见）
- [x] Claude Code 复审
- [x] 用户真机验收（2026-10-29 产品经理确认此前已验收通过）
- [x] 合并最新 main（045–061）并合入 main

## 实现说明（Codex，2026-09-29）

- `WatchWorkoutFeedback.swift`：新增可测试的 UI 层中文错误映射，覆盖 `SessionRejection`、`SyncError`、`WorkoutDeviceError`、`PersistenceError`、`TrainingSaveError`；未知错误使用固定中文，不输出关联值、类型名或系统原始描述。开始身份不一致使用已确认的指定文案。
- 提示按开始、课表同步、保存、健康、恢复、续练、记录交付、授权、一般操作分类。成功准备清除开始和课表同步类；成功开始还清除已解决的操作及授权提示（第 1 轮 review 修正）；准备槽的落盘失败归同步类，替换准备前旧训练保存失败单独保留为保存类，避免同步重试成功后留下已解决的同步存储提示。
- `WatchWorkoutRuntime.swift`：接收与恢复准备均由同步展示状态包住完整的 receive → prepare 窗口；进入第一个 await 前就标记同步中，用计数处理重入，失败后退出等待并提供重试说明。prepare 的幂等、同版本更新、新身份安装成功路径均清除对应旧提示；start 成功后同样清除。其他错误拼接全部改用中文映射。
- `WatchWorkoutPresentation.swift` / `WatchWorkoutView.swift`：增加 `syncing` 页面，显示“正在同步最新训练内容…”，没有开始按钮，保留原生同步图标与“检查同步”入口；正在接收时禁用重复检查。新准备已落盘但身份未安装时保持同步中，失败时可检查同步重试。训练中、恢复、中断和未解决的完成保存页不被同步页覆盖。
- `SlashWODWatchApp.swift`：开始失败按开始类报告，各类提示分别展示；控制器历史 `lastIssue` 保留中文开头提示的冒号前内容，无冒号的中文提示保持原文；原始错误字符串使用通用中文（第 1 轮 review 修正），避免隐藏“训练已停止”等关键信息。
- 沿用原有准备身份、课表版本、授权和控制器守卫，没有修改同步协议、持久数据格式或增加依赖。沿用既有决定：同步中的等待不放宽开始条件；操作结束后，若原课表准备身份仍一致（例如建议附件失败），不额外撤销既有开始资格。

## 验证记录

- 定向回归先红后绿：`newRevisionAwaitingInstallationShowsSyncing` 修复前实测得到 `blocked`，与预期 `syncing` 不符；修复后通过。命令采用 `swift test --package-path code/SlashWODCore --disable-sandbox --cache-path "$PWD/code/DerivedData/SwiftPMCache" --filter newRevisionAwaitingInstallationShowsSyncing`，并将模块缓存指向仓库内 `code/DerivedData/ModuleCache`。
- 新增 11 项具名测试：四组错误枚举逐项中文映射及未知错误；开始错误分类；真实持久课表接收与控制器之间的暂停窗口；接收／安装失败及重试；重入同步；成功开始／准备只清对应提示；不遮盖训练、恢复和保存状态；身份仍一致时保留既有开始条件。使用虚构数据，未读取用户真机资料。
- 展示与异步时序测试运行于 macOS 包测试。真实 Watch runtime 通过 App 构建检查接线；没有声称包测试已经运行 Watch App 或实机 WatchConnectivity 回调。
- 同步页补入既有 205 pt／170 pt、默认／辅助字号参数的离屏渲染检查，人工核对 170 pt 截图文字换行和无开始按钮。macOS 离屏渲染不能代表 watchOS 动态字体实际缩放、滚动和触控效果。
- 首轮实现的完整 `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh` 退出码 0：语义色检查、491 项具名测试（52 + 77 + 22 + 121 + 219）、iOS 与 watchOS generic Simulator 构建全部通过。日志位于 `code/DerivedData/check-logs/`（生成产物，不提交）。`git diff --check` 通过。
- 本地交接提交题目：`fix: Watch 同步中开始的提示与状态`，分支 `fix/watch-start-sync`；未推送、未合并 main。

## 未执行项与交接

- 未执行 Watch 模拟器自动点击、真机安装及两端同步窗口复现；本次使用包测试与无签名 Simulator 构建，没有模拟器／真机运行证据。未验证实机最大动态字体、VoiceOver 或真实收包延迟。
- Claude Code 第 1 轮 review 已收到，三项修正已落实，复审待执行。请重点检查提示分类边界、接收／恢复 prepare 的 await 窗口，以及保留 042 旧记录保存门槛和 041 完成导航的行为。
- 真机验收：在 iPhone 更新并确认课表，Watch 同步期间应显示等待且不能开始；完成后恢复开始，旧开始错误消失。同步失败时点“检查同步”重试；另有保存／健康／恢复／续练提示时，成功准备和开始均不能清掉它们。还需验证冷启动恢复准备与建议后续包到达。
- 无新增产品待决定项。真实同步到达时序及 watchOS 原生交互仍待实机验收，不以静态渲染代替。


## Claude Code 第 1 轮 review 修正

- **提示保真**：`controllerNotice` 对中文开头的消息保留中文／英文冒号前的原文，无冒号则保留全文；仅原始错误字符串使用通用中文。补测镜像对齐、指令／校验失败、编码失败、数据保存失败及“训练已停止，但中断记录尚未可靠保存”。未修改控制器或镜像协议。
- **操作提示生命周期**：`WatchWorkoutFeedback.perform` 仅在操作成功后清除 `.operation`；runtime 的 `perform`（含 `switchPart`、暂停、继续与结束）及 `start` 接入。等待中和失败时保留提示；保存、健康、恢复、续练等类别不被清除。成功开始确认授权可用后清除旧授权提示；从设置返回及成功操作时重新读取实际授权状态，仅在可用时清除。原授权请求结果的中文指引继续保留。
- **准确同步状态**：以 `hasNewerPreparation` 替代“存在待练课表”的宽泛条件。仅实际 `isSynchronizing`，或当前持久准备会话和已准备会话均明确且不同、尚未失败且身份未就绪时显示同步中。缺少续练准备绑定、同会话的其他校验不匹配回到 `.blocked`，仍不能开始且保留检查同步入口。首次接收仍由真实同步操作覆盖等待窗口。
- 回归先红后绿：修改前运行中文提示、开始清理、未核实续练三项定向测试，三项均失败；修改后 45 项 Watch 相关测试通过。新增 5 项具名测试，并扩充原有开始与续练测试，覆盖操作拒绝／等待／成功、切换／暂停／继续／结束、授权状态及新旧准备会话组合。
- `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh` 全部通过：语义色、496 项具名测试（52 + 82 + 22 + 121 + 219）、iOS / watchOS generic Simulator 构建；`git diff --check` 通过。日志在 `code/DerivedData/check-logs/`，不提交构建产物。
- 待执行：Claude Code 复审、Watch 模拟器自动点击、两端真机同步、动态字体／VoiceOver 和实际触控。此次未改页面布局，未重新导出截图；自动离屏渲染随完整包测试执行，不能作为真机验收证据。
- 原提交 `310f5b5`；本轮将在 `fix/watch-start-sync` 单独提交 `fix: 修正 Watch 提示清理与同步状态判断`，不推送、不合并 main。无新增产品待决定项。

## Claude Code review 结论（2026-09-29）

- 第 1 轮提出 3 项（控制器中文提示被泛化、训练中操作提示常驻、“正在同步”可能永久显示），Codex 已在 d82e3c6 修正，复核通过。
- Claude Code 在 worktree 非受限环境独立运行 `./code/scripts/check.sh`：496 项测试通过（52 + 82 + 22 + 121 + 219），iOS / watchOS 构建成功。
- 待用户 Watch 真机验收：同步中点击开始的提示与自动恢复、开始后旧提示消失。

## 合并 main（Claude Code，2026-10-29）

- 分支落后 main 70 个提交（045–061），四处冲突：`WatchWorkoutPresentation`、`WatchWorkoutRuntime`、`WatchWorkoutTests`、`codingplan/README.md`。
- `WatchWorkoutPresentation`：保留 main 的 `Equatable` 与重绘标记（045），同时把 `isSynchronizing`／`hasNewerPreparation`／`preparationFailed` 纳入相等比较，否则“正在同步”与“可开始”之间切换不会触发重绘。
- `WatchWorkoutRuntime`：以 main 版本为底重新套用本任务改动（`issue` 改为分类 `feedback`、接收与恢复准备包在同步状态内、准备成功清除对应提示）。保留 main 的 061 行为：已作废课表直接忽略、训练中返回 busy 延后处理，这两条路径不进入“同步中”，也不显示同步失败；开始仍保留 045 的重复点击守卫。
- 049 新增的 `roundSaveFailed`：中文映射为“轮次保存失败，请重试。”，单独归入 `round` 类别，仅在轮次计数／撤销成功后清除，保持 main 原有语义，不会因切换等其他操作成功而被误清。
- 049 新增的三种轮次拒绝补齐中文：暂停时计轮次“训练已暂停，继续后再计轮次。”、无可撤销“当前没有可撤销的轮次。”、手机端计轮次“请在手表上计轮次。”。
- 测试：两侧新增测试全部保留；错误映射测试纳入四个新错误，新增“轮次保存失败不被其他操作清除”测试。

- 验证：`./code/scripts/check.sh`（非受限环境）退出 0——语义色检查、**662 项具名测试全部通过**（55 + 125 + 29 + 146 + 307）、`SlashWOD` iOS 与 `SlashWODWatch` watchOS Simulator 构建 `BUILD SUCCEEDED`。首轮因 049 新增拒绝原因未映射编译失败，补齐后通过。合并后的代码未重新真机验证；产品经理此前验收的是合并前分支。

## TestFlight（2026-10-29）

- 从 main `ae53b62`（含 061、062，已推送 origin）的临时干净 worktree 执行 `code/scripts/testflight.sh`：`ARCHIVE SUCCEEDED`、`EXPORT SUCCEEDED`、`Upload succeeded`。
- 版本 `0.1.0`，构建号 `202610291007`，iPhone 与 Watch 一致；包内课表解析 `bailian`（主目录本地未提交的 `jev` 改动未带入）。
- 待真机复验合并后的改动：同步中点开始的提示与自动恢复、暂停时计轮次的提示、轮次保存失败提示不被其他操作清除。App Store Connect 处理状态与设备安装未执行。

