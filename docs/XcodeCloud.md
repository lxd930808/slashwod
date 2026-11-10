# Xcode Cloud 构建与内部 TestFlight

## 本次报错与修复

Cloud Build 2 拉取 main `c0b9cee` 后，依赖解析报 `code/SlashWOD.xcodeproj does not exist`。项目使用 XcodeGen，生成工程不提交 Git；本机的 `check.sh` / `testflight.sh` 会先生成工程，云端此前没有执行这一步。

`code/ci_scripts/ci_post_clone.sh` 现在负责：

1. 检查云端团队与百炼配置。
2. 使用环境现有 XcodeGen；没有时通过 Homebrew 安装。最低版本由 `code/project.yml` 的 `minimumXcodeGenVersion` 检查。
3. 写入 Git 忽略的临时 `Signing.local.xcconfig` / `Secrets.xcconfig`。
4. 在 `code/` 下生成 `SlashWOD.xcodeproj`，再让 Xcode Cloud 继续解析依赖和构建。

Apple 规定 `ci_scripts` 与工程/工作区同级，因此这里是 `code/ci_scripts/`。日志显示的相对路径 `ci_scripts/ci_post_clone.sh` 不是要求把脚本放在仓库根目录。脚本需有可执行权限，并提交到工作流实际构建的分支。

## 在 App Store Connect 设置工作流

进入 SlashWOD → Xcode Cloud → 编辑当前工作流。

- 分支：修复所在分支；修复合入主干后使用 `main`。重试旧提交 `c0b9cee` 不会带上新脚本，需启动修复提交的新构建。
- 工程：`code/SlashWOD.xcodeproj`；scheme：`SlashWOD`。
- 环境：添加 `SLASHWOD_BAILIAN_API_KEY`，值填写 Mac 本机已有的百炼 API Key，勾选 **Secret**。不要把密钥发到聊天或提交到仓库，不需要 OpenRouter 密钥。
- Actions：添加 iOS **Archive**，选择 **TestFlight (Internal Testing Only)**。现有日志是 `CI_XCODEBUILD_ACTION=build`，普通 Build 只编译，不能代替发布用的 Archive。
- Post-Actions：添加内部 TestFlight 分发，选择已有内部测试组。

云端使用 `CI_TEAM_ID` 生成两个 target 的团队配置；证书与 provisioning 交给 Xcode Cloud 的签名流程，不上传 Mac 私有证书。Release 仍由 `AI-Release.xcconfig` 固定百炼并清空 OpenRouter Key。构建缺少百炼密钥时允许普通 Build 编译并提示 AI 不可用；Archive 则提前失败，避免发布无法调用 AI 的安装包。

## 加 Test 动作

### 为什么不能直接加

Xcode Cloud 的 Test 动作是对一个 scheme 跑 `xcodebuild test`，跑的是该 scheme 的 Test 动作里列出的 test target。本仓库的测试全部在 SwiftPM 包 `SlashWODCore` 里（`SlashWODCoreTests`、`SlashWODUITests`、`SlashWODPersistenceTests`、`SlashWODSyncTests`、`SlashWODWorkoutTests`），应用工程本身没有 test target；而 `project.yml` 原先写 `scheme: {}`，生成的 `SlashWOD` scheme 不含任何可测项。此时在云端加 Test 动作会得到一个不跑任何用例的结果，比不加更坏——绿色但无意义。

### 仓库侧改动（已提交）

`code/project.yml` 的 `SlashWOD` target 下把包的五个 test target 挂进 scheme：

```yaml
    scheme:
      testTargets:
        - package: SlashWODCore/SlashWODCoreTests
        - package: SlashWODCore/SlashWODUITests
        - package: SlashWODCore/SlashWODPersistenceTests
        - package: SlashWODCore/SlashWODSyncTests
        - package: SlashWODCore/SlashWODWorkoutTests
```

`package: {包名}/{target 名}` 是 XcodeGen 的 Testable Target Reference 写法，用于引用本地 Swift Package 的 test target。XcodeGen 会把它们同时加入 scheme 的 build targets 与 test 列表，scheme 生成为 shared（Xcode Cloud 只能用 shared scheme）。

