# 043 按部分建议评估（全部数据虚构）

2026-09-29，`qwen3.8-max`，百炼现有大陆 endpoint。两次成功调用使用 `live-advice.zh.txt` 与 v3 schema；请求与解析后的输出分别保存在 `with-ability.json`、`unknown-unit.json`。不留密钥、授权头或供应商请求标识。未使用真实个人资料。

- 有相关能力：三个有内容的部分分别返回建议，普通 5 次完成记录没有被称为 1RM；未发送身体资料。
- 单位未知／没有能力：三个部分分别返回文字，力量部分指出缺少单位和能力，不给具体重量。
- 两组结果加入 `AIAdvicePartsTests.liveFictionalOutputPassesProductionValidation`，使用相同虚构请求重建生产 `AdviceRequest`，通过生产校验器回放。
- 发现的语义问题：第一组将 `enteredOn` 录入日当成完成日（“九天前”）。最终提示词新增 enteredOn / performedOn 区别；受本次 1–2 次调用范围限制，此单句修订未再次真实调用，离线检查已覆盖模板加载。格式校验不能证明建议内容正确。
- 校验器拒绝未知／无课表部分、空白／超长文本、空 parts、null、额外顶层字段；单位未明确时丢弃包含常见阿拉伯／中文数值＋重量单位的该部分文本，其余部分保留；全部丢弃才失败（第 1 轮 review 修正）。自然语言的所有变体无法由此规则穷尽，不能视为完整语义验证。
- 首次 Python HTTPS 因本机证书链缺失失败（未收到模型响应）；后续使用系统 curl 的正常 TLS 校验完成两次调用，未关闭证书验证。

离线命令：`./code/scripts/evaluate-prompts.sh code/Fixtures/Evaluations/advice-043/offline`，结果和 SHA-256 在 `offline/`。真实调用保存的是最初评估提示词，最终版本以 `code/Prompts/advice.zh.txt` 及离线 SHA-256 为准。

第 1 轮 review：`parts-dark.png` / `legacy-light.png` 更新为默认字号 `.large`；辅助字号另存 `parts-dark-accessibility.png` / `legacy-light-accessibility.png`，避免把允许折行的辅助字号样例当作默认布局。`parts-interactive.png` 展示非分享内容的补记按钮与紧凑标签行。WOD 样例专门只含资料不足提示、没有建议文本，用于核对局部提示。
