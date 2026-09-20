# 010：watchOS 训练记录（T07）

- 状态：待验收（逻辑层技术验证完成；真机清单全部未验证，转 T21）
- 负责人 / agent：Claude Opus 5 指挥与 review；实现由 Codex 执行
- 分支 / worktree：`feat/m1-训练闭环`
- 最后更新：2026-09-20

## 用户目标

把 T03 的状态机接到真实的 HealthKit 训练会话上，让 Watch 真正记录训练：计时、分段、心率、活动热量、崩溃恢复，并把训练中的数据镜像到 iPhone。

## 范围

- **包含**：HealthKit 会话封装（协议 + 真实实现 + 假实现）、镜像会话适配器（接 T06 的 `DeviceSyncTransport`）、崩溃恢复接线、必要授权核查、Action 按钮切换阶段、后台配置。
- **不包含**：界面（T14／T11）、健康写入与删除（T16）、备份（T17）。不修改 T02 契约、T03 状态机、T04 统计、T06 协调器。
- **涉及设备**：**大量能力只能真机验证**，见下文「必须真机验证」。

## 规则来源

[需求文档](../需求文档/slashwod.md)：设备分工、开始训练、训练记录与分段、暂停与继续、异常中断与恢复、训练中心率展示、活动热量。
**必读** [HealthKit 权限与会话核查](../docs/healthkit-权限与会话核查.md)——本任务的 SDK 事实依据，7.1–7.7 是必须真机验证的清单。

## 必须遵守的既有约定

| 来源 | 约定 |
| --- | --- |
| T03 `SESSION-STATE-MACHINE.md` | **中断截止只能在设备层确有证据时用 `.deviceConfirmedThrough`，否则必须用 `.appLastKnownOnly`。** 这是 T07 的义务，不得图省事传当前时刻 |
| D-04 | M1 只交付「在手表上发起开始」；iPhone 发起待 7.2 真机验证通过后再开放 |
| D-04 | 必要健康授权缺失时**阻止开始**并引导到系统设置，**不做降级计时模式** |
| 核查 6.2 | 没有活跃会话时 watchOS App 无法可靠后台运行，因此不存在「只计时」的降级路径 |
| 核查 4 | 镜像 handler 可能被多次调用，每次是新会话实例；T06 协调器已按此设计，不要绕过 |
| T02 | 心率样本非正值构造不出来；缺失只能用 `HeartRateGap` 表达 |

## 验收标准

- [x] HealthKit 会话能力定义为**协议**，真实实现与假实现分离；假实现能确定性复现：授权缺失、会话启动失败、另一 App 抢占会话（`errorAnotherWorkoutSessionStarted`）、设备锁定、崩溃后可恢复、崩溃后不可恢复。
- [x] 状态机驱动会话：开始／切换（`beginNewActivity`）／暂停／继续／结束与 T03 事件一一对应，**不在设备层另建一套状态**。
- [x] 崩溃恢复接 `handleActiveWorkoutRecovery()` + `recoverActiveWorkoutSession`；**只有系统返回 session 才算恢复**，否则走不可恢复分支。
- [x] 中断截止严格按 T03 义务选择证据类型；有测试证明**没有设备证据时不会延伸到发现时刻**。
- [x] 必要授权缺失时阻止开始并给出可区分原因；**不存在绕过授权直接计时的代码路径**。
- [x] Action 按钮与屏幕按钮**并存**（设计裁决 1），两者触发同一个阶段切换事件。
- [x] 工程配置：HealthKit capability、`NSHealthShareUsageDescription`／`NSHealthUpdateUsageDescription`（两端）、watchOS `workout-processing` 后台模式。
- [x] 需求对照表追加 T07 部分；`./code/scripts/check.sh` 一条命令通过。
- [x] 任务记录**明确列出全部未做真机验证的项目**，不得以模拟器或编译成功代替。

## 必须真机验证（本任务不声称通过，转 T21）

沿用核查文档第七节：7.1 拒绝写权限后会话能否启动、7.2 iPhone 唤起手表能否启动会话、7.3 锁屏时镜像心率、7.4 恢复机制覆盖面、7.5 暂停期间采样与分离、7.6 `HKWorkoutActivity` 是否同样扣除暂停、7.7 Action 按钮可用性与配置方式。

## 待确认与假设

- 需求未写清楚的不得发明产品规则，列为待确认。
- 不实现 P-07 各阶段心率汇总。

