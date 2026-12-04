# 078：AI 代理服务与 Apple App Attest 公测安全

- 状态：服务端、客户端代码、CI 门禁与本机 Python 测试完成；待 Mac/Xcode Cloud 执行 Swift 编译单测与真机 App Attest 联调
- 日期：2026-12-04

## 目标

为 TestFlight 外部公开测试消除发布包内嵌 DeepSeek API Key 的泄露与刷量风险：
1. 新增自有 VPS 可部署的 Python AI 代理服务（`server/ai-proxy/`），API Key 仅存于服务端环境变量。
2. 引入 Apple App Attest 真机硬件证明（首次 `attestKey` + 每请求一次性 challenge & 绑定请求体的 `generateAssertion` + 原子单调 `signCount` 防重放），叠加单设备 RPM/日限流与全站每日总请求硬熔断。
3. 改造 iOS 客户端与 Release / Xcode Cloud / TestFlight 构建配置，彻底禁止 Release 包内嵌 DeepSeek API Key。

## 关键变更

- **服务端**（`server/ai-proxy/`）：
  - `attestation.py`：纯 Python RFC 8949 CBOR 解码、ASN.1 DER 解析（提取叶子证书扩展 OID `1.2.840.113635.100.8.2` nonce 与 P-256 公钥未压缩点）及 OpenSSL X.509 链验签与 ECDSA-SHA256 Assertion 验签。
  - `app.py`：`/healthz`、`/api/v1/ai/challenge`、`/api/v1/ai/attest`、`/api/v1/ai/chat/completions`；SQLite WAL 原子消费 challenge、原子推进 `sign_count`、单设备 RPM/日限流与全局每日熔断；模型白名单与零正文日志。
  - `test_ai_proxy.py`、`README.md`：完整动态 PKI 密码学测试与 VPS/Nginx 部署指南。
- **客户端与核心包**：
  - `code/SlashWODCore/Sources/SlashWODCore/AI/AIGateway.swift`：新增 `AIServiceIdentity.deepseekProxy(model:)`，与旧直连服务身份隔离，确保切换代理后重新核对授权。
  - `code/SlashWODCore/Sources/SlashWODCore/AI/AIProxyAttestation.swift`：新增 `AIProxyConfiguration`、`AppAttestDriver` / `AppleAppAttestDriver`、`KeychainAppAttestKeyStore`（`AfterFirstUnlockThisDeviceOnly`）与 `AppAttestRequestSigner`。
  - `code/SlashWODCore/Sources/SlashWODCore/AI/DeepSeekAIGateway.swift`：复用 `DeepSeekBackend` 支持代理路由与后台会话，`401 + X-SlashWOD-Auth-Error: device_not_attested` 自动重置并最多重注册一次；`DeepSeekRecoveryWordingService` 同步支持代理。
  - `code/SlashWOD/Capture/CaptureServices.swift`：优先启用 `AIProxyConfiguration`；Release 构建编译期禁用直连 `DeepSeekLocalConfiguration` 回退。
  - `AIDataDisclosureView.swift` / `AIConsentView.swift`：代理模式下透明告知数据经由 SlashWOD 安全代理转发且不留存正文。
  - `code/SlashWODCore/Tests/SlashWODCoreTests/AI/AIProxyGatewayTests.swift`：新增配置校验、跨语言 `clientDataHash` 向量、首次 Attest + 复用、自动重注册恢复与授权隔离单测。
- **配置与发布门禁**：
  - `code/Config/AI-Release.xcconfig` 改为独立引入 `Proxy.local.xcconfig`，不再引入 `Secrets.xcconfig`；新增 `code/Config/Proxy.local.xcconfig.example` 并忽略 `**/Proxy.local.xcconfig`。
  - `code/project.yml`、`code/SlashWOD/Info.plist` 新增 `SlashWODAIProxyURL`。
  - `code/ci_scripts/ci_post_clone.sh` 改为校验并转义写入 `SLASHWOD_AI_PROXY_URL`（`https:/$()/`），忽略旧 `SLASHWOD_DEEPSEEK_API_KEY`。
  - `code/scripts/testflight.sh` 归档核验新增 HTTPS 代理地址必选校验，并阻断任何真实 DeepSeek API Key 混入发布包。
  - `docs/XcodeCloud.md` 同步更新云端环境变量配置说明。

- **同馆计划分享（`server/box-channel/` + 客户端 + 部署）**：
  - `server/box-channel/app.py`：新增 `/healthz`、SQLite 分级限流（读/建馆/发布/领取与全站日上限）、移动端分享落地页（一键复制口令 + `slashwod://` 唤起），以及可选共享 `ai-proxy.sqlite3` 的 `BoxAttestVerifier`（写接口真机 App Attest 校验，浏览器落地页与读接口保持免签公开）。
  - `URLSessionBoxChannelGateway.swift` / `CaptureServices.swift`：写接口（`create`、`publish`）自动复用 `AppAttestRequestSigner` 签名并在 `device_not_attested` 时单次自动重注册；Release 构建要求 `SlashWODBoxServerURL` 为 HTTPS。
  - `ci_post_clone.sh` / `AI.xcconfig` / `AI-Release.xcconfig` / `Proxy.local.xcconfig.example`：支持独立配置并自动转义 `SLASHWOD_BOX_SERVER_URL`。
  - 新增 `server/README.md` 单台 VPS 同域一体化部署指南（Nginx 分流 + systemd 模板）。

## 验证记录

- 本机（Linux / Python 3.14.8 / OpenSSL 3.6.5）已执行并通过：
  - `python3 -m unittest discover -s server/ai-proxy -v`（6/6 通过，含真实 X.509 链、nonce、ECDSA-SHA256、防重放、防篡改与双层限流熔断）
  - `python3 -m unittest discover -s server/box-channel -v`（8/8 通过，含限流、落地页与共享 App Attest 写校验）
  - `python3 code/scripts/test-xcode-cloud-bootstrap.py -v`（12/12 通过）
  - `python3 code/scripts/test-testflight-guardrails.py -v`（4/4 通过）
  - `bash -n code/ci_scripts/ci_post_clone.sh && bash -n code/scripts/testflight.sh`（通过）
- 待 Apple 环境验证（本机无 Swift / Xcode 工具链）：
  - 在 Mac 或 Xcode Cloud 执行 `./code/scripts/check.sh`（覆盖 `AIProxyGatewayTests` 与两端构建）。
  - 在 Apple Developer Portal 为 `com.slashwod.SlashWOD` 启用 **App Attest** 能力后，使用真机 TestFlight 包联调真实 Apple Root CA 证书链校验与后台续传。
