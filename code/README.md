# SlashWOD 工程

T01 提供 iOS / watchOS 骨架、设计色值和三个共用组件，记录见 [004](../codingplan/004-工程搭建与设计基座.md)。T02 新增纯 Swift 领域类型、schema/备份 v1 和跨设备消息契约，入口见 [领域契约说明](SlashWODCore/DOMAIN-CONTRACTS.md) 与 [005](../codingplan/005-领域模型与契约冻结.md)。T03 新增[纯函数训练状态机](SlashWODCore/SESSION-STATE-MACHINE.md)及[需求场景测试对照](Tests/需求对照表.md)。T05 新增独立本机持久化模块（见本文末节）；尚未接入设备服务或业务界面。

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