`SlashWODWatch` 的 scheme 不加测试：这些包测试在 watchOS 上没有运行价值，且 watchOS 模拟器跑包测试在云端另有限制，两端共用代码由 iOS 侧一次覆盖。

### 在 App Store Connect 配置

App Store Connect → SlashWOD → Xcode Cloud → 编辑工作流 → Actions → 加号 → **Test**：

- Scheme：`SlashWOD`
- Test Plan：没有 `.xctestplan` 文件，此处选「所有测试」/ 默认，即跑 scheme 里列出的全部 test target
- Destination：iOS Simulator，建议选最新 iPhone 机型（部署目标 iOS 26）。只选一个机型，多选会成倍延长构建时间
- 要覆盖率就勾 Code Coverage；当前仓库没有覆盖率门槛要求

**Post-Action 的条件是工作流整体成功，不是所属动作成功。**（2026-11-10 构建 11 实测更正）Archive - iOS `SUCCEEDED`、Test - iOS `FAILED` 时，工作流整体为 `FAILED`，Post-Action `TestFlight 内部测试 - iOS` 状态为 `SKIPPED`，构建不会分发。

因此「测试不过就不分发」是 Xcode Cloud 的默认行为，无需额外配置。反过来说，Test 一旦失败（包括偶发失败）就发不出 TestFlight，没有「Archive 成功就先发」的旁路。此前本节与 [codingplan/070](../codingplan/070-云端构建号.md) 记录的「两者都失败才算工作流失败」「Archive 成功即分发、不等 Test」均为错误推测，已作废。

需要让 Test 失败不阻断分发时，唯一办法是把 Test 动作的 `isRequiredToPass` 关掉（该字段 API 可写），但这会让云端绿灯失去意义，不建议。

### 两点预期风险

1. 这些测试此前只在 macOS 上由 `code/scripts/check.sh` 的 `swift test` 执行过。改走 iOS Simulator 后，编译目标从 macOS 变成 iOS，`SlashWODUITests` 里多处 `#if os(macOS)` 分支会改走另一条路径，可能出现新的编译错误或断言失败。这不是回归，是首次在 iOS 上执行。
2. 包测试经 Xcode scheme 跑，首次构建时间会明显增加（693 个 `@Test` 函数）。

## 接续构建号


云端 post-clone 脚本自动使用 `date +%Y%m%d%H%M` 生成 12 位构建号，并将 `CURRENT_PROJECT_VERSION` 与 `DEVELOPMENT_TEAM` 一起写入 Git 忽略的 `code/Config/Signing.local.xcconfig`。iOS 与 watchOS 共用这份签名配置，因此使用同一个构建号，覆盖 `project.yml` 中的默认值 `"1"`。

无需在 App Store Connect 编辑 Next Build Number，也不依赖 `CI_BUILD_NUMBER`。需要指定构建号时，可设置工作流环境变量 `SLASHWOD_BUILD_NUMBER`；值必须为纯数字，非法时脚本直接失败且不打印该值。未设置或为空时按日期生成。同一分钟内重复发布时需另指定更大的构建号。

**注意：云端分发包的构建号不是这里生成的值。** Xcode Cloud 会在导出前用自己的 run number（`10`、`12`…）改写它，仓库侧不可控，详见下方「TestFlight 分发」。本节的规则只对本机 `testflight.sh` 上传的包完全成立。

**构建号大小决定测试员看到哪个包。** 同一 `CFBundleShortVersionString` 下，TestFlight App 向测试员展示构建号最大的那个。2026-11-10 构建 12 成功分发进内部组 `nice` 且状态为「正在测试」，但测试员看不到——因为 `12` 小于 `0.1.0` 下本机上传的 `202611051651`，App 认为已是最新。解决办法见 [codingplan/071](../codingplan/071-云端语义色像素测试偶发失败.md) 的「版本号升到 0.1.1」一节。

