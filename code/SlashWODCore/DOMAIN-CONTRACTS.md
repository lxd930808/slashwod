# T02 领域契约 v1

实现：[Sources/SlashWODCore/Domain](Sources/SlashWODCore/Domain)。测试：[Tests/SlashWODCoreTests/Domain](Tests/SlashWODCoreTests/Domain)。需求来源、八条不变量、验证与待确认事项见 [005](../../codingplan/005-领域模型与契约冻结.md)。只有 Foundation 依赖；没有存储、传输、设备调用或训练状态机。

## 类型入口与责任边界

| 文件 | 入口 | 含义 |
| --- | --- | --- |
| `Primitives.swift` | `EntityID<Tag>`、`CalendarDay`、`YearMonth`、`Weight`、`Distance`、`MachineCalories`、`PersonalProfile`、`AIConsent` | 身份、日期、单位、可空个人资料和四项独立同意 |
| `TrainingContent.swift` | `TrainingContent`、`TrainingDraft`、`ConfirmedPlan`、`TrainingPreparation`、`RetiredPlan` | 三个具名部分；草稿/已确认是不同类型；全局状态只有一个可空草稿和一个可空待练槽 |
| `Recommendation.swift` | `UsedMaterial`、`RecommendationBasis`、`RecommendationSet`、`TrainingStartSnapshot` | 实际使用资料的值快照；部分资料不足、失败、旧依据；冻结开练时课表和建议 |
| `TrainingRecord.swift` | `TrainingRecord`、`TrainingConclusion`、`TimedSegment`、`ActivePause`、`HeartRateSeries`、`HeartRateSummary`、`EstimatedActiveEnergy`、`DeletedTraining` | 训练明细、可靠截止、主动暂停、缺失、估算和三个独立保存结果，以及删除墓碑 |
| `Ability.swift` | `MovementDefinition`、`AbilityRecord`、`AbilityKey`、`AbilityProfile` | 内置动作指标约束、当前选择、历史和删除信息 |
| `Backup.swift` | `BackupContents`、`BackupFile`、`LocalData`、`PersistenceDocument` | 备份白名单和本地 schema 分开；各自版本 1 |
| `DeviceMessage.swift` | `DeviceMessage`、`MessageContext`、`CommandDelivery` | 强类型消息身份、会话/版本校验、重复判定及未确认状态 |

所有数据字段为 `let`；修改资料、补记或保存状态时显式创建新值。`Codable` 解码走与直接构造相同的约束校验，不能通过 JSON 绕过五图上限、能力指标匹配、课表回执版本、分段顺序或备份成员规则。错误类型与用于 ID 区分的无实例 tag 不属于序列化数据。

## 后续工作线必须保留的语义

