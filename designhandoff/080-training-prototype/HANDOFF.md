# SlashWOD UI 改版开发交接 · V3

2026-12-16 · 交接分支 `design/080-slashwod-ui-v3` · 应用代码基线 `95eac89`

目标是让训练者在开练前知道今天练什么、是否需要调整，练后能从负荷变化追溯到具体训练。当前交付是可交互 HTML、视觉预览与调研结论。两项 P0 仍需在 SwiftUI 落地。GitHub 上的应用代码已含删除排期和备份合并时跳过已删除项，原型没有完整展示这两个行为，改版须保留。

## 在 xd 上接手

在已有 SlashWOD 仓库执行。先确认 origin 对应 lxd930808/slashwod，工作区有改动时先妥善保留，不强制切换。以下命令适合第一次接手，创建独立开发分支，保留设计分支供后续对照。

```bash
git status --short --branch
git remote get-url origin
git fetch origin design/080-slashwod-ui-v3
git switch --no-track -c feat/080-ui-refresh FETCH_HEAD
git log -1 --oneline
xdg-open designhandoff/080-training-prototype/index.html
```

已有本地开发分支时直接切回该分支，不要重复创建。不要向 main 推送、合并或发版。Mac 上的预览地址只在那台机器有效，xd 打开仓库中的 HTML 即可。原型无需依赖，刷新或切换展示模式会清空模拟数据。

1. 阅读 [仓库规则](../../AGENTS.md)、[功能对照与验收路径](README.md) 和 [调研报告](../../docs/Gentler-Streak-实机调研.md)。
2. 对照 [四屏预览](preview.png) 与 [可交互原型](index.html)。从右上角「原型导览」检查深层流程。「单屏体验」用于判断真实手机的返回路径。
3. 先做下方第一个 P0，从七日趋势进入现有详情再返回。每个阶段在 codingplan 中记录改动范围、回归项目和未实测事项。

## 设计与实现边界

- 延续「今日、统计、我的、准备」顺序。今日以 WOD、动作、重量和开练为第一层，统计保留月历、搜索及筛选，我的保留能力维护，准备解释恢复与训练负荷。空课表、离线、权限不足时仍有可走通的操作路径。
- 使用黑橙训练卡、双斜杠标记和高对比数字。原型浅色画布 #F6F6F3、文字 #191A19、动作橙 #FA501B、状态绿 #147953。建议以 16–20 pt 页边距、约 22 pt 卡片圆角起步。沿用语义色和系统字体，核对文字对比度、深色模式、动态字体、VoiceOver 与至少 44 pt 触控区域。橙底文字按实测对比度调色。
- 浏览器里的设备外框、状态栏、并排展示、导览和模拟故障按钮仅供评审。正式应用复用原生导航、系统授权、已有存储和同步服务。原型日期、计时逻辑、颜色阈值、样例重量、心率和建议均不可直接作为生产数据或算法。
- 保留正式工程现有功能。以 Swift 业务逻辑和测试确定数据含义，原型用于布局和交互参考。遇到差异先记录，再做产品取舍。不要用 WebView 替换 SwiftUI。

## 两项 P0 的交互与验收

### 1. 从准备趋势找到对应 WOD

在七日 HRV 和负荷图共用选中日期。图下显示日期、对应前夜睡眠、HRV 偏离、当日负荷和按时间排列的各次训练。每条显示课名、成绩或有效时长、练后 RPE。按会话 ID 进入已有详情，返回保留选中日。统计页的月历与详情使用同一份记录。

- 以现有统计日历和保存状态为准，复用训练记录分组。ReadinessDay 提供日期、训练次数、负荷及恢复信号，不能用它的次数猜测具体训练。日期按本地日界确定，覆盖跨午夜与时区变更。
- 区分休息、未记录、已训练但缺心率和基线不足。缺测留空并断线，暂停不累计，不因部分缺测丢弃成绩。删除或同步后刷新关联项，同一会话不能重复出现。
- 用原型 12 月 12 至 15 日依次验证休息、缺测、同日两练、分轮详情。再测无健康授权、删除一场后返回、重复同步及空历史。

