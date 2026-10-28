# 059：TestFlight 发布 056–058

- 状态：验收通过（真机）
- 负责人 / agent：Claude Code
- 分支 / worktree：`release/059-testflight`（`../slashwod-059`，基于 main 6c1a5c1）
- 最后更新：2026-10-28

## 用户目标

2026-10-27 产品经理要求把未合并的 056/057（`feat/notes-strength-prefill`）与 058（`feat/058-ability-partial`）全部合并，一起发 TestFlight；版本号与构建号沿用现有规则。

## 已确认决定

- 版本号保持 `0.1.0`，构建号由 `testflight.sh` 按时间生成，两端一致（沿用 055）。
- 课表解析使用仓库提交的 `bailian`；产品经理主目录未提交的 jev 试验配置不进入此包。
- 仅内部测试员；百炼 API Key 在包内可提取的风险同 055。

## 合并

- 先合并 `feat/notes-strength-prefill`（无冲突），再合并 `feat/058-ability-partial`。
- 冲突：`AIGateway.swift` 协议同时保留 058 的 `AbilityParseResult` 返回类型与 057 新增的 `parseStrengthLog`；`codingplan/README.md` 两边条目均保留。057 测试桩 `StrengthLogParsingTests` 的 `parseAbilities` 签名随 058 更新。

## 验证记录

- `code/Scripts/check.sh`（合并后）：语义色检查、全部包测试 613 项、iOS 与 watchOS 构建均通过。
- `code/Scripts/testflight.sh`：Archive 成功，`EXPORT SUCCEEDED`，`Upload succeeded`。
  - 版本 `0.1.0`，构建号 `202610271643`，iPhone 与 Watch 构建号一致。
  - 包内 `SlashWODParseProvider = bailian`，`ITSAppUsesNonExemptEncryption = false`（057 分支已声明，无需网页回答出口合规）。
- 未执行：TestFlight 安装与 App Store Connect 处理状态，需要产品经理在网页和设备上确认。

## 交接

- 内部测试员：等 App Store Connect →「TestFlight」中构建 202610271643 处理完成后，加入内部测试群组并在 TestFlight App 安装；Watch App 随 iPhone 安装。
- 本构建待验收内容：056 力量相对容量、057 补记 AI 预填力量核对、058 能力描述长段落不再整份报错（见各任务记录的真机验收步骤）。
- 057 记录中「真实虚构百炼评估／截图因工具审批超时未执行」仍未补做。

## 产品验收

- 2026-10-28 产品经理在 TestFlight 构建 202610280905（含 056–060）真机测试通过。
