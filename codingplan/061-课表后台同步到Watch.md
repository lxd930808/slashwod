# 061：课表后台同步到 Watch

- 状态：验收通过（真机，构建 202610281301）
- 负责人 / agent：Claude Code 统筹与复核，Codex（gpt-6-astra，high）实现
- 分支 / worktree：feat/061-plan-background-sync，`../slashwod-061`
- 最后更新：2026-10-29

## 用户目标
早上拍照解析课表后点"同步"，手表 App 当时没打开。希望点完同步后，之后任何时候打开手表 App 就能看到课表，不需要先开手表再回手机重试。

## 现状（Claude Code 读代码）
- 课表只走 `sendMessageData`（`SlashWODConnectivity/WatchConnectivityPlanTransport.swift`），发送前要求 `isReachable`；Watch App 不在前台即不可达。
- 不可达时 `SyncCoordinator.submit` 直接记 `.failed("请在手表上操作")`，无排队；手机端未接 `onReachable`，需手动 `CaptureCoordinator.retrySync`。
- 手机 App 点同步后通常退到后台被挂起，即使补上手机端 `onReachable` 也覆盖不了本场景。

## 范围
- 课表（含建议附件更新）不可达时改用 `WCSession.updateApplicationContext` 后台投递；可达时保留现有 `sendMessageData` 实时路径与回执。
- Watch 在 `didReceiveApplicationContext` 及启动／激活完成时读取 `receivedApplicationContext`，走现有 `receivePlan` 校验与落盘，旧版本或已被替代的课表忽略。
- Watch 处理后回执：手机可达用 `sendMessageData`，不可达用 `transferUserInfo` 排队；手机在 `didReceiveUserInfo`／消息中按计划身份与版本核对，持久化为已确认。手机 App 被杀后重启也要能核对迟到回执（不能只依赖内存中的 `SyncCoordinator.pending`）。
- 手机状态文案区分"已发出，打开手表即可查看"（后台投递中）与"已同步"（收到回执）；真正的失败（编码失败、未配对／未安装 Watch App 等）仍显示失败。
- Watch 正在训练或需恢复时（`receivePlan` 抛 busy）不得丢失课表：训练结束／回到可准备状态后重新处理 `receivedApplicationContext`。
- 不包含：训练记录、续练、健康状态等反向通道的改动（047 已处理）；训练控制指令仍不排队。

## 验收标准
- 手表 App 未打开时在手机点同步：手机不显示失败，显示后台投递中的提示。
- 随后手机 App 退到后台或被杀，打开手表 App 能看到该课表并可开始训练。
- 手表收到后，手机（回到前台或重启后）显示"已同步"；回执不能匹配到其他课表或旧版本。
- 连续修改并同步多次，手表只显示最新版本；旧回执不会把新版本标为已同步。
- 手表 App 开着时同步，体验与现在一致（即时确认）。
- 手表正在训练时同步新课表：不打断训练，训练结束后课表到位。
- 已删除／被替换的课表不会因迟到投递在手表上重现。

## 已确认决定
- 2026-10-28 用户选定 applicationContext 方案（体验最好：点同步后打开手表即可看到），交 Codex 实现。
- 保留"有领域回执才算已同步"的原则；后台投递中是独立状态，不冒充已同步。

## 待确认与假设
- 已核查：普通虚构课表信封仅 1,338 B；官方所查页面未给固定大小上限，不能保证任意长度。实际提交超限等错误明确显示失败，不截断；依据与测试见下文。
- 后台投递时机由系统决定，模拟器无法充分验证，列入真机验收。

## 实现计划与进度
- [x] 核查 Apple 官方文档：`updateApplicationContext`、`receivedApplicationContext`、`transferUserInfo` 的投递、覆盖、大小与激活时序
- [x] 传输层：不可达时 applicationContext 投递；Watch 启动／接收处理；回执 sendMessage／transferUserInfo 双路径
- [x] 手机持久化回执核对与新状态（兼容已有持久化数据解码）
- [x] 手机状态文案与 Watch 等待提示（原生 watchOS 样式）
- [x] 训练中 busy 的延后处理
- [x] 测试：版本覆盖、迟到回执、重复投递幂等、busy 延后、重启后核对、旧数据解码

