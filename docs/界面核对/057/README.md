# 057 核对页视觉复验入口

2026-10-26，pi（gpt-6-astra）。**本次未生成截图，不代表视觉验收通过。**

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
