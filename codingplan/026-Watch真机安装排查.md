# 026：Watch 真机安装排查

- 状态：待验收（真机安装与进程启动成功，待用户确认手表界面）
- 分支：feat/m1-训练闭环
- 最后更新：2026-09-21

## 用户目标与验收

用户反馈 Xcode 运行 Watch App 报错；需将 SlashWODWatch 安装并运行在配对手表上，以 Xcode Running 与手表可打开 App 为验收。此任务不替代 025 的原图解析验收。

## 已确认事实

- Xcode 原配置为手机 scheme `SlashWOD` + Apple Watch destination，界面明确标记 `mismatched platform`。
- 已通过 Xcode 切换为 `SlashWODWatch`，确认 destination 为实际 Apple Watch，平台不匹配标记消失。
- CoreDevice 查询确认手表为 Apple Watch Ultra 2、watchOS 26.6、已配对连接；返回 `The operation failed because Developer Mode is turned off`，Developer Mode Status 为 Disabled。
- 工程及实际构建的 Watch App 最低系统版本为 26.0，手表满足要求，不要求 watchOS 27。
- 手机构建产物内包含 Watch App，bundle ID、版本与 companion 关系匹配；尚未验证真机安装与启动成功。

## 当前处理与交接

- 已请用户在 Watch 设置 → 隐私与安全性 → 开发者模式中开启，按系统提示重启并确认、解锁。未替用户变更安全设置。
- 待完成后通过当前正确 scheme 执行 Run，继续检查签名、安装与启动结果。
- 未修改 App 代码、最低版本或用户原有签名／entitlements；未提交、推送。
- 官方参考：[Apple 真机运行说明](https://help.apple.com/xcode/mac/current/en.lproj/dev5a825a1ca.html)、[开启开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)。

## 开启开发者模式后的结果

- 用户开启并重启后，CoreDevice 确认 Developer Mode Enabled、连接正常。
- Xcode Run 出现设备未注册提示；提示随后消失，进入 Fetching debug symbols，数分钟未完成。未将此状态视为安装成功。
- 停止等待中的 Run，单独构建。带 `-allowProvisioningUpdates` 的命令被自动审批拒绝（可能修改开发者账户），未执行；改为仅使用现有签名，不注册／更新账户的构建，成功。
- 命令：`xcodebuild -project code/SlashWOD.xcodeproj -scheme SlashWODWatch -configuration Debug -destination 'generic/platform=watchOS' build`，退出 0，`BUILD SUCCEEDED`。本机日志 `/tmp/slashwod-026-watch-build.log`。
- 通过 `devicectl device install app` 安装 Debug-watchos/SlashWODWatch.app，返回 App installed；随后 process launch 返回 Launched application，退出 0。
- 再次查询进程，确认 SlashWODWatch 运行中（PID 447）。本次安装阻塞已解除；尚未验证 Xcode 调试器连接完成、手表界面体验、健康授权与训练采集。
- 下一步：用户查看手表 App 界面。Xcode 后续调试仍可能等待系统符号准备；不影响本次已安装并启动的事实。
