# 057 力量补记预填评估

## 已执行：离线约束回归

- 最终报告：[offline-exact-final/report.md](offline-exact-final/report.md)，完整日志及指纹同目录。`evaluate-prompts.sh` 退出0：`Test run with 63 tests in 12 suites passed after 0.050 seconds.`
- [offline/](offline/) 与 [offline-final/](offline-final/) 保留前两次63项通过记录；最终以 offline-exact-final 指纹为准，最终需求案例原文使用中文分号，覆盖本机失败回退分行。
- 新增14项 Swift Testing 测试（含参数化）在 `Tests/SlashWODCoreTests/AI/StrengthLogParsingTests.swift`。需求案例 Fake JSON → 后蹲70kg×5×4、70kg×3×1、硬拉90kg×5×3；后者输出单位null、本机按默认kg处理。
- 覆盖上传字段白名单、力量目录、独立system/user、百炼单次消息、Jev路由、未授权/关闭/服务需确认/无补记/已有核对不发送、错误保留、取消/撤权/晚到丢弃、手动重试、改过再改回也不覆盖、动作歧义、非法数值/伪造ID/quote、百分比本机1RM换算、课表补齐重量与来源标记。
- Schema允许空行列表（明确未做时保持空草稿，不能确认空记录）。数字上限是防御性草稿约束，不是运动建议；不能凭结构校验认定模型理解完全正确。

## 已执行：真实百炼虚构样例（2026-10-26，Claude Code）

审批恢复后由 Claude Code 运行 `evaluate-live.py 1..4`，每个样例单次请求、无重试，模型 qwen3.8-max，北京端点，4 次均 HTTP 200、`finish=stop`。首次运行 4 次均为本机 Python（python.org 3.11）缺少 CA 证书导致 `CERTIFICATE_VERIFY_FAILED`，未发出请求；设置 `SSL_CERT_FILE=/etc/ssl/cert.pem` 后重跑，脚本未改。原始响应 `sample-N-raw.json`、正文 `sample-N-output.json`、输入 `sample-N-input.json` 均已保存，不含凭证。

生产校验与本机转换回放：`Tests/SlashWODCoreTests/AI/StrengthLogLiveReplayTests.swift`，2 项通过。

| 样例 | 目标 | 实际（校验后本机草稿） | 结论 |
| --- | --- | --- | --- |
| 1 | 需求后蹲拆组＋硬拉无单位 | 后蹲 70kg 5×4、70kg 3×1；硬拉 90kg（默认 kg）5×3，均来自补记 | 通过 |
| 2 | 补记 lb 不传播，硬拉保留课表 | 前蹲 65lb 4×4（补记）；硬拉 90kg 5×3（课表，默认 kg） | 通过 |
| 3 | 75% 只给 percent | percent=75、weight=null；无 1RM 时重量留空，1RM 200lb 时本机换算 150lb | 通过 |
| 4 | 补记只改次数，课表补重量 | 前蹲 60kg 5×4、60kg 3×1（补记）；硬拉 90kg 5×3（课表） | 通过 |

限制：4 组虚构样例只说明这些写法可用，不代表所有场馆写法或真实补记的识别率；真机体验仍需产品验收。

两轮606项全量及双端构建证据见 [verification.txt](../../../../docs/界面核对/057/verification.txt)。地域/供应商留存核查与模型质量不由离线测试证明。
