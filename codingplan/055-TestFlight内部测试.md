# 055：首次 TestFlight 内部测试

- 状态：待验收（构建已上传，待内部测试员安装验收）
- 负责人 / agent：Claude Code（原计划交给 Codex；以完全访问权限启动 Codex 被权限检查拦截，2026-10-25 用户改为由 Claude 直接打包上传）
- 分支 / worktree：`release/055-testflight`（`../slashwod-055`，基于 main a1f1c04）
- 最后更新：2026-10-25

## 用户目标

把当前 main（含 054 Apple 运动类型按阶段归类）发到 TestFlight，供内部测试员在真机上安装验收。

## 已确认决定（2026-10-24 用户确认）

- 代码：main + 054。
- 课表解析使用百炼（`SLASHWOD_PARSE_PROVIDER = bailian`，即仓库提交版本）；用户本地的 jev 试验配置不进入此包。
- 只发给 App Store Connect 内部测试员，不提交外部 Beta 审核。
- 已知并接受：百炼 API Key 通过 Info.plist 打进安装包，拿到包的人可以提取；因此只限内部测试员。
- 「遗留与未决事项」中 P-06（分发人数／方式）仍未定；本次仅为内部测试，不代表已决定对外分发。

## 待确认与假设

- App Store Connect 记录已建（2026-10-25 用户截图确认）：名称 slashwod，套装 ID `com.slashwod.SlashWOD`，Apple ID 6826799379，iOS App「1.0 准备提交」。上传的构建版本号仍为 `0.1.0`；还没有已上架版本，TestFlight 可以接收。
- 版本号 `0.1.0`；构建号在打包时通过命令行覆盖为时间戳（两端一致），不修改 `project.yml`。

## 实现计划与进度

- [x] 发布前自检 `./code/scripts/check.sh`
- [x] 新增 `code/scripts/testflight.sh` 与 `code/Config/ExportOptions.plist`，以后可直接重复执行
- [x] Archive（Release，含 Watch App）并上传 App Store Connect
- [x] 记录结果与内部测试员安装步骤

## 验证记录

- 2026-10-25 `./code/scripts/check.sh`：首次运行有 1 项失败，是 053 的 `JevHybridTests.bothStartBeforeEitherFinishesAndUseSameSources`。该测试单独连续运行 6 次均通过，失败出在全量测试负载下的 100 ms 计时断言，与本次打包内容无关。整套重跑后全部通过：573 项测试，iOS 和 watchOS 构建均成功。
- `./code/scripts/testflight.sh`：Archive 成功，`EXPORT SUCCEEDED`，`Upload succeeded`。
  - 版本 `0.1.0`，构建号 `202610251807`，iPhone 与 Watch App 的构建号一致。
  - 包内课表解析服务为 `bailian`。
  - Archive 路径：`code/DerivedData/testflight/202610251807/SlashWOD.xcarchive`（Git 已忽略）。
- 包内未设置 `ITSAppUsesNonExemptEncryption`，App Store Connect 会要求在网页上回答出口合规问题。
- 未执行：在 TestFlight 中安装，以及 App Store Connect 的处理状态，需要用户在网页和设备上确认。

## 交接

- 内部测试员安装：
  1. 等 App Store Connect →「TestFlight」中构建 202610251807 处理完成，通常需要几分钟到半小时。
  2. 如提示「缺少出口合规证明」，点开回答：App 只通过系统 HTTPS 访问网络，未使用自定义或非豁免加密，选择不使用非豁免加密的选项。
  3. 在「内部测试」群组中添加测试员和该构建，测试员在 iPhone 的 TestFlight App 中安装。
  4. Watch App 随 iPhone App 一起安装；如手表没有自动装上，在 iPhone「Watch」App 的「可用 App」里手动安装。
- 风险：百炼 API Key 在包内可被提取，只限内部测试员；对外分发前须改为网关方式（P-06、D-01）。053 有一项计时测试在高负载下偶发失败，建议另开小任务加宽时间窗口。
- 下一步：内部测试员安装，按 054 记录验收 Apple 运动类型拆分。以后发新构建，在仓库根目录运行 `./code/scripts/testflight.sh`。
- 相关提交：`release/055-testflight`，已合并本地 main，未推送。
- 2026-10-26：两端 Info.plist 新增 `ITSAppUsesNonExemptEncryption = NO`（project.yml 维护）。依据：App 仅经系统 URLSession 使用 HTTPS，源码无 CryptoKit/CommonCrypto/Security 自有加密，无第三方运行期依赖；与用户在 App Store Connect 选择“不属于上述任意一种算法”一致。之后上传不再需要回答出口合规问题；若引入自有加密需重新评估。