## 实现计划与进度

- [x] Codex 执行：协议、真实实现、假实现、恢复接线、授权门禁、Action 按钮、工程配置、测试。
- [ ] Claude review：重点查中断证据选择、授权绕过路径、是否另建状态。
- [ ] Codex 修复 review 问题。
- [x] Claude 复验并记录证据（见「Claude 复验记录」）。

## 实现记录

- 2026-09-20 Codex 接续，HEAD `ff1e3ff`，分支未变；保留用户已暂存的本任务文件，未执行 commit／push。未改 T02 Domain、T03 Session、T04 Statistics、T06 Sync。
- 新增独立 `SlashWODWorkout`、`SlashWODHealthKit`、`SlashWODWorkoutTestSupport`；生产 target 不依赖假实现。协议隔离 SDK；controller 只调用原 T03 reducer，原生效果需 delegate 确认，不以发起 API／发送成功冒充完成。
- 必要授权由 controller 与真实 adapter 双重核实，首次请求完成再查 workout 写权限；已拒绝只返回系统设置引导，读权限不作推断。手机开始禁用，无降级计时。
- 恢复接 WK delegate → recover API → 重取 builder、重设 datasource／delegate → 身份、版本、起点、阶段、计时状态及原生事件历史核验。中断全部走 `.appLastKnownOnly`；pending 效果不重放。
- 独立原子设备日志保存 T03 已接纳输入和传感数据；不能写入 T05 的 T02 编码槽。正常结束／中断完成接 T05 仓储；磁盘错误不重新计时，不保证失败数据已持久化。源码路径、证据来源、原生活动撤销限制和调用次序见 [WORKOUT-DEVICE.md](../code/SlashWODCore/WORKOUT-DEVICE.md)。
- HealthKit 初段、推进、结束接原生活动；显式心率／活动能量采集政策在切换后维持。心率使用真实正数及时间，活动能量仅本 App 来源的增量，复用 T04 扣暂停，缺失不填 0。
- 镜像每个新 HK 实例握手新代次，直接接 T06 attach／align／disconnect，先核验状态；正常结束先停止采集，待 T06 回执／最终快照提交后才 end 原生会话（传输成功不证明送达）；旧未决隔离，不离线排队。iPhone 在 App 初始化时安装 handler，Watch 断连后新握手重新绑定；序号过滤旧快照。镜像携带最近心率时间及可靠活动热量。
- Watch Action Intent 和屏幕切换调用同一 `switchToNextPart`；配置使用 HealthKit entitlements、两端用途说明与 Watch workout-processing。业务 UI、准备同步身份的最终装配、保存失败页仍属 T11／T14，没有向占位 App 注入虚构已同步课表。

## 验证记录

### 标准入口：未通过，环境阻塞

原样运行 `./code/scripts/check.sh`，退出 **1**：语义色检查通过；`swift test` 在默认模块缓存 `/Users/xudongliu/.cache/clang/ModuleCache` 写入处被拒，尚未进入源码编译，脚本后续 App 构建未执行。仅重定向模块缓存后，仍遇到 `sandbox-exec: sandbox_apply: Operation not permitted`。**脚本未修改，验收项保持未勾选，不能写“check.sh 通过”。** 最后一次输出：`code/DerivedData/t07/check-final.log`。

独立执行两端 `xcodebuild` 均在包解析阶段因默认模块缓存／manifest diagnostic 路径权限失败（退出 74），完整 iOS／watchOS App 构建 **未通过／未验证**；不是已经通过的 App 打包。日志为 `code/DerivedData/t07/ios-build.log`、`watch-build.log`。

### 补充完整包验证

使用 Xcode 27／Swift 6，模块缓存置于工作区，并通过 SwiftPM 自身的 `--disable-sandbox` 避免嵌套子进程沙箱（外层工具权限仍有效）：

```sh
CLANG_MODULE_CACHE_PATH="$PWD/code/DerivedData/t07/cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/code/DerivedData/t07/cache" \
swift test --disable-sandbox --package-path code/SlashWODCore
```

最终 **170 项全部通过，退出 0**：Core 94、UI 6、T05 Persistence 23（含 3 项真实 Mac SwiftData 存储）、T06 Sync 22、T07 Workout 25。该命令包含全部包测试与真实 Mac SwiftData 存储测试；不是标准脚本或 App／设备验证。SwiftData 测试有受环境限制的 store-change notification 日志，断言结果另行核对。日志：`code/DerivedData/t07/package-final.log`。

