# 074 SlashWOD V2 全量演进原型画布

- 画布根目录：`designhandoff/074-v2-prototype/`
- 索引文件：`project/canvas.json`（4 个画布分页 × 双行排版，共 **29 块** `.dc.html` 画板：第 1 行为核心主路径 16 块，第 2 行为空状态、分支变体、半屏抽屉、横屏看板与离线降级态 13 块）
- 对应任务规划：[codingplan/074-V2全量功能与画板规划.md](../../codingplan/074-V2全量功能与画板规划.md)

## 本地打开与校验方式

```sh
node ~/.gemini/config/skills/claude-design/scripts/artifact.mjs check designhandoff/074-v2-prototype
node ~/.gemini/config/skills/claude-design/scripts/artifact.mjs open designhandoff/074-v2-prototype
```

## 4 组分页与全部 29 块画板对照

### 1. 训练前与云频道（`prep`，共 8 块）
- **第 1 行主路径**：`Main`（今日准备联动、调降双档与灵活多段）、`CaptureMultimodal`（百炼视觉直解、微信文字粘贴、多段编排）、`BoxChannelAndShare`（同馆云频道订阅与 6 位口令秒传）、`BenchmarkAndQueue`（多日排期队列与经典 Benchmark 库）
- **第 2 行分支与抽屉**：`TodayEmptyAndOnboarding`（无待练空状态四入口 + 首次一键开启 AI 授权抽屉）、`BoxSearchAndClassSwitch`（同馆多班次/纠错修订版切换 + 搜索与新建 Box）、`TodaySheetsPlateAndScaling`（今日页内嵌动作快速配片抽屉 + 伤病受限部位与器械替换抽屉）、`ShareExtensionImport`（微信/相册 iOS 系统分享扩展一键导入与排期）

### 2. 训练中计时与副屏（`live`，共 9 块）
- **第 1 行主路径**：`WatchFreeAndStart`（无课表直接开练与赛制预览）、`WatchLiveControl`（左页控制、完赛拍表与组间倒计时）、`WatchLiveFocus`（中页 WOD 倒计时、区间色心率与单轮配速差）、`WatchLiveCourse`（右页课表浏览）、`PhoneFloorKiosk`（iPhone 竖屏地面常亮看板与灵动岛）
- **第 2 行分支与变体**：`WatchLiveStrengthAndFree`（纯力量 E2MOM 主屏隐藏计轮 + 无课表自由训练分段打点主屏）、`WatchTransitionAndEnd`（阶段间过渡休息独立计时 + 防汗水两步结束确认）、`PhoneLandscapeKiosk`（852×393 横屏全屏远距大字看板）、`PhoneSoloAndBLE`（摘表戴护腕纯手机独立会话 + Polar/Garmin 蓝牙心率带扫描配对与无心率诚实留空）

### 3. 复盘 PR 与配片工具（`review`，共 7 块）
- **第 1 行主路径**：`UnifiedCompletionSheet`（练后一站式力量核对与 AMRAP 成绩）、`PRCelebrationModal`（新 PR 达成庆祝卡）、`DetailLapSplitsAndPhoto`（每轮耗时拆解与白板原图缩略图）、`PlateCalculatorAndSkill`（杠铃百分比彩色配片器与四档体操能力总览）
- **第 2 行分支与弹窗**：`CompletionForTimeAndCap`（For Time 按时完赛分秒录入 vs 被 Cap 关门折算次数 vs EMOM 达成率）、`FreeWorkoutBindCourse`（无课表自由训练事后补拍白板/套用频道自动对齐分段）、`CustomMovementAndSkillEdit`（新建自定义动作弹窗表单 + 四档体操掌握度详情与 AI 处方联动）

### 4. 检索分享与小组件（`eco`，共 5 块）
- **第 1 行主路径**：`StatsSearchAndFilter`（全局动作/WOD/PR 检索与进步曲线）、`SocialPosterAndSticker`（9:16 运动海报与透明背景 PNG 数据贴纸）、`WidgetsAndSync`（iOS 桌面组件、Watch 表盘组件、iCloud 自动同步与极简授权）
- **第 2 行编辑器与降级兜底**：`StickerPhotoEditor`（实拍训练照片叠放透明贴纸编辑器：支持亮/暗反色、位置与心率/PR 模块开关）、`LockWidgetsAndDegradedStates`（iOS 锁屏小组件三件套 + 地下室无信号自动离线 OCR / 手表跑远断连本地守护 / 心率断档如实留白）
