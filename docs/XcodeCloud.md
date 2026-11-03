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

## 接续构建号

现有版本 `0.1.0` 已上传构建 `202611021518`，本次 Cloud 日志编号为 `2`。继续发布同一个版本时，应接续之前的编号：

App Store Connect → SlashWOD → Xcode Cloud → Settings → Build Number → Edit Next Build Number，填写大于已上传最大构建号的整数；若最新仍为 `202611021518`，可从 `202611021519` 开始。此后由云端递增，不再按日期生成。编辑需要 Admin 或 App Manager 权限。

不要在 Cloud 脚本里执行 `testflight.sh`，它是 Mac 本机发布入口；云端由 Archive/Post-Actions 管理构建号、签名和分发。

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