独立驱动曾验证 164 项逻辑测试通过（不包含 3 项 SwiftData 实存测试，之后另补异步确认／存储故障回归）；最终完整包测试优先作为代码逻辑证据，不累加不同命令的测试数。

### SDK、配置与源码检查

- 真实 HealthKit、Workout、WatchConnectivity 适配器已按 iOS 26／watchOS 26 Simulator target、27 SDK、Swift 6 独立编译通过；未启动模拟器、未运行 HealthKit。
- 两端 App 源码（包括 Watch runtime、WK delegate、Action Intents）补充类型检查均通过，退出 0；该检查使用 `swiftc -disable-sandbox` 避免嵌套宏进程沙箱，包含真实 UI／Persistence 模块，不替代 Xcode App 构建、签名和 App Intents 元数据提取。
- `xcodegen generate --spec code/project.yml` 成功；两端 entitlements 和 Watch Info.plist 均经 `plutil -lint` 检查通过；`git diff --check` 通过。
- 需求对照表仅在末尾追加 T07，原有部分未改。没有真机、模拟器交互、VoiceOver 或动态字体验收。

## 真机未验证清单（逐项，全部转 T21）

首测设备要求：iPhone 15／iOS 27 + Apple Watch Ultra 2／watchOS 27；本轮没有接入设备，以下每项均 **未验证**。

| 编号 | 未验证项目 | 接手验证方式／影响 |
| --- | --- | --- |
| 7.1 | 拒绝 workout 写权限后系统会话能否创建／启动 | 使用隔离探针核查系统事实；正式 App 的拒绝门禁不开放旁路 |
| 7.2 | iPhone 唤起 Watch 后启动、后台错误、是否需抬腕 | 正式 M1 不开放手机开始；通过后另行实现 |
| 7.3 | iPhone 锁屏时镜像心率接收与展示 | 配对设备锁屏／后台／解锁对照；不把旧样本当实时 |
| 7.4 | 崩溃、CPU 挂起、强退、恢复时间窗及 delegate 调用次序 | 故障注入，核验返回 session、metadata、事件历史、阶段与 running/paused；普通启动不冒认恢复 |
| 7.5 | 暂停期间心率／活动能量采样与区间分离 | 保留原始样本比对暂停边界；无法分离时维持 incomplete |
| 7.6 | 原生活动 duration／statistics 是否扣暂停 | 比对 T03/T04；不能用原生统计替代已确认 App 口径 |
| 7.7 | Ultra Action 按钮设置、donation、实际触发与屏幕按钮并存 | 配置“操作 → 体能训练 → SlashWOD”，核对一次按键只切一次，非 Ultra 用屏幕入口 |
| 追加 A | 放下手腕、切后台、长训练 CPU／耗电／逐秒文件写入及系统退出错误 | 验证 workout-processing 是否实际生效、采样持续性及数据完整性 |
| 追加 B | 另一 App／系统体能训练抢占后的错误及结束回调顺序 | 核对旧可靠截止、中断自动本地保存、无新健康训练补存 |
| 追加 C | 真实锁定／首解锁前后的查询失败、App 文件保护、HealthKit 保存 | 假设备测试不证明系统锁屏写入能力；健康写入需 T16 联测 |
| 追加 D | 必要授权首次请求／拒绝／撤回／企业限制，系统设置实际路径 | `authorizationStatus` 只核实写权限；不猜读权限，不提供只计时 |
| 追加 E | begin／end activity、暂停／继续日期、原生自动暂停／恢复、撤销 metadata | 核对同会话、零长误触、异步回调延迟、原生误切边界的最终健康展示 |
| 追加 F | 镜像后台启动、多次新实例、断连重连、回执丢失／乱序、双端同时操作 | 核对新代先对齐、旧 pending 不重放、接收账本去重、未知不转成功 |
| 追加 G | 会话系统效果与日志写入之间崩溃、存储耗尽／写失败／重启 | 核对 pending 不重做、最后可靠截止和保存失败入口；真实文件持久可靠性未验证 |
| 追加 H | 心率新鲜度、采样丢失、活动能量延迟／重复／完整性、镜像大小与频率 | 采集阈值尚未确认，不把测试样本或聚合估算冒充真实测量 |
| 追加 I | 正常结束 endCollection 失败、健康写入和两端结论一致性 | T16 联测；本次不写健康、不验证训练照片或健康数据上传 |
| 追加 J | iOS／watchOS 26 装机、签名／entitlement、Intent 元数据及系统入口发现 | 源码支持 26 不等于已验证兼容；首测仍是 27 |

