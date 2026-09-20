# T04 心率、活动热量与月度统计

入口：[TrainingStatistics.swift](Sources/SlashWODCore/Statistics/TrainingStatistics.swift)、[MonthlyStatistics.swift](Sources/SlashWODCore/Statistics/MonthlyStatistics.swift)、[输出类型](Sources/SlashWODCore/Statistics/StatisticsTypes.swift)。[需求对照表](../Tests/需求对照表.md)逐条列出场景、测试与范围；进度及真实验证见 [007](../../codingplan/007-心率热量与月度统计口径.md)。T02 `Domain/` 和 T03 `Session/` 原样保留。

所有入口均为纯函数，无系统时钟、全局状态、随机身份或设备调用。只使用 Foundation；没有新增依赖或序列化字段，不改变冻结契约。

## 单次心率回看

`try TrainingStatistics.heartRate(for: record)` 返回 `HeartRateReview`：

- `summary` 沿用 `HeartRateSummary.noData / available(average:maximum:completeness:)`；没有有效非暂停读数时，绝不用暂停读数或 0 补足。
- 平均值采用实际有效读数的**算术平均**，最高值取其中最大值。正常休息没有单独过滤条件；仅主动暂停和已识别缺失区间排除读数。不按读数间时间加权，也不推断样本间的值。
- `runs` 是独立连续绘制组，每组只含保留的真实读数。**组间不得连线**。缺失和暂停都切断曲线；暂停期间样本本次不输出到曲线，保留 `pauses` 供界面标示。此为派生数据呈现选择，不删除原始样本，不承诺暂停时持续采样。
- `segments` 保留实际阶段及其边界，跳过阶段不补造；没有 P-07 分阶段心率汇总。
- `gaps` 裁至可靠记录区间；中断、有缺失、没有有效读数或过滤了越界样本时，`completeness` 为 incomplete。中断另外保留 `includesInterruption`。`noData` 没有关联完整性时也可通过 review 的状态传到界面。
- 暂停／缺失采用 `[start, end)`：暂停开始时刻排除，继续时刻可计入；整次可靠截止点的有效读数保留。排序不改变读数权重；同刻同值重复去重，同刻冲突值或非有限时间明确抛错。

采集层 T07 必须提供已识别缺失区间；T04 无法从稀疏读数自行证明采集完整，也不擅自制定缺失超时阈值。`complete` 表示所提供的可靠范围内未报告缺失，不承诺连续实测。平均算法与端点是实现约定，须在接入层保持一致；设备采样、缺失判定和暂停期间具体显示交 T07／T14 验证。

## 活动热量

原始增量入口：

```swift
let result = try TrainingStatistics.activeEnergy(
    samples: activitySamples,
    during: reliableInterval,
    pauses: activePauses,
    coverage: .complete // 必须是采集层明确核实的事实
)
let storedEnergy = try result.recordValue() // 写入 T02 EstimatedActiveEnergy
```

`EstimatedActivitySample` 只表示**活动能量增量**，不接收静息消耗、累计计数器或 `MachineCalories`；没有器械成绩转换。样本区间是该增量的归属范围，上游需保证没有重复来源／累计值重复相加。

- 完全在非暂停可靠区间内的样本才累计；完全在暂停内的忽略，未暂停的组间休息照常计入。
- 跨主动暂停边界且不能可靠细分的增量整块排除，输出 `cannotSeparateActivePauses`，即使仍有其他可靠数值也不能丢掉这个原因。不从总量中减去按时长比例估算的暂停部分。
- 跨可靠起点／截止点的样本同样不按比例切割；不完整标为 `missingSamples`。无关区间外样本忽略。
- 通过区间差集检查非暂停区间的覆盖；上游 incomplete 或覆盖不足都会传递。重叠增量明确抛 `overlappingEnergySamples`，不擅自去重或重复累计。
- 输出 `ActiveEnergySummary.noData(completeness:) / available(EstimatedActiveEnergy)`。值始终是估算；无可用值不产生 0。`recordValue()` 无损映射到 T02，不把 nil + complete 当成有数据；不能直接把汇总当 Double。
- T02 `EnergyCompleteness` 只能携带一个原因；若同时缺样本且无法分离暂停，保留更具体的 `cannotSeparateActivePauses`。这不表示其他部分完整，两个 case 都是不完整。

`try TrainingStatistics.activeEnergy(for: record)` 读取 T02 已保存的**可靠非暂停**能量，并使中断记录至少为 `missingSamples`。它不能事后核验一个裸记录里的数值是否真的扣过暂停；T07／T05 应使用上面的增量入口得到保存值，不得把含暂停的总量塞入 T02。中断时 `during` 必须止于最后可靠时点；能量不可用不截短训练时长。

## 月历与汇总

`try TrainingStatistics.monthly(records: records, month: month, calendar: calendar)` 返回按开始日期分组的完整记录，以及 `MonthlySummary`。

- 日历必须显式注入。T02 日／月为公历，非公历输入明确拒绝；时区由调用方提供，不使用 Calendar.current 或固定时区，不制定 P-04 跨时区产品规则。
- 同日不同身份保留两条、计 1 天 2 次；同一身份同一内容重复输入只计一次，内容冲突抛错，交持久化层解决。日期组内保持输入顺序，排序产品规则未定。
- 只读实际开始日期，忽略课表录入日期；跨午夜整条训练及全部可靠时长、热量归开始日／月，不切片。返回原始快照、分段、曲线、补记，互不覆盖。
- 时长沿用 T02 `TimedSegment.totalDuration(excluding:)`，累计实际可靠分段，扣除主动暂停并集，含正常休息；无记录时 `RecordedDurationSummary.noData`，已确认的全部暂停时间可以得到真实 0 秒。
- 有可靠分段的中断记录照常计数及日期去重；只累计已保留时长／能量，输出 `includesInterruptions`、整体 incomplete、时长 incomplete，以及至少不完整的能量状态。
- 任何记录缺热量，全月能量只能是部分合计 + 不完整或暂无数据；缺失绝不参与为 0。心率不完整不会错误地把可靠时长标为不完整，但整体状态会保留该事实。
- 无分段的记录（包括 T02 可表达的空中断）返回 `countingPolicyRequired(recordIDs:confirmedRecordsOnly:)`，仍在日期分组保留原记录。`confirmedRecordsOnly` **仅已明确计数规则的记录小计，不是全月总量**；调用方必须处理待确认分支，不把空记录默默计入或跳过。P-04 决定后再实现相应规则。即使开始／截止有日期、但没有可靠分段，也不猜算时长。
- 调用方传入 App 保留的记录；T05／T16 负责排除已删除身份。本函数不读写存储，不判断删除重试或健康同步是否成功。

所有数值累加拒绝溢出；Decimal 不精确累加也明确抛错，不输出看似合理的截断值。T14 必须消费完整输出状态，不能只抽数值丢弃估算、不完整、中断或计数待确认信息。

验证入口仍为 `./code/scripts/check.sh`。源码测试不是 SwiftPM／两端构建或真机验收的替代。
