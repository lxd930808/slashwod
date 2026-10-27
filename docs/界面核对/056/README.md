# 056 模拟器界面核对

2026-10-25，iPhone 17 Pro / iOS 26.5，1206 × 2622 像素。使用独立临时库、虚构后蹲/前蹲/硬拉数据，不读取用户训练库。

| 页面 | 浅色 | 深色 | 浅色大字号 | 深色大字号 |
| --- | --- | --- | --- | --- |
| 详情 | [截图](detail-light.png) | [截图](detail-dark.png) | [截图](detail-light-accessibility.png) | [截图](detail-dark-accessibility.png) |
| 编辑 | [截图](editor-light.png) | [截图](editor-dark.png) | [截图](editor-light-accessibility.png) | [截图](editor-dark-accessibility.png) |
| 统计 | [截图](statistics-light.png) | [截图](statistics-dark.png) | [截图](statistics-light-accessibility.png) | [截图](statistics-dark-accessibility.png) |

标准字号为 `large`，大字号为 `accessibility-extra-large`。截图为可滚动页面的当前视口，不是整页长图；大字号允许换行，后续字段/月份/提示继续向下滚动查看。统计大字号隐藏图内月份轴，图下完整列出六个月及数值。

详情虚构结果为后蹲 20.0、前蹲 9.4，合计 29.4；前蹲 1RM 为估算 81.67 kg 且实际重量 85 kg，提示参考可能过期；硬拉缺少参考未计入。编辑页前蹲 `@75%` 预填 61.25 kg，带“按百分比换算，请核对”。

复现：Debug 模拟器设置启动环境 `SLASHWOD_VISUAL_AUDIT` 为 `strength-detail`、`strength-editor` 或 `strength-statistics`，直接进入相应真实视图。仅 Debug Simulator 识别这些场景，Release/真机不生效。

```sh
SIMCTL_CHILD_SLASHWOD_VISUAL_AUDIT=strength-detail \
  xcrun simctl launch --terminate-running-process <模拟器ID> com.slashwod.SlashWOD
xcrun simctl ui <模拟器ID> appearance dark
xcrun simctl ui <模拟器ID> content_size accessibility-extra-large
xcrun simctl io <模拟器ID> screenshot <输出路径>.png
```

已核对文字换行、1RM 标识、实际完成明细、缺参考/超参考提示、月度次数及六个月柱状图。截图与组件渲染不替代完整手动交互、VoiceOver、真实设备、WatchConnectivity 或 HealthKit 验收。
