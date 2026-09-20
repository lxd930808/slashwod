# SlashWOD

面向 CrossFit（CF）训练的 iOS 与 watchOS App。产品负责人是一位产品经理；不同 coding agent 将基于同一份需求、任务记录和协作约定持续开发。

## 当前阶段

2026-09-20 已建立 T01 工程与设计基座，待 review：iOS / watchOS 占位 App、明暗语义色、三个共用组件及包测试已落地，两端构建通过。尚未实现业务功能，未执行装机验证。首版需求范围已确认，产品功能仍按后续任务开发与验收。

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
- 工程与运行说明：[code/README.md](code/README.md)；实现与验证记录：[T01 任务](codingplan/004-工程搭建与设计基座.md)。

各工具对规则文件的自动读取方式不同。开始新会话时，可直接告诉 agent：

> 请先阅读根目录 AGENTS.md、docs/coding-agent-collaboration.md、需求文档/slashwod.md 和 codingplan/README.md，检查 Git 状态，再继续本次任务。

## 运行与自检

已验证环境：Xcode 27.0、Swift 6.4、XcodeGen 2.46.0；App 最低 iOS 26.0 / watchOS 26.0，包测试宿主 macOS 26.0 起。

从仓库根目录运行已实际通过的自检命令：

```sh
./code/scripts/check.sh
```

脚本自动生成工程，并依次完成 Mac 包测试及两端模拟器目标构建。也可在 `code/` 内执行已验证的 `xcodegen generate`，再用 Xcode 打开生成的 `SlashWOD.xcodeproj`，选择 `SlashWOD` 或 `SlashWODWatch` scheme 查看占位页。iOS 占位页已在 iPhone 17 Pro 模拟器（iOS 26.5）实测启动并核对背景像素；**watchOS 占位页因本机无 watchOS 模拟器 runtime，仅构建通过、未运行验证**。完整生成、测试、构建命令及缓存说明见 [工程说明](code/README.md)。

## 尚未确定的事项

AI 已选定阿里云百炼与 `qwen3.8-flash`。AI 调用成本、实际留存与部署核查、部分权限和异常交互仍待落实。首轮必测 iPhone 15／iOS 27 与 Ultra 2／watchOS 27；App 免注册、不做自动云备份，AI 数据只在中国大陆处理与存储。工程已采用 Swift / SwiftUI 和本地 Swift Package；尚无运行期第三方依赖，最低系统的装机兼容性仍待验证。
