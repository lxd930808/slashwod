# T10 提示词 v1

- [parse-workout.zh.txt](parse-workout.zh.txt)：课表来源归类、明确重复去重、缺单位及冲突核对。
- [advice.zh.txt](advice.zh.txt)：逐项目建议、依据精确匹配、资料不足和授权边界。
- [Schemas/](Schemas/)：独立 JSON Schema 2020-12 输出契约，版本 1；Swift 校验还会执行跨字段及请求上下文检查。schema 不是客户端校验的替代品。

负责人：T10 实现由 Codex；任务中安排的 Claude review 尚待执行。规则来源是需求文档，不能靠改提示词放宽产品边界。仅使用虚构样例，没有凭证或真实训练／个人资料。本轮不新增能力描述解析用途，因此没有 `parse-ability` 提示词，也没有 AI 自动写能力档案的入口。

加载、变量和接线说明见 [code/README.md](../README.md#t10-提示词与输出校验)。每次请求重新读取 UTF-8 文件，`{{OUTPUT_SCHEMA}}` 为唯一占位符，用户数据单独作为 JSON 消息。两端 App 的文件夹资源来自此目录，无第二份提示词副本；修改文字后重新构建即可生效，不支持远程热更新。

修改任一提示词、schema 或校验后运行 `./code/scripts/evaluate-prompts.sh`，留存报告和 SHA-256；最新交付评估见 [t10-v1-final](../Fixtures/Evaluations/t10-v1-final/report.md)。这只是离线约束回归，**未执行真实模型调用，提示词效果未验证**。
