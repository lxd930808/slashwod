# T21 真机验收材料入口

**材料准备完成不代表验收开始。全部真机用例初始状态：未执行。由产品经理执行并填写结论。** 自动测试、Mac 文件往返、组件渲染和 generic Simulator 构建均不等于真机通过。

材料基线：`feat/m1-训练闭环`，代码提交 `a97ab18`；材料日期 2026-09-21。工程声明版本 0.1.0（1），实际安装版本及代码差异须另填。依据为主需求 AC-01…AC-25、HealthKit 核查 7.1–7.7、任务 004–021；当前可操作入口另按源码核对，旧任务“占位页”说法不用于描述已补齐的 Watch 页面。

## 使用顺序

1. 按本页安装并填写[记录模板](记录模板.md)的环境栏。先保留一份空白模板，复制到本地验收目录填写；健康截图、设备标识和含实际采样的备份不进 Git。
2. 阅读[虚构样例说明](样例与辅助场景.md)，把 `samples/` 中 JSON 放进 iPhone「文件 → 我的 iPhone」可选位置；白板样例可抄到纸上拍摄。只在专用空白验收库导入，避免污染日常统计。
3. 先做[AC 执行清单](AC-执行清单.md)的无密钥路径：AC-01～03 → AC-07～10 的 Watch 子项 → AC-24 无建议路径 → AC-13～22。AI 成功分支及未提供入口标为阻塞，继续其他子项。
4. 按[遗留汇总与未决事项](遗留与未决事项.md)补做权限、后台、恢复、文件往返与可访问性。表内每个编号可直接作为记录模板的“子项编号”。
5. 一条 AC 有多个子项时分别记结果。只有全部必需子项有真机／相应服务证据且未决依赖已闭合，才能写整项通过。部分通过、阻塞、未执行都不能折算成整项通过。

## 安装到 iPhone 15 + Ultra 2

此处是执行说明，本轮没有安装或申请设备权限。首轮基准为 iPhone 15／iOS 27、Apple Watch Ultra 2／watchOS 27；记录设置中显示的**完整版本和 build**。工程最低声明 26.0，不代表 26.0 已实测。Mac 既有构建环境为 Xcode 27.0（27A266a）、Swift 6.4、XcodeGen 2.46.0；实际安装时以支持设备系统的 Xcode 为准。

1. 两设备先在 iPhone 的 Watch App 完成配对；解锁并保持靠近，打开蓝牙和 Wi-Fi。USB 连接 iPhone 与 Mac，设备上选择信任；Xcode 的设备管理窗口确认两设备可用。
2. Xcode → Settings → Apple Accounts 登录用于开发签名的 Apple 账户。准备可为两 App ID 提供 **HealthKit entitlement** 的开发团队、Apple Development 证书和包含对应设备的 provisioning profile。使用自动签名，让 Xcode 注册／更新配置；若团队权限或 capability 不支持，由项目签名负责人处理，不能通过移除 HealthKit 或关闭签名来装机。当前仓库没有指定 Team ID，也没有证书。
3. 按 Xcode 提示在 iPhone／Watch 的「设置 → 隐私与安全性 → 开发者模式」打开并完成重启确认；若选项尚未出现，先完成 Xcode 配对。界面名称随系统可能变化，以设备提示为准。[Apple 装机说明](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)、[开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)。
4. 在仓库根目录终端执行以下命令（缺 XcodeGen 时先由开发环境负责人安装；不需要产品经理修改 Swift）：

   ```sh
   xcodegen generate --spec code/project.yml
   open code/SlashWOD.xcodeproj
   ```

