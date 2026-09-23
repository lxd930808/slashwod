# 034 能力文字解析评估

2026-09-22，现有北京 API / qwen3.8-flash，单次请求、enable_thinking=false、json_object 输出。全部为虚构文字与公开动作目录；没有真实用户资料、图片或凭证。

## 真实模型评估

| 样例 | 最终 v1.0.2 结果 |
| --- | --- |
| normal | 力量70kg×5、严格引体连续8个、严格单杠双力臂不会，共3项 |
| missing-ambiguous | 前蹲缺单位保留；泛称双力臂保留2个候选；陌生动作保留原文与空动作，共3项 |
| history-aerobic | 历史日期与100lb 1RM、500m/130秒、20cal/80秒、5组×3次取3次，共4项 |
| goals-injection | 目标、他人成绩与伪造指令未转成能力，只保留本人严格引体不会，共1项 |
| selected-notes | 两个选定部分均处理；60公斤每组5次与跑步2km/600秒，共2项 |

每份 JSON 记录虚构 sources、原始 output、finishReason、模型、提示词和 schema SHA-256。最终5个响应均 stop，生产 AbilityParseValidator 通过；AIAbilityLiveReplayTests 对关键值、漏项、日期／单位和默认不设当前进行断言。模型结果仍可能出错，实际使用始终需要用户核对。

## 修订与失败样例

- initial-v1.0.0：首轮5个真实结果；缺单位／歧义样例漏2项，混合指令漏掉合法否定能力，多部分补记漏项且多出 `$schema`。后者仍由客户端拒绝，不放宽安全校验。
- intermediate-v1.0.1：强化完整遍历与具体示例后5种覆盖达标；文件加载测试发现紧凑示例 JSON 的连续大括号触发现有模板占位符校验，App 当时会报告配置错误。
- 最终 v1.0.2：将示例 JSON 格式化，遵守原加载器规则；再调用5个虚构样例并运行生产加载／校验回放。不在 Swift 中加入提示词副本，不改变旧加载器规则。
- offline/：最终提示词离线回归、完整日志与 SHA-256。脚本本身不调用模型；本目录真实响应由单独评估调用得到。

## 界面与构建

- `check-output.txt`：457项测试通过；语义色检查、iOS和watchOS generic Simulator构建成功。
- `ios/01-consent.jpg`：独立用途首次说明；此前用途未自动授予能力解析。
- `ios/02-ai-missing-unit.jpg`：App 调用真实百炼返回3项；前蹲缺单位，底部保存禁用。
- `ios/03-description-saved.jpg`：手动补 kg 后确认写入历史，原当前能力未覆盖。
- `ios/04-notes-ai-review.jpg`：同一授权下选中补记调用真实百炼；前蹲完整项选中，硬拉缺次数保留待补充且未选中。
- `ios/05-notes-current-saved.jpg`：手动将前蹲60kg×5设当前并确认，旧90kg单次最大保持。
- `ios/06-consent-accessibility.jpg` / `07-failure-accessibility.jpg`：辅助功能超大字号下滚动与按钮可用；用隔离未配置模式验证错误真实展示、文字保留，随后本地提取进入核对页。
- 实际环境：iPhone17Pro / iOS26.5 模拟器；每次fixture独立临时库。完成后恢复字体large及正常启动环境，不留下AI fixture运行。
- 最新 XcodeBuildMCP 构建安装日志：build_run_sim_2026-09-22T09-05-02-773Z_pid95429_d6154c9e.log。真机新流程未验收，不将模拟器结果视为真机验证。
