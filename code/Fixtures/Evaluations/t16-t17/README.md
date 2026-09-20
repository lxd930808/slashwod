# T16 / T17 验证证据

2026-09-21，在 `feat/m1-训练闭环` / 基线 `2bc1055` 的未提交工作区执行。

- 环境：Xcode 27.0（27A266a）、Apple Swift 6.4、arm64 macOS 27，Codex seatbelt。
- [默认检查原始输出](default-check.txt)：`./code/scripts/check.sh`，退出码 0；脚本自动使用受限环境选项。
- [显式受限检查原始输出](constrained-check.txt)：`SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh`，退出码 0。
- 两次均为 323 项测试（26 + 16 + 22 + 87 + 172）及 iOS / watchOS generic simulator 构建通过。本次新增 32 项具名测试，含参数化测试；所有健康故障场景使用假实现，没有访问真实健康数据。
- 每步完整工具日志保留于 `code/DerivedData/check-logs/`（未跟踪），此目录中的文本是脚本真实 stdout，不是手写成功摘要。
- 用户缓存、CoreData 通知和 CoreSimulator 服务有沙盒相关诊断；不影响以上退出码，不表示模拟器界面或真机操作已运行。
- 冻结契约无差异；017 规则表与验收标准和原始暂存版本逐字相同；需求对照表原内容逐字保留，仅追加本任务。
- 所有真实健康读写、权限、源归属、底层样本、跨设备删除、换机与界面操作均未验证。完整清单见 [017](../../../../codingplan/017-健康写入删除与备份.md)。
