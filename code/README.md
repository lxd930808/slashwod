# SlashWOD 工程

T01 提供 iOS / watchOS 骨架、设计色值和三个共用组件，记录见 [004](../codingplan/004-工程搭建与设计基座.md)。T02 新增纯 Swift 领域类型、schema/备份 v1 和跨设备消息契约，入口见 [领域契约说明](SlashWODCore/DOMAIN-CONTRACTS.md) 与 [005](../codingplan/005-领域模型与契约冻结.md)。T03 新增[纯函数训练状态机](SlashWODCore/SESSION-STATE-MACHINE.md)及[需求场景测试对照](Tests/需求对照表.md)；尚无持久化或设备服务。

## 实际验证环境

2026-09-20 使用 macOS 27.0（26A428）、Xcode 27.0（27A266a）、Apple Swift 6.4（swiftlang-6.4.0.34.1）、XcodeGen 2.46.0；iOS / watchOS SDK 均为 27.0。

App 最低版本为 **iOS 26.0 / watchOS 26.0**。本地包声明 macOS 26.0，供 Mac 直接运行 Core 与 SwiftUI 组件测试，无需启动模拟器。版本约定统一为 **Swift 6 语言模式**：`project.yml` 显式设置 `SWIFT_VERSION: "6"`，`Package.swift` 显式设置 `swiftLanguageModes: [.v6]`。`swift-tools-version: 6.2` 是包清单 API / 最低工具链版本（使用 `.iOS(.v26)` 等平台声明），不是 6.2 语言模式；当前实际编译器为上文的 Swift 6.4。26.0 的装机兼容性尚未验证；首轮真机仍按需求使用 iPhone 15 / iOS 27 与 Ultra 2 / watchOS 27。

没有 App 运行期第三方依赖；XcodeGen 用于生成工程，ripgrep（`rg`）用于语义色源码检查，本机均已安装。签名团队、证书和 provisioning profile 不进入仓库。

## 一条命令自检

从仓库根目录执行：

```sh
./code/scripts/check.sh
```

依次执行语义色源码扫描、包单元测试、工程生成、iOS 构建和 watchOS 构建；任一步失败即返回非零退出码。日志位于 `code/DerivedData/check-logs/`。

扫描 `SlashWOD/`、`SlashWODWatch/`、`SlashWODCore/Sources/SlashWODUI/` 的 Swift 源码，拒绝十六进制字面色值、`Color` / `UIColor` / `NSColor` / `CGColor` 直接构造、带颜色参数的 `.init` 与 `#colorLiteral`，支持跨行并报告文件与行号。仅 `SlashWODColor.swift` 和 `SlashWODColor+SwiftUI.swift` 例外。此检查保守地把这些目录中的十六进制常量当作违规，注释中的匹配也会报告；不是完整 Swift 语法分析器。

T01 的 8 项测试（含参数化用例）覆盖色表数据基线、RGB 通道、估算后缀去重、缺失与零值区分、明确成功状态及组件真实像素。ImageRenderer 结果转换为 8-bit sRGB RGBA；要求文字/图标至少 20 个不透明像素匹配预期语义色，徽标卡片至少 100 个，RGB 每通道容差最多 2/255；同时拒绝前景/卡片抗锯齿混色之外的内部颜色，防止图标正确掩盖文字错误。覆盖明暗模式与 accessibility3 字号。色表常量断言仅作为设计数据回归基线，不作为 UI 接线证据。

**T01 review 时标准自检未通过**：2026-09-20，语义色扫描通过，`swift test` 因当前会话不能写入默认模块缓存而退出 1。独立执行两端 `xcodebuild` 同样在包解析阶段受权限阻止（退出 74），不是已确认的源码编译失败。已另外使用 `swiftc` 在工作区输出编译并运行这 8 项测试，全部通过，并验证四种颜色误改均被像素断言拒绝；这不代替标准自检。完整证据与后续步骤见 [004](../codingplan/004-工程搭建与设计基座.md)。

## 标准生成、测试与构建命令

以下与自检脚本的生成、测试、构建步骤一致，使用工具默认缓存及沙箱设置；语义色扫描由脚本执行。

