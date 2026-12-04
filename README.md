# SlashWOD

面向 CrossFit 与功能性跟课训练的 iOS + watchOS App。

## 当前能力概览

- **训练前准备**：iPhone 拍照/选图（含补拍补充与后台继续解析）或手动录入课表，AI 解析整理并生成分部分训练建议；结合睡眠、HRV、静息心率与近期训练负荷展示当日「准备状态」。
- **训练中记录**：课表同步至 Apple Watch，支持阶段切换、跳过、撤销、轮次计数（含双指互点）、暂停扣除、实时心率与活动热量记录，以及 iPhone 实时镜像查看与控制。
- **训练后复盘**：月历汇总、带阶段与暂停标记的心率曲线、Edwards TRIMP 心率负荷、力量相对容量核对与趋势、训练补记及整页分享。
- **能力与数据**：内置 CrossFit 动作目录与个人力量/技巧/有氧能力档案（支持 kg/lb 换算与历史记录）、Apple「健康」读写联动、本地持久化与备份导入导出。

## 常用入口

- 协作与工作规则：[AGENTS.md](AGENTS.md)（`agent.md`、`CLAUDE.md` 为兼容入口）
- 协作流程说明：[docs/coding-agent-collaboration.md](docs/coding-agent-collaboration.md)
- 任务与交接目录：[codingplan/README.md](codingplan/README.md)
- 工程架构与构建说明：[code/README.md](code/README.md)
- 首版历史需求归档：[需求文档/slashwod.md](需求文档/slashwod.md)、[内置动作库](需求文档/内置动作库.md)

## 快速构建与自检

环境要求：Xcode 27+、Swift 6.4+、XcodeGen、`ripgrep`（`rg`）；最低系统版本 iOS 26.0 / watchOS 26.0。

在仓库根目录执行一键自检（颜色规范检查 + SwiftPM 包单元测试 + XcodeGen 生成工程 + iOS / watchOS 模拟器构建）：

```sh
./code/scripts/check.sh
```

在 Xcode 中打开调试：

```sh
cd code && xcodegen generate && open SlashWOD.xcodeproj
```

真机签名与 DeepSeek API 密钥配置方法见 [code/README.md](code/README.md)（复制 `code/Config/*.example` 到对应本地忽略配置即可）。
