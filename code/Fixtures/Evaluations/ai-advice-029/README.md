# 029 文字建议评估

2026-09-21，使用当前 advice.zh v2.0.0 / qwen3.8-flash，阿里云百炼兼容接口，enable_thinking=false、JSON object 输出。

- `with-ability.json`：T10 虚构前蹲课表及能力记录，无身体资料。
- `course-only.json`：相同虚构课表，无动作关联、能力及身体资料。
- 两次 finish_reason 均为 stop；均返回 version=2 和一段中文说明，无依据编号或逐项处方。
- 人工阅读：有记录时引用记录并区分单组与多组；无记录时承认无法个性化判断。文字建议仍可能有质量局限，格式校验不代表事实/训练建议正确。
- `AdviceParagraphTests.liveFictionalParagraphPassesProductionValidator` 回放这两份输出，不访问网络。
- `offline/` 保存提示词离线协议回归及 SHA-256。

没有真实用户数据、原始照片或凭证。
