# SlashWOD

面向 CrossFit（CF）训练的 iOS 与 watchOS App。产品负责人是一位产品经理；不同 coding agent 将基于同一份需求、任务记录和协作约定持续开发。

## 当前阶段

项目处于需求整理与开发准备阶段。已有原始需求，尚未创建 Xcode 工程、业务代码或测试，因此目前没有可运行的 App，也没有构建命令。

产品方向来自 [原始需求](需求文档/slashwod.md)：

- iPhone：首页展示当日训练，通过图片解析录入 WOD，并结合个人记录提供训练建议。
- Apple Watch：开始并记录训练，展示训练内容与心率，支持训练分段和结束确认。
- 统计：按月查看某天的训练、建议、心率与卡路里。
- 我的：管理昵称及力量、体操等个人训练记录，支持从文本提取记录。

以上是方向摘要，交互细节与首版范围仍需确认，不能直接当作完整开发规格。

## 从这里开始

- 产品经理：[coding agent 协作文档](docs/coding-agent-collaboration.md)，包含分工、需求表达方式和验收流程。
- Coding agent：先读 [AGENTS.md](AGENTS.md)，再读原始需求与 [任务目录](codingplan/README.md)。
- 兼容入口：[agent.md](agent.md) 与 [CLAUDE.md](CLAUDE.md) 均指向统一规则。
- 代码目录：[code/](code/README.md)，后续存放 iOS / watchOS 工程。

各工具对规则文件的自动读取方式不同。开始新会话时，可直接告诉 agent：

> 请先阅读根目录 AGENTS.md、docs/coding-agent-collaboration.md、需求文档/slashwod.md 和 codingplan/README.md，检查 Git 状态，再继续本次任务。

## 尚未确定的事项

最低系统版本、首版范围、工程结构、账号与云同步、AI 服务及数据处理方式尚未确定。建议从原生 Swift / SwiftUI 方案进行评估，但这不是已批准的技术决策。创建工程时必须补充实际环境要求、运行步骤和验证命令。
