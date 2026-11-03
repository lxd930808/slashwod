# 066 虚构准备状态场景

全部为构造数据，不读取真实个人健康信息。`threshold-cases.json` 是工程行为试验与 Swift 回归的共用输入，不是生理学验证集。

## 阈值试验

```sh
python3 code/scripts/experiment-readiness.py
```

实际输出留存于 `experiment-output.txt`。15 个场景、54 组候选，选定规则的结果 15/15；这不是 Swift 执行结果。领域、同意与异步回归在 `SlashWODCore/Tests/SlashWODCoreTests/Readiness/`，设置隔离测试在 `SettingsTests.swift`，组件测试在 `ReadinessViewTests.swift`。

## 7 种模拟器视觉入口

仅 `DEBUG && targetEnvironment(simulator)` 生效，沿用 `SLASHWOD_VISUAL_AUDIT` 环境变量与独立临时库。恢复信号和训练负荷均为虚构；全部 AI 服务不可用，健康查询使用假来源，点击读取也不申请真实权限。固定日期为 2026-11-03。

| 环境变量值 | 对应画板／入口 |
| --- | --- |
| `readiness-main` | Main，完整准备页 |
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

切换场景前先终止 App，再重新启动。依次核对浅色／深色和默认／辅助字号、今日卡片切到准备 tab、长按趋势与逐日读数、返回与同意保存。**本次未启动模拟器，也没有生成已验收截图。**

## 本机静态检查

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
