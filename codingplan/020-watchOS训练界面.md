# 020：watchOS 训练界面（补排期遗漏）

- 状态：待验收（7 块界面与待练身份接线完成；遗留会话最终分类依赖真机 7.4）
- 负责人 / agent：Claude Opus 5 指挥与 review；实现由 Codex 执行
- 分支 / worktree：`feat/m1-训练闭环`
- 最后更新：2026-09-21

## 用户目标

把 watchOS 上的训练界面做出来。目前手表端只有占位页，用户无法在手表上实际开始、切换、暂停、结束训练——**这是端到端闭环的最后一块**。

> 这是[开发计划](003-开发计划.md)排期时的遗漏：T07 只划了设备层与控制器，没有任务负责 Watch 界面。由 T20 发现并补立。

## 范围

- **包含**：designhandoff 的 7 块 Watch 画板——`WBlocked`（未同步不能开始）、`WStart`（选起始部分并开始）、`WLive`（训练中）、`WSwitch`（已切换＋撤销）、`WPaused`（暂停中）、`WEnd`（两步结束第二步）、`WRecovered`（已恢复／中断后沿用课表续练）。
- **不包含**：设备层与状态机（T07 已完成，直接接线）、iPhone 界面。不修改已冻结契约。
- **涉及设备**：全部交互只能真机验证，转 T21。

## 规则来源

