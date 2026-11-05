# 066 模拟器截图索引

2026-11-03，iPhone 17／iOS 26.5；全部为隔离的虚构场景。AX3 = accessibilityExtraLarge。技术核对证据，产品经理待验收。

| 场景 | 浅色默认 | 深色默认 | 浅色 AX3 | 深色 AX3 |
| --- | --- | --- | --- | --- |
| 完整准备页 | [light large](readiness-main-light-large.png) | [dark large](readiness-main-dark-large.png) | [light accessibility-extra-large](readiness-main-light-accessibility-extra-large.png) | [dark accessibility-extra-large](readiness-main-dark-accessibility-extra-large.png) |
| 今日：可按计划 | [light large](today-readiness-high-light-large.png) | [dark large](today-readiness-high-dark-large.png) | [light accessibility-extra-large](today-readiness-high-light-accessibility-extra-large.png) | [dark accessibility-extra-large](today-readiness-high-dark-accessibility-extra-large.png) |
| 今日：降低强度 | [light large](today-readiness-low-light-large.png) | [dark large](today-readiness-low-dark-large.png) | [light accessibility-extra-large](today-readiness-low-light-accessibility-extra-large.png) | [dark accessibility-extra-large](today-readiness-low-dark-accessibility-extra-large.png) |
| 仅负荷 | [light large](readiness-partial-light-large.png) | [dark large](readiness-partial-dark-large.png) | [light accessibility-extra-large](readiness-partial-light-accessibility-extra-large.png) | [dark accessibility-extra-large](readiness-partial-dark-accessibility-extra-large.png) |
| 建立基线 | [light large](readiness-baseline-light-large.png) | [dark large](readiness-baseline-dark-large.png) | [light accessibility-extra-large](readiness-baseline-light-accessibility-extra-large.png) | [dark accessibility-extra-large](readiness-baseline-dark-accessibility-extra-large.png) |
| 缺失与休息日趋势 | [light large](readiness-trend-light-large.png) | [dark large](readiness-trend-dark-large.png) | [light accessibility-extra-large](readiness-trend-light-accessibility-extra-large.png) | [dark accessibility-extra-large](readiness-trend-dark-accessibility-extra-large.png) |
| 恢复同意默认关闭 | [light large](readiness-consent-light-large.png) | [dark large](readiness-consent-dark-large.png) | [light accessibility-extra-large](readiness-consent-light-accessibility-extra-large.png) | [dark accessibility-extra-large](readiness-consent-dark-accessibility-extra-large.png) |

补充滚动及交互截图见 [Scrolled](Scrolled/)，来自 iPhone 17／iOS 26.5；只有 VoiceOver 聚焦图来自 iPhone Duo／iOS 27.2。完整逐页截图与 xcresult 在本机 `code/DerivedData/readiness-ui/`，重跑方法见 [场景说明](../README.md)。

069 新增 `readiness-short-sleep`：昨晚 5.7 小时，结论卡片内显示不足 6 小时的试用提示，其余沿用完整准备页。已接入截图脚本和明暗／默认／AX3 审计矩阵。2026-11-05 用 iPhone 17／iOS 26.5 系统级切换生成：[light large](readiness-short-sleep-light-large.png)、[dark large](readiness-short-sleep-dark-large.png)、[light accessibility-extra-large](readiness-short-sleep-light-accessibility-extra-large.png)、[dark accessibility-extra-large](readiness-short-sleep-dark-accessibility-extra-large.png)。不属于上表 2026-11-03 的验证证据。

注意：`ReadinessAuditTests` 的 dark 组合在本次运行中实际呈现为亮色，暗色只能以上述截图为证，不能以该测试通过为证。