- 三个部分顺序由 `TrainingPart.allCases` 固定；空文字由展示层隐藏。每段是自由文本；`CourseUnitStatus` 的 `.unspecified` 表示该段存在单位未明确的内容，`.explicitInText` 不假定整段只有一种单位。没有热身条目或逐动作字段。2026-10-13（051）新增 `TrainingSection.defaultWeightUnit: WeightUnit?`，确认时读取偏好并冻结进所有部分、同步报文、建议依据与训练快照；原文不改。数字后紧跟单位才是对应重量的证据，同段其他单位不传播。新草稿按原文证据记录状态，不进入单位待核对。缺字段／null 解码为 nil，旧 `.unspecified` 保留提示与建议限制，绝不用当前设置改写历史；旧建议 v1/v2 继续兼容，备份封装格式仍为 v1，无需迁移版本。单位偏好不能写回 `Weight`，改变设置不刷新建议。
- `TrainingPreparation.draft` 是唯一草稿槽。`SelectedImages` 只保存本机临时副本的逻辑 ID，不把相册路径或图片字节放进正式课表。T05/T11 负责对唯一槽的持久化与确认/放弃后的清理，本任务没有全局单例存储实现。
- `ConfirmedPlan` 没有图片和草稿入口；构造为已确认值代表调用方已经完成用户确认。旧版本的同步回执不能构造最新版已同步课表。T06 须用真实回执更新状态，显式成功枚举本身不能证明设备副作用发生。
- 每条建议通过 `part` 绑定部分；`text` 是建议本身，`basis` 只能是结构化资料清单。`UsedMaterial` 持有实际值快照，不依赖可变能力档案；不包含昵称、心率、活动热量或完整训练历史。T12 可从清单生成一两句依据说明，不另存不可校验的自由文本依据。
- `RecommendationBasis.validate(actualUsed:)` 校验报告清单与实际使用清单完全相符（不受顺序影响）。T09/T10 仍须根据已授权请求、模型结构化声明和评估确认实际使用集合；类型不能证明模型内部推理真的用过某字段，不能直接把模型自报清单当已验证资料。发送门禁与供应商调用未在 T02 实现。
- `RecommendationSet` 同时容纳有效建议、对应项目资料不足和当前生成状态，因此刷新失败时可保留 `.outdated` 的旧建议。快照保留这些状态；晚到结果接纳规则属于 T03/T12，不改写历史。
- 正常结束用 `.ended(at:health:)`，只接受 `EndedHealthWriteStatus`（无 `.notApplicable`）；无法恢复用 `.interrupted(recordedThrough:)`，后者的 `endedAt` 为 nil，健康状态固定 `.notApplicable`、数据不完整固定成立。截止不是重新打开 App 的时间。`LocalSaveStatus` 和 `WatchToPhoneSyncStatus` 与健康状态互不推导，没有默认成功构造。
- 分段为空时保留 P-04 的待确认边界；非空时必须连续铺满 `[startedAt, recordedThrough]`，首尾及相邻边界严格相接。分段只列实际发生的阶段；跳过的部分不创建空分段。`TimedSegment.totalDuration(excluding:)` 是区间长度减主动暂停并集的派生值，正常休息已在区间内；不编码、不缓存可写时长。这里仅落实 T02 必需的区间口径，不包含 T04 心率、热量、月度统计算法。
- 心率原始样本与缺失区间分别保存；样本及汇总中的心率必须为有限正数，0、负数和非有限值在构造与解码时均拒绝。`HeartRateSummary` 仅定义整次汇总输出形状，不存入记录，T04 从原始曲线与暂停导出，避免缓存过时；没有各阶段心率汇总字段。热量值可以是 nil，已填值须为正数；`cannotSeparateActivePauses` 表示暂停区间不可可靠分离，数值只能放可靠保留的有效部分，不允许用包含暂停的总值冒充已扣除结果。
- 能力历史按 `AbilityRecord.key` 归组；当前选择必须指向同组有效记录。不同次数、距离、cal 并存；2 km 与 2000 m 的目标相同，但原距离数值与单位保留。明确单次最大与普通单次完成分开表达，不能因做了 1 次就冒充极限。`.neverSet` 与 `.cleared` 均无当前值，但恢复含义不同；任何一项都不隐式取历史最高/最新。
- 技巧水平是四种关联值，构造记录时必须匹配动作预设；预设尚未确定时用 nil，仅允许掌握状态，不猜指标。T13 提供完整内置动作数据和正式稳定 ID；目前没有把需求附件的来源编号擅自定为运行时主键。器械 cal 仅接受已指明 rower/airBike/skiErg 的动作定义，不能赋值为活动热量。
- `DeletedTraining` 是 App 已删除的身份墓碑，健康删除待确认/待重试仍可保留；健康关联未知时为 nil，不按时间猜关联。T16 负责健康关联核查，T17 负责合并去重；本任务不执行删除或恢复。
- 记录归属调用 `attributionDay(in:)`，只读开始时间。日历/时区由调用方明确传入，未固定跨时区产品政策。完成日期 `performedOn` 可空，录入日 `enteredOn` 必填；出生年月另用无 day 字段的 `YearMonth`。

## 数值构造边界

重量（包括体重）、距离、器械 cal、身高、已填活动热量在构造时须使用 `try`，只接受有效正数。次数使用 `RepetitionCount`、指标秒数与完成用时使用 `PositiveDuration`、归一化距离目标使用 `PositiveDecimal`、心率汇总使用 `HeartRateValue`；这些类型的 `.value` 提供原值，不支持绕过检查的数字字面量构造。缺失用 Optional、明确缺失状态或心率缺失区间表达；不新增尚未确认的体格、成绩上下限。

