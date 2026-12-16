# Apple Watch 配重真机验收

2026-12-16，Apple Watch Ultra 2，watchOS 27.2.1。

临时 Debug 验收代码在手表上读取已同步的 Squat 100kg / Clean 60/40kg 测试课表，另用固定 5×5 课表复核。两次均使用独立 WorkoutController，调用 WatchWorkoutCommand.perform 并读取 WatchWorkoutPresentation。用测试设备提供时间证据，组间推进 100 秒，训练日志只放内存。未发起 HealthKit 训练。验收后已移除临时代码，重新安装并启动正常版本。

- 20 → 60 → 80 → 90 → 100 kg，每侧依次加 20、10、5、5 kg。到达目标并确认之前不能记正式组，确认后仍无正式组完成标记。
- 正式组逐组完成至第 5 组，首组休息期间重复提交被拒绝。
- 100 → 60 kg，每侧依次卸 5、5、10 kg，保留内侧 20 kg。确认后仍在过渡段，单独开始后 WOD 从该时刻计时。日志重放一致。

未覆盖手指点击、腕上排版、传感器采集和实际断连。

## 从真机读回的检查结果

```text
PLATE85 27.2.1
synthetic 5x5
ok step 20 locked; added []
ok step 60 locked; added [20]
ok step 80 locked; added [10]
ok step 90 locked; added [5]
ok step 100 locked; added [5]
ok formal 1 unlocked; no mark
ok set 1 rest
ok rest duplicate rejected
ok set 2 rest
ok set 3 rest
ok set 4 rest
ok set 5 rest
ok swap -5 -5 -10 keep 20
ok no WOD auto-start
ok explicit WOD start
ok journal replay
received plan
ok step 20 locked; added []
ok step 60 locked; added [20]
ok step 80 locked; added [10]
ok step 90 locked; added [5]
ok step 100 locked; added [5]
ok formal 1 unlocked; no mark
ok set 1 rest
ok rest duplicate rejected
ok set 2 rest
ok set 3 rest
ok set 4 rest
ok set 5 rest
ok swap -5 -5 -10 keep 20
ok no WOD auto-start
ok explicit WOD start
ok journal replay
DONE
```