```sh
cd code
swift test --package-path SlashWODCore
xcodegen generate

xcodebuild -project SlashWOD.xcodeproj -scheme SlashWOD -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData/iOS \
  CODE_SIGNING_ALLOWED=NO build

xcodebuild -project SlashWOD.xcodeproj -scheme SlashWODWatch -configuration Debug \
  -destination 'generic/platform=watchOS Simulator' -derivedDataPath DerivedData/watchOS \
  CODE_SIGNING_ALLOWED=NO build
```

`project.yml` 是工程配置来源，生成的 `.xcodeproj` 不入 Git。已在不含 `.xcodeproj`、`.build`、`DerivedData` 的源码副本中生成工程，并确认重复生成及原工程的 `project.pbxproj` 完全一致。iOS target 嵌入 Watch App；Watch 的 `WKCompanionAppBundleIdentifier` 为 `com.slashwod.SlashWOD`。

## 查看占位页面

生成后用 Xcode 打开 `code/SlashWOD.xcodeproj`，选择共享 scheme `SlashWOD` 或 `SlashWODWatch`，选择对应模拟器运行。iOS 提供「今日 / 统计 / 我的」三个标签页；Watch 提供恒定深色占位页。页面仅展示「功能准备中」、估算标题、暂无数据和未确认徽标。

用户已在 iPhone 17 Pro / iOS 26.5 模拟器复现旧版背景错误；本轮修正了两端背景层级，**修复后的装机与页面像素复验未执行**。请在三个 iOS 标签页空白区分别取样：浅色应为 `#F4F2EE`、深色应为 `#0B0B0D`；Watch 恒定深色应为 `#0B0B0D`。避开文字、玻璃标签栏等覆盖区域。组件像素测试不替代导航容器、整页布局、标签切换、VoiceOver 或真机验证。

## 目录与组件契约

| 位置 | 内容 |
| --- | --- |
| `SlashWOD/`、`SlashWODWatch/` | 两端 App 入口及无业务逻辑的占位页 |
| `SlashWODCore/Sources/SlashWODCore/` | `SlashWODColor` 色值与 `Domain/` 领域契约；不依赖 UI 或设备框架 |
| `SlashWODCore/Sources/SlashWODUI/` | SwiftUI 色值转换及三个共用组件 |
| `SlashWODCore/Tests/` | Mac 直接执行的单元与组件渲染测试 |
| [Prompts/](Prompts/README.md) | 提示词约定，实际内容由 T10 编写 |
| [Fixtures/](Fixtures/README.md) | 虚构样例约定，具体数据等后续任务契约明确后添加 |

颜色以 [设计交接](../designhandoff/README.md) 为基线，功能代码使用具名 token，不写字面色值。估算标题组件现名为 `EstimatedTitleLabel`（原 `EstimatedValueLabel`，只负责标题、不接收数值），会归一化已有的连续末尾后缀，其 `text` 固定只带一个「（估算）」且无隐藏开关；缺失标签不接受数值或自定义替代文案；状态徽标必须传入 `state`，成功只能显式写为 `.success(.synced)`、`.success(.savedToHealth)` 或 `.success(.deleted)`，没有布尔、可选值、原始字符串或默认成功入口。状态在 UI 包内，只是展示契约，不核实外部操作或取代后续业务结果校验。

提示词为 `Prompts/` 下独立 UTF-8 `.txt` 文件，解析与建议分开保存；候选命名与需求约束见该目录 README。最终文件名、变量注入和加载方式由 T10 定稿，本次没有实际提示词、加载器或 AI 调用。提示词不得含密钥和真实数据，模型输出必须经 App 侧校验，改动后用虚构样例评估。

## T02 验证补充（2026-09-20）

共 25 项领域测试，包括八条不变量、全部数据类型 Codable 往返、备份兼容性、消息去重/过期判定及真实编译失败检查。本轮修复后共 33 项测试通过独立 `swiftc` 驱动执行；编译失败测试先编译正确用例，再核对 13 个非法构造的类型错误。

原始 `./code/scripts/check.sh` 本轮仍退出 1：语义色检查通过，`swift test` 在包清单阶段无法写默认模块缓存，尚未进入包源码编译；将缓存指向工作区后仍被 `sandbox-exec: sandbox_apply: Operation not permitted` 阻止。脚本后续两端构建未执行。独立测试不代替标准自检。脚本未修改，真实输出和复验步骤见 [005](../codingplan/005-领域模型与契约冻结.md#验证记录)。
