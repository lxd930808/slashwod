# 080 SlashWOD V3 界面改版与双 P0 视觉核对

> 采集时间：2026-12-16
> 验证环境：远程 Mac（iPhone 17 Pro iOS Simulator + macOS 离屏渲染组件测试），全部使用虚构合成夹具，不含真实个人健康数据。
> 验证基线：`feat/080-ui-refresh`（1/4 语义色检查通过、2/4 SwiftPM 849 项测试全绿、3/4 iOS Simulator 构建成功、4/4 watchOS Simulator 构建成功）。

## 截图清单

| 文件 | 覆盖场景 | 外观与字号 | 核对要点 |
|---|---|---|---|
| `01-today-light.png` | 今日训练（高强度建议） | 浅色 / 默认 | 顶部系统估计与「说说体感」合并条、黑橙英雄 WOD 卡、双斜杠抬头、胶囊 Tab 栏 |
| `02-today-dark.png` | 今日训练（高强度建议） | 深色 / 默认 | 深色画布与英雄卡层级、文字对比度、选中 Tab 胶囊态 |
| `03-today-low-ax3.png` | 今日训练（降强度提示） | 浅色 / AX3 大字号 | 大字号下自动纵向折行、无重叠截断、调整建议说明完整可读 |
| `04-readiness-light.png` | 准备状态主页 | 浅色 / 默认 | 三档半圆分段仪表（无虚构分数）、昨晚睡眠/HRV/静息心率三列读数、练前自评卡、7 天趋势入口 |
| `05-readiness-dark.png` | 准备状态主页 | 深色 / 默认 | 深色模式下仪表弧、自评 CTA 与迷你柱图对比度 |
| `06-readiness-trend-light.png` | P0-1 7 天恢复与负荷趋势 | 浅色 / 默认 | HRV 缺测断线+虚线空心圈、零负荷短横、选中日高亮与图下当日 WOD 列表（核对中发现并修复 `-0%` 负零显示为 `0%`） |
| `07-readiness-baseline-light.png` | 准备状态 · 基线建立中 | 浅色 / 默认 | 缺基线状态明确标注「个人基线建立中」，仍可填写练前自评 |
| `08-readiness-load-only-light.png` | 准备状态 · 无恢复数据 | 浅色 / 默认 | 睡眠/HRV/静息心率诚实显示 `—` 不填 0，仍可填写练前自评 |
| `09-stats-sessions-light.png` | 统计页 · 月历与同日两练直出 | 浅色 / 默认 | 月历指标一体卡、多练圆点与中断标记、选中日「7 天负荷 >」与逐条 WOD 卡片 |
| `10-stats-sessions-dark.png` | 统计页 · 月历与同日两练直出 | 深色 / 默认 | 深色下月历高亮、多练标记与列表层次 |
| `11-stats-empty-ax3.png` | 统计页 · 空历史大字号 | 浅色 / AX3 大字号 | 无障碍列表回退布局清晰、空月提示诚实 |
| `12-detail-effort-light.png` | 训练详情 · 复盘分栏与心率断档 | 浅色 / 默认 | 顶部「开练前自评（含记录时间）」与「练后 RPE」严格分栏，心率曲线缺测断档+暂停斜纹排除 |

## 视觉核对中发现并修复的缺陷

- **HRV 偏离负零显示（`-0%`）**：首次截图 `06-readiness-trend-light.png` 暴露出 `ReadinessDeviationReading.percent` 对 `-0.0` 格式化为 `"-0%"`；已修复为四舍五入归零后输出 `"0%"`，补充单元测试 `percentFormattingAvoidsNegativeZero()`，并重新跑通远程 Mac 849 项测试与重截验证。
