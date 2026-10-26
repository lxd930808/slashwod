# 057 核对页视觉复验入口

2026-10-26，场景由 pi（gpt-6-astra）建立；截图由 Claude Code 补拍（iPhone 17 Pro / iOS 26.5，标准字号）。

| 状态 | 浅色 | 深色 |
| --- | --- | --- |
| 识别中 | [截图](loading-light.png) | [截图](loading-dark.png) |
| 识别完成 | [截图](result-light.png) | [截图](result-dark.png) |
| 识别失败 | [截图](failure-light.png) | [截图](failure-dark.png) |

**补拍时发现并修复缺陷**：已授权时状态区起初为空，SwiftUI Form 不渲染空 Section，其 `.onAppear` 不触发，自动识别从未发起（三个场景显示同一课表预填画面，真机同样会发生）。协调器单元测试直接调用 `appear`，未覆盖此问题。改为由编辑页 Form 的 `.onAppear` 触发后，三个状态均正确显示：识别中进度、识别完成后行替换为后蹲 70 kg × 5 × 4（来自补记）、失败提示与重试。

以下为原始交接说明（安装审批超时部分已由上述补拍解决）：

- iPhone 17 Pro / iOS 26.5 模拟器已启动（simctl 查询成功）。
- 两端模拟器构建均通过，但 `xcrun simctl install … SlashWOD.app` 被工具审批超时阻止，返回 `Cindy could not approve this tool call: timeout`；不能确认安装执行，未继续声称完成界面运行或截图。
- Debug、Simulator 专用 `VisualAuditFixture` 已增加下列场景，全部用临时独立库、Fake 网关；不读取真实库，不调用外部模型、Watch 或健康服务。正式构建不启用。

在 Xcode 的 SlashWOD scheme → Run → Arguments → Environment Variables 设置 `SLASHWOD_VISUAL_AUDIT`：

| 值 | 应查看 |
| --- | --- |
| `strength-ai-loading` | 本机课表行、来源课表、正在按补记识别…（保持约120秒） |
| `strength-ai-result` | 补记识别完成、后蹲70kg×5×4标来自补记；前蹲按75%本机换算、标来自课表 |
| `strength-ai-failure` | 失败提示、课表原预填与手动重试 |

接手各场景在浅色、深色各截一张，共6张，保存此目录；补查辅助大字号滚动、来源标记、修改后结果不覆盖及“使用识别结果”按钮。截图时必要滚动查看第二行。场景结果仅供视觉展示，完整需求后蹲拆组／硬拉由 Fake 固定响应测试覆盖。

构建与测试证据见 [verification.txt](verification.txt)。真实 iPhone / Watch、VoiceOver、产品经理验收及 TestFlight 未执行。