## 待确认／接手边界补充

- **产品待确认**：P-07 仍不做各阶段心率汇总；心率“未更新”阈值待采样依据；健康是否展示最终分段，以及撤销误切后健康如何呈现需 T16 确认。沿用 T03 已列的暂停中切换／结束确认期间操作／P-04 空中断记录政策，不自行扩展。
- **技术待验证**：原生会话 metadata／事件历史能否在各类恢复中充分核验连续性；不满足就保守中断，不取发现时刻。
- **T11／T14 既定后续工作**：把当前 preparation receiver 和预分配 sessionID 接 Watch runtime；把当前 coordinator／receiver 接 phone mirror service；完成授权设置页、训练与失败页面、普通启动的孤儿分类调度、完成后／中断续练的准备槽轮换。此任务不声称占位 App 已可走完整真实训练流程。
- **T16 边界**：只提供结束后的 builder 和 collectionIssue；不调用 finishWorkout，不写／删健康条目，不能直接消费含误切痕迹的原生活动统计。

## Claude 复验记录（2026-09-20）

### 标准自检

`./code/scripts/check.sh` 本机退出码 0，**170 项测试全过**（Core 94 + 设备 25 + 持久化 23 + 同步 22 + UI 6），**两端 App 构建均 BUILD SUCCEEDED**。上文「完整 App 构建未通过」一项由此闭合——那是 Codex 环境的缓存权限限制，不是工程问题。

### 三条硬约定的独立验证

| 约定 | 实测结果 |
| --- | --- |
| 必要授权缺失时阻止开始，无绕过入口 | 三种拒绝状态（写权限被拒／未决定／HealthKit 不可用）均抛错，**设备效果数 0**，状态机停在 `ready` ✓ |
| 无设备证据时中断不延伸到发现时刻 | 证据到 1800、2400 发现中断 → 记录截至 **1800**，标中断，健康状态 `notApplicable` ✓ |
| checkpoint 必须有设备证据 | 设备拿不出证据时 checkpoint 被拒，`reliableThrough` 保持 600 未推进 ✓ |

### 架构上值得记录的三点

- **设备层没有第二份训练状态。** 它维护的是一份「已接受的 T03 输入日志」，崩溃后**回放 reducer** 重建状态。类型上不存在与状态机不一致的可能。
- **checkpoint 由设备证据驱动，不是定时器。** 中断处有明确注释拒绝 checkpoint：失败时刻、重开时刻、心率都不是连续性证据。这正是 T03 review 时建立的义务被正确履行。
- **没有 `dispatch(SessionEvent)` 之类的公开入口，也没有调用方自带授权的参数。** 授权绕过在 API 形状上就不存在。

### 遗留问题（不阻塞提交）

新增设备层代码的注释为英文，与 T01／T02 已统一的简体中文不一致。已记入后续统一整理，不单独退回。

### 真机未验证（全部转 T21）

核查文档 7.1–7.7 七项，加上后台持续运行、另一 App 抢占、设备锁定、镜像重连、真实落盘与结束时序，**本轮全部未验证**。逐项清单见上文「真机未验证清单」。当前占位 App 尚不能体验完整训练闭环，需等 T11／T14 接入界面。

### 复验结论

9 条验收标准的逻辑部分全部通过。**可以提交**；真机部分按清单转 T21。

## 交接

- 查看实现：[设备接线说明](../code/SlashWODCore/WORKOUT-DEVICE.md)、[需求对照表 T07](../code/Tests/需求对照表.md#t07-watchos-训练记录)。可先通过假实现运行确定性场景；不是用假数据在真机界面冒充采样。
- 下一步：Claude review（尤其核查中断证据、权限旁路、恢复 pending 与新镜像实例）；在允许默认缓存／子进程沙箱的环境原样执行 `./code/scripts/check.sh`；再接 T11／T14／T16 与上述 T21 真机清单。
- 无 Git 提交。用户原先暂存的 010 保留；本轮修改留在工作区，不擅自改变暂存区。
