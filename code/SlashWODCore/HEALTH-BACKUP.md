# T16 / T17：健康写入、删除联动与备份

冻结的 T02 `Domain/`、备份 v1 和本地 schema v1 均未修改。任务与验证入口：[017](../../codingplan/017-健康写入删除与备份.md)、[需求对照表](../Tests/需求对照表.md)。

## 健康边界与执行日志

- `HealthService` 只暴露 workout 写权限、精确身份核对、保存与删除；结果直接复用 `EndedHealthWriteStatus` / `HealthDeletionStatus`。没有“读权限已批准”或“授权变更通知”。拒绝后提示到系统设置，不循环请求授权。
- `HealthKitHealthService` 是真实适配器，`SlashWODHealthTestSupport/FakeHealthService` 是独立故障注入实现。假实现提供拒绝、明确写入失败、提交成功但结果不明、未提交但结果不明、删除失败、关联不可见和挂起写入。
- `HealthCoordinator` 持有每个本机资料库唯一的执行日志；日志使用独立的版本 1 格式和原子/CAS 存储，不是 `PersistenceDocument`，也不在备份白名单中。
- `localTrainingEnded(id)` 只能由原生训练完成的组合根调用；先验证本地 `.saved` 且正常结束。不能对导入或跨设备接收到的记录调用。`retryRecoverableWrites()` 只处理日志内任务，不扫描所有训练的健康枚举。
- Watch 是唯一健康写入所有者。正常结束本地保存完成后及 Watch 回到前台/重启时处理已有任务；无权限时记录 `needsAuthorization`，前台重入时重新检查写权限，不承诺系统后台定时执行。

| 执行凭据 | 允许的动作 | 下一步 |
| --- | --- | --- |
| ready（明确未提交） | 检查写权限；先持久化 uncertain，再将 App 健康状态设为 awaitingConfirmation，然后发起保存 | 确认成功保存 UUID；明确未提交失败可回 ready |
| uncertain（可能已提交） | 只查询 session 身份和本 App 来源；不再调用 save | 唯一匹配才更新 saved；空结果/多条/查询失败一直待确认 |
| confirmed(UUID) | 提交已确认的健康状态；不会再保存 workout | 本地提交失败后可重试状态提交 |

日志在副作用之前预留；故障后即使不确定是否真正调用了 HealthKit，也保守核对，避免重复写。真实写入额外携带稳定的 `HKMetadataKeySyncIdentifier` 和固定 sync version，但不把这个机制替代执行日志和结果核对。

真实适配器当前写最小训练摘要：crossTraining、实际起止、扣主动暂停后的时长、已有可靠活动热量（缺失为 nil）、会话身份元数据。不向健康发送课表、建议、补记，不重放心率/能量样本，不调用 live builder 的 `finishWorkout` 另建一条。使用 SDK 仍支持的 `HKWorkout` 摘要构造接口（有弃用提示），以保留显式时长；改用 builder 的完整样本关联须先核对 P-02/P-03，不凭编译通过声称传感样本或健康统计已经一致。

## 删除及所有者协调

1. 仓储原子移除 App 训练、写入 `DeletedTraining`，保留能力档案，并保留已使用课表身份。失败则不调用健康删除。
2. 同一协调器的待补存由墓碑阻止；保存中删除先排除 App 记录，晚到成功继续进入健康删除，不复活记录。明确未提交的本机任务可以确定为 `notApplicable`。
3. iPhone 使用 `OwnerHealthDeletionService`，经已有 WCSession 的独立 `health-deletion-v1` 请求联系原记录 Watch。Watch 先持久化自身墓碑并取消后续写入，再处理健康条目。只有所有者返回已持久化结果，手机才能确认健康删除完成。传输不修改 T02 `DeviceMessage`，不排队任何训练控制指令。
4. 所有者以 session 元数据 AND `HKSource.default()` 查询；已知 workout UUID 时再 AND UUID。只接受唯一准确匹配，只对该 `HKWorkout` 对象调用 delete。不会根据时间重叠匹配，也不删除其他来源或底层心率/能量样本。
5. 断连、拒绝、无可见结果、关联不明或删除结果提交失败时，App 墓碑保持待确认/待重试；已删除记录不参与统计。“统计 → 健康尚未确认删除 → 重试健康删除”提供持久重试入口。训练详情有显式删除确认，删除后独立确认的能力不变。

