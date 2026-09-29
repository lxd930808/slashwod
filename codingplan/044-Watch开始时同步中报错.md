# 044：Watch 开始时同步中报错

- 状态：进行中
- 负责人 / agent：开发 Codex；诊断与 review Claude Code
- 分支 / worktree：`fix/watch-start-sync`，worktree `../slashwod-044`
- 最后更新：2026-09-29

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
- [ ] Codex 实现与测试
- [ ] Claude Code review
- [ ] 用户真机验收
