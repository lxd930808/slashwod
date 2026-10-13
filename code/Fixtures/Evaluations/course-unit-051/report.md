# 051 默认课表单位离线验证

- 日期：2026-10-13；分支 feat/course-unit-default。
- 命令：`./code/scripts/check.sh`；语义色检查、519 项测试、xcodegen、iOS/watchOS 构建全部通过。
- 单元测试分组：55 + 75 + 22 + 133 + 234。原始日志：`code/DerivedData/check-logs/`（本机生成，不提交构建产物）。
- default-unit-kg/lb JSON 是人工样式响应，由 AdvicePartsTests 读取，调用生产 PromptTemplate / AdviceValidator；验证冻结单位传入及 v3 具体重量建议通过。旧 missing-unit 继续验证旧数据限制。
- CourseUnitTests 验证单位证据、混合单位、旧字段缺省与 v1/v2 建议备份。CaptureTests / SettingsTests 验证确认时偏好、持久化、同步、快照及设置切换无刷新。
- 输入指纹见 sha256.txt。未调用真实百炼服务，不证明模型生成质量。
- 模拟器 capture 启动成功，但自动点击后页面未变化，未完成核对页交互。capture-home-interaction-blocked.jpg 为首页现场证据，不能作为核对页通过截图。完整接手步骤见 codingplan/051。

Git 提交因共享 worktree 元数据 index.lock 写权限受限而未完成，具体错误及接手命令见任务记录。