查不到条目不等于已删除；删除成功但回执/落盘丢失也不能靠空查询冒报成功。原 Watch 丢失或更换后如何取得旧来源的执行权，仍待确认；当前保留未确认状态，不改成手机自行猜测删除。

## 备份 API 与合并

`LocalTrainingRepository.exportBackup()` 返回无密码 JSON 文件内容；`importBackup(Data)` 解码、合并后整体原子提交，返回逐项冲突/跳过说明。文件选择、分享和恢复确认由 T18 接这些入口，不在本任务增加设置页。

- 直接使用 `BackupFile` / `BackupContents` 白名单；仅导出 `.saved` 训练，完整保留曲线、阶段、暂停、缺失、能力、个人资料、待练及建议；不包含草稿、临时图片、执行日志、AI 同意或显示偏好。
- 编码保持 v1 的 Foundation 默认 Date 策略；解码走冻结契约的全部校验。不兼容版本、损坏、非法字段和落盘失败都不部分更新现有数据。
- 训练/能力按稳定 ID 去重，同 ID 内容冲突保留本机并说明；不同 ID 同日训练仍独立。墓碑迁移，可识别已删身份不恢复。备份墓碑与本机有效同 ID 记录冲突时同样保留本机，并说明冲突。
- 能力不同当前选择保留本机，另一有效记录入历史；`cleared` 保持清空，`neverSet` 只接受备份明确且有效、同组的选择，不从历史选最高或最新。删除集合和清空状态也随备份迁移。
- 退休课表迁移，并利用已完成训练快照中的 planID 识别已使用课表；本机待练与备份状态冲突保留本机。已有待练时跳过另一份；已使用/已替换课表即使首页为空也不恢复，给出原因。
- 新恢复的待练保持原建议内容/依据/陈旧状态，强制 `watchSync = .notRequested`，不自动开练。
- 新库恢复个人资料；既有库保留整份本机资料（包括全空）。不能以“字段全空”推断是全新设备。后续若要做逐字段合并/清空迁移，须确认规则，不能悄悄填回。
- 导入函数没有 HealthService 或执行日志依赖，绝不补写健康或重建补存任务。同机已有正常训练任务不增不减。备份健康状态是原设备历史事实，导入结果明确提示尚未核对当前健康数据库；不能用导入结果宣称新健康写入成功。
- 只知道旧备份的新设备无法知道备份之后的未知删除/替换，不作此承诺。

## Apple 依据与 SDK 核查

2026-09-21 核对 Apple 官方 [sync identifier](https://developer.apple.com/documentation/healthkit/hkmetadatakeysyncidentifier)、[按来源查询](https://developer.apple.com/documentation/healthkit/hkquery/predicateforobjects(from:)-9h87f)、[删除本 App 写入对象](https://developer.apple.com/documentation/healthkit/hkhealthstore/deleteobjects(of:predicate:withcompletion:))，并检查本机 Xcode iOS 27 SDK 的 `HKMetadata.h`、`HKHealthStore.h`。权限事实沿用 [权限与会话核查](../../docs/healthkit-权限与会话核查.md)。这些是文档/编译依据，不是真机结果。

## 尚未验证与待确认

- 所有真实健康读写、关联核对、源归属、删除与重复写入表现：未执行真机验证。
- `HKWorkout` 摘要与 live builder 采集的样本、活动能量和暂停口径在健康端的表现：未验证；底层样本如何关联和删除仍属于 P-03 待确认，不扩大范围。
- 原 Watch 不可达时保留未完成状态；丢失/换表后的健康删除所有者迁移待确认。
- 写入不明且永远无法查询到、删除回执丢失且条目不可见时，后续人工核对/结案规则待确认；当前不重写、不冒报成功。
- P-02 7.1–7.7、完整 iPhone/Watch 闭环以及新删除界面的真机/动态字体操作验收均未执行，见 017 的逐项清单。
