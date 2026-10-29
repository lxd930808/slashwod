# 063：发布包移除 OpenRouter

- 状态：已完成（构建核对）
- 负责人 / agent：Claude Code
- 分支：main（小型修正，用户直接安排）
- 最后更新：2026-10-29

## 问题
- OpenRouter 只用于 053 Jev 课表解析试验，但 `SlashWODOpenRouterAPIKey` 在 Debug 与 Release 都注入 iPhone Info.plist；只要本机 `Secrets.xcconfig` 填了密钥，此前所有 TestFlight 包都带有 OpenRouter 密钥，即使解析供应商是 `bailian`。
- 用户决定不在中国大陆分发，但境外密钥随包分发仍有被提取滥用的风险（见 [中国大陆上架合规研究](../docs/中国大陆上架合规研究.md) 第五节）。

## 做法
- 新增 `code/Config/AI-Release.xcconfig`：引入 `AI.xcconfig` 后固定 `SLASHWOD_PARSE_PROVIDER = bailian`、清空 `SLASHWOD_OPENROUTER_API_KEY`；`project.yml` 中 iPhone target 的 Release 改用此文件。Debug 不变，本机仍可切 `jev` 试验。
- `code/scripts/testflight.sh` 在 Archive 后、上传前读取包内 Info.plist：provider 不是 `bailian` 或 OpenRouter 密钥非空即停止上传。
- 不删除 Jev 代码与试验资料；不改百炼密钥的处理（仍随包，后续另议服务端中转或 Foundation Models）。

## 验证
- `xcodebuild -showBuildSettings`：Debug 为 `jev` 且有 OpenRouter 密钥（本机配置）；Release 为 `bailian`、OpenRouter 密钥为空。
- Release iOS Simulator 构建 `BUILD SUCCEEDED`；生成的 `SlashWOD.app/Info.plist` 中 `SlashWODParseProvider = bailian`、`SlashWODOpenRouterAPIKey` 为空，构建产物中检索不到 OpenRouter 密钥前缀。`bash -n scripts/testflight.sh` 通过。
- 未执行：真实 Archive／上传（下次发布时由脚本检查兜底）；未改代码，未重跑包测试。

## 待用户处理
- 已发出的 TestFlight 构建（含 202610281301、202610291007 等）仍包含旧 OpenRouter 密钥，需在 OpenRouter 后台作废并重新生成，新密钥只填本机 `Secrets.xcconfig`。
