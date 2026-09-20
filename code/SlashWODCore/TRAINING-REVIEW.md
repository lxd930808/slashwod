# T14 + T15 复盘与补记接线

入口为 `Sources/SlashWODUI/Review/`。App 根页面持有唯一 `CaptureServices`，首页、统计、补记和能力确认复用其 `LocalTrainingRepository`。详情与补记入口为「统计 → 月历日期 → 独立训练 → 编辑」；能力确认成功后跳到「我的」查看独立能力与历史。未完成本地保存的记录在首页保留重试入口，不冒充成功记录进入汇总。

## 统计只读

- 月历与日列表按 `TrainingStatistics.monthly` 的 `recordsByDay` 取记录，不在 UI 分组、去重或重算次数。
- 详情调用新增的组合入口 `TrainingStatistics.review`：心率、能量直接调用原 T04；整次时长取单记录的月度结果；分段时长在统计模块包装原 T02 `totalDuration(excluding:)`。冻结的 Domain、Session 与原 T04 算法未修改，没有新增数据口径。
- `TrainingReview` 保留整份 `HeartRateReview`、`ActiveEnergySummary`、`RecordedDurationSummary`。`MonthlyPresentation` 原样保留源结果，明确区分全月结果与 P-04 已确认规则记录小计；待确认记录仍在日期列表中，不能把小计叫全月总量。
- 心率使用 Swift Charts 的独立 `series` 绘制每个 run，单点也绘点；缺失、暂停都不跨组连线。暂停配中性斜纹与文字，阶段边界来自 T04 segments。未添加阶段心率汇总。
- 热量只由 `EnergySummaryView` 读取完整枚举；标题使用 T01 估算标签，noData 使用 T01 缺失标签。月度 completeness、能量原因、时长状态与中断状态归入一个轻量脚注。
- `TrainingHealthStatusView` 只接收 T02 `TrainingConclusion`，仅正常结束的 `.saved` 显示 T01 成功徽标，中断没有成功路径。

Charts 接口依据：[Apple LineMark](https://developer.apple.com/documentation/charts/linemark)、[Apple RuleMark](https://developer.apple.com/documentation/charts/rulemark)；已用本机 SDK 编译。没有调用 HealthKit 进行新增写入或删除。

## 补记与能力分别持久化

`TrainingReviewRepository` 是新增的窄协议，原 T05 协议不改。`saveNotes` 只替换 notes，其余过程、课表、建议、保存状态与能力保持原值；用 expected notes 防止旧编辑器覆盖新文字。只有 App 已确认保存的训练可以编辑。

`TrainingNotesEditor.beginAbilityReview` 只打开用户主动选择的核对会话；目录选择及指标填写调用 T13 `AbilityProfileEditor.review`，仅形成内存候选。`confirmAbilities(selected:)` 才将所选项确认为当前能力，保留旧值和日期，再用 expected profile 原子提交。失败保留候选；取消不撤销此前已保存的补记；后续修改补记不调用能力确认，也不建立补记至能力的动态关联。

现有 T13 没有补记自然语言解析接口，本次不新增外部上传：核对页提供本机内置动作选择和力量／技巧／有氧指标填写，明确说明是手动填写，不显示“已识别”假状态。自动识别方案列为待确认。确认后触发既有 T12 `abilitiesConfirmed`，只影响符合条件的当前待练建议；历史仍读开练快照。

## 接续与范围

- 「我的」本轮提供确认结果和历史的只读落点；完整 T13 档案纠错界面仍需接入，不能把修改补记当作纠错。
- 现有 `PhoneWorkoutMirrorService` 在 App 组合根尚未配置接收器，Watch 完成记录也尚未接入 iPhone 的训练仓储。复盘读取本机已保存记录的路径已实现；端到端同步入库、待练槽消费及重启后的同步／建议上下文恢复由对应训练接线任务接续。本轮未扩大修改 T06／T08／T11 协议。
- P-04 跨时区、空中断计数、排序政策未裁决；显式传公历和设备当前时区用于展示，不持久化新归属政策。
- 不实现 T16 健康写删、T17 备份、T18 设置，也不创建 WOD 成绩统计。

具名测试与范围见 [需求对照表](../Tests/需求对照表.md) 的 T14+T15 追加节；完整验证证据与未做真机项目见 [016](../../codingplan/016-训练后复盘与补记.md)。