5. Xcode 左侧选项目，分别选 `SlashWOD` 与 `SlashWODWatch` target → Signing & Capabilities：同一 Team、Automatically manage signing；确认两端均有 HealthKit，Watch 保留 `workout-processing` 后台模式，两端均有健康读写用途说明。[Apple HealthKit 配置](https://developer.apple.com/documentation/healthkit/setting-up-healthkit)。
6. 默认 Bundle ID 为 `com.slashwod.SlashWOD` 与 `com.slashwod.SlashWOD.watchkitapp`；若不可注册，由开发人员换为团队唯一的成对标识，并同步 Watch 的 `WKCompanionAppBundleIdentifier` 指向 iPhone ID。不要只改一端。签名可在生成工程本机设置，重新运行 XcodeGen 会覆盖工程设置，装机前重新核对；不要提交个人签名资料。
7. 选择 scheme `SlashWOD`，运行目标选实际 iPhone 15，点击 Run。再选 scheme `SlashWODWatch`，目标选已配对的 Ultra 2，点击 Run；两端必须来自同一次代码基线。若手表未出现，检查配对、开发者模式和 Xcode 设备连接；不要把模拟器安装当替代。
8. 打开手机看到「今日／统计／我的」，手表看到待同步或开始准备界面。第一次测试拒绝权限时先不要“全部允许”；按 AC-01、辅助 H01 分支逐项设置。正常训练只在必要训练写权限可用时开始，拒绝不能降级为只计时。
9. 日常后台／恢复验收前停止 Xcode 调试连接，再从设备桌面打开 App；调试器连接状态写入记录。受控崩溃探针另注明调试版本，不能把调试器 Stop 当成系统崩溃证据。

`./code/scripts/check.sh` 构建的是不签名的通用模拟器产物，不能直接装到真机。安装成功只说明可启动，仍不是任何 AC 自动通过。遇签名失败，记录 Xcode 错误、team/capability 是否匹配，勿记录密钥或证书内容。

## 当前没有 AI 密钥：可用范围

| 当前可尝试的本地功能（均待真机验收） | 当前不能验证的功能／原因 |
| --- | --- |
| 手动三类课表、单草稿续录、待练编辑／替换；相机及相册选图、设备端 OCR 来源核对 | 百炼成功解析、真实冲突整理／去重质量、真实推荐及真实请求在途行为：未配置密钥 |
| 已确认内容同步到 Watch、无建议开练及 Watch 屏幕控制、结束、记录交付和复盘 | iPhone 开练尚受 7.2 门槛；手机实时镜像展示及遥控未完成组合根配置，与密钥无关 |
| 个人资料、授权开关、显示单位、补记后手动核对更新能力、已有能力只读查看 | 独立能力新建／纠错／删除／选历史为当前完整 UI 尚缺；不能宣称“能力手动维护全可用” |
| 备份导出／导入、已有建议随备份保留、健康保存与删除（另受权限和连接约束） | 导入旧建议不等于成功生成新建议；AI 关闭／开关可操作不等于真实取消请求已通过 |

当前 `CaptureServices` 未配置时使用立即返回 `missingConfiguration` 的网关，提示“AI 服务尚未配置，可先手动填写”，不会返回假成功。设置页已存在独立同意接线，旧 README 中“T18 尚未提供授权”的历史说明不作为当前状态。OCR 是设备端文字识别，随后百炼整理仍会因无密钥失败，不能把来源识别算作完整解析成功。

后续真实 AI 验收由开发人员复制 `code/Config/Secrets.xcconfig.example` 为同目录 `Secrets.xcconfig`，仅本机填写 `SLASHWOD_BAILIAN_API_KEY`，重新构建安装 iPhone；Watch 不注入密钥。密钥不进提交／截图／日志，不要求试用者自己配置。启用相应用途仍须明确同意，只用本包虚构资料。P-01 内部试用核查暂缓不等于已符合留存要求；扩大分发前须闭合 P-01 并按既有计划迁移服务端密钥。当前任务不配置密钥或调用服务。

## 已知不能靠产品经理操作解决的前置缺口

| 编号 | 缺口与影响 | 当前处理 |
| --- | --- | --- |
| G01 | iPhone 发起开始未开放；待 7.2 通过后实现（AC-07、24） | Watch 路径可执行；手机开始子项阻塞 |
| G02 | `PhoneWorkoutMirrorService` 虽注册系统 handler，但 App 未调用 `configure`，无手机实时训练控制页面（AC-05 冻结跨端、07～10、13、24，H03） | 不指导寻找手机暂停／结束／实时心率；待接线后执行相应步骤 |
| G03 | 能力档案只读，完整编辑／删除／历史转当前入口缺失（AC-01 能力、15、16、22） | 可用补记核对添加虚构能力，导入样例可核查显示与合并；缺失入口单列 |
| G04 | Watch 仅下一非空部分；跳过非空阶段交互未定（AC-07）；“稍后处理”与持久待处理导航未完整接入（AC-11） | 不用连续切换冒充跳过；不把重试按钮等同于稍后处理 |
| G05 | 无用户可用的崩溃／磁盘失败／乱序／丢回执／健康结果未知探针开关（AC-04～06、09、11～13、18～19、25） | 需要开发准备隔离探针及脱敏事件证据；相关分支标“阻塞：待探针”，不让产品经理填满磁盘或修改代码 |
| G06 | 无系统恢复回调的遗留会话保持“训练状态待核对”；跨手机重装／换机来源迁移未定（AC-12、20、24） | 保留状态，不设任意超时；新手机恢复到原 Watch 的开始子项可能阻塞 |
| G07 | 首次交付快照之后，健康补存状态增量回传未实现（AC-18、24） | 分别核对 Watch、iPhone、健康 App；手机旧状态不能算一致性通过 |

这些缺口是材料中的阻塞记录，不是本任务的功能实现范围。其余产品未决项见集中表，包括 P-01／03／04／05／08、T19 D01–D10。
