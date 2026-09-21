# 020：watchOS 训练界面（补排期遗漏）

- 状态：阻塞（界面实现与默认技术检查完成；真实首次开练仍缺可信准备身份协商，待 review／T21）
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

- [ ] 7 块画板对应的界面全部存在且可导航；状态由 T07 的 `WorkoutController` 驱动，**界面层不另建状态**。
- [ ] 切换入口只有一个：Action 按钮与屏幕按钮调用同一方法。
- [ ] 心率缺失显示「暂无数据」，热量带（估算）；用 T01 共用组件。
- [ ] 触控目标 ≥ 52 pt；关键状态有无障碍标签。
- [ ] 需求对照表追加本任务部分；`./code/scripts/check.sh` 通过。

## 待确认与假设

- 全部交互与 Action 按钮配置只能真机验证，转 T21。

## 实现计划与进度

- [ ] Codex 执行：7 块界面、导航、接线、测试。界面与控制器调用、13 个具名测试已交付；首次准备身份协商无调用方，完整接线未完成，故保留未勾选。
- [ ] Claude review：重点查界面层是否另建状态、切换入口是否唯一、心率热量表述。
- [ ] Codex 修复 review 问题。
- [ ] Claude 复验并记录证据。

## 验证记录

- 实现与验证进行中；详见下方 Codex 实施记录。

## 交接

- 已完成：7 块画板的状态分支、浏览导航、T07 控制器调用、唯一切换通路、T01 心率与估算标签、恒定深色与大触控按钮；13 个具名测试；默认检查通过。
- 查看：[界面与导航](../code/SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutView.swift)、[状态映射与命令适配](../code/SlashWODCore/Sources/SlashWODUI/Watch/WatchWorkoutPresentation.swift)、[Watch 组合根](../code/SlashWODWatch/WatchWorkoutRuntime.swift)、[测试](../code/SlashWODCore/Tests/SlashWODUITests/WatchWorkoutTests.swift)、[需求对照表追加部分](../code/Tests/需求对照表.md#t20-补排期watchos-训练界面任务-020)。
- 实际查看：当前新安装 App 可显示 WBlocked；接手者先闭合下面的准备身份协商，再从 `configurePreparation(from:)` 注入可信接收器，才可进入 WStart。不能以测试构造器中的虚构课表代替正式同步接线。真机正常流程为选起始部分 → 开始 → 训练／撤销／暂停 → 结束确认；WRecovered 由 T07 系统核验结果自动呈现。
- 下一步：Claude review；闭合可信准备身份协商与普通启动分类；按下方列表执行 T21，用户验收后再更新验收复选框。此次不改验收标准、不声明产品验收通过。
- Git：基于 e01a2c8，保留进入任务时已暂存的本任务文件；没有 git add、commit、push。


## Codex 实施记录（2026-09-21）

- 已将 Watch 占位页替换为控制器驱动的训练界面；使用 SwiftUI UI Patterns 技能，遵循项目已有 SwiftUI、语义色与 T01 组件约定。
- `WatchWorkoutPresentation` 持有控制器引用，所有展示属性即时读取 T07；没有独立训练状态、计时器或 reducer。组合根只监听已有 `onChange` 刷新，不每秒用 `.id` 重建界面。
- Action intent 与屏幕按钮均进入 `WatchWorkoutRuntime.switchPart → perform(.switchPart) → WorkoutController.switchToNextPart`。浏览只展示快照；撤销来自 T03 的 `canUndoLastSwitch`。
- 恢复成功提示来自 T07 journal 的 `.recovered` 事实；中断结果来自 T03 completion。续练通过 T03 原 `prepareContinuation` 推导准备课表，原记录先保存，另建 UUID 和独立 journal，并最后提交当前 journal 指针。没有改 T02 契约、T03 状态机或 T06/T07 协议。

### 已发现的接线缺口（不能冒充仅待真机验证）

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

1. **WBlocked 同步检查**：首次配对、当前课表版本协商、检查同步／手机重试、课表替换／迟到包、回执丢失、断连、两端开始并发、重启后的准备身份。首次协商目前还未实现，是前置阻塞。
2. **WStart 选择与授权**：默认／改选起始部分、空部分隐藏、建议和缺单位内容滚动、首次授权、拒绝后设置引导、返回后的授权状态刷新、开始失败／重复开始、无建议开练。
3. **实体开始**：StartWorkoutIntent 的系统配置、前后台唤起、必要授权不足、未同步时拒绝，以及用户选择阶段是否与实际首段一致。
4. **WLive 显示与浏览**：表冠／触控滚动、浏览其他部分再返回不分段、计时更新、阶段总时长与本次时长、长文本／长训练、熄屏和后台恢复、手机不在线时独立训练。
5. **心率与热量**：实际无读数、首次读数、停止／恢复更新、乱序读数、暂停期间样本、数据库锁定、真实热量缺失或覆盖不完整的文案；不得显示推测权限原因或用 0 补缺失。自动过期阈值仍待确定。
6. **唯一阶段切换**：Action 配置与 donation、前后台／熄屏按键、屏幕切换、快速交替或重复点击、设备效果尚未确认、最后阶段无下一阶段。跳过非空阶段的交互方案尚待确认。
7. **WSwitch 撤销**：切换后滚动回看／返回、长时间后撤销、暂停时撤销、最近一次限制、撤销后再次切换、连续误触，真实分段／健康 activity 纠正与统计归属。
8. **WPaused**：两端暂停／继续、断连后 Watch 操作、扣除时长／心率汇总／活动热量、恢复原阶段、系统暂停回调、前后台和重复操作。
9. **WEnd**：运行／暂停分别请求结束、保持原计时、确认结束、取消后仍暂停／仍运行、确认期间 Action 误触、两端并发与响应丢失、实际结束时刻与计时停止。
10. **WRecovered 成功分支**：真实崩溃后系统回调、保持同一 ID／阶段／暂停状态、恢复提示、恢复后的切换／暂停／结束、镜像重新绑定，不自动重放旧指令。
11. **WRecovered 中断分支**：系统返回 nil／身份不符／未决系统操作、可靠截止、不完整状态、不补写健康、不补未知时间。普通无恢复回调启动的最终分类目前仍未接线。
12. **沿用课表续练**：旧记录保存失败时阻止换槽；同步重新核对、选起始部分、显式开始形成新 ID；磁盘／指针写失败及各写入点进程退出；重启后找到正确 journal；旧记录和传感数据不混入新训练。没有当前接收事实时仍不能开始。
13. **结束后状态与重试**：本地保存失败和手动重试、健康保存／补存、记录送达手机／待确认／失败／手动重试、多条记录交付、重新进入 App。既有“稍后处理”及未决保存导航仍属后续完成流程，本次仅接本地重试与 T20 交付入口。
14. **全局视觉与可访问性**：7 块页面恒定深色、各字号（含辅助字号）换行与滚动、≥52 pt 实际触控、边缘误触、所有按钮与系统浏览返回控件；VoiceOver 对暂无数据／已暂停／未同步／已恢复／中断的准确朗读、顺序、焦点更新及手势操作。
15. **完整 AC-24**：录入核对 → 同步 → 有／无建议 → Watch 选部分开始 → 浏览／切换／撤销／暂停 → 两步结束 → iPhone 复盘；必须先补齐已列明的接线缺口。手机镜像配置等此前遗留工作没有因本界面交付而完成。

当前没有任何一项 Watch 交互标为“已验证”。验收复选框保持原样，等待 review、接线闭合与真机结果。