## 验证记录

- 环境：本 worktree，Xcode 27／Swift 6.4／macOS 27；无签名配置或 AI.xcconfig 修改，未提交／推送。
- 原样 `swift test --package-path code/SlashWODCore`：退出 1，包清单的 `sandbox-exec: sandbox_apply: Operation not permitted`，未进入测试。日志 `/tmp/slashwod-061-standard-test.log`。
- 按 code/README.md 指定缓存并 `--disable-sandbox` 后：新路径及其他运行测试通过；两个既有独立 swiftc 编译契约测试因 Observation 宏子进程嵌套沙箱失败。测试 harness 已沿用现有 `SLASHWOD_CONSTRAINED_BUILD=1`／`CODEX_SANDBOX=seatbelt` 开关传入 `-disable-sandbox`；不跳过正负对照，不改变生产配置。
- 完整验证命令：`SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh`（仓库根目录）。脚本按 README 生成 Xcode 工程并运行两个实际 scheme；初次直接构建时 worktree 尚无被忽略的 xcodeproj，已用 `xcodegen generate` 生成后构建。最终结果见下方最终检查。
- 虚构 fixture 位于 `BackgroundPlanTests.fixture`：三部分课表、默认 kg、按部分建议；普通样例 JSON **1,338 B**，binary property list **1,410 B**。长文本（建议重复 1,000 次）JSON **82,257 B**，plist **82,337 B**，编码／解码完整。只测量，不将该长度宣称为 WC 真机允许上限；注入提交失败验证失败提示且不记已发出。
- 新增测试覆盖：不可达后台状态、最新上下文覆盖、可达即时路径／断连后备、回执双路径、激活前最新值、未配对／未安装／写入失败、busy（含实际 busy 抛错）／重建通道再处理、重复幂等、已用／被替换版本保护、手机协调器和业务仓库重启核对、session／version／sequence／replyTo 四项错误、不同课表错误复用版本、附件迟到回执、存储失败、旧状态枚举解码。既有 042／047 回归继续包含在完整测试。
- 最后收紧 Watch 结束操作期间的 busy 门槛时，既有建议接线测试依赖旧 `self.controller` 字符串而失败；已更新为检查共用准备门槛及未完成操作保护，没有删除断言或跳过测试。
- 配对真机、安装／运行 UI、动态字体实机检查：**未执行**。本轮未连接／操作用户设备，Simulator 不能验证 transferUserInfo。只改现有原生文字状态，未新增 Watch 控件；不能将构建／单元测试当作产品或真机验收。

### 最终检查（2026-10-28，本 worktree）

- `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh` **退出 0**：语义色扫描通过；**645 项具名测试全部通过**（55 + 108 + 29 + 146 + 307，参数化测试另含多个样例）；`SlashWOD` iOS Simulator 与 `SlashWODWatch` watchOS Simulator Debug 构建均 `BUILD SUCCEEDED`。
- 最终脚本输出：`/tmp/slashwod-061-validation.log`；分步日志：`code/DerivedData/check-logs/{swift-test,ios-build,watchos-build,colors}.log`（本机忽略产物，不提交）。
- `git diff --check` 通过；`bash -n commit-061.sh` 通过；无 AI 配置／签名变更。工作区最初已有 061 任务记录与 README 改动，本次在其基础上接续，没有覆盖其他任务。

### Claude Code 复核（2026-10-28）

