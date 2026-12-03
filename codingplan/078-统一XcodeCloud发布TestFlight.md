# 078：统一 Xcode Cloud 发布 TestFlight

状态：待验收（2026-12-03）

## 目标与变更

- 内部 TestFlight 统一由 Xcode Cloud 上传和分发，避免本机时间戳构建号与云端计数器撞号或影响测试员看到的版本。
- 云端 post-clone 将纯数字 `CI_BUILD_NUMBER` 写入共用的 `Config/Signing.local.xcconfig`，使归档使用与云端分发相同的构建号。变量缺省时沿用工程默认值，遗留的云端 `SLASHWOD_BUILD_NUMBER` 被忽略。
- 本机上传脚本只用于应急，须同时设置 `SLASHWOD_EMERGENCY_LOCAL_UPLOAD=1` 和纯数字 `SLASHWOD_BUILD_NUMBER`。应急上传前后均提示调整云端 `Next Build Number` 或在下一版提升版本号。
- 产品 Swift 代码无改动；按产品经理要求将 `code/project.yml` 的 `MARKETING_VERSION` 由 `0.1.1` 升至 `0.1.2`（清场隔离历史本机时间戳包），`CURRENT_PROJECT_VERSION` 默认值仍为 `1`。

## 验证

- `bash -n code/ci_scripts/ci_post_clone.sh` 与 `bash -n code/scripts/testflight.sh` 均退出 `0`，无输出。
- `python3 code/scripts/test-xcode-cloud-bootstrap.py` 通过 10 项测试，覆盖合法、缺省、空及非法构建号、遗留变量、签名和 Secret 配置、工程生成与 Homebrew 流程。
- `python3 code/scripts/test-testflight-guardrails.py` 通过 4 项测试，覆盖默认拦截、构建号必填及格式校验、向归档传递指定构建号。两组测试均在临时目录使用替身工具。
- `./code/scripts/check.sh` 的语义色检查通过，随后因 Linux 环境没有 Swift 以 `127` 退出。真实 XcodeGen、macOS `xcodebuild`、签名、包内构建号对照、云端上传和真机安装待验证。仅本地提交，未推送远端或触发发布。

## Lead 验收（2026-12-03）

- 逐文件审阅全部改动并独立复跑：`bash -n`（两份脚本均通过）、`python3 code/scripts/test-xcode-cloud-bootstrap.py -v`（10/10 通过）、`python3 code/scripts/test-testflight-guardrails.py -v`（4/4 通过）、`git diff --check` 与 `git diff --exit-code -- '*.swift'`（均通过）。
- 仓库侧改造验收通过，无阻断问题；按产品经理确认将 `MARKETING_VERSION` 升至 `0.1.2` 并完成本地提交，真机 / macOS 构建与 Xcode Cloud 实际归档分发待推送后实测确认。