本机 `code/scripts/testflight.sh` 的构建号规则不变，同样默认按日期生成并允许 `SLASHWOD_BUILD_NUMBER` 覆盖。不要在 Cloud 脚本里执行它；云端由 post-clone 脚本写入构建号，由 Archive/Post-Actions 管理签名和分发。

## 验证与排错

- 新构建应显示执行 post-clone 脚本，并出现 `Xcode Cloud project ready: code/SlashWOD.xcodeproj`。
- 然后依赖解析、构建/Archive 应继续执行；若还有签名或依赖错误，按该新错误处理，不能因生成成功就视作发布成功。
- 成功完成 Archive 和内部测试 Post-Action 后，再检查 TestFlight 构建处理及安装。
- Linux 可运行 `bash -n code/ci_scripts/ci_post_clone.sh` 和 `python3 code/scripts/test-xcode-cloud-bootstrap.py`。后者仅用替身命令验证脚本编排与配置处理，不执行真实 XcodeGen、Xcode、签名或上传。

## 官方依据

- [Writing custom build scripts](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts)：脚本目录、命名与执行阶段。
- [Environment variable reference](https://developer.apple.com/documentation/xcode/environment-variable-reference)：`CI_TEAM_ID`、`CI_XCODEBUILD_ACTION`。
- [Creating a workflow that builds your app for distribution](https://developer.apple.com/documentation/xcode/creating-a-workflow-that-builds-your-app-for-distribution)：Archive、内部 TestFlight 与 Post-Actions。
- [Setting the next build number for Xcode Cloud builds](https://developer.apple.com/documentation/xcode/setting-the-next-build-number-for-xcode-cloud-builds)：构建号、设置入口和角色权限。

2026-11-03 核查官方文档。当前环境只能完成脚本级验证，真正云端构建及分发待执行。

## TestFlight 分发（2026-11-09 实测）

构建 10（提交 `d7cfd6c`）是第一次经 Xcode Cloud Archive 分发，实测结论：

**Archive 动作的 `buildDistributionAudience = INTERNAL_ONLY` 不等于已分发。** 它只标记「限内部测试、不走外部 Beta 审核」。构建 10 完成后 `internalBuildState` 停在 `READY_FOR_BETA_TESTING`，`betaGroups` 关系为空，测试员看不到。把构建显式加入内部组后状态才变为 `IN_BETA_TESTING`。

**组级 `hasAccessToAllBuilds` 不足以自动纳入 Xcode Cloud 的构建。** 内部组 `nice` 本就是 `hasAccessToAllBuilds = true`，构建 10 仍未被自动加入。

**分发目标无法经 App Store Connect API 配置。** `ciWorkflows` 的动作对象字段固定为 `actionType`／`buildDistributionAudience`／`destination`／`isRequiredToPass`／`name`／`platform`／`scheme`／`testConfiguration`，没有指定测试组的字段；`/v1/ciWorkflows/{id}/betaGroups` 与 `/v1/ciWorkflows/{id}/relationships/betaGroups` 均返回 404。

因此要让后续构建自动分发，须由用户在网页上配置一次：

App Store Connect → SlashWOD → Xcode Cloud → 编辑工作流 `Default` → `Archive - iOS` 动作 → Post-Actions → 添加 **TestFlight Internal Testing** → 选择内部测试组（当前为 `nice`）。

配置前的替代办法：用只读之外有写权限的 API 密钥，对每个新构建执行
`POST /v1/betaGroups/{groupId}/relationships/builds`，body 为 `{"data":[{"type":"builds","id":"<buildId>"}]}`，成功返回 204。该组 `autoNotifyEnabled = true`，加入后会自动通知测试员。

### 构建号

分发包的构建号由 Xcode Cloud 用自己的 build run number 改写，发生在 xcodebuild 之后、导出之前，仓库侧无法控制；唯一控制点是 Settings → Build Number → Edit Next Build Number（需 Admin／App Manager，API 无端点）。证据与推导见 [codingplan/070](../codingplan/070-云端构建号.md)。
