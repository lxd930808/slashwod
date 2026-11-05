# 066 虚构准备状态场景

全部为构造数据，不读取真实个人健康信息。`threshold-cases.json` 是工程行为试验与 Swift 回归的共用输入，不是生理学验证集。

## 阈值试验

```sh
python3 code/scripts/experiment-readiness.py
```

实际输出留存于 `experiment-output.txt`。15 个场景、54 组候选，选定规则的结果 15/15；这不是 Swift 执行结果。领域、同意与异步回归在 `SlashWODCore/Tests/SlashWODCoreTests/Readiness/`，设置隔离测试在 `SettingsTests.swift`，组件测试在 `ReadinessViewTests.swift`。

## 8 种模拟器视觉入口

仅 `DEBUG && targetEnvironment(simulator)` 生效，沿用 `SLASHWOD_VISUAL_AUDIT` 环境变量与独立临时库。恢复信号和训练负荷均为虚构；全部 AI 服务不可用，健康查询使用假来源，点击读取也不申请真实权限。固定日期为 2026-11-03。

| 环境变量值 | 对应画板／入口 |
| --- | --- |
| `readiness-main` | Main，完整准备页 |
| `readiness-short-sleep` | 069，完整准备页；昨晚 5.7 小时并显示试用提示，睡眠分期合计同步为 5.7 小时，其余沿用 `readiness-main` |
| `today-readiness-high` | TodayReadyHigh，今日卡片 |
| `today-readiness-low` | TodayReadyLow，同一课表配降强度卡片 |
| `readiness-partial` | ReadinessPartial，仅负荷 |
| `readiness-baseline` | ReadinessBaseline，3/7 晚 |
| `readiness-trend` | ReadinessTrend，单独趋势页；10/30 恢复缺失且负荷为真实 0 |
| `readiness-consent` | ConsentRecovery，独立同意页，默认关闭 |

在 Xcode 的 SlashWOD scheme → Run → Arguments → Environment Variables 设置该变量；或先安装 Debug App，然后在启动模拟器上执行：

```sh
SIMCTL_CHILD_SLASHWOD_VISUAL_AUDIT=readiness-main \
  xcrun simctl launch booted com.slashwod.SlashWOD
```

切换场景前先终止 App，再重新启动。依次核对浅色／深色和默认／辅助字号、今日卡片切到准备 tab、长按趋势与逐日读数、返回与同意保存。2026-11-03 已在 iPhone 17／iOS 26.5 实际核对 7 场景 × 明暗 × 默认／辅助字号，28 张首屏截图见 [Screenshots](Screenshots/)。截图为技术验证证据，产品经理尚未验收。

## macOS 复现方法

先执行 `./code/scripts/check.sh`，再选择专用于虚构数据的启动中 iPhone 模拟器：

```sh
SLASHWOD_AUDIT_DEVICE=<模拟器UUID> ./code/scripts/capture-readiness.sh
SLASHWOD_AUDIT_DEVICE=<iOS27或更新模拟器UUID> \
  SLASHWOD_VISUAL_DEVICE=<视觉核对用iPhone模拟器UUID> ./code/scripts/check-readiness-ui.sh
```

前者保存 32 张首屏截图（含 069 新增短睡场景），辅助字号为 accessibilityExtraLarge（AX3）。后者生成独立 UI 测试 scheme，核对全部组合并逐页滚动留图，检查今日卡片跳转、逐日缺失读数、同意项默认关闭与保存，并用 `XCUIVoiceOverService` 真正开启 VoiceOver 遍历趋势图和读数。必须三项测试全部通过，VoiceOver 跳过会令脚本失败；退出后自动恢复正式工程。不要在同一模拟器同时运行截图和测试。

主目录及 `Screenshots/Scrolled` 的视觉与交互截图来自 iPhone 17／iOS 26.5；VoiceOver 聚焦截图来自 iPhone Duo／iOS 27.2（该设备有侧边系统状态区域）。三项自动化通过后仍须目视核对截图，模式切换请求不能替代实际明暗呈现。本机 iOS 27 双屏模拟器的外观与截图不一致，因此只用于实际 VoiceOver，明暗矩阵使用 iPhone 17。完整 UI 附件与 xcresult 留在 Git 忽略的 `code/DerivedData/readiness-ui/`，选定截图和真实 VoiceOver 朗读文本保存在本目录。本次仅技术验证；真实 HealthKit 采样、拒绝读取等场景及产品经理验收仍待真机。

## 初次 Linux 阶段静态检查（历史记录）

- `python3 code/scripts/experiment-readiness.py`：实际通过。
- `git diff --check`：实际通过。
- JSON Schema、fixture JSON、Watch plist 可用 Python 标准库加载；提示词须且仅有一个 `{{OUTPUT_SCHEMA}}`，新用途缺失字段的兼容行为由待执行的 Swift 测试覆盖。
- 原始自检、现有受限选项、提示词评估均因 Linux 缺少 Swift 退出 127。实际 Swift 测试、Apple SDK 编译与界面渲染未执行；详细口径、真实输出和真机清单见 [066 任务记录](../../../codingplan/066-准备状态与训练建议.md)。

2026-11-03 留存的 SHA-256（提示词评估脚本在打印 Swift 版本时已停止，以下为单独计算的指纹，不是评估通过证明）：

```text
911eb1f10be178ac8dbae8e392fb5cf59fb8af99a028678070ccc103bfe501a2  code/Prompts/recovery-wording.zh.txt
51f1478d8a7e7a1631af9cdfe4425b3e07b162b32947fb9682cd2ee63b239bc0  code/Prompts/Schemas/recovery-wording.schema.json
f6f55d1ac32dc59359a91287cb8c9762ff7938d00f89d91f0e4461d7b5ccc28c  code/Fixtures/Readiness/threshold-cases.json
ff587ece58464f7b2ceab5698950e0bb8c6037bc4e39a578efe44dd5221dc5fa  code/scripts/experiment-readiness.py
```
