# HealthKit 权限与训练会话核查（P-02）

- 核查日期：2026-09-20。
- 触发：[待解决清单](../需求文档/slashwod.md#待解决清单) P-02「健康权限拒绝／撤回、会话启动失败时还能做什么」，用户要求先调研 Apple 的权限与 SDK。
- 本文只记录**核查到的事实**与由此得出的**实现约束**，不新增产品需求。结论中需要产品经理取舍的部分单列在[第六节](#六-需要产品经理决定的取舍)。
- **未执行任何真机或模拟器验证**；下文凡标「待真机验证」的，都还不能当作已确认能力。

## 核查方法与来源

| 来源 | 具体内容 |
| --- | --- |
| 本机 SDK 头文件 | Xcode 27.0（Build 27A266a）；`WatchOS27.0.sdk` 与 `iPhoneOS27.0.sdk` 的 `HealthKit.framework/Headers`、`WatchKit.framework/Headers` |
| Apple 官方文档 | [Authorizing access to health data](https://developer.apple.com/documentation/healthkit/authorizing-access-to-health-data)、[Setting up HealthKit](https://developer.apple.com/documentation/healthkit/setting-up-healthkit)、[Running workout sessions](https://developer.apple.com/documentation/healthkit/running-workout-sessions)、[HKWorkoutSession](https://developer.apple.com/documentation/healthkit/hkworkoutsession)、[authorizationStatus(for:)](https://developer.apple.com/documentation/healthkit/hkhealthstore/authorizationstatus(for:))、[recoverActiveWorkoutSession(completion:)](https://developer.apple.com/documentation/healthkit/hkhealthstore/recoveractiveworkoutsession(completion:))、[workoutSessionMirroringStartHandler](https://developer.apple.com/documentation/healthkit/hkhealthstore/workoutsessionmirroringstarthandler)、[Building a multidevice workout app](https://developer.apple.com/documentation/healthkit/building-a-multidevice-workout-app) |

文档正文经由 Apple 文档站的 JSON 接口取得（网页版为 JS 渲染，直接抓取只得到标题）。引文为原文转述，未逐字复制整段。

## 一、权限模型

### 1.1 读权限和写权限是两套，且不对称

- `authorizationStatus(for:)` **只报告写（share）权限**。头文件与文档都写明它检查的是「保存数据到 HealthKit store」的授权；枚举只有 `notDetermined` / `sharingDenied` / `sharingAuthorized` 三个值，**没有任何表示读权限的值**。
- 文档原话的要点：为防止敏感健康信息泄露，**App 无法判断用户是否授予了读权限**；如果没有读权限，「看起来就像 HealthKit 里没有这个类型的数据」。如果只有写权限没有读权限，App 只能看到自己写进去的数据，其他来源的数据保持隐藏。
- **对 SlashWOD 的直接影响**：心率读不到时，App 在技术上**无法区分**「用户拒绝了心率读权限」和「传感器此刻没有新读数」。这两种情况都表现为没有数据。

### 1.2 还存在「有限时间窗」授权

- iOS/watchOS 的授权表单在数据类型之后会再问一次历史范围：用户可以只授予**最近一段时间**的数据，而不是全部历史。
- `getEarliestAuthorizedSampleDate(for:)` 可以查出某类型「最早可读日期」。文档明确：**这是 App 唯一能正面识别的授权状态**——完全授权和被拒绝在结果里都表现为「没有条目」，无法区分。
- 文档还提醒：不要把「读不到更早的样本」当成「这些样本不存在」。

### 1.3 用户可以随时改权限，且没有任何变更通知

- 文档明确：用户可以随时通过「设置」或「健康」App 更改权限；一旦 App 请求过授权，它就会出现在「健康」的「数据来源」里，**即使用户当时全部拒绝了**。
- 核查 SDK 头文件后确认：HealthKit **没有提供权限变更的通知或回调**。`HKHealthStore` 里唯一的通知是 `HKUserPreferencesDidChangeNotification`，那是「首选单位」变化，与授权无关。
- **对 SlashWOD 的直接影响**：权限被撤回只能在**实际使用时**发现（写入报错、或读不到数据），不能提前感知，也不能在训练中主动监听。

### 1.4 再次调用 `requestAuthorization` 不等于能重新弹窗

- 文档说明：如果用户已经对这批类型做过选择，completion 会直接返回而**不再提示用户**。
- 且 completion 的 `success` 参数**只表示弹窗流程没有出错或被取消，不表示获得了授权**——头文件里用大写 NOT 强调了这一点（`It does NOT indicate whether the application was granted authorization`）。
- `getRequestStatusForAuthorization(toShare:read:)` 可以查「再请求一次会不会弹窗」，返回 `shouldRequest` / `unnecessary` / `unknown`。**注意 `unnecessary` 的含义是「不用再问了」，不是「已授权」**——用户全部拒绝后同样是 `unnecessary`。
- **对 SlashWOD 的直接影响**：用户拒绝后，App 内不可能靠再次请求把权限要回来，只能引导用户去「设置 → 健康 → 数据访问与设备」自己改。

### 1.5 写入失败的错误是明确的

文档写明保存数据时：

- 从未请求过授权 → 保存失败，错误码 `errorAuthorizationNotDetermined`。
- 用户拒绝了写权限 → 保存失败，错误码 `errorAuthorizationDenied`。

**写权限是唯一可以提前检查、也能明确得到失败原因的一侧。**

### 1.6 工程配置要求

- Xcode 中为 target 开启 **HealthKit capability**（对应 `com.apple.developer.healthkit` 权限）。
- Info.plist 两个键分别对应读和写的授权说明文案：`NSHealthShareUsageDescription`（读）、`NSHealthUpdateUsageDescription`（写）。**watchOS 6 起手表端也要单独写这两个说明**。
- 调用任何 HealthKit 方法前先 `HKHealthStore.isHealthDataAvailable()`；设备不支持返回 `errorHealthDataUnavailable`，受企业策略限制返回 `errorHealthDataRestricted`。
- watchOS target 需要 **Background Modes → Workout processing**。文档：「有活跃训练会话的 App 才能在后台运行，因此需要给 WatchKit 扩展加后台模式能力。」

## 二、训练会话的启动、运行与失败

### 2.1 启动一个会话需要什么

[Running workout sessions](https://developer.apple.com/documentation/healthkit/running-workout-sessions) 给出的要求是：**必须请求 workout 类型的写权限**（`HKQuantityType.workoutType()`），另外通常还要请求心率、活动能量等的读权限。

文档只说 `HKWorkoutSession` 的初始化器在**配置无效**时会抛错，**没有写明「写权限被拒时初始化是否失败」**。这是一个**未查明的关键点**，见[第七节](#七-必须真机验证的清单)。

### 2.2 会话失败的错误码（来自 `HKDefines.h`，watchOS 27 SDK）

| 错误码 | 头文件原义 | 对 SlashWOD 的含义 |
| --- | --- | --- |
| `errorHealthDataUnavailable` | 设备不支持 HealthKit | 不应出现在首测设备上 |
| `errorHealthDataRestricted` | 设备上 HealthKit 被限制 | 企业/家长控制场景，无法训练 |
| `errorAuthorizationNotDetermined` | 尚未请求授权 | 引导用户完成首次授权 |
| `errorAuthorizationDenied` | 无权执行该操作 | 写入被拒；结束训练保存健康条目会失败 |
| `errorDatabaseInaccessible` | 设备锁定时受保护的健康数据不可读 | 文档补充：**锁屏时查询会失败，但保存仍可进行**，数据先进临时文件、解锁后并入 |
| `errorAnotherWorkoutSessionStarted` | 另一个主会话已开始或正在进行 | 文档明确：**Apple Watch 同时只跑一个训练会话**；用户在别的 App（含系统「体能训练」）开始第二个训练时，**我们的会话会收到此错误并结束** |
| `errorUserExitedWorkoutSession` | 训练会话运行时用户退出了 App | 文档补充「会话在 App 进入后台时结束」；正确配置 workout-processing 后台模式的 watchOS App 不应命中，**须真机确认** |
| `errorBackgroundWorkoutSessionNotAllowed` | **App 处于后台时不允许启动或准备会话**（iOS 17 / watchOS 10 起） | 直接影响「iPhone 发起开始训练」，见 2.3 |
| `errorWorkoutActivityNotAllowed` | 该活动类型不允许创建会话 | 选择 activityType 时注意 |
| `errorNoData` | 查询无可计算数据 | 汇总缺失时按「暂无数据」处理 |

### 2.3 后台不能启动会话，这影响「iPhone 发起开始训练」

- `errorBackgroundWorkoutSessionNotAllowed` 的头文件原义是「App 在后台时不允许 start 或 prepare 一个训练会话」。
- 需求[开始训练](../需求文档/slashwod.md#开始训练已确认)已确认「iPhone 和 Watch 都可发起开始训练」。**Watch 端发起没有问题**（用户正在手表上操作，App 在前台）。**iPhone 端发起需要让手表 App 起来**：
  - SDK 提供 `HKHealthStore.startWatchApp(toHandle:)`（iOS 10+，watchOS 不可用），文档说明它会**启动或唤醒**对应的手表 App，并回调手表端的 `WKApplicationDelegate.handleWorkoutConfiguration(_:)`（该方法在 watchOS 27 SDK 中存在，`WKApplication.h:69`）。
  - 这条路径是否能规避 `errorBackgroundWorkoutSessionNotAllowed`、以及用户是否需要抬腕确认，**文档未写明，必须真机验证**。
- **保守结论**：在真机验证之前，不能承诺「手机放在口袋里点一下就能在手表上开始训练」。需求里已有的可观察场景（在手表上发起开始）不受影响。

### 2.4 会话运行期间的后台行为

文档明确的能力：会话活跃时 App 全程在后台运行，放下手腕或切到别的 App 也继续；抬腕可快速回到 App；表盘顶部有训练图标可点回来；后台持续接收 HealthKit 与传感器数据；可用音频或触感提醒用户。

同时明确的限制：后台占用 CPU 过多，**watchOS 可能直接挂起 App**；系统在终止时会生成带 backtrace 的日志。

**反过来的推论（重要）**：**没有活跃训练会话，watchOS App 就没有这种后台运行能力。** 这决定了「权限被拒时能不能退而求其次只做个秒表」——见[第五节](#五-对-p-02-的结论)。

### 2.5 iPhone 侧在训练中能不能看到心率

- [HKWorkoutSession](https://developer.apple.com/documentation/healthkit/hkworkoutsession) 文档提到：**iPhone 在训练中通常是锁屏状态，出于隐私原因锁屏时健康数据一般不可访问**；系统可以提示用户授予「锁屏时也能访问训练数据」，以便显示实时活动（Live Activity）。
- 需求[训练中心率展示](../需求文档/slashwod.md#训练中心率展示已确认)要求 iPhone 同步展示心率。镜像会话的 `sendToRemoteWorkoutSession(data:)` 传的是我们自己打包的数据、不是 HealthKit 查询，因此**可能不受锁屏限制**，但这只是推论，**必须真机验证**。已确认的「断连或未更新要明确提示、不把旧值当实时值」规则正好覆盖这种情况。

## 三、崩溃与异常恢复

- `HKHealthStore.recoverActiveWorkoutSession(completion:)`：watchOS 5.0+（**iOS 26.0+ 也已提供**）。头文件原义：「在客户端崩溃后恢复一个活跃的训练会话。如果没有可重新挂接的会话，返回 nil。出错时 session 为 nil 且 error 被设置。」
- 触发时机由系统给出：App 崩溃后重新启动时，系统调用 `WKApplicationDelegate.handleActiveWorkoutRecovery()`（watchOS 27 SDK 中存在，`WKApplication.h:72`），在该方法里调用上面的恢复方法。
- 文档强调：**拿到 session 对象后必须重新取它的 builder，并重新设置 data source 和各个 delegate**。
- **对需求[异常中断与恢复](../需求文档/slashwod.md#异常中断与恢复已确认)的对应关系**：
  - 「系统仍保留且可成功恢复同一次训练」→ 对应 `recoverActiveWorkoutSession` 返回非 nil。
  - 「系统已无法恢复原会话」→ 对应返回 nil 或 error。此时按已确认规则保留为「训练中断、数据不完整」的记录。
  - 需求要求的「不把打开 App 当成会话已恢复」在 API 层面是成立的：**只有 `handleActiveWorkoutRecovery()` 被系统调用且恢复方法返回了 session，才算恢复**。
- **未查明**：这个恢复机制只覆盖「客户端崩溃」，还是也覆盖被系统因 CPU 超限挂起、用户强制退出等情况；恢复有没有时间窗口上限。**须真机注入验证**。

## 四、镜像与两端操作（对需求的正面发现）

- `startMirroringToCompanionDevice(completion:)`（watchOS 10+，仅手表端可调用）把会话镜像到 iPhone。文档与 WWDC23 说明：调用后**系统会在后台启动 iPhone 上的 App** 并把会话交给它。
- iPhone 侧必须在**每次启动（前台或后台）时尽早**设置 `HKHealthStore.workoutSessionMirroringStartHandler`，否则接不到会话。
- 文档明确提醒：**这个 handler 可能被调用多次**——手表和手机中途断连后会自动重连，每次都是一个新的 `HKWorkoutSession` 实例。
- 双向通信：`sendToRemoteWorkoutSession(data:completion:)` 发送，`workoutSession(_:didReceiveDataFromRemoteWorkoutSession:)` 接收，`workoutSession(_:didDisconnectFromRemoteDeviceWithError:)` 断连通知（断连后镜像会话即不再有效）。
- **对计划的影响**：训练中的两端心率展示、两端暂停／继续、两端结束，**可以走镜像会话自带的通道，不必全部压在 WatchConnectivity 上**。课表同步（训练前）仍然需要 WatchConnectivity。这一点要回写到开发计划 T06／T07 的方案里。
- 「handler 可能被多次调用、每次是新实例」与需求[暂停与继续](../需求文档/slashwod.md#暂停与继续已确认)「不保留恢复连接后延迟执行的指令」是一致的：**每次重连都要重新对齐状态，不能沿用旧实例上的未决操作**。

## 五、顺带查明：计时分段有原生对应物

- `HKWorkoutSession.beginNewActivity(configuration:date:metadata:)` 与 `endCurrentActivity(on:)`（watchOS 9+／iOS 17+）可以在**同一个会话内**划分多个 `HKWorkoutActivity`。
- `HKWorkoutActivity` 自带 `startDate`、`endDate`、`duration`（「该活动在记录状态下的时长」）、`metadata`、`workoutEvents`，以及 `allStatistics`（**按活动分别统计各数量类型**）。
- `HKLiveWorkoutBuilder.elapsedTime` 的头文件原义是「至今构建的训练已用时长，**已考虑暂停时间**」。
- **对需求的意义**：三个训练部分（力量／技巧 → WOD → 素质）的[计时分段](../需求文档/slashwod.md#训练记录与分段已确认)可以直接映射为 `HKWorkoutActivity`，从而把分段一并写进 Apple「健康」的这条训练里，而不只存在 SlashWOD 内部。
- **注意**：`beginNewActivity` 的文档说明，若未曾显式改过 data source 的 `typesToCollect`，HealthKit 会**按新活动自动调整采集类型**；若显式设过，则不会自动调整，需要自己更新。
- **这不构成新需求**：是否把分段写入健康、以及 P-07 的「各阶段另列心率汇总」是否做，仍未确认。此处只记录「技术上原生支持」，避免后续 agent 误以为需要自己造分段结构。

## 六、对 P-02 的结论

### 6.1 已经可以确定的事

| 场景 | 技术事实 | 用户还能做什么 |
| --- | --- | --- |
| **拒绝「写入体能训练」** | 保存必然失败并返回 `errorAuthorizationDenied`；可用 `authorizationStatus(for:)` **提前**查出 | 按已确认规则：App 内训练记录照常保留与统计，健康状态显示为未保存。**但会话能否启动尚未查明**，见 7.1 |
| **拒绝／撤回心率、活动能量的读权限** | App **无法区分**这与「暂时没有读数」 | 需求已确认「心率暂时读不到时计时和分段照常继续、显示暂无数据、不记 0」，此规则天然覆盖这种情况 |
| **训练中途撤回权限** | **没有任何通知**，只能在使用时发现 | 只能在写入失败或长时间无数据时如实反映状态，不能提前提示 |
| **用户在别的 App 开始训练** | 收到 `errorAnotherWorkoutSessionStarted`，**我们的会话被结束** | 这是需求[异常中断与恢复](../需求文档/slashwod.md#异常中断与恢复已确认)的一个具体成因：应按「无法恢复的中断记录」保留至最后可靠时点 |
| **设备锁定** | 查询失败（`errorDatabaseInaccessible`），**但保存仍可进行** | 不应因锁屏就判定训练失败或丢弃数据 |
| **崩溃后重启** | 仅当系统调用 `handleActiveWorkoutRecovery()` 且恢复方法返回 session 才算恢复 | 与需求的两分支（可恢复／不可恢复）严格对应 |

### 6.2 一个影响产品取舍的硬约束

**watchOS App 只有在训练会话活跃时才能可靠地后台运行。** 这意味着：**做不出「不开 HealthKit 会话、只用 App 自己计时」的降级记录模式**——用户一放下手腕，App 就可能被挂起，计时和分段会静默中断。而「关键训练数据不得静默丢失」是 [AGENTS.md](../AGENTS.md) 的硬要求。

所以「权限被拒时退而求其次记个时间」这条路在技术上不成立，不应作为候选方案提给产品经理。

### 6.3 产品取舍：已由产品经理裁决

2026-09-20，产品经理对本节原列的三项取舍逐条答复，P-02 的产品取舍到此闭合。已同步修订需求文档，变更原因保留在此。

| # | 取舍 | 裁决 | 已写入 |
| --- | --- | --- | --- |
| 1 | 必要健康授权缺失时，开始训练怎么处理 | **阻止开始，明确说明缺哪项、为什么必须，引导到系统设置开启；不提供降级计时模式** | 需求文档[开始训练](../需求文档/slashwod.md#开始训练已确认) |
| 2 | 心率读不到时是否区分「可能没授权」和「暂时没读数」 | **统一显示「暂无数据」**，权限状态与引导放在设置页，训练中不做原因推测 | 需求文档[训练中心率展示](../需求文档/slashwod.md#训练中心率展示已确认) |
| 3 | 「iPhone 发起开始训练」的承诺力度 | **先交付「手表发起」，iPhone 发起待 7.2 真机验证通过后再开放**；需求条款不变，只是分两步交付 | [003 开发计划](../codingplan/003-开发计划.md) T07 |

裁决 1 的依据是 6.2 的硬约束：没有活跃会话就没有可靠的后台运行，「只计时」的降级模式在技术上不成立。裁决 2 的依据是 1.1：读权限是否获批对 App 不可见，训练中的任何原因提示都是推测。裁决 3 不改变需求，只调整交付顺序，因此不修订需求正文。

这三条是**界面与流程取舍的确认，不等于技术可行性已验证**；第七节的 7.1–7.7 仍须真机验证。

## 七、必须真机验证的清单

以下每一条都会改变实现方案，且**只能在 iPhone 15 / iOS 27 与 Apple Watch Ultra 2 / watchOS 27 上验证**：

| 编号 | 待验证 | 为什么重要 |
| --- | --- | --- |
| 7.1 | 拒绝 workout 写权限后，`HKWorkoutSession` **还能不能创建和启动** | 决定 6.3 第 1 项的可选范围。文档未写明 |
| 7.2 | `startWatchApp(toHandle:)` 唤起手表 App 后能否成功启动会话，是否命中 `errorBackgroundWorkoutSessionNotAllowed`，是否需要用户抬腕 | 决定「iPhone 发起开始训练」能否兑现 |
| 7.3 | iPhone 锁屏时，镜像会话传来的心率能否正常展示 | 决定训练中 iPhone 心率展示的实际可用性 |
| 7.4 | `recoverActiveWorkoutSession` 的实际覆盖面：仅崩溃，还是也含系统挂起、强退；有无时间窗 | 决定「可恢复／不可恢复」两分支的真实边界 |
| 7.5 | 主动暂停期间心率与活动能量的采样行为，以及暂停区间能否可靠分离 | 需求要求暂停区间不计入汇总；无法可靠区分时必须如实标注不完整 |
| 7.6 | `HKWorkoutActivity` 的 `duration` 与 `allStatistics` 是否同样扣除暂停时间 | 决定能否直接复用原生分段统计，还是必须自行计算 |
| 7.7 | Ultra Action 按钮在训练中执行自定义动作的实际可用性与配置方式 | 需求[训练记录与分段](../需求文档/slashwod.md#训练记录与分段已确认)的首选切换方式；本次未核查，仍属 V-03 |

## 八、本次未核查的事项

- Action 按钮（7.7）本次未查，不在 P-02 范围内，留给 V-03／T07。
- 删除训练时底层心率／能量样本的归属与删除范围（P-03）未查。
- 后台 CPU 预算的具体阈值、watchOS 挂起判定标准，Apple 未公开具体数值。
- 未创建任何 Xcode 工程，未运行任何代码，未申请任何权限。
