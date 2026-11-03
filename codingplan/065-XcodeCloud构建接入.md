# 065：Xcode Cloud 构建接入

- 状态：进行中
- 负责人 / agent：Codex
- 分支：`fix/xcode-cloud-bootstrap`
- 最后更新：2026-11-03

## 用户目标与问题

用户已连接 Xcode Cloud，希望从 Linux 推送代码后由云端构建并分发 TestFlight。Cloud Build 2 在 main `c0b9cee` 失败：依赖解析前找不到 `code/SlashWOD.xcodeproj`。

根因：工程由 `code/project.yml` 经 XcodeGen 生成，`.gitignore` 排除了生成的 `.xcodeproj`；本机构建脚本会生成，云端尚无 post-clone 脚本。日志同时显示 `CI_XCODEBUILD_ACTION=build`，仅修复工程生成不等于已配置 TestFlight 分发。

## 范围与验收

- 新增 `code/ci_scripts/ci_post_clone.sh`，云端解析依赖前安装/调用 XcodeGen，生成正确路径的工程。
- 使用云端团队标识设置两个 target 的签名团队；不提交个人证书或配置。
- 从 Secret 环境变量注入百炼密钥，不输出密钥；Release 继续只使用百炼且不含 OpenRouter 密钥。
- 记录工作流 Archive、TestFlight、构建号接续和 Secret 设置步骤。
- 验证脚本成功/缺配置/依赖安装失败等路径；真实 Xcode Cloud 构建和 TestFlight 分发另行验收，不以 Linux 桩测试代替。

## 进度与验证

- [x] 检查失败日志、工程生成与忽略规则、现有发布/签名配置。
- [x] 实现云端启动脚本及操作说明。
- [x] 脚本验证与交接。
- [ ] 修复进入工作流构建的分支后，验证真实 Xcode Cloud Build / Archive / TestFlight。

## 已知约束

- 当前 Linux 环境无 Xcode/XcodeGen，不能执行真正的 Apple 构建。
- 之前上传过时间戳构建号 `202611021518`；云端编号应高于此前已上传构建号，避免后续上传被拒。
- 用户需在 App Store Connect 配置 Secret 和工作流分发目标；Agent 未操作该账户。

## 实现与验证记录

- `code/ci_scripts/ci_post_clone.sh`：与工程路径同级，已有可执行权限；自动安装缺失的 XcodeGen，生成工程并检查 `project.pbxproj` 存在。
- 团队使用 `CI_TEAM_ID`；百炼 Key 使用 `SLASHWOD_BAILIAN_API_KEY` Secret，临时写入 Git 忽略的配置，权限限制为仅当前用户读写，不输出值。Archive 缺密钥时提前停止，普通 Build 提示 AI 不可用后仍可编译。
- `docs/XcodeCloud.md` 与 `code/README.md`：说明脚本路径、Secret、Archive、内部 TestFlight、接续构建号，以及必须启动新提交的构建而非重跑旧提交。
- 2026-11-03 通过 Apple 官方文档核查脚本同级目录、云端变量、Archive/Post-Actions 和构建号设置；官方来源见操作说明末尾。网页工具未返回可读取正文，补用只读方式获取 Apple 官方 Markdown 正文。
- `bash -n code/ci_scripts/ci_post_clone.sh`：通过。
- `python3 code/scripts/test-xcode-cloud-bootstrap.py`：7 项通过，覆盖生成路径/团队/私有文件权限、不泄漏虚构 Key、安装缺失生成器、安装失败停止、Archive 缺密钥停止/普通 Build 降级、非法配置、生成器未产出工程、本机误运行不改配置。
- `git diff --check`：通过。
- 未执行：真正的 XcodeGen 生成、Swift/Xcode 构建、云端签名与上传、TestFlight 安装。当前 Linux 无 Apple 工具链；替身测试只证明脚本编排，不证明 Apple 云端成功。

## 交接

2026-11-03 用户确认已添加百炼环境变量，并要求“你再发布试试”，授权本次修复合并 main 并推送，以 main 的 push 启动条件重试云端构建。沿用版本 `0.1.0`，不新增 GitHub Release 或版本标签。

本机再次执行 Shell 语法检查、7 项脚本替身测试及差异空白检查均通过。GitHub CLI 未登录，尝试只读查询检查状态时返回需认证；当前没有可用的 App Store Connect 会话或 API 凭证，不能从本机确认云端是否成功启动、签名或分发，也不能替用户修改工作流。

接续步骤：推送 main 后，在 Xcode Cloud 查看对应新提交的 post-clone / Archive 结果。用户已报告 Secret 添加完成；Archive/内部 TestFlight Post-Action、构建号设置仍未核实。任务保持进行中，不把 Git 推送等同 TestFlight 上传成功。
