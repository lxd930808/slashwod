# 060 心率负荷验证

2026-10-27，全部为虚构数据，没有读取真实训练库或调用 AI。

## 数学与阈值

运行：

    python3 code/Fixtures/Evaluations/heart-rate-load-060/compare_peak_thresholds.py

| 已知区间 | 10秒门槛 | 15秒门槛 |
| --- | ---: | ---: |
| 130 bpm背景中的10秒210 bpm尖峰 | 210 bpm | 130 bpm |
| 130 bpm背景中的15秒210 bpm平台 | 210 bpm | 210 bpm |
| 130 bpm背景中的1秒210 bpm孤立尖峰 | 130 bpm | 130 bpm |

选择15秒；领域测试另验证包含两端观测的最低值、暂停／缺失切断、单点210→130不取210。该门槛是保守工程规则，不代表生理学有效性验证。

## 模拟器截图

iPhone 17 Pro，iOS 26.5，独立模拟器“SlashWOD 060 心率负荷核对”。文件名 detail / statistics / settings 分别对应详情、统计、个人资料；light / dark / large-type 对应浅色、深色、最大辅助字号（accessibility-extra-extra-extra-large）。大字号界面纵向滚动，AdaptiveRow 自动堆叠。

启动场景（只在 DEBUG + simulator 编译生效，使用独立临时虚构库、禁用设备同步及生产 AI）：

    SIMCTL_CHILD_SLASHWOD_VISUAL_AUDIT=heart-load-detail xcrun simctl launch <SIMULATOR_ID> com.slashwod.SlashWOD
    SIMCTL_CHILD_SLASHWOD_VISUAL_AUDIT=heart-load-statistics xcrun simctl launch <SIMULATOR_ID> com.slashwod.SlashWOD
    SIMCTL_CHILD_SLASHWOD_VISUAL_AUDIT=heart-load-settings xcrun simctl launch <SIMULATOR_ID> com.slashwod.SlashWOD

修改场景前先结束本模拟器里的该 App，再以新环境变量启动。设置场景自动定位最大心率卡片。正常运行不加载这些虚构记录。

## 真实能力限制

未执行 Watch 真机训练、胸带对照、医学／运动生理效度验证；模拟器截图和纯计算测试不能替代这些验证。未执行 TestFlight 发布，由 Claude Code 后续接手。
