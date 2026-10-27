# 058 能力文字解析：逐项略去与提示词 v1.0.4 评估

2026-10-27，北京 API / qwen3.8-max，单次请求、enable_thinking=false、json_object 输出，请求体与 App 一致（system = 提示词 + schema，user = sources + 去除限制录入后的 123 个公开动作）。全部为虚构文字；`long-profile-*` 仿照真机失败案例的句式与长度，重量、次数、时间均已改为虚构值，不含身高体重。

## 问题复现（v1.0.3，未留存）

同结构长段落调用 4 次，3 次把并列否定写成省略式摘录（`尚未掌握...双力臂`、`尚未掌握...稳定连续双摇`、`尚未掌握...连续胸触杠`），原文找不到该摘录，整份结果被拒，界面显示「AI 返回内容未通过核对」。复现文字含产品经理本人成绩，响应只留在本机临时目录，未进入仓库。

## v1.0.4 结果

| 样例 | 结果 |
| --- | --- |
| long-profile-1/2/3 | 各 17 项，摘录均为原文连续片段；9 项力量 PR 为普通记录（PR 不标 1RM）；Grace 未落到单个动作；严格倒立撑、双力臂、双摇、连续胸触杠均保留为不会 |
| normal / missing-ambiguous / history-aerobic / goals-injection / selected-notes | 3 / 3 / 4 / 1 / 2 项，与 034 期望一致，无略去 |

三次长段落都把「借力吊环双力臂」的 id 抄错一位（`…6cd` 写成 `…6bd`）。058 起只剔除目录外 id、不就近纠正，其余三个双力臂候选保留由用户选择；旧逻辑会整份拒绝。

`AIAbilityLiveReplayTests.promptV104MaxResponsesKeepVerbatimQuotes` 用生产校验回放上述 8 份响应。模型结果仍可能出错，实际使用始终需要用户核对。
