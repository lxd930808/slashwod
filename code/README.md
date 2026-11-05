# SlashWOD 工程

Xcode Cloud 的工程生成、Secret 配置与内部 TestFlight 工作流见 [云端构建说明](../docs/XcodeCloud.md)。云端通过 `ci_scripts/ci_post_clone.sh` 生成工程，本机继续使用原有脚本。

T01 提供 iOS / watchOS 骨架、设计色值和三个共用组件，记录见 [004](../codingplan/004-工程搭建与设计基座.md)。T02 新增纯 Swift 领域类型、schema/备份 v1 和跨设备消息契约，入口见 [领域契约说明](SlashWODCore/DOMAIN-CONTRACTS.md) 与 [005](../codingplan/005-领域模型与契约冻结.md)。T03 新增[纯函数训练状态机](SlashWODCore/SESSION-STATE-MACHINE.md)及[需求场景测试对照](Tests/需求对照表.md)。T05 新增独立本机持久化模块（见本文末节）；尚未接入设备服务或业务界面。

## 实际验证环境

2026-09-20 使用 macOS 27.0（26A428）、Xcode 27.0（27A266a）、Apple Swift 6.4（swiftlang-6.4.0.34.1）、XcodeGen 2.46.0；iOS / watchOS SDK 均为 27.0。

App 最低版本为 **iOS 26.0 / watchOS 26.0**。本地包声明 macOS 26.0，供 Mac 直接运行 Core 与 SwiftUI 组件测试，无需启动模拟器。版本约定统一为 **Swift 6 语言模式**：`project.yml` 显式设置 `SWIFT_VERSION: "6"`，`Package.swift` 显式设置 `swiftLanguageModes: [.v6]`。`swift-tools-version: 6.2` 是包清单 API / 最低工具链版本（使用 `.iOS(.v26)` 等平台声明），不是 6.2 语言模式；当前实际编译器为上文的 Swift 6.4。26.0 的装机兼容性尚未验证；首轮真机仍按需求使用 iPhone 15 / iOS 27 与 Ultra 2 / watchOS 27。

没有 App 运行期第三方依赖；XcodeGen 用于生成工程，ripgrep（`rg`）用于语义色源码检查，本机均已安装。签名团队、证书和 provisioning profile 不进入仓库。

## 真机签名配置

本机开发团队保存在被 Git 忽略的 `Config/Signing.local.xcconfig`：`DEVELOPMENT_TEAM = 你的团队ID`。首次配置可复制 `Config/Signing.local.xcconfig.example`；当前机器已沿用用户在 Xcode 选定的团队。共享 `Signing.xcconfig` 为两端开启自动签名，iPhone 通过 AI.xcconfig 引入，Watch 直接绑定，Debug／Release 均生效。

不要只在生成的 `.xcodeproj` 中修改 Team：`xcodegen generate`／自检脚本会重建工程。需要更换 Team 时修改本机配置文件；重新生成工程不会删除该文件。两端需使用同一个有相应权限的团队，本机仍需有有效证书与 provisioning profile。

真机签名构建验证（不安装、不发布、不自动更新开发者账户）：

```sh
xcodebuild -project code/SlashWOD.xcodeproj -scheme SlashWOD -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath code/DerivedData/device-signing build
```

该 iPhone scheme 同时构建和嵌入 Watch App；运行手表时在 Xcode 选择 `SlashWODWatch` scheme 和 Watch 设备。

## 一条命令自检

从仓库根目录执行：

```sh
./code/scripts/check.sh
```

依次执行语义色源码扫描、包单元测试、工程生成、iOS 构建和 watchOS 构建；任一步失败即返回非零退出码。日志位于 `code/DerivedData/check-logs/`。

测试读取仓库文件统一使用 `SlashWODRepositoryTestSupport.TestRepository`（优先测试 bundle，缺失时回退源码）；新增数据目录须同步该 target 的资源符号链接、`Package.swift` 的直接 `.copy(...)` 声明及定位映射。不要对含嵌套符号链接的父目录整体 `.copy`，也不要直接用 `#filePath` 推算路径；这样 Xcode Cloud 的 `test-without-building` 无需仓库源码。资源仍以 `Fixtures`、`Prompts` 和原源码为唯一来源，App 的提示词打包方式不变。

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
| [Prompts/](Prompts/README.md) | T10 解析与建议提示词、输出 schema |
| [Fixtures/](Fixtures/README.md) | T10 五类虚构输入、响应、预期与离线评估 |

颜色以 [设计交接](../designhandoff/README.md) 为基线，功能代码使用具名 token，不写字面色值。估算标题组件现名为 `EstimatedTitleLabel`（原 `EstimatedValueLabel`，只负责标题、不接收数值），会归一化已有的连续末尾后缀，其 `text` 固定只带一个「（估算）」且无隐藏开关；缺失标签不接受数值或自定义替代文案；状态徽标必须传入 `state`，成功只能显式写为 `.success(.synced)`、`.success(.savedToHealth)` 或 `.success(.deleted)`，没有布尔、可选值、原始字符串或默认成功入口。状态在 UI 包内，只是展示契约，不核实外部操作或取代后续业务结果校验。

提示词为 `Prompts/` 下独立 UTF-8 `.txt` 文件，解析与建议分开保存；T10 已实现加载器、结构化输出与校验，详见本文末节。本次没有 AI 调用；提示词效果未验证。

## T02 验证补充（2026-09-20）

共 25 项领域测试，包括八条不变量、全部数据类型 Codable 往返、备份兼容性、消息去重/过期判定及真实编译失败检查。本轮修复后共 33 项测试通过独立 `swiftc` 驱动执行；编译失败测试先编译正确用例，再核对 13 个非法构造的类型错误。

