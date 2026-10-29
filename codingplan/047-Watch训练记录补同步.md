# 047：Watch 训练记录补同步

- 状态：待验收
- 负责人 / agent：Claude Code 统筹，Codex（gpt-6.1-sol，high）实现
- 分支 / worktree：feat/044-047-wod-stats-watch-fixes
- 最后更新：2026-10-05

## 用户目标
Watch 结束训练后若未同步到手机，之后能自动或手动补同步，统计不缺记录。

## 现象（用户反馈）
10 月 4 日在 Watch 点击结束训练（确认结束），未点完成页的“完成”；次日手机统计中没有这次训练。

## 初步定位（Claude Code 读代码）
- `TrainingRecordDelivery` 仅在本地完成时发送一次（`sendMessageData`，要求手机可达），注释写明“没有重连自动发送”。
- `onReachable`、启动和回到前台只重试续练身份与健康状态，不重试训练记录；`retain` 对已入账记录返回 false，不会再发。
- Watch 首页的待同步记录列表只在 `controller == nil` 或已结束时显示；收到新课表进入 ready 后，手动重试入口被隐藏。

## 范围
- 待确认（awaitingAcknowledgement／failed）记录在 Watch 启动、回到前台、手机变为可达时自动重发；手机端按身份幂等接收，不重复入账。
- 无论当前是否已准备新课表，Watch 首页始终保留未同步记录的重试入口（原生 watchOS 样式）。
- 评估 `transferUserInfo` 作为不可达时的排队后备通道；若采用需说明回执与去重方式。
- 已存在于 Watch 的 10/4 记录在安装新版本后可补同步。

## 验收标准
- 手机不可达时结束训练，恢复连接后无需手动操作记录出现在手机统计中。
- 重复发送不产生重复训练记录。
- 已准备新课表时仍能看到并重试未同步记录。
- 删除过的记录不会因补同步重现。

## 已确认决定
- 2026-10-05 用户要求提供后续同步方式，交 Codex 开发。

## 实现计划与进度
- [x] 自动重发触发点
- [x] 首页常驻待同步入口
- [x] 后备通道评估
- [x] 测试

## 核实与实现
- 初步定位三项均成立：旧 `retainCompletedRecords` 仅 `retain == true` 才重发；已有出站记录返回 false。可达回调原来只处理续练身份／健康状态；首页以 nil／finished 为门禁隐藏了 ready 的手动入口。
- 首先原样提取旧 retain/retry 循环到实际生产入口 `TrainingRecordDelivery.retryPending(retaining:)`，运行 `swift test --package-path code/SlashWODCore --filter retainedRecordResendsOnLifecycleRetry`：旧出站箱重启后应发送 1 条，实际 0 条，回归失败。修改为“先补齐、再遍历未确认记录”后该测试通过；不存在要求用户再点完成页的保存门禁，故不把「未点完成」认定为直接根因。
- `retryPending` 发送 awaitingAcknowledgement／failed／notRequested，排除 acknowledged；不依赖当前 journal、当前课表或 retain 返回值，v1 JSON 不变。单条入账失败不阻断其他记录；每条在途发送合并，系统回调后再允许重试，不加循环计时器。
- runtime 启动、前台、WC 激活且可达、恢复可达、检查同步均接线；完成回调先交付本地已保存记录，再做健康处理。两者失败相互独立，App 本地保存失败仍须用户重试，没有改为自动保存。
- 手机现有按 session／version／消息／序号校验与收据账本复用，不覆盖补记，重复交付不重复入账；删除标记继续由训练仓库保护。Watch 已收到删除标记时，回执只消费，不恢复已删记录。
- 首页原生 NavigationLink → List 展示待同步日期、状态与重试按钮，只要仍有待同步记录就保留，包括 ready 和训练中；同步成功的条目不占待同步列表。

## 后备通道评估
- 已核查 [Apple WCSession 文档](https://developer.apple.com/documentation/watchconnectivity/wcsession)、[transferUserInfo](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferuserinfo(_:)) 及本机 WatchOS SDK `WCSession.h`。后台队列可以在系统调度时交付；发送完成并不是手机业务库落盘回执。
- 本次不采用 `transferUserInfo`：现有完整记录交付已具备持久出站箱及严格回执，补齐指定触发点即可复用；新增后台通道还须处理跨重启回执队列、重复排队清理及大消息体量，不能只把“已排队”记为成功。无新增第三方依赖、网络服务或数据上传范围。
- 保留边界：Watch App 被系统挂起／终止且未获运行机会时，不能承诺蓝牙恢复后立即到账；回到前台会补发。长训练记录的 `sendMessageData` 体量上限仍需配对真机验证，超限不会因重试自动变小；仍保留本地完整记录，不冒报成功。本轮没有用后台可靠性未验证的实现掩盖该限制。

## 验证记录
- 2026-10-05：`./code/scripts/check.sh` 通过；496 项包测试、语义色检查、`SlashWOD` iOS Simulator／`SlashWODWatch` watchOS Simulator Debug 构建成功。
- `RecordDeliveryTests` 共 15 项（新增 6）：旧 failed 出站箱重启、awaiting 出站箱脱离当前记录补发、notRequested 离线保留后可达、重叠触发合并、丢回执后幂等、单条入账失败隔离、手机删除后补发不复活；既有错误回执、落盘失败、手机补记保留、中断训练与完整快照测试继续通过。
- 静态接线检查：onReachable、ordinaryLaunch／scenePhase、完成回调与首页无 phase 门禁已核对；不将静态检查当作真实连接通过。
- 配对真机、后台运行、真实 10/4 数据读取及补发：未执行；未安装或操作用户设备，本机没有 watchOS simulator runtime。新版本读取原 `trainings.store`／`record-delivery.json`，不迁移或清空；只有记录确实仍持久存在，才能从原库补发，不能宣称已救回用户数据。

## 交接
- 关键文件：Core `Sync/TrainingRecordDelivery.swift`、Watch `WatchWorkoutRuntime.swift`／`SlashWODWatchApp.swift`，测试 `RecordDeliveryTests.swift`，边界说明 `code/SlashWODCore/SYNC.md`。
- 验收步骤：两端覆盖安装保留原 App 数据，打开 Watch 和 iPhone；查看手机 10 月统计中 10/4 记录是否到账；若仍待同步，从 Watch 首页「待同步训练」选择该日期重试。不要卸载 App 或清库来处理待交付数据。
- 必测真机场景：①离线结束且不点完成，恢复可达后自动到账；②结束后退出、次日启动补发；③已准备新课表仍有入口；④手动与自动交叠、丢回执重复发送只一条；⑤手机删除后补发不复活；⑥较长训练及后台／锁屏连接恢复。检查训练开始／结束时间、分段、曲线及统计次数，不能只看 Watch 标签。
- 遗留：真机首次连接／系统后台调度及大消息上限未验证；10/4 实际记录未读取，恢复结果待用户验收。无其他已知逻辑测试失败。相关提交以 `fix: Watch 已保存训练自动补同步并保留重试入口` 查询。
