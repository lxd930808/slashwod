# SlashWOD

面向 CrossFit（CF）训练的 iOS 与 watchOS App。产品负责人是一位产品经理；不同 coding agent 将基于同一份需求、任务记录和协作约定持续开发。

## 当前阶段

项目处于开发准备阶段。2026-09-20 已确认首版功能范围，需求基线、待解决清单和验收清单已整理。尚未创建 Xcode 工程、业务代码或测试，目前没有可运行的 App，也没有构建命令。

已确认范围见 [首版需求文档](需求文档/slashwod.md)，文末保留原始思维导图：

- iPhone：最多 5 张图片录入整份训练内容，经核对后同步到 Watch；也可手动录入，按数据授权及相关能力生成个人建议。
- Apple Watch：必须使用手表记录训练，支持分段、跳过、撤销、暂停、两步结束及心率、活动热量估算。
- 复盘：月历与汇总、心率曲线、文字补记；补记可主动确认后更新能力，不增加补记成绩对比。
- 能力与保存：官方来源内置动作，力量／技巧／有氧能力与历史；免 App 注册，本机保存、手动备份及按授权写入健康。

功能范围及 AI 供应商／模型已确认，不等于全部接入细节或技术能力已验证。继续工作时查阅 [待解决清单](需求文档/slashwod.md#待解决清单) 与 [首版验收清单](需求文档/slashwod.md#首版验收清单)；验收场景均未执行运行验证。

## 从这里开始

- 产品经理：[coding agent 协作文档](docs/coding-agent-collaboration.md)，包含分工、需求表达方式和验收流程。
- 需求附件：[内置动作库](需求文档/内置动作库.md)与[领域术语](CONTEXT.md)；确认过程见[需求完善记录](codingplan/001-需求完善.md)。
- Coding agent：先读 [AGENTS.md](AGENTS.md)，再读原始需求与 [任务目录](codingplan/README.md)。
- 兼容入口：[agent.md](agent.md) 与 [CLAUDE.md](CLAUDE.md) 均指向统一规则。
- 代码目录：[code/](code/README.md)，后续存放 iOS / watchOS 工程。

各工具对规则文件的自动读取方式不同。开始新会话时，可直接告诉 agent：

> 请先阅读根目录 AGENTS.md、docs/coding-agent-collaboration.md、需求文档/slashwod.md 和 codingplan/README.md，检查 Git 状态，再继续本次任务。

## 尚未确定的事项

AI 已选定阿里云百炼与 `qwen3.8-flash`。最低系统版本、工程结构、AI 调用成本、实际留存与部署核查、部分权限和异常交互仍待落实。首轮必测 iPhone 15／iOS 27 与 Ultra 2／watchOS 27；App 免注册、不做自动云备份，AI 数据只在中国大陆处理与存储。原生 Swift / SwiftUI 是待评估方向；创建工程时须补充实际环境要求、运行步骤和验证命令。
