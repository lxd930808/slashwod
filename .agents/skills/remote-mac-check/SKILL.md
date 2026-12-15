---
name: remote-mac-check
description: Run SlashWOD unit tests (swift test) and iOS/watchOS Simulator builds (xcodebuild / code/scripts/check.sh) on a remote Mac via Cua when coding on Linux. Use whenever on Linux and verifying Swift changes, running ./code/scripts/check.sh, swift test, or dual-target iOS/watchOS builds.
---

# Remote Mac Build & Test (SlashWOD)

当你在 Linux 机器上开发 SlashWOD，需要执行 `./code/scripts/check.sh`、SwiftPM 单元测试或 iOS / watchOS 双端构建时，使用此流程将本机增量改动同步到远程 Mac 执行，并在完成后自动还原远程 Mac 工作区。

## 前置配置

读取仓库根目录的 `.remote-mac.env`（已被 `.gitignore` 忽略，模板见 `.remote-mac.env.example`）：
- `REMOTE_MAC_SPACE`：远程 Mac 在 Cua 中的 Space 名称或 ID
- `REMOTE_MAC_REPO`：远程 Mac 上 SlashWOD 仓库的绝对路径

若 `.remote-mac.env` 不存在，提示用户复制 `.remote-mac.env.example` 为 `.remote-mac.env` 并填入远程 Mac 信息。严禁将 `.remote-mac.env` 或个人路径提交到仓库。

## 路径 A：直接执行脚本（终端 / 非受限沙箱 Agent 首选）

```bash
./code/scripts/remote-check.sh           # 默认：增量同步 + 完整 check.sh（语义色 + 单测 + iOS + watchOS）
./code/scripts/remote-check.sh test      # 仅语义色检查 + SwiftPM 单元测试
./code/scripts/remote-check.sh ios       # 仅 xcodegen + iOS Simulator 构建
./code/scripts/remote-check.sh watchos   # 仅 xcodegen + watchOS Simulator 构建
```

- 默认跑完（无论成功或失败）都会自动还原远程 Mac 工作区并清理临时目录，保留 Mac 端 `code/DerivedData/` 增量缓存。
- 若需保留同步过去的改动供用户在 Mac 上打开 Xcode 调试，传 `--keep` 或 `sync-only`。
- 若远程 Mac 当前已有未提交改动，脚本默认中止保护现场；未经用户明确确认，不要自动加 `--force-clean`。

## 路径 B：受限沙箱 Agent 经 Cua MCP 执行（无需退出沙箱）

当你的 Shell 处于无网/受限沙箱导致 `cua` CLI 无法直连，但你拥有 `cua` MCP 工具（`space_bash`、`upload`、`space_job`）时，复用同一脚本的 `--prepare-only` 模式：

1. **读取配置**：读取 `.remote-mac.env` 获取 `REMOTE_MAC_SPACE` 和 `REMOTE_MAC_REPO`。
2. **检查远程 Mac 状态**（`space_bash`，`space=$REMOTE_MAC_SPACE`）：
   ```bash
   cd "$REMOTE_MAC_REPO" && git rev-parse HEAD && git status --porcelain
   ```
   - 若状态非空（有未提交改动），先向用户确认，不要擅自覆盖。
3. **本地打包增量同步包**（沙箱内本地运行，无网络依赖）：
   ```bash
   STAGE="/tmp/slashwod-remote-stage-$$"
   ./code/scripts/remote-check.sh all --prepare-only "$STAGE" --remote-head "<步骤2拿到的HEAD>"
   ```
   （可将 `all` 替换为 `test` / `ios` / `watchos`。）
4. **上传同步包**（Cua MCP `upload`）：
   - `space`: `$REMOTE_MAC_SPACE`
   - `path`: 本地 `$STAGE` 目录
   - `dest`: `/tmp/slashwod-remote-stage-<id>`
   - 上传后顺手删除本地临时目录 `$STAGE`。
5. **远程异步执行并跟进日志**（Cua MCP `space_job`）：
   - `action: "start"`, `space: $REMOTE_MAC_SPACE`, `command: "bash /tmp/slashwod-remote-stage-<id>/run-on-mac.sh"`, `timeout: 900`
   - 使用 `space_job`（`action: "logs"`, `offset`, `follow_ms: 25000`）持续读取输出直到 `state == "exited"`。
   - `run-on-mac.sh` 结束时会自动还原远程 Mac 工作区并删除 `/tmp/slashwod-remote-stage-<id>`。

## 结果口径

- 如实汇报通过/失败项及关键错误日志；远程模拟器构建与单测不替代真机验证（权限弹窗、传感器采集、后台保活等仍按 `AGENTS.md` 标明待真机验证）。
