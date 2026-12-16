# SlashWOD V3 · iPhone 与 Watch 交互原型

打开 [index.html](index.html)。桌面右上角「原型导览」可直达深层场景。手机宽度下从「我的 → 设置与数据管理 → 原型导览」进入。电脑可切换并排、无课表和单屏。所有数据均为虚构，切换场景、重置或刷新会清空本轮体验。

## 推荐验收顺序

1. 在「今日」选择有点累，确认自评，比较调整版与原版。系统估计和本人感受分别保留。
2. 从导览进入分段训练，选择力量段开练，记轮、撤销、切换到过渡再开下一段。暂停后结束，体验保存失败与重试。
3. 在「准备 → 7 天恢复与负荷」选择 12 日休息、13 日缺测、14 日两练、15 日四轮。点进详情再返回，日期保持选中。新建模拟训练进入 16 日。
4. 在「统计」查看 15 日复盘，试用结构化成绩、笔记、力量组、分享。模拟同日多练后可以单独删除其中一场。
5. 在「我的」选择硬拉的一条历史，纠错、切换当前、删除当前。确认后不自动回退。前往设置体验授权、模拟备份或基线不足。

## 与正式界面逐项对照

| SwiftUI 入口 | V3 对照路径与新增覆盖 | 演示边界 |
|---|---|---|
| PermissionViews、QuickAIOnboardingSheet、WidgetDashboardViews | 导览 → 首次使用、系统入口、锁屏、组件与外部图片导入 | 静态系统界面和应用内跳转 |
| CaptureFlowView、CaptureReviewView、TodayScheduleView | 多页白板、拍照与选图样例、文字追加与去重、草稿、分段名称正文、上移、移除、6 种计时、指定日期排期 | 预设白板，文字按行拆分；日期以模拟 2026-12-16 为今天，不触发真实跨日调度 |
| BenchmarkQuickStartView、BenchmarkWODCatalog | 按课名和动作搜索、Girls/Heroes 分类、Rx/Scaled、历史、微调、追加与替换 | 沿用仓库 9 套课表正文。示例成绩不代表实际 PR 检测 |
| BoxChannelSheetView、BoxSearchAndTrackView | 频道口令 BOX007、扫码预览、场馆搜索创建、主场馆切换、班次、日期、编排发布、修订说明、离线提示 | 不创建真实场馆或可用二维码，无网络、外发或订阅 |
| TodayToolsSheet、TodayWorkoutCards | 1RM 档案或手输、百分比、调降、每侧配重、锁定、动作临时替换、跑步与器械距离或 Cal 换算 | 只演示部分动作和固定配速，非实际训练建议 |
| TodayPhoneTimer、PhoneFloorKiosk、WatchWorkoutView、WatchLiveFocusView | 设备、起始阶段、模拟蓝牙与健康授权、Watch 倒数、常亮看板、计轮撤回、组间休息、分段与过渡、暂停、续练、重试同步和本机保存失败恢复 | 浏览器内计时；提示音为文字提示；无真实保活、传感器、声音震动或跨端同步。关闭页面不恢复 |
| TrainingStatisticsView、HeartRateLoadViews、StrengthLogView | 月历、按日多场、搜索与动作筛选、类型/PR/Rx/Scaled、近六个月两种趋势、WOD 构成 | 示例月历仅 11 和 12 月，早期趋势为固定示例；12 月按本页样例计算，不等于正式统计引擎 |
| TrainingDetailView、HeartRateReviewView、WhiteboardPhotosView、FreeWorkoutBindView | 分段、成绩与原始要求、时间轴、心率区间、缺测、暂停、白板、自由训练补绑和映射、再练、模拟删除与健康待处理 | 心率图和白板使用演示数据，新增训练不生成虚构心率曲线 |
| UnifiedCompletionSheetView、TrainingNotesView、StrengthLogView | 详情 → 记录实际完成。支持 AMRAP、For Time / Cap、EMOM、RPE、补记提取、力量多组、相对容量及单次突破写回 | 成绩、笔记和力量核对分步骤完成。仅对样例动作演示解析和突破，未移植完整判定规则 |
| SocialShareStudioView、PRCelebrationModalView | 海报主题、贴纸、长图、实拍叠图示例、位置、场馆水印、心率和 PR 金标 | 不读取照片，不保存或分享文件 |
| AbilityProfileView、AbilityMaintenanceView、AbilityCandidateForm、SkillTierEditorView | 力量/体操/有氧、自定义项目、日期、器械、次数、档位、描述核对、仅存历史、纠错与设为当前 | 自建计量和多次记录简化；文字识别仅匹配已知力量动作与 kg/lb |
| ProfileInfoView、SettingsView、AIConsentView、BackupResultViews、HealthDeletionViews | 资料、最大心率、7 项数据授权、模拟 iCloud、备份合并、待处理删除 | 备份为当前页面内存快照，仅演示补齐缺失的能力、待练与新增训练；不读写设备或云端 |
| ReadinessPage、ReadinessViews | 自评、睡眠分期、个人基线、健康授权状态、7 天选点、逐日读数、训练详情联动 | 固定系统估计与预览文案；不运行实际恢复或 AI 算法 |

原型定位是交互与布局验收。未覆盖全部系统弹窗、算法边界、真实错误码、设备生命周期及原生无障碍行为。正式 SwiftUI、Watch 和数据存储未修改。