可靠区间必须具有有限正时长；阶段时长扣完主动暂停后可以为 0（需求规定暂停不计时）。无分段且没有可靠时长的中断记录仍可表达，不提前决定 P-04 的统计政策。所有 Decoder 复用构造校验，非法 JSON 不会被自动修复或降级成缺失。

## v1 编码约定

采用 Swift `Codable` 的 JSON 表达：字段名即源码属性名；无关联值的 String enum 使用 raw string，关联值 enum 使用 case 名对象及参数名（未命名参数是 `_0` 等）；UUID ID 是 UUID 字符串。Optional 缺失可省略或解码为 null，空数组与缺字段不同；必填字段缺失明确失败。Date 使用 Foundation 默认 `deferredToDate`（距 2001-01-01 00:00 UTC 的秒数），日/月另用结构化公历数字。Decimal 用 JSON 数字，重量/距离始终附单位。校验标量使用单值编码，保持原有合法数字形状；本轮 review 只收紧非法输入，尚未发布的 v1 不升级版本。不要在同一个 v1 文件上自行改用 ISO 字符串或毫秒时间戳策略。

`BackupFile` 与 `PersistenceDocument` 根对象均为 `{ "version": 1, "contents": … }`，版本先于内容解码，非 1 明确抛出 `ContractError.unsupportedVersion(kind:found:)`。两种文件的 contents 类型不同；本地 schema 包含单份草稿、同意、显示偏好，以及尚未本地保存成功的记录；备份只接受 `.saved` 的训练，排除草稿、图片。备份未擅自增加同意自动迁移语义。

最小有效备份（有冻结 JSON 测试，不依赖编码器先生成输入）：

```json
{"version":1,"contents":{"trainings":[],"deletedTrainings":[],"abilities":{"records":[],"selections":[],"deletedRecordIDs":[]},"personalProfile":{},"retiredPlans":[]}}
```

同一版本新增未知对象字段会忽略；未知枚举 case、缺少必填字段或违反不变量会失败。新增 enum case/改变字段语义不属于“多余字段兼容”，须评估并升级 schema/备份版本。记录 ID 不因编辑而变，内容 Equatable 可用于冲突识别；版本 ID 只作相等校验，不具有大小排序含义。

备份里的同步/健康状态是原设备历史事实，**不是恢复后的执行许可**。T17 恢复待练内容必须重新置为待同步；不能根据备份健康待补存状态创建任务。同机已有任务如何合并、删除记录跳过和当前选择冲突保留本机，都交由 T17 实现，不由解码产生副作用。

## 跨设备接收约定

每个 payload 都在同一 `DeviceMessage` 信封内，必带消息 ID、会话 ID、课表版本；课表/记录 payload 与信封必须一致。`disposition(for:)` 仅返回 `.eligible` / `.duplicate` / `.wrongSession` / `.stalePlanVersion`，eligible 不等于已执行或成功。T06 提供当前预期会话/版本；准备同步课表时也须有拟用的会话关联，不能使用旧会话冒充。

T06 将已处理 ID 与处理结果原子保留后，重复投递不得重复执行。`CommandDelivery.awaitingAcknowledgement` 明确保留“已发出、未确认”；响应要通过 `replyTo` 与请求关联。T03/T06 继续负责当前阶段/暂停状态是否合法、同版本乱序、回执关联、断连请求不排队及重启去重账本；本任务只定义纯判定契约，不实现遥控队列或训练状态机。

## 049 轮次可选字段

`TrainingRecord.rounds` 是可选的 `[TrainingRound]`，每项保存 `part` 与 `timestamp`，序号由部分内顺序派生；旧记录缺字段和无有效计数均不展示轮次，不迁移既有 v1 文件。构造／解码核对时间顺序及部分区间；零时长尾段仅保留截止时刻的点，不生成虚假时长。记录副本、同步、备份和身份冲突判断包含轮次。运行期计数／撤销通过原状态机及 `WorkoutJournal` 重放，手机不新增轮次命令；详情见 [049](../../codingplan/049-训练轮次计数器.md)。
