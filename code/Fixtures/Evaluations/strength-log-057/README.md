# 057 力量补记预填评估

## 已执行：离线约束回归

- 最终报告：[offline-exact-final/report.md](offline-exact-final/report.md)，完整日志及指纹同目录。`evaluate-prompts.sh` 退出0：`Test run with 63 tests in 12 suites passed after 0.050 seconds.`
- [offline/](offline/) 与 [offline-final/](offline-final/) 保留前两次63项通过记录；最终以 offline-exact-final 指纹为准，最终需求案例原文使用中文分号，覆盖本机失败回退分行。
- 新增14项 Swift Testing 测试（含参数化）在 `Tests/SlashWODCoreTests/AI/StrengthLogParsingTests.swift`。需求案例 Fake JSON → 后蹲70kg×5×4、70kg×3×1、硬拉90kg×5×3；后者输出单位null、本机按默认kg处理。
- 覆盖上传字段白名单、力量目录、独立system/user、百炼单次消息、Jev路由、未授权/关闭/服务需确认/无补记/已有核对不发送、错误保留、取消/撤权/晚到丢弃、手动重试、改过再改回也不覆盖、动作歧义、非法数值/伪造ID/quote、百分比本机1RM换算、课表补齐重量与来源标记。
- Schema允许空行列表（明确未做时保持空草稿，不能确认空记录）。数字上限是防御性草稿约束，不是运动建议；不能凭结构校验认定模型理解完全正确。

## 未执行：真实百炼虚构样例

本机存在被忽略的 `code/Config/Secrets.xcconfig`，没有打印或提交内容。首次执行下列命令时，工具返回：

```text
Cindy could not approve this tool call: timeout
```

随后目录检查只有脚本，没有输入或响应输出；不能确认网络请求曾执行，**不提供虚构原始响应，不声称模型效果通过**。此阻塞与网络超时/模型失败不同。

可授权后复跑（每条命令一个虚构样例、一次请求、不自动重试；脚本不读真实训练库）：

```sh
python3 code/Fixtures/Evaluations/strength-log-057/evaluate-live.py 1
python3 code/Fixtures/Evaluations/strength-log-057/evaluate-live.py 2
python3 code/Fixtures/Evaluations/strength-log-057/evaluate-live.py 3
python3 code/Fixtures/Evaluations/strength-log-057/evaluate-live.py 4
```

| 样例 | 目标 |
| --- | --- |
| 1 | 需求后蹲拆组＋硬拉无单位，70×5×4、70×3×1、90×5×3 |
| 2 | 补记65lb覆盖前蹲kg课表，硬拉未提保留并标course；不传播lb |
| 3 | 75%只输出percent，不上传能力，不让模型计算1RM |
| 4 | 补记只改最后一组次数，课表补齐60kg；硬拉保留course |

脚本保存 `sample-N-input.json`、完整API `sample-N-raw.json` 与模型正文 `sample-N-output.json`，不保存请求Authorization。接手须人工核对与生产Validator回放，记录实际结论，失败也保留原始响应；不能只用HTTP200判通过。调用使用本机有效模型配置，默认共享配置为qwen3.8-max；数据流沿现有北京端点。

两轮606项全量及双端构建证据见 [verification.txt](../../../../docs/界面核对/057/verification.txt)。地域/供应商留存核查与模型质量不由离线测试证明。