- 逐段阅读传输层（`BackgroundPlanChannel`、`WatchConnectivityPlanTransport`）、手机出站账本（`PlanDeliveryLedger`、`SyncCoordinator`）、Watch 接收（`WatchWorkoutRuntime`、`PairedPlanPreparation`）与两端接线：回执仍须匹配 session／version／sequence／replyTo；已替换课表的迟到回调不写账本；已开练版本 `markConsumed` 后旧上下文不复活；同版本重复接收在 `prepare` 中早返回，无重绘循环。
- 已知非阻塞：Watch 每次启动／可准备时会对同一未消费上下文重发一次回执（手机无 pending 时忽略），属无害冗余；手机进行中训练时不再拒绝发送下一课表，改由 Watch busy 延后处理，不改当前镜像。
- 复跑 `./code/scripts/check.sh`（非受限环境）退出 0：645 项测试全部通过，iOS／watchOS 构建成功。
- 产品与真机验收：**未执行**，按下方清单进行。

### TestFlight（2026-10-28）

- 产品经理要求直接发 TestFlight；从 `feat/061-plan-background-sync`（8d0ffb7，未合并 main）执行 `code/scripts/testflight.sh`：`ARCHIVE SUCCEEDED`、`EXPORT SUCCEEDED`、`Upload succeeded`。
- 版本 `0.1.0`，构建号 `202610281301`，iPhone 与 Watch 一致。课表解析供应商按仓库默认 `bailian`（与 059/060 相同；主目录本地未提交的 `jev` 改动未带入）。
- 未执行：App Store Connect 处理状态与设备安装，需产品经理确认。

### 真机验收清单（2026-10-29 产品经理确认通过，未逐项记录）

两端覆盖安装保留数据，使用 iPhone 15／Ultra 2，记录实际 OS 版本：

- [ ] Watch App 关闭，手机确认／同步虚构课表：显示“已发出，打开手表即可查看”，随后手机退后台和终止两种情况，打开 Watch 检查完整课表及可开练状态。
- [ ] 手机不可达时 Watch 落盘；稍后手机重启，后台回执匹配后显示“已同步”，建议状态也按最新版核对。
- [ ] 离线连续编辑／确认 A→B→C，含建议附件更新；只保留最新上下文；注入／重放旧回执及旧包，不能覆盖 C 或确认其新附件。
- [ ] Watch 正在训练／暂停／恢复待核对期间投递下一课表：不打断、不改当前快照；结束且保存处理完成后下一课表可见。特别检查手机已有活动镜像时的下一准备身份绑定。
- [ ] 实时可达同步仍即时确认；重复启动／检查同步／丢回执重试不重复创建课表或训练。
- [ ] 已使用课表完成后删除该训练，旧上下文不回到待练；换新课表后旧版不复活；旧记录补同步不受影响（042／047）。
- [ ] 蓝牙断连、锁屏、无网络／恢复连接、App 被系统挂起或终止、激活尚未完成；记录实际投递时机，不承诺固定秒数。
- [ ] 卸载 Watch App／未配对的提示；真实较长课表及超限错误明确失败、手机内容完整；大字号下两端新增状态文字可读。


## 交接
- 已完成：`BackgroundPlanChannel`／WCSession 适配器、`PlanDeliveryLedger`／`SyncCoordinator`、Capture 两个状态页与手机镜像接线、Watch 延后处理及已使用版本冻结；新测试与同步边界文档已更新。
- 数据：新增手机 `plan-delivery.json`（不进入手动备份），Watch 原准备文件只新增可选 consumedVersions，旧数据可读；不清库、不迁移真实个人资料。训练记录／健康／续练反向通道不改。
- 未完成：上列配对真机／产品验收。系统后台时机、大小边界以及两端同时结束／下一课表到达的实际镜像顺序需真机确认。手机整安装账本重置／换表来源迁移沿用原限制，不属本次范围。
- 下一步：Claude Code 复核工作区与测试记录，执行根目录 `commit-061.sh`，然后按上列清单覆盖安装验收。不卸载／清库验证旧数据。
- 提交：按用户要求**未执行 git commit**；脚本只显式加入本次文件，提交信息 `feat: 061 课表后台同步到 Watch`；不推送、不合并、不发布。

## 产品验收

- 2026-10-29 产品经理在 TestFlight 构建 202610281301 真机测试通过；未逐项回报清单各边界场景。2026-10-29 已合并到 main（ad8495a），worktree 已清理。

