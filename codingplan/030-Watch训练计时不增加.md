# 030：Watch 开始后时长不增加

- 状态：待验收
- 用户复现：进入暂停/结束界面，提示“训练计时证据尚未确认”。
- 目标：查清 HealthKit evidence 核对失败项，恢复可靠计时；不通过 UI 假计时绕过系统状态。
- 排查：heartbeat 已运行，checkpoint 拒绝系统证据；需区分身份、开始时间、阶段 metadata、暂停事件等。
- 验收：真机开始后递增、暂停停止、继续递增；缺失心率不影响计时；保存时长正确。

## 本轮诊断准备

- 已将 evidence 合并 guard 拆分为具体原因：系统会话/本地状态、身份 metadata、身份一致性、开始时间、检查点时间、暂停状态、当前阶段及尚未对齐事件。没有放宽任何接受条件，不记录个人数据。
- watchOS 界面展示该具体原因；iOS/内嵌 watchOS 构建通过（`/tmp/slashwod-030-build.log`），`git diff --check` 通过。
- 尚未安装：用户手表存在当前测试训练，已请求先结束，避免覆盖安装中断记录。接续：安装诊断 Watch App，让用户开始新测试并反馈具体原因，定位后修复与回归验证。
- 核查 Apple `startMirroringToCompanionDevice` 文档确认镜像为独立异步操作；本次用户已明确出现 checkpoint 错误，故优先查 evidence，不将镜像等待当成已证实根因。

- 用户已结束测试训练；诊断版已成功安装到 Watch（未自动开始），待新一次复现的具体失败项。

## 真机定位与修复

用户反馈诊断文字为“系统与本地开始时间不一致”。开始路径曾使用 didChangeTo running 的状态变化日期创建身份、本地开始和采集；evidence 则与 session.startDate 比较。两者语义不同，真机已证明不相等。现等待 running 确认后，读取 native.startDate 作为唯一开始时间；缺失则启动失败，不放宽比较、不猜时间。

Apple 依据：[startDate](https://developer.apple.com/documentation/healthkit/hkworkoutsession/startdate)、[didChangeTo 日期为状态变化时间](https://developer.apple.com/documentation/healthkit/hkworkoutsessiondelegate/workoutsession(_:didchangeto:from:date:))。

HealthKit 真机适配器仅 watchOS 可用，现有 macOS fake 无法复现系统两类日期不同的行为；不以 fake 测试冒充本问题回归。保留具体诊断并构建真机复验，同时运行现有训练生命周期测试。

- 修复版 iOS/内嵌 watchOS 构建通过；Workout 筛选的 66 项测试通过（48+16+2），`git diff --check` 通过。真机递增、暂停和恢复待用户复验；旧测试记录不自动改写。

- 用户结束后，修复版已安装至 Watch；下一步新开一次训练验证时长递增及暂停/继续。

## 用户真机反馈

2026-09-21：安装开始时间修复版后，用户反馈“目前看是正常”，开始训练后时长不增加的原症状已获初步真机确认解决。用户尚未明确反馈暂停/继续、最终保存时长，继续保留这些验收项；不将初步正常扩大为完整生命周期验收。
