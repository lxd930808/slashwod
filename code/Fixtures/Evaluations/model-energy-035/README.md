# 035 模型配置与热量展示验证

2026-09-22。全部截图／请求为独立虚构样例，无真实用户资料或密钥。

- check-output.txt：最终463项测试，iOS／watchOS generic Simulator构建成功。
- ios/01-month.jpg、02-day.jpg、03-detail.jpg：原值413.0499999999711232显示413 kcal；月汇总、日列表和详情无暂停导致的不完整告警。原始值未改写。
- ios/04-consent.jpg：模型说明从构建配置读取qwen3.8-max。
- ios/05-max-review.jpg、06-max-skills.jpg：v1.0.3提示词，App真实百炼调用，3项候选正确；前蹲缺单位仍阻止直接保存。
- initial-v1.0.2/max-description.json：max返回契约外continuousRepetitions，被拒绝；保留失败案例，不放宽客户端。
- max-description.json：独立提示词补充技巧字段映射后的真实响应，生产校验器回放通过，含提示词与Schema SHA-256。
- 本次共4次虚构能力请求：修正前App与脚本各1次，修正后脚本与App各1次；App不保存原始响应。既有034评估仍是当时flash/v1.0.2结果，不冒充新模型评估。
- 环境：iPhone17Pro / iOS26.5模拟器；完成后恢复正常启动环境。未进行真机训练和watchOS运行时验证。