## Apple 依据与实现边界（2026-10-28）

已核对 Apple 官方页面（Markdown 版本）和本机 Xcode 27 WatchOS SDK `WatchConnectivity.framework/Headers/WCSession.h`、`WCError.h`：

- [updateApplicationContext](https://developer.apple.com/documentation/watchconnectivity/wcsession/updateapplicationcontext(_:))：接受 property list 字典，替换此前上下文；对端不可达也可调用，但本端 session 必须 activated。系统择机投递，目标是在对端唤醒前准备好数据，没有固定时限。SDK 说明 App 退出后仍可传输，成功到达后下次启动交给 delegate。
- [receivedApplicationContext](https://developer.apple.com/documentation/watchconnectivity/wcsession/receivedapplicationcontext)：保存最近收到的上下文；新数据也经 didReceiveApplicationContext 通知。启动／激活完成／恢复可准备状态主动读取，用于恢复 busy 或处理失败后尚未落盘的数据。
- [transferUserInfo](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferuserinfo(_:))：本端须 activated；字典排队，按提交顺序传输，App 挂起后传输可继续。它表示系统队列，不等于业务成功。Apple 明确要求配对设备测试，Simulator 不支持该方法。
- [didReceiveUserInfo](https://developer.apple.com/documentation/watchconnectivity/wcsessiondelegate/session(_:didreceiveuserinfo:))：后台线程回调，Simulator 不调用。适配器只带 Sendable 的 Data 跨到 MainActor，再做领域核对。
- [WCSession](https://developer.apple.com/documentation/watchconnectivity/wcsession)：先设置 delegate 再 activate；SDK 明确 activation 是异步，激活前属性不保证有效。因此激活前暂存最新请求，激活后才检查配对／安装并提交，真正提交前不显示“已发出”。
- [payloadTooLarge](https://developer.apple.com/documentation/watchconnectivity/wcerror/code/payloadtoolarge)：存在超限错误，但上述当前官方 API 页面和 SDK 头文件未公布固定字节上限。不能把网上的 65 KB 或 256 KB 当作官方保证；不作固定上限承诺。实际 updateApplicationContext 抛错会显示失败，保留完整手机课表，不截断、不冒报已发出。大载荷与错误边界仍需真机验证。

### 已采用的设计

- `BackgroundPlanChannel` 通过 `PlanConnectivitySession` 注入，生产适配器调用 WCSession；可达仍用原 sendMessageData 请求／响应。每次课表发送先更新同一个 applicationContext key（包括可达时），防止先前后台旧快照在实时新版之后成为系统的“最新值”。非课表反向通道及训练控制不走此路径。
- 手机 `PlanDeliveryLedger` 独立 `plan-delivery.json`：请求先于传输持久化，保存原 packet、内容身份、序号、课表／附件状态；重启恢复原 session 和 sequence，不再因新建 SyncCoordinator 丢掉核对证据。回执严格比对 channel、session、version、sequence、replyTo；再查当前待练槽的 plan ID／version。已使用／已替换槽不恢复。回执先落盘再显示已同步。
- 当前版本内旧请求的 applied 仍可证明课表内容已到达，但只有最新请求能确认最新建议附件；不同版本不能互相确认。`backgroundPending` 为新增枚举 case，保留旧 case 的 Codable 形状。
- Watch 复用 `PhonePlanConfirmationOrder` 的 source／revision 和 `WatchPlanPreparation`／`SyncReceiver` 的持久去重；同版本附件由 sequence 排序。busy 时保留系统上下文，结束操作及恢复可准备后重新处理；旧版忽略，已开练版本持久冻结，删除训练后旧上下文不能把该版本重新变成待练课表。
- 手机已有活动训练镜像时，下一课表可先投递，收到 Watch 已落盘回执后再绑定下一准备身份，不提前替换活动控制会话。
- Watch 使用现有原生等待文字，没有新增网页式控件；iPhone 首页与录入完成页区分“已发出，打开手表即可查看”和“已同步”。