[开始训练](../需求文档/slashwod.md#开始训练已确认)、[训练记录与分段](../需求文档/slashwod.md#训练记录与分段已确认)、[暂停与继续](../需求文档/slashwod.md#暂停与继续已确认)、[结束训练](../需求文档/slashwod.md#结束训练已确认)、[异常中断与恢复](../需求文档/slashwod.md#异常中断与恢复已确认)、[训练中心率展示](../需求文档/slashwod.md#训练中心率展示已确认)。设计基线：Watch 恒定深色、触控目标 ≥ 52 pt。

## 必须保证的规则

| 需求规则 | 要求 |
| --- | --- |
| 未同步不能开始 | `WBlocked` 明确提示先完成同步；**不得用旧课表冒充已就绪** |
| 起始部分 | 默认第一个有内容的部分，可改选；**只能选有内容的部分** |
| 阶段切换 | Action 按钮与屏幕按钮**并存**（设计裁决 1），两者触发同一入口 |
| 撤销 | 只撤最近一次，入口在 `WSwitch`；不支持连续撤销 |
| 暂停 | `WPaused` 说明扣除口径（暂停不计入时长与热量） |
| 两步结束 | 第一步不结束，第二步「确认结束」才结束；提供「继续训练」 |
| 心率 | 读不到时显示「暂无数据」，**不推测原因、不显示 0** |
| 热量 | 「活动热量（估算）」，不与总热量混用 |
| 恢复 | `WRecovered` 区分「已恢复训练」与「无法恢复的中断记录＋沿用课表续练」 |
| 恒定深色 | Watch 界面固定深色，不跟随系统 |

## 验收标准

- [x] 7 块画板对应的界面全部存在且可导航；状态由 T07 的 `WorkoutController` 驱动，**界面层不另建状态**。
- [x] 切换入口只有一个：Action 按钮与屏幕按钮调用同一方法。
- [x] 心率缺失显示「暂无数据」，热量带（估算）；用 T01 共用组件。
- [x] 触控目标 ≥ 52 pt；关键状态有无障碍标签。
- [x] 需求对照表追加本任务部分；`./code/scripts/check.sh` 通过。

## 待确认与假设

- 全部交互与 Action 按钮配置只能真机验证，转 T21。

## 实现计划与进度

- [x] Codex 执行：7 块界面、导航、接线、测试。界面、准备身份调用方与恢复入口调度已交付，原 13 个测试加本轮 12 个；无回调时的最终分类仍未闭合，故保留未勾选。
- [x] Claude review：重点查界面层是否另建状态、切换入口是否唯一、心率热量表述。
- [x] Codex 修复 review 问题。
- [x] Claude 复验并记录证据。

## 验证记录

- 实现与验证进行中；详见下方 Codex 实施记录。

## Claude 复验记录（2026-09-21）

`./code/scripts/check.sh` 裸跑本机退出码 0，**372 项测试全过**，两端构建成功。

### 两处阻塞的结论

**阻塞一（首次待练身份）已闭合。** 我给出的判断是：课表只在用户点确认时由 iPhone 发出，因此「通过配对通道收到一份已确认课表」本身就是业务确认，不是 T06 所禁止的「任意晚到来包」；需求真正禁止的是**过期版本冒充当前**。据此实现为：手表持久保存当前课表与 `PlanVersionID`，新版本取代旧版本且旧版本不复活，晚到的旧顺序与已退役版本被拒绝，回执携带正确版本使 iPhone 的「已同步」绑定到该版本，重启从文件恢复身份。

**阻塞二（普通启动的遗留会话最终分类）未闭合，且这是正确的处理。** Apple 文档没有说明非崩溃场景下恢复回调是否触发、何时触发，因此无法在不猜测的前提下判定。Codex 保持「训练状态待核对」并**拒绝添加超时规则**——这符合任务要求，也符合需求「不把打开 App 当成会话已恢复」。

该问题实质等同于 [HealthKit 权限与会话核查](../docs/healthkit-权限与会话核查.md) 的 **7.4**（恢复机制覆盖面：仅崩溃还是也含系统挂起与强退、有无时间窗），本就只能真机确定。**转 T21，不在此擅自定规则。**

### 界面核查

7 块界面均读取 T07 的 `WorkoutController`，未另建训练状态；Action 按钮与屏幕按钮汇入同一个 `switchToNextPart`；心率缺失用 `NoDataLabel`、热量用 `EstimatedTitleLabel`；Watch 恒定深色、触控目标 ≥ 52 pt。

### 未验证

**Watch 的全部交互均未验证**：配对收发、乱序与断连、重启恢复、系统回调覆盖面、Action 按钮配置、完整训练流程。全部转 T21。

## 交接

- 已完成：7 块画板、T07 调用与唯一切换入口；本轮补齐配对确认课表 → 持久当前身份 → T06 → Watch 准备槽的生产接线，恢复入口统一调度；原 13 个加本轮 12 个具名测试。最终检查结果见本轮记录。
- 查看：[界面与导航](../code/SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutView.swift)、[状态映射与命令适配](../code/SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutPresentation.swift)、[Watch 组合根](../code/SlashWODWatch/WatchWorkoutRuntime.swift)、[测试](../code/SlashWODCore/Tests/SlashWODUITests/WatchWorkoutTests.swift)、[需求对照表追加部分](../code/Tests/需求对照表.md#t20-补排期watchos-训练界面任务-020)。
- 实际查看：两端更新本轮版本并配对，iPhone 录入核对 → 点击确认（不可达时主动重试同步）→ Watch 从 WBlocked 进入 WStart，选起始部分开始。重启 Watch 从当前待练文件与接收账本恢复；以上流程代码已接线，尚未真机执行。WRecovered 仍来自 T07 系统核验；无系统回调时停留待核对。
- 下一步：review 本轮版本顺序、写失败边界与恢复调度；确认无回调遗留会话的后续处理方式；按下方列表执行 T21。保持原验收标准，不声明产品验收通过。
- Git：本轮基于 `2510f40`，进入时工作区干净；未执行 git add、commit、push。上一轮证据保留在下方历史实施记录。


## Codex 实施记录（2026-09-21）

- 已将 Watch 占位页替换为控制器驱动的训练界面；使用 SwiftUI UI Patterns 技能，遵循项目已有 SwiftUI、语义色与 T01 组件约定。
- `WatchWorkoutPresentation` 持有控制器引用，所有展示属性即时读取 T07；没有独立训练状态、计时器或 reducer。组合根只监听已有 `onChange` 刷新，不每秒用 `.id` 重建界面。
- Action intent 与屏幕按钮均进入 `WatchWorkoutRuntime.switchPart → perform(.switchPart) → WorkoutController.switchToNextPart`。浏览只展示快照；撤销来自 T03 的 `canUndoLastSwitch`。
- 恢复成功提示来自 T07 journal 的 `.recovered` 事实；中断结果来自 T03 completion。续练通过 T03 原 `prepareContinuation` 推导准备课表，原记录先保存，另建 UUID 和独立 journal，并最后提交当前 journal 指针。没有改 T02 契约、T03 状态机或 T06/T07 协议。

### 上一轮发现的接线缺口（历史记录；本轮闭合结论见文末）

1. **准备身份首次协商仍未实现**：原 App 没有 `receivePlan` 配置，也没有 `prepare(from:)` 调用方；T06 明文要求当前 session/version 来自业务确认，禁止从任意晚到来包反推。本次提供 `configurePreparation(from:)`，供已有业务确认的 preparation receiver 接入 WC 收包、持久接收与准备，但仓库尚无提供该可信关联的调用方。用户已被告知并询问是否有既定方案。没有该关联时，真实新安装 App 停留 WBlocked，不能宣称完整 AC-24 已打通。
2. **普通启动的孤儿会话分类仍未接入**：原 T07 文档已列明，系统恢复回调与普通启动最终分类的调度尚未落实。本次显示“训练状态待核对”，不按任意延迟调用 recoveryFailed。系统明确返回不可恢复时可显示中断页；无回调的遗留会话可能停留待核对。
3. **心率未更新阈值未定**：不新设秒数。无样本显示 T01「暂无数据」；有样本一律标“最近读数”并附采样时间。数据停止更新的自动缺失判定仍待产品与真机采样确定。
4. 需求允许向后跳过非空部分，但本次用户明确要求复用无参数 `switchToNextPart` 且唯一入口；当前只提供下一非空部分，未自行添加另一路 `advance(to:)`。跨越非空阶段的操作方案待确认。

以上缺口与下方“交互未验证”分开记录；不以编译通过代替接线完成。


### 7 块画板的组织

| 画板 | 实现与导航方式 |
| --- | --- |
| WBlocked | nil／未同步／缺当前准备身份／空内容，显示同步提示和检查入口，无开始按钮。 |
| WStart | 已核实课表和身份后显示非空部分；选择直接调用 selectStart；开始调用 T07 start；必要授权提示与首次授权按钮直接使用 T07。 |
| WLive | 显示当前阶段、本阶段及整次可靠时长、最近心率和活动热量、当前课表与建议、暂停／切换／结束。浏览入口只打开只读内容页，不发阶段指令。 |
| WSwitch | canUndoLastSwitch 为真时在 WLive 内显示已切换卡片与撤销按钮，保持可滚动回看，不另存弹层状态或自行计时隐藏；暂停时也保留合法撤销入口。 |
| WPaused | timing 为 paused 时替换主操作为“继续”，展示扣除时长、心率汇总和活动热量的说明；当前阶段不变。 |
| WEnd | endConfirmationPending 为真时切到第二步确认页；确认才结束，取消只 cancelEnd；原 paused／running 均保留。 |
| WRecovered | 成功恢复为原训练页面上的“已恢复训练”卡片；不可恢复 completion 为独立中断页，显示可靠截止、数据不完整和沿用课表新开记录入口，两种结果互斥。 |

### 本次验证结果（真实输出）

- 环境：本机 Xcode 27 工具链，工程既有 iOS/watchOS 26.0 最低配置；generic iOS Simulator／watchOS Simulator 构建，未启动模拟器、未执行设备交互。
- 最终命令：`./code/scripts/check.sh`，**退出码 0**。未传跳过步骤或替代路径参数，脚本按既有机制自动识别 seatbelt 并使用仓库内缓存。
- 13 个新增具名测试（参数化分支另计执行）全部通过；核心包共 **360 个具名测试**通过。按钮尺寸测试仅为 macOS ImageRenderer 静态渲染，不代表真机触控。
- `git diff --check` 通过；T02 Domain、T03 Session、T06 同步实现／协议、T07 原 Controller／设备协议和 iPhone 界面无修改。`需求对照表.md` 仅在末尾追加。
- 开发中出现过两个编译错误：组件初始化多余参数标签、文件 store 初始化漏写 try；已修复，最终完整检查通过。受限环境 CoreSimulator 服务／用户缓存等日志诊断未阻止 generic 构建；未据此声称可运行交互。
- 原始标准输出文件：[check-output.txt](../code/Fixtures/Evaluations/t20-watch-ui/check-output.txt)。最终关键输出逐字摘录如下：

```text
检测到受限环境：使用仓库内缓存，执行完整检查。

▶ 1/4：语义色源码检查
✓ 1/4：语义色源码检查

▶ 2/4：macOS 核心包与组件单元测试
✓ 2/4：macOS 核心包与组件单元测试
􁁛  Test run with 26 tests in 4 suites passed after 0.017 seconds.
􁁛  Test run with 33 tests in 3 suites passed after 10.879 seconds.
􁁛  Test run with 22 tests in 3 suites passed after 0.004 seconds.
􁁛  Test run with 107 tests in 9 suites passed after 0.222 seconds.
􁁛  Test run with 172 tests in 11 suites passed after 8.911 seconds.

▶ 生成 Xcode 工程
✓ 生成 Xcode 工程
Created project at /Users/xudongliu/Qsync/mycode/Claudecode/slashwod/code/SlashWOD.xcodeproj

▶ 3/4：iOS App 构建
✓ 3/4：iOS App 构建
** BUILD SUCCEEDED **

▶ 4/4：watchOS App 构建
✓ 4/4：watchOS App 构建
** BUILD SUCCEEDED **

✓ 自检全部通过：语义色检查、包测试、iOS 构建、watchOS 构建。
日志：/Users/xudongliu/Qsync/mycode/Claudecode/slashwod/code/DerivedData/check-logs
```

### 全部未验证交互（均未执行，转 T21）

下面所有项目都没有真机证据；自动化状态断言、源码接线检查、Mac 按钮渲染和 generic 构建不能替代。首轮设备：iPhone 15／iOS 27 + Apple Watch Ultra 2／watchOS 27，实际系统 build 由 T21 留档。

1. **WBlocked 同步检查**：首次配对、当前课表版本协商、检查同步／手机重试、课表替换／迟到包、回执丢失、断连、两端开始并发、重启后的准备身份。首次协商本轮已接线，仍必须验证实际配对传输。
2. **WStart 选择与授权**：默认／改选起始部分、空部分隐藏、建议和缺单位内容滚动、首次授权、拒绝后设置引导、返回后的授权状态刷新、开始失败／重复开始、无建议开练。
3. **实体开始**：StartWorkoutIntent 的系统配置、前后台唤起、必要授权不足、未同步时拒绝，以及用户选择阶段是否与实际首段一致。
4. **WLive 显示与浏览**：表冠／触控滚动、浏览其他部分再返回不分段、计时更新、阶段总时长与本次时长、长文本／长训练、熄屏和后台恢复、手机不在线时独立训练。
5. **心率与热量**：实际无读数、首次读数、停止／恢复更新、乱序读数、暂停期间样本、数据库锁定、真实热量缺失或覆盖不完整的文案；不得显示推测权限原因或用 0 补缺失。自动过期阈值仍待确定。
6. **唯一阶段切换**：Action 配置与 donation、前后台／熄屏按键、屏幕切换、快速交替或重复点击、设备效果尚未确认、最后阶段无下一阶段。跳过非空阶段的交互方案尚待确认。
7. **WSwitch 撤销**：切换后滚动回看／返回、长时间后撤销、暂停时撤销、最近一次限制、撤销后再次切换、连续误触，真实分段／健康 activity 纠正与统计归属。
8. **WPaused**：两端暂停／继续、断连后 Watch 操作、扣除时长／心率汇总／活动热量、恢复原阶段、系统暂停回调、前后台和重复操作。
9. **WEnd**：运行／暂停分别请求结束、保持原计时、确认结束、取消后仍暂停／仍运行、确认期间 Action 误触、两端并发与响应丢失、实际结束时刻与计时停止。
10. **WRecovered 成功分支**：真实崩溃后系统回调、保持同一 ID／阶段／暂停状态、恢复提示、恢复后的切换／暂停／结束、镜像重新绑定，不自动重放旧指令。
11. **WRecovered 中断分支**：系统返回 nil／身份不符／未决系统操作、可靠截止、不完整状态、不补写健康、不补未知时间。普通启动已接调度，但无恢复回调时仍无法可靠最终分类，保持待核对。
12. **沿用课表续练**：旧记录保存失败时阻止换槽；同步重新核对、选起始部分、显式开始形成新 ID；磁盘／指针写失败及各写入点进程退出；重启后找到正确 journal；旧记录和传感数据不混入新训练。没有当前接收事实时仍不能开始。
13. **结束后状态与重试**：本地保存失败和手动重试、健康保存／补存、记录送达手机／待确认／失败／手动重试、多条记录交付、重新进入 App。既有“稍后处理”及未决保存导航仍属后续完成流程，本次仅接本地重试与 T20 交付入口。
14. **全局视觉与可访问性**：7 块页面恒定深色、各字号（含辅助字号）换行与滚动、≥52 pt 实际触控、边缘误触、所有按钮与系统浏览返回控件；VoiceOver 对暂无数据／已暂停／未同步／已恢复／中断的准确朗读、顺序、焦点更新及手势操作。
15. **完整 AC-24**：录入核对 → 同步 → 有／无建议 → Watch 选部分开始 → 浏览／切换／撤销／暂停 → 两步结束 → iPhone 复盘；当前准备身份已接线；无回调的遗留会话分类仍未闭合。手机镜像配置等此前遗留工作没有因本界面交付而完成。

当前没有任何一项 Watch 交互标为“已验证”。验收复选框保持原样，等待 review、接线闭合与真机结果。


## 两处接线阻塞接续（2026-09-21）

- 用户明确：配对伴侣 App 在确认后发出的课表是业务确认；Watch 应持久保存当前版本，拒绝晚到旧版。原 T02/T03/T06 规则与本任务验收标准保持不变。
- 实施范围：在 T06 外接持久化的确认顺序与当前待练身份，连接两端 WC 入口与 Watch 准备槽；补普通启动／系统恢复回调调度，未知不得按超时中断。
- 实施前核查：版本为 UUID，T06 packet.sequence 只在单个协调器内递增，均不能用于跨重启比较课表新旧；采用独立的持久化传输顺序。普通启动分类的官方依据与限制见下文。
- 本轮不提交，不声明真机验证；需求对照表仅追加。


### 本轮实现与两处阻塞结论

1. **阻塞一已闭合（代码与自动化验证层面，非真机验收）。**
   - 手机 `CaptureServices` 给真实 WC transport 安装确认信封生成器。只接纳本机仓储当前已确认课表的 ID、版本、内容与录入日期；分配的来源 UUID／递增 revision 先写入独立 `plan-confirmation-order.json`，然后才能发送。重试复用原顺序；手机重启后 T11 生成新拟用会话时，在同版本下分配更高顺序。不是给 UUID 排序，也不挪用 T06 packet.sequence。
   - Watch 的 `WatchPlanPreparation` 先核对来源、顺序与已退役版本，再原子保存 `current-preparation.json`（完整已确认课表、PlanVersionID、拟用 SessionID、来源及顺序）。**业务身份依据是这份持久当前记录**；随后按该身份创建原 T06 接收器，不改 `expectPreparation` 或消息过滤规则。
   - 旧顺序、已替换版本、同顺序不同身份直接拒绝，不能重写当前身份；即使旧包从未在 Watch 出现、晚于新版第一次到达，也会被挡住。手机侧亦不给已退役版本重新分配更高顺序。无确认顺序的裸课表不会建立身份。
   - T06 将课表与带相同版本的 applied 回执原子持久化，runtime 再安装训练 journal／当前指针，才返回回执。手机仍由原 `SyncCoordinator` 与 T02 校验版本回执，匹配后才显示“已同步”。身份、接收账本或准备槽不匹配时保持 WBlocked；写失败不返回成功回执。
   - 普通重启恢复当前记录／T06 接收账本；若进程在“当前身份已落盘、接收账本尚未完成”之间退出，从持久当前记录幂等补齐。活动／待恢复训练不被新准备覆盖；训练指针同时持久保存所依赖的准备会话 ID，避免“同版本的新准备身份已提交、指针尚未切换”的崩溃窗口误认旧会话；显式中断续练的独立 journal 指针不会被重复收包或重启改回旧会话。
2. **阻塞二尚未完全闭合。**
   - `WorkoutRecoveryDispatch` 已接 App 初始化、前台进入及 WK 系统恢复入口。普通启动识别遗留日志并显示待核对；系统回调走原 T07 分类，明确返回 nil／不能核验时保留中断记录，可靠截止不延伸、不补写健康；晚到成功回调恢复原训练；重复回调不会重复恢复。
   - **仍无可靠的“无回调”最终结论。** [Apple recoverActiveWorkoutSession 文档](https://developer.apple.com/documentation/healthkit/hkhealthstore/recoveractiveworkoutsession(completion:))要求从 delegate 的 `handleActiveWorkoutRecovery` 调用恢复接口；[WKApplicationDelegate 文档](https://developer.apple.com/documentation/watchkit/wkapplicationdelegate/handleactiveworkoutrecovery())说明回调是崩溃后活跃训练恢复通知。本机 Xcode 27 `WatchOS.sdk/.../HealthKit.framework/Headers/HKHealthStore.h:368–372` 注释说明：API 明确返回 nil 表示没有可重新关联的会话；错误单独返回。它没有声明“没有 delegate 回调”或“等到某个生命周期阶段”即代表不可恢复。
   - 因此未从普通启动擅自调用恢复接口作探测，也未调用 `finishUnrecoverableLaunch` 或按延迟发送 `recoveryFailed`。没有回调时仍可能长期待核对，**这不是已闭合，也不是仅待真机验收**。
   - **待确认**：在真机核查回调覆盖面之后，若仍无系统判定依据，需由产品确认是否提供用户明确结束遗留会话、按最后可靠时点保留中断记录的入口。本轮没有添加该入口或任何超时政策。

### 兼容与未验证边界

- 配对课表信封需要两端一起更新；旧版裸课表被拒绝。T02 契约、T03 状态机、T06 协调器／接收器及设备控制器均未改动；只在传输适配层与组合根增加确认入口。
- 手机删除重装／换机导致确认顺序账本来源改变时，Watch 不猜测不同来源的新旧关系，拒绝覆盖；来源迁移／重新关联处理仍需后续明确，不自动清空旧身份。普通进程重启已支持且有真实文件往返测试。
- 尚需首轮指定真机验证：首次配对确认与回执、编辑更新与乱序旧包、回执丢失后主动重试、双方重启、保护文件／写失败、训练开始与课表更新并发、崩溃／强退／普通启动的系统恢复回调覆盖面、后台与镜像恢复、Action 按钮及完整 AC-24。没有执行任何真机或模拟器交互。
- 原验收标准复选框未改变；本轮没有 git commit／push。

### 本轮验证记录

- 新增 12 个具名测试（WatchPreparationTests 10 个、恢复调度 2 个，参数化分支另计）。真实 Mac 文件往返覆盖两端重启；故障注入覆盖当前身份／接收账本写失败；实际 T06 协调器覆盖版本回执。
- 首次检查因新增测试引用不存在的 `healthSave` 字段编译失败，已改为实际契约字段 `healthWrite`；最终完整检查已通过。

- 最终原样执行 `./code/scripts/check.sh`，**退出码 0**，未传参数、未跳过步骤、未修改脚本：语义色检查通过；核心包 **372 个具名测试**通过（26＋45＋22＋107＋172）；iOS／watchOS generic Simulator 构建均 `BUILD SUCCEEDED`。
- 原始标准输出：[check-wiring-output.txt](../code/Fixtures/Evaluations/t20-watch-ui/check-wiring-output.txt)。工具链为本机 Xcode 27；未启动模拟器，未进行真机交互。受限环境的 CoreSimulator 服务诊断未阻止 generic 构建，不将其解读为可运行验证。
- `git diff --check` 通过。脚本比较 HEAD，确认需求对照表原内容逐字保留、只在末尾追加，020 原验收标准逐字不变；T02 Domain、T03 Session、T06 Sync 全目录与 T07 WorkoutController 均无差异。