原始 `./code/scripts/check.sh` 本轮仍退出 1：语义色检查通过，`swift test` 在包清单阶段无法写默认模块缓存，尚未进入包源码编译；将缓存指向工作区后仍被 `sandbox-exec: sandbox_apply: Operation not permitted` 阻止。脚本后续两端构建未执行。独立测试不代替标准自检。脚本未修改，真实输出和复验步骤见 [005](../codingplan/005-领域模型与契约冻结.md#验证记录)。

## T05 本机持久化与保存恢复

选用 **SwiftData**，实现位于独立 `SlashWODPersistence` target；`SlashWODCore/Persistence/TrainingRepository.swift` 只增加纯 Swift 协议与错误，T02 Domain 与 T03 Session 原样保留。Swift 6 / Xcode 27 SDK 中已核对 `ModelContext.save()`／`rollback()`、`VersionedSchema`／`SchemaMigrationPlan` 接口：显式事务保存与版本化迁移满足当前单进程串行仓储需求，因此没有改用 Core Data。依据：[Apple ModelContext](https://developer.apple.com/documentation/swiftdata/modelcontext)、[Apple SchemaMigrationPlan](https://developer.apple.com/documentation/swiftdata/schemamigrationplan)。真实 SwiftData 运行验证仍受下述环境阻塞，选型尚不能视为性能或真机可靠性验收。

- `TrainingRepository` 面向 T07／T11／T14；`PersistenceDocumentStore` 是原子文档存储边界。所有入口在 `@MainActor` 串行、无 suspension；每个设备本机库由一个仓储持有。写入比较先前原始字节，旧实例报冲突，不自动合并或覆盖。暂不支持 App Extension／多进程共写。
- `LocalTrainingRepository.stage(record)` 只接受明确的 `.notSaved` 记录（由 T03 `SessionCompletion.makeRecord` 组合），首先持久化包含原 ID、结束／可靠截止、课表快照、分段和暂停等的完整检查点。首次成功仍是 `.notSaved`（重复输入则返回原有状态），**不能据此退出失败页或展示已保存**。
- 首次正式保存与用户点击重试均调用 `retry(id:)`：先将完整记录落为 `.saving`，再显式提交 `.saved`；中间任一步失败保留 `.failed` 并抛 `TrainingSaveError`，不重新调用状态机、不接收新日期、不生成新 ID。失败状态的救援写入不是自动正式重试。调用方捕获错误后停在失败页，只有用户选择重试或稍后处理才继续相应动作。
- `deferSave(id:)` 明确写入 `.deferred`，`pendingTrainings()` 包括所有非 `.saved` 记录；可用同一 ID 重试。没有自动重试、删除、健康写入、备份或同步副作用。
- `TrainingSaveError.recoveryAvailable` 与 `latestStatusPersisted` 区分完整记录能否确认从磁盘恢复、最新 failed／deferred 状态是否也已落盘。若失败状态写入也失败，重启可能读到旧 `.notSaved`／`.saving`，它们仍必须显示为待处理。若连初始及救援检查点都失败，仅本进程保留，不能承诺重启恢复。`durableRecord(id:)` 直接读取存储以核对保障；读取失败不冒报可恢复。
- `savePreparation` 原子保存单份草稿／待练槽和已使用／替换的课表身份；不读系统日期、不跨日清理、不改录入日期，不产生训练记录。调用方仍负责用户确认和图片实际文件生命周期；T05 只保存 T02 图片逻辑引用。

实际存储通过 `SwiftDataDocumentStore(url:)` 打开 App 私有目录中的库；调用方负责目录路径。关闭自动保存、CloudKit；每次写入使用专有短生命周期 context，失败回滚。以单个 SwiftData 行存储 T02 `PersistenceDocument` JSON，事务不会公开半份文档，跨字段保持一致。代价是每次重写整份文档、在主 actor 编解码，较大历史／心率曲线的延迟与空间成本需要 T21 测量；当前没有承诺高频传感器逐样本写入性能。T07 活动会话状态与系统恢复证据的序列化／接线仍须按 T03 约束单独完成，本模块处理已结束／中断结论的本地保存，不声称能恢复尚未编码的 `TrainingSessionState`。

内层版本直接使用 T02 `PersistenceDocument.currentVersion == 1`，包括默认 Foundation Date 编码。外层 SwiftData `LocalStoreSchemaV1` 与 `LocalStoreMigrationPlan` 也从 1 开始；目前没有历史版本可迁移，因此 stages 为空，不虚构 v0 迁移。0／高版本明确失败，损坏文件／模型打开失败不删库重建。未来 schema 变化需要增加具体迁移及 fixtures 后才能发布，不能靠自动降级读取。

`FaultInjectingTrainingRepository` 也直接实现 `TrainingRepository`，供上层替换依赖；通过其 `store` 配置故障，不复制生产状态规则。测试注入示例（测试 target 依赖 `SlashWODPersistenceTestSupport`，生产 App 不链接它）：

```swift
let disk = FaultInjectingDocumentStore.Disk()
let store = FaultInjectingDocumentStore(disk: disk)
let repository: any TrainingRepository = try LocalTrainingRepository(
    store: store, initialData: initialData) // 显式传入初始资料、同意与空训练列表
try repository.stage(endedRecord) // endedRecord.localSave 必须为 .notSaved
store.writes = [.succeed, .partialWrite, .succeed] // saving 成功，正式提交部分失败，救援成功
// try repository.retry(id: endedRecord.id) 将抛 TrainingSaveError。
// 重启模拟：丢弃原仓储，以 FaultInjectingDocumentStore(disk: disk) 重新初始化。
```

两端 `project.yml` 均依赖新存储 product；现有 `check.sh` 的 `swift test` 自动包含新测试 target，两端构建也会编译存储 target。**脚本没有修改。** 当前验证结果：120 项独立源码测试通过（既有 100 + T05 逻辑 20）；新增 3 项 SwiftData 实际存储测试未能执行。`check.sh` 默认模块缓存无写权限，重定向缓存后又受嵌套沙箱限制；SwiftData 宏加载同样失败，两端 `xcodebuild` 包解析失败。工程生成成功，不能据此声称包或 App 构建通过。真实输出、后续复验及风险见 [008](../codingplan/008-持久化与保存失败恢复.md)；需求对应测试见 [对照表](Tests/需求对照表.md#t05-持久化与保存失败恢复)。

## T06 跨设备同步

新增 Core 的 `DeviceSyncTransport`／`SyncCoordinator`／`SyncReceiver`，复用 T02 消息、版本判定、回执和同步状态。训练前课表使用独立 `SlashWODConnectivity` product；镜像会话实际传输与控制留给 T07。确定性假传输独立在 `SlashWODSyncTestSupport`，生产 App 不链接。协议、接线、持久化账本与边界见 [SYNC.md](SlashWODCore/SYNC.md)。

未确认始终保持 awaiting；离线遥控不排队，恢复连接不自动执行；镜像新实例先对齐、隔离旧未决操作。接收去重账本通过 T05 原子文档接口保存，需使用专属存储 URL。没有自动重试或超时阈值。两端 `project.yml` 已依赖实际 WC product；标准 `check.sh` 无改动，新包测试和 adapter 会自动纳入检查。

本轮独立逻辑验证 **142 项通过**（原 120 + T06 22），真实 WC adapter 已通过 iOS/watchOS Simulator 目标的 Swift 6 独立编译；标准 `check.sh` 与完整两端 App 构建仍受当前缓存写权限阻塞。**真实 WatchConnectivity 未做真机验证**，不能将这些结果称为完整构建或 AC-09 真机通过。真实输出与接手步骤见 [009](../codingplan/009-跨设备同步.md)。

## T07 Watch 训练设备层

新增 `SlashWODWorkout`（协议、T03 驱动、持久日志、T06 镜像传输）、`SlashWODHealthKit`（真实会话、采集、恢复与镜像）、独立假设备测试 target。说明与后续接线见 [WORKOUT-DEVICE.md](SlashWODCore/WORKOUT-DEVICE.md)，真实验证结果及完整未验证清单见 [010](../codingplan/010-watchOS训练记录.md)。iPhone 启动入口已尽早安装镜像 handler；Watch 入口已接系统恢复、Action Intent 和活动状态下的屏幕切换。业务准备／训练／保存失败页面仍由 T11／T14 接入，当前占位 App 不是完整可体验的训练流程。

标准脚本未修改。当前环境仍不能通过原样 `./code/scripts/check.sh`（默认模块缓存权限／嵌套沙箱）；补充包验证可从仓库根目录运行：

```sh
CLANG_MODULE_CACHE_PATH="$PWD/code/DerivedData/t07/cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/code/DerivedData/t07/cache" \
swift test --disable-sandbox --package-path code/SlashWODCore
```

这是不同于标准脚本的补充验证，不代表 App 构建或真机行为通过。健康写入／删除未实现；全部 HealthKit 设备行为 **未验证**。

### T13 能力档案与动作库

[能力档案说明及 128 条字段映射](SlashWODCore/ABILITIES.md)：工程内目录、别名候选、核对／确认、当前与历史、纠错／删除，以及默认 kg 的只读显示换算。入口在 `SlashWODCore/Abilities`，沿用 T02 类型；没有新增界面、AI 或补记。映射待确认项与验证证据见 [任务 011](../codingplan/011-能力档案与内置动作库.md)。

## T10 提示词与输出校验

057 补充：[parse-strength-log.zh.txt](Prompts/parse-strength-log.zh.txt) / 独立 Schema 按力量补记优先、课表补齐生成实际完成草稿，仍复用下述唯一占位符与独立 user JSON 规则。沿用 abilityParsing，不改 scopeVersion；只上传力量部分的补记、课表、默认单位与力量目录，百分比/1RM仅本机计算。详情首次打开核对页时自动识别，已编辑内容不被晚到结果覆盖；失败或无授权保留本机预填。评估见 [057](Fixtures/Evaluations/strength-log-057/README.md)，Debug模拟器场景及未执行截图说明见 [视觉核对](../docs/界面核对/057/README.md)。

实现位于 [Core/AI](SlashWODCore/Sources/SlashWODCore/AI)，沿用 T02 的 `TrainingSection`、`CourseUnitStatus`、`UsedMaterial`、`RecommendationBasis` 与 `RecommendationSet`，没有另一套依据校验或本地重量公式。两个独立提示词是 [parse-workout.zh.txt](Prompts/parse-workout.zh.txt) 与 [advice.zh.txt](Prompts/advice.zh.txt)，当前均为 v1.0.0；能力描述解析未在本任务新增。输出 schema v1 与领域持久化 v1 是不同协议，不更改领域 Codable 兼容性。

### 文件加载和变量注入（定稿）

`project.yml` 将 `code/Prompts` 整个文件夹复制进两端 App 资源。`try PromptTemplate.bundled(in: .main)` 定位目录；每次 `messages(for:)` 按用途重新用 UTF-8 读取对应 `.txt` 和 `Schemas/<用途>.schema.json`，没有缓存或源码中的备用提示词。缺文件、错编码、缺失／重复／未知占位符均失败。

唯一模板变量为 `{{OUTPUT_SCHEMA}}`，恰好出现一次，替换为对应 schema 原文后成为 **system** 消息。`AdviceRequest` 或 `WorkoutParseRequest` 用 `JSONEncoder` 的 sortedKeys／withoutEscapingSlashes 编为独立 **user** 消息；用户文字不做第二次模板替换、不拼进 system，不支持任意键值注入。目录可注入以便离线测试；实际 App 使用 bundle。编辑 `.txt` 并重新构建／启动即改变下一次组装的内容，不改业务代码；离线目录加载下一次直接生效。本版不实现联网更新提示词。

T09 内部复用形状（网关实现见本文 T09 节；业务层不直接执行以下步骤）：

```swift
let template = try PromptTemplate.bundled()
let messages = try template.messages(for: request) // request 为下述已授权上下文
// T09 将 messages.system / messages.user 传入相应角色；绝不能直接显示响应文字。
let result = try AdviceValidator.validate(responseData, request: request)
// T12 再通过同意、请求身份、课表版本、开练状态门禁，才能展示 result.recommendations。
// catch：生成失败；保留原课表、允许手动重试，不显示 responseData，不自动重试。
```

### 请求与可信上下文

- `AdviceRequest` 的公开构造器检查 AI 总开关与个人能力用于建议的同意；独立检查身体资料同意，只加入已填写的四项，缺项用 `unavailableBodyFields` 如实提示。拒绝供应商模型训练不阻断构造。昵称、心率、活动热量、历史、任意 metadata 没有编码字段；按 subjects 的 movement 过滤掉无关能力。调用方只传当前已确认能力，不传历史列表。
- `AdviceSubject` 是已确认课表的项目引用，含部分、内置动作 ID 与原文片段；片段必须出现在对应部分。T11 必须由用户核对来建立动作关联，不能从本次建议返回值反向构造校验上下文。T13 仍负责能力是否使用合法目录及当前选择。未知／歧义动作不能擅自匹配一个已知能力来获得建议。
- `WorkoutParseRequest` 只包含选定课程的来源片段；构造时检查总开关与课表解析同意。`WorkoutSource.id` 为来源 ID，`occurrence` 是**独立确认的同一处课表内容身份**，不确定时每条用不同身份。文本相同不代表同一处，正常重复组不能共享 occurrence。
- 图片字节识别、原图位置与来源单位判断属于 T09/T11 的接入和用户核对步骤。2026-09-21 修订：实际 OCR 会传入所有识别行，正式／非正式内容过滤和双语合并由解析提示词先整理，结果再交用户核对。本轮只实现基于文本来源快照的整理契约；**没有 OCR、视觉核验，也不能用同一个待验证响应自己生成来源快照来证明自己正确**。对未经核对的识别文字／单位／同一处关系，必须保留待核对状态；无法提供独立来源时不可把结果标为已验证课表。五类样例中的图片使用虚构转录，不声称完成真实多图解析。
- 以上请求构造是数据白名单与初始授权检查；请求发出前／返回后仍须 T09/T12 重新检查当前同意、已关闭的在途请求与课表生命周期。缓存旧 request 不能当作继续调用许可，正文中的用户文本也不能被用作新指令。T10 本身不包含网络实现；发送时授权与关闭隔离现由本文 T09 网关承担，T12 仍负责课表生命周期。

### 校验与展示边界

两个 schema 都要求模型不添加未知字段；建议的 Swift 校验仍严格拒绝未知字段。解析草稿容忍并忽略额外元数据，只解码固定结构，文字／单位完全从选中的输入来源重建，附加文字不进入页面。两类仍要求必需字段及精确枚举，并限制响应最大 1 MiB。建议成功字段只允许动作、值、单位、项目和依据引用；不允许任意建议文本、能力断言、医疗／健康风险／体成分字段。医疗语句即使换同义词或混进 ID／枚举也不能形成有效输出，不依赖关键词黑名单。

`AdviceValidator.validate` 校验每个项目恰好出现一次；suggested 必须引用实际提供且同动作的能力，旧课表没有 defaultWeightUnit 时，项目所在部分单位不能为 unspecified；新课表使用确认时冻结的 defaultWeightUnit，数值正且有限、单位与能力类型匹配。insufficient 的处方字段必须全空、依据为空、原因是固定枚举；不能携带具体数值。没有可用项目时返回 `.insufficientInformation`，部分可用时保留其建议与其他项目不足；任何非法输出抛错，调用方进入生成失败，不能直接显示原始 JSON。原课表作为 `originalContent` 原样保留，不保存建议为成绩、不要求采纳。

v1 建议语言支持力量重量、单项有氧配速、已知掌握情况的技巧练习。它不开放自由长文、未验证替代动作、整体配速或整体完成时间；若模型认为单项资料仍不够，必须 insufficient。App 不计算建议值、不设本地权重；超出此结构的建议需要扩展 schema 与校验后再开放。单位状态继承 T02 的**部分级别**，同一部分存在不明单位时保守地标该部分项目不足，不对局部单位可靠性作隐含猜测。

依据的 `basisIDs` 从本次请求解析为 `UsedMaterial` 原值；`actualUsed` 从结构化建议引用的动作能力、对应课表及请求中全部已授权身体字段独立构造，直接调用 **`RecommendationBasis.validate(actualUsed:)`**，拒绝多列、少列、重复、错列以及未提供依据。没有把 basisIDs 自己传回去当 actualUsed。`AdviceBasisSummary.text` 只渲染这些值快照，保持重复次数／单次最大区别，不展示模型自写依据。缺失／未授权的身体字段不推断、在 `unavailableBodyFields` 提示，也不撤掉其他有依据的建议。

这里验证的是**可观察的引用依赖与说明一致性**，无法证明模型内心真的用了哪个字段、建议值科学合理或能力记录足够支持某强度；本版要求所有提供的身体字段参与，提示词约束实际参考，真实输出质量仍须 T09 回归。不能把结构通过包装成训练安全性或医学结论。

`WorkoutParseValidator.validate` 只从引用的来源重建文字／单位状态，允许模型选择来源子集、省略截图杂字／标题／双语重复，并允许 keep 包含同分类多行；仍拒绝编造、重复引用、第四类、未证实去重及拆开已选中的 OCR 冲突。2026-09-21 用户确认采用“先宽松后严格”，双语内容默认优先中文，英文独有条件保留。同一处数值冲突必须保留全部候选，候选独立存于 `WorkoutParseReview.candidates`，不放进已选文字。结果仅供核对草稿，调用方须解决候选再走已有用户确认流程；不能忽略 candidates 直接形成正式课表。

### 离线复验

运行 `./code/scripts/evaluate-prompts.sh`（可追加报告目录），执行生产校验器的 Swift 测试，保留模板／schema／样例／实现／测试 SHA-256、真实日志和退出码。详见 [样例说明](Fixtures/README.md)、[最新记录](Fixtures/Evaluations/t10-v1-final/report.md) 与 [任务 012](../codingplan/012-提示词设计与离线评估.md)。没有模型调用，**提示词效果与视觉识别效果未验证**。标准自检仍用 `./code/scripts/check.sh`，本轮结果及权限限制写入任务记录，不将补充测试等同于两端构建通过。

## T09 AI 网关与同意门禁

业务只保存 `any AIGateway`。组合根用 `BailianAIGateway.make(enabled:grant:prompts:configuration:)` 创建直连实现，或用 `FakeAIGateway(...).gateway` 注入假网关。将来在 Core 内新增代理 backend，复用 `ConsentAIGateway`，更换组合根即可，T11／T12 不改调用代码；服务变化必须重新取得匹配 `AIServiceIdentity`（服务＋范围版本）的 `AIConsentGrant`。

- `parse(sources:receive:)` 接收用户选定、独立核对的 `WorkoutSource`；`recommend(_:receive:)` 接收本机 `AIAdviceInput`。后者不符合 `Encodable`，网关从 `AbilityProfile.selections` 提取当前项，再用 T10 **`AdviceRequest`** 过滤相关动作与身体授权；不把整个能力档案发给 backend。`WorkoutParseRequest`、两种输出 validator 和 `PromptTemplate` 直接复用 T10。
- 发送前才构造请求，中间没有 suspension。总开关、服务／范围授权与供应商用途先检查，各用途再由 T10 类型检查。没有 `send(Data)`、任意 messages、图片路径、相册枚举、URL、metadata 或完整训练记录上传入口。心率／活动热量／训练历史无请求字段；器械目标 cal 仍是 T02 已区分的动作能力指标，不是活动热量。未同意身体资料时四字段连 JSON key 都不出现，昵称始终不发送。
- 当前沿用 T10 的**来源文字整理接口**；图片识别／来源核对仍须 T11 接入，本轮不新增原图上传接口，不能把模型响应反向构造为其自身校验依据。没有宣称完成视觉识别或图片链路验证。
- 各项同意独立（034 增加能力文字解析）。百炼实现只使用按量 API 推理服务，不调用任何训练／调优接口；拒绝模型训练仍可生成已授权建议。内部 service policy 可表达“不训练”“需单独同意”“用途未知”，未知时拒绝发送，普通解析／身体同意不能替代模型训练同意。此策略与离线测试不是供应商实际行为已验证的证据。
- `setEnabled(false)` 同步移除全部在途 ID 并取消客户端任务。即使服务忽略取消、重开后才返回，也不进入结果回调。回调只含校验后的领域值或固定分类失败，在 MainActor 上检查有效性后同步调用；**T12 应在该回调内同步检查版本／开练状态并更新展示与保存，不另排无门禁延迟写回**。网关没有建议／草稿仓储权限，关闭不清空旧建议、依据或 `.outdated`；不代表服务端停止处理或删除了已发送内容。
- `retryParsing`／`retryRecommendation` 是显式手动入口，必须传当前资料，重新执行全部门禁；不缓存待重发请求。HTTP 只调用一次，超时／断网／429／5xx 均终止；没有定时器、退避或网络恢复监听。URLSession 使用 ephemeral、无 cookie／缓存／凭证共享、`waitsForConnectivity=false`，禁止所有重定向。失败状态由调用方保留，网络恢复不改变它。无法确定原因只给“生成失败”，不显示供应商原始错误正文。
- P-05 **未决**：`updateConsent` 要求显式传 `AIRecommendationRevocationHandling`，没有默认选择。它只提供“丢弃／完成在途”的技术机制，T18 在产品裁决前不能选择其中之一作为实际撤权行为；没有在途时更新同意不涉及该取舍。全局关闭的丢弃规则固定，不受此参数影响。
- T12 负责触发时机、开练冻结、版本归属及 UI 失败状态；T18 负责首次说明、保存同意和界面。本任务没有自动生成／刷新流程或业务界面。

### 本机构建配置注入密钥

1. 复制 `code/Config/Secrets.xcconfig.example` 为同目录 `Secrets.xcconfig`，在本机编辑 `SLASHWOD_BAILIAN_API_KEY`。**不要提交此文件，不要在命令参数、截图或日志中放实际密钥。** 现有 `.gitignore` 的 `**/Secrets.xcconfig` 已覆盖该路径。
2. `project.yml` 为 iPhone Debug／Release 引用共享 `Config/AI.xcconfig`，该文件先设置占位符，再可选包含本机 Secrets。iPhone 的源 `Info.plist` 只保存 `$(SLASHWOD_BAILIAN_API_KEY)`，Xcode 在构建时展开；Watch 不注入密钥。
3. 组合根通过 `try BailianLocalConfiguration.bundled()` 读取；缺失、未展开、占位值立即报 `missingConfiguration`。创建网关本身不调用模型；本轮没有创建真实 Secrets、没有注入真实凭证、没有实际模型调用。

直连安装包中的密钥仍可被提取，源代码不含密钥并不等于分发安全。**扩大分发前必须换成服务端持有密钥的代理**；P-01 同时必须闭合。

### 接口依据与验证边界

仅查阅实现所需的公开接口：固定北京现有域名 `https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions`、模型 `qwen3.8-flash`、非流式 `enable_thinking=false`、`response_format=json_object`；结构和依据仍由 T10 validator 核对。[官方 Chat 接口](https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-chat-completions)说明北京旧域名仍支持，[模型页](https://help.aliyun.com/zh/model-studio/qwen3-8-flash)列明模型能力；[官方 FAQ](https://help.aliyun.com/zh/model-studio/faq-about-alibaba-cloud-model-studio)提供不用于训练的公开声明。这些不是实际账户配置或全链路证明，不能据此把 P-01 标为完成。**按 D-02 未执行留存期限、删除方式与大陆实际链路核查；未执行真实调用、效果或地域验证。**

离线测试见 [需求对照表 T09](Tests/需求对照表.md#t09-ai-网关与同意门禁)，实际输出、构建阻塞与接手步骤见 [任务 013](../codingplan/013-AI网关与同意门禁.md)。

## T12 个性化建议时机与冻结

[AdviceCoordinator](SlashWODCore/Sources/SlashWODCore/AI/AdviceCoordinator.swift) 是 MainActor 纯协调器，注入 T09 `any AIGateway`，不连接真实服务、不做 UI、存储或网络自动重试。测试使用 `FakeAIGateway.gateway`，输出继续经过 T10 `AdviceValidator`。需求映射见 [T12 对照表](Tests/需求对照表.md#t12-个性化建议生成与冻结--ac-05ac-06)，验证及待确认见 [014](../codingplan/014-个性化建议生成与冻结.md)。

- **确认时**：传入 `ConfirmedPlan` 和 T11 已核对的 `AdviceSubject`，调用 `confirm`；编辑／取消／解析草稿不调用它。编辑或整份替换必须有新课表版本，并先标未同步；旧建议不继承到新版本。相同身份、版本与内容的重复通知不重发。
- **资料变化时**：把确认后的完整当前档案交给 `abilitiesConfirmed`；仅相关当前能力有变化才刷新。`personalProfileConfirmed` 仅在已授权的出生年月／性别／身高／体重发生变化时刷新，昵称不触发。旧建议保留并标 outdated，失败不清标识。`unavailableBodyFields` 是当前待练的缺项提示，不是另一份历史建议。
- **授权与开关**：同一设置来源经 `updateConsent` 和 `setEnabled` 进入协调器，再转给网关；不要另行直接改网关开关造成事件遗漏。P-05 的在途撤权策略必须显式指定，测试策略不代表产品默认。关闭使在途永久失效；重新开启只对当前缺少建议的正式待练发新请求。
- **失败时**：读取 `failure`／`offersManualRetry`；只有用户点击才调用 `retry`。既定的新课表、相关能力变更、重开事件仍可触发新的生成，网络恢复没有入口、队列或计时器。
- **同步与开练**：同步事实经 `updateWatchSync` 更新，不触发生成。T03/T07 使用当前 `pendingPlan` 完成正常开始门禁与实际启动，权威开始成功后在同一 MainActor 事务中把 T03 的 `TrainingStartSnapshot` 交给 `trainingDidStart`，中间不得 await；启动失败不调用。跨设备接线必须使用 Watch 实际开练快照，不能用响应到达时的手机建议重建。此入口校验身份、版本、内容并移出待练槽、取消请求；不保存可变的本次或历史建议。训练及复盘只读 T03/T02 原快照，包含开练时的 generating／失败／outdated 状态。

这里只提供纯逻辑接线边界和 T03 组合测试，尚未接入 T18 界面、T05 持久化事务或真实跨设备开练通知。重启恢复不能把载入旧 `ConfirmedPlan` 当成新的用户确认事件来调用 `confirm`；相关恢复装配留给集成任务，须保持已有快照和建议。

## T08 + T11 录入、草稿与解析核对

「今日 → 录入训练」打开 Capture；可拍照、选择最多 5 张图片或手动填写。已有草稿会提供继续／明确放弃入口；取消保留草稿。Review 由 T02 的三个 `TrainingPart` 生成三个文本框；冲突需要用户选择，不再核对课表单位。2026-10-13（051）：无单位重量按确认时重量显示偏好冻结为 defaultWeightUnit，数字后紧跟单位才用原文单位，同段不传播；后续切换设置不改课表或建议。旧数据缺字段继续读取并保留原提示。确认成功落盘后才触发 T06 同步与 T12 建议；本任务只提供结果状态，不包含 T14 首页课表与复盘。

核心入口是 [CaptureCoordinator](SlashWODCore/Sources/SlashWODCore/Capture/CaptureCoordinator.swift)，UI 和组合根在 [Capture](SlashWOD/Capture)。`DraftFiles` 的私有目录不参与备份；图片用 UUID 引用，候选／动作关联使用草稿版本的恢复文件。先写恢复文件，再由 T05 原子更新草稿指针；缺失恢复文件时阻止确认而不丢弃候选。确认／明确放弃先落盘，再清理图片；清理失败可重试，启动会清理已完成目录。移出选择的图片也在最终确认／明确放弃时统一清理，不持有相册删除接口。

图片在设备端通过 Vision 识别，T09 只接收课程来源文字；不同图片位置不凭文字相同认作同一处，仅完全相同的图片字节可共享来源身份。OCR 候选仍需用户核对，单位保持未明确，用户也可逐项标明文本已有单位／不涉及重量。不自动将自由文本匹配成动作能力；可在对应分类下明确关联内置动作，经确认一起交给 T12。

**当前实际 App 的 AI 尚未启用**：T18 尚未提供服务与范围版本授权，P-01 仍未闭合。本组合根不从历史四个同意布尔值伪造有效 grant，不会发送真实课程。已配置密钥时装配关闭的百炼网关；未配置时使用关闭的假网关，并明确提示不可用。手动录入可用；真实 AI 待 T18/P-01 接线，离线流程测试通过已授权假网关。`CaptureServices` 只在无在途请求的初始化中传 T12 必需的撤权参数，不代表裁决 P-05。

T14/T18 接手请复用同一 `CaptureServices.repository`、协调器及网关。T09／T06 交付后，组合根事件装饰器先让既有协调器核实结果，再调用 `refreshConfirmedEffects` 保存匹配的当前版本。冷启动不会将旧待练内容当作新确认来生成建议；恢复待练同步、真实 Watch 接收／启动对齐由后续集成衔接。

验证、环境受限时的补充命令、未做真机项目及待确认事项见 [015](../codingplan/015-录入草稿与解析核对.md)。本轮未修改 `check.sh` 来跳过检查，未声称完整 App 构建或界面验收通过。

## T14 + T15 复盘与补记

首页展示当前待练内容、录入日期、同步与个人建议状态；「统计 → 日期 → 训练详情 → 编辑」查看完整统计状态并补记。主动选择「用于更新能力档案」后，先保存补记，再选择内置动作、填写指标并核对；确认成功切到「我的」查看独立能力历史。完整接线、手动核对与上游集成边界见 [TRAINING-REVIEW.md](SlashWODCore/TRAINING-REVIEW.md)。虚构组件图与本轮检查证据见 [016](../codingplan/016-训练后复盘与补记.md)。

常规验证仍是 `./code/scripts/check.sh`。在不能写用户级缓存或创建工具嵌套沙箱的 coding-agent 环境中，可显式使用：

```sh
SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh
```

此选项将编译缓存放在 `code/DerivedData/`，关闭 SwiftPM／编译器自身的嵌套沙箱和 Xcode 的 manifest 缓存；仍受宿主沙箱限制，不跳过四项检查，也不更改签名或工程默认配置。Xcode 专用选项已在本轮 Xcode 27 环境验证，未来工具链升级须重新核对。

### T16 / T17 健康与备份

健康协议、执行日志、防重复与所有者删除协调见 [HEALTH-BACKUP.md](SlashWODCore/HEALTH-BACKUP.md)。训练详情提供删除确认；未完成的健康删除在统计页有手动重试入口。备份使用 `LocalTrainingRepository.exportBackup()` / `importBackup(Data)`，文件选择与设置页交给 T18。

`./code/scripts/check.sh` 会在 `CODEX_SANDBOX=seatbelt` 的受限环境默认使用仓库内缓存和现有受限构建选项，仍执行完整检查；也可显式使用 `SLASHWOD_CONSTRAINED_BUILD=1`。普通环境保留原默认路径，`SLASHWOD_CONSTRAINED_BUILD=0` 可显式关闭自动检测。构建通过不代表真实健康读写或界面操作验收通过。


### AI 动作关联（027）

图片解析同时返回内置动作引用；明确匹配预填，歧义只作为候选。编辑核对页可使用「AI 关联动作」补全已有课表，原文／分类／单位不变；关联名称可查看、移除或手动修正。全部仍需确认课表才进入建议流程，相关能力不足时不猜测。确认动作引用保存在 `ConfirmedPlan.subjects`，旧数据缺省为空；同步状态与建议更新、备份恢复保留该字段。输入只有本次课表来源及公开动作目录，沿用课表解析授权。

### 029 个人建议文字版

建议提示词 v2.0.0 输出 `{version:2,text}`，展示单段文字；新结果不要求 basisIDs。缺少动作关联/能力记录时仍允许请求，只发送已授权的相关资料。客户端检查版本、非空和 4000 字符上限，不对自然语言事实作自动核实。旧结构化数据继续读取；文字保存在建议集，随同步及开练快照保存。评估见 `Fixtures/Evaluations/ai-advice-029`。


### 034 能力文字解析

- 「我的 → 用一段话描述你的能力 → AI 解析并核对」与「统计 → 训练详情 → 补记 → 用于更新能力档案」共用百炼能力解析；补记可逐部分选择，补记本身先保存。
- 首次需单独选择能力文字解析用途；设置可撤回。老数据缺少 `abilityParsing` 时按 false 解码，原有用途同意不改变，备份不迁移授权。暂停、撤权、取消和离开页面丢弃晚到结果。
- 仅编码本次选定文字和公开目录；复用北京端点／qwen3.8-flash／单次请求，不附带现有档案或身体资料。服务未配置、无网络、超时、非法输出都保留输入，可手动重试、本地提取或手动补充。
- 提示词唯一来源为 `Prompts/parse-ability.zh.txt`，配套 `Schemas/parse-ability.schema.json`。加载规则与 T10 相同。候选必须引用来源原文和目录 ID；字段缺失留空，不能推算 1RM。用户确认前不落库，默认仅保存历史，设为当前必须主动选择。
- 真实模型虚构样例和离线回放见 [034 评估](Fixtures/Evaluations/ai-ability-034/README.md)。验证调用使用本机现有配置，凭证不写入评估文件。
- 模拟器 Debug `SLASHWOD_VISUAL_AUDIT=abilities-ai` 使用独立临时库与虚构文字，允许用户在界面明确同意后调用真实百炼；不连接 Watch／HealthKit，不读真实库。其他视觉核对模式仍禁用外部 AI，Release／真机不识别该环境变量。


### 035 模型配置与活动热量展示

编辑 `code/Config/AI.xcconfig` 的 `SLASHWOD_BAILIAN_MODEL = qwen3.8-max`，重新 Build 即可生效（不是运行中热更新）。课表解析、个人建议、能力文字解析共用；可改回 `qwen3.8-flash`，也可填写已开通且支持当前非思考 JSON 协议的百炼模型。密钥继续放在被 Git 忽略的 `Secrets.xcconfig`；若该文件也设置模型，会覆盖共享配置。模型名无效或服务不支持时明确失败，不自动切到另一模型。

模型名通过 Info.plist 注入请求、授权身份与用户说明。模型变化后原服务收据不匹配，需重新核对 AI 用途，已有训练／能力／建议不删除。提示词仍只有 Prompts 中的独立文件。

所有活动热量（iPhone／Watch实时、完成页、训练列表／详情、日／月汇总）显示向下取整后的整数，例如 413.049999 → 413 kcal。存储、同步、健康写入与汇总继续保留原始精度；月度先相加再取整。暂停及跨暂停边界无法可靠拆分的样本仍排除，不按比例猜算；其状态不再引发“数据不完整”提示，其他采样缺失、中断仍保留。历史记录不迁移，按新规则立即展示。

Debug Simulator 的 `SLASHWOD_VISUAL_AUDIT=energy` 为独立虚构长小数／暂停状态截图样例，不读取真实库或调用 AI／健康服务。验证见任务035。

### 036 动漫 App 图标

两端图标分别位于 `SlashWOD/Assets.xcassets/AppIcon.appiconset` 和 `SlashWODWatch/Assets.xcassets/AppIcon.appiconset`；由 `project.yml` 的 `ASSETCATALOG_COMPILER_APPICON_NAME` 指定。使用用户确认的动漫原稿缩放成1024×1024不透明PNG，系统生成各尺寸。更新后重新 Build／Run 安装到对应设备即可查看。验证记录见 `../codingplan/036-动漫图标接入.md`。

## 047 Watch 待同步记录补发

Watch 启动、回到前台或手机恢复可达时，自动重试已保存但尚未获手机回执的记录；新待练课表不会隐藏首页「待同步训练」入口。正常结束后无需点击完成页「完成」来提交记录。原 v1 出站箱直接兼容；查看手机统计确认实际到账，未确认期间保留原记录。传输和后台限制见 [同步说明](SlashWODCore/SYNC.md#047-后备通道评估与设备边界)及 [047 任务](../codingplan/047-Watch训练记录补同步.md)。

相关回归：`swift test --package-path code/SlashWODCore --filter RecordDeliveryTests`（仓库根目录）；完整验证继续使用 `./code/scripts/check.sh`，未修改签名配置。


### 053 Jev 课表解析试验

默认 `Config/AI.xcconfig` 中 `SLASHWOD_PARSE_PROVIDER = bailian`，现有百炼行为保持。仅试验时将其改为 `jev` 后重新 Build；「录入训练」解析及核对页「AI 关联动作」并行使用 OpenRouter `typesafe/jev-1.13` 分类、百炼关联动作，个人建议、能力文字解析继续百炼。未知 provider 明确配置失败，不自动切供应商。

OpenRouter 密钥只填写在本机、被 Git 忽略的 `Config/Secrets.xcconfig` 的 `SLASHWOD_OPENROUTER_API_KEY`，仅在 Debug 构建由 iPhone Info.plist 注入；Watch 不注入密钥。Release（Archive／TestFlight）使用 `Config/AI-Release.xcconfig`：固定 `bailian` 并清空 OpenRouter 密钥，本机切到 `jev` 也不会进入发布包；`scripts/testflight.sh` 上传前再核对包内 provider 与密钥，不符即停止。不要把密钥放到共享配置或命令行。`project.yml` 已配置资源与占位符，重新生成沿用 `Signing.xcconfig` / 忽略的 `Signing.local.xcconfig`，不改变签名方式。

切换后必须重新确认 AI 用途；服务身份为 `openrouter-jev-1.13-api`、scopeVersion 2（旧 Jev 同意也需重新确认），收据同时记录用于动作关联及建议/能力解析的百炼模型身份。授权页面只切换供应商说明文字，录入/核对交互和三类文本框保持。恢复 bailian 并 Build 同样重新比对收据，不删除既有课表/建议。

Jev 输入只有完整课表的 id/occurrence/text 与本地切段，不含动作目录。每段一题 segment、每行 omit / bilingual_dup 两题，按实际题数每批最多 2048 题（已实测预算，非 API 硬上限）；通常一次请求完成。分组始终来自 Jev，任一 Jev 批次失败整次失败。并行百炼使用原提示词和请求，整份校验通过后只取动作；仅保留 Jev keep 行、且 ID 属于本次公开目录的关联。百炼失败或 15 秒内未完成，照常交付 Jev 分组、动作留空；默认百炼独立模式超时和行为不变。暂停、撤权、取消或服务变化同时取消两路，不交付半份或晚到结果。

模板为独立的 [jev-parse-workout.zh.json](Prompts/jev-parse-workout.zh.json) v3.0.1；切段词表 v2.0.0、双语省略阈值 0.80。纯拼装与合并后照常经过 `WorkoutParseValidator`；occurrence 重复/冲突规则、原文及单位保持。评估、真实备份只读入口及离线回放见 [053 评估](Fixtures/Evaluations/jev-053/README.md)。这是实验配置，地域/留存/用途核查未完成，不改变正式百炼选择。真机体验由产品经理验收。

### 061 课表后台同步

不可达时课表通过 WatchConnectivity 最新上下文投递，手机显示“已发出，打开手表即可查看”；只有 Watch 持久接收回执才显示已同步。手机重启可核对迟到回执，Watch 训练结束后补处理最新课表。实现、Apple 依据及真机清单见 [061](../codingplan/061-课表后台同步到Watch.md)。受限环境仍运行 `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh`；编译契约测试的 swiftc 子进程也沿用该开关（仅关闭工具嵌套沙箱，不改变宿主权限或签名）。

### 066 准备状态

今日顶部卡片可切到第四个「准备」tab，展示本地三档训练强度参考、恢复／负荷／连续天数分项和 7 日趋势。准备页点击「读取睡眠与恢复数据」独立申请健康读取；无数据和基线不足时负荷侧仍可用。设置 → AI 与准备页都可管理「上传恢复数据用于 AI 建议」，默认关闭；开启后百炼仅选择同档位措辞，不改变结论或课表建议重量。恢复样本不写入 App 备份。

规则、阈值试验与真实验证状态见 [066](../codingplan/066-准备状态与训练建议.md#codex-实现与交接2026-11-03)。虚构阈值试验、7 种模拟器入口和待执行测试见 [Readiness fixtures](Fixtures/Readiness/README.md)。本轮在 Linux 环境无法执行 Swift、Xcode 和设备验证；原始自检仍是 `./code/scripts/check.sh`，没有修改检查脚本或宣称两端构建通过。