### 2. 合并展示系统估计与练前自评

「今日」和「准备」共享同一条反馈。展示估计依据、三档感受和确认动作。未填时不代选，取消不写入，允许跳过和修改。选「有点累」后可以比较原计划和调整预览，用户确认后才用于本次训练。无课表保留自由开练，缺恢复信号也可自评。

- 现有 high / normal / reduced 及 complete / partial / loadOnly / buildingBaseline 决定可展示的系统结论。仪表只表达已有档位，不虚构连续分数。自评、系统结论、练后 RPE 分开存取。自评不能自动提高训练建议强度或改写原课表。
- 建议首版按本地日保存最新确认值与时间，开练时将该次选择固定到训练快照。历史复盘不受后续修改影响。此为建议方案，跨日、同日复练与是否同步需在实现前核对现有模型。老记录默认无自评。
- 默认不新增上传字段。任何需要外传自评或身体数据的改动先明确用途与授权，保留本机路径。Watch 断连或开练未确认时保留重试与状态核对，不能静默创建第二次会话。

## 代码入口与实施顺序

下表路径相对 code/。UI 包目录为 SlashWODCore/Sources/SlashWODUI，领域包目录为 SlashWODCore/Sources/SlashWODCore。

| 阶段 | 优先阅读 | 交付与回归 |
|---|---|---|
| 1. 组件与趋势 | SlashWOD/SlashWODApp.swift、SlashWOD/Readiness/ReadinessPage.swift、UI 包 DesignComponents.swift 与 Review/ReadinessViews.swift、领域包 Readiness/Readiness.swift | 复用主题和图表选点。打通 P0 1，复用 Review/TrainingStatisticsView.swift 与 TrainingDetailView.swift 的详情操作 |
| 2. 今日与准备 | SlashWOD/Capture/CaptureEntryView.swift、TodayToolsSheet.swift、UI 包 Review/TodayWorkoutCards.swift、领域包 Readiness/ScalingAssistant.swift | 打通 P0 2。验证有课、无课、草稿、调整、开练和回到进行中会话 |
| 3. 课表与训练 | SlashWOD/Capture 下的 CaptureFlowView、CaptureReviewView、TodayScheduleView、BoxChannelSheetView、TodayPhoneTimer，UI 包 Watch 目录 | 保留追加、替换、排期删除、白板、馆课、手机及 Watch，核对中断、过渡、暂停和保存失败恢复 |
| 4. 复盘与档案 | UI 包 Review 下的 UnifiedCompletionSheetView、TrainingNotesView、SocialShareStudioView，SlashWOD/Settings 和 Flows | 对照 README 逐项验收成绩、力量、PR、分享、能力历史纠错、权限及备份。保留删除当前能力后不自动回退的语义 |

## 验证与交付

本次仅同步原型和文档。后续修改 Swift 时，在 Mac 仓库根目录运行 `./code/scripts/check.sh`。xd 已配置并可访问远程 Mac 时，可按 [远程检查说明](../../.agents/skills/remote-mac-check/SKILL.md) 执行 `./code/scripts/remote-check.sh test`，交付前执行 `./code/scripts/remote-check.sh all`。本机配置参考 [.remote-mac.env.example](../../.remote-mac.env.example)，不要提交本地配置或使用强制清理覆盖远端改动。

测试真实状态转换与渲染，不读取 Swift 源码匹配字符串。交付附浅色、深色、大字号和缺测状态截图。健康授权、心率、后台继续、断连重连、跨设备去重及锁屏恢复需 iPhone 与 Watch 真机验证。同步到 GitHub 不等于已在 xd 完成本地切换或通过原生验证。
