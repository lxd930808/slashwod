# 042：Watch 课表同步被已删除记录阻断

- 状态：待验收
- 分支：`fix/watchosui`
- 最后更新：2026-09-23

## 用户目标与证据

- iPhone 已保存确认后的文字课表，却提示 Watch 未收到本版课表；Watch 的“检查同步”显示 `storageUnavailable`，仍停留在“训练内容未同步”。
- 用户提供的 Xcode 日志只显示调试动态库、Application Context 为空、CoreData 维护和系统 LaunchServices 报错；这些行没有直接说明课表同步失败。两端截图才明确显示本次同步未确认。
- 本次未读取真机持久数据，无法断言用户设备上旧记录确已删除。以下修复针对可稳定复现且与 Watch 错误一致的阻断路径。

## 范围与验收

- 已完成并删除的旧训练不会妨碍 Watch 接收下一份确认课表；已删除身份的墓碑仍保留。
- 旧训练仍待保存时，继续遵守既有保存门槛，不能为了接收新课表丢失训练记录。
- 课表持久接收后仍产生版本对应的回执，并显示待练入口。

## 定位与实现

- `WorkoutController.completedRecord()` 对已删除训练返回 `nil`；原来的 `WatchWorkoutRuntime.prepare(from:)` 把这个 `nil` 当作旧训练保存失败，直接抛出 `PersistenceError.storageUnavailable`，从而不返回新课表回执。
- 提取 `WatchCompletionReplacement.prepare`：检查本地墓碑与持久记录；若旧训练已删除且没有仍存在的记录，允许切换准备槽。其余状态沿用原来的稍后处理或先保存再替换规则。
- 使用真实训练控制器、训练仓库、课表接收器与回执建立回归测试。定向测试在修复前报 `storageUnavailable`，修复后通过；覆盖已删除记录、新课表接收和待练展示。

## 验证与交接

- 定向测试 `deletedCompletedWorkoutCanBeReplaced` 修复前失败，修复后通过。
- 定向测试 `deletedWorkoutDoesNotBlockNewPreparationReceipt` 通过。
- 完整 `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh` 通过：语义色检查、470 项具名测试、iOS 与 watchOS Simulator 构建均成功；`git diff --check` 通过。
- 未在用户真机安装、重现或验证。`xcrun devicectl list devices` 显示 Watch 已连接，但配对 iPhone 不可用，当前无法做两端同步验收。本次修复需安装新构建后，用 iPhone“重新同步”与 Watch“检查同步”核对；若仍失败，需取得失败当时 Watch 的具体错误和新课表接收状态，再排查其他路径。
