# 076：AI 轻量错误码诊断日志与全量迁移 DeepSeek（`deepseek-flash`）

- 状态：编码与自动化自检完成，待审查与真机验收
- 分支 / worktree：`feat/076-deepseek-diagnostics`（`.worktrees/076-deepseek-diagnostics`，基于 `main` `a069082`）
- 负责人 / 协作分工：**Antigravity** 负责方案设计、计划拆解、代码审查与验收；**Codex（`gpt-6.2-sol` + `fast`）** 负责编码与自动化测试实现
- 最后更新：2026-12-01

---

## 一、产品经理已确认决定（2026-12-01）

1. **轻量本地错误码与分类诊断日志**：
   - 失败提示末尾直接附带简短错误码，例如：`AI 返回内容未通过核对（E-ADV-PART）`，方便真机复现时通过截图快速定位失败原因。
   - 同时写入本机轻量诊断日志（系统 `os.Logger` + 本机内存/文件环形缓冲区），**严禁记录任何敏感正文、课表/能力/健康数据或 API Key**，仅记录时间戳、用途、模型名、思考强度、耗时、HTTP 状态码、`finish_reason`、错误码及校验失败的轻量结构标签（如非法 key 名）。
2. **模型与服务商全量切换为 DeepSeek**：
   - **替换范围**：全部 5 个 AI 功能（课表文字与白板原图视觉解析、个性化训练建议、能力文字解析、力量完成记录智能预填、准备状态恢复文案润色）以及 Debug / Release / Xcode Cloud / TestFlight 构建配置**全部替换**为 DeepSeek API（`https://api.deepseek.com/chat/completions`），移除阿里云百炼与 OpenRouter（Jev）试验后端及配置。
   - **模型与模式**：使用 `deepseek-flash`，开启**思考模式**（`"thinking": {"type": "enabled"}`）与 **JSON Output**（`"response_format": {"type": "json_object"}`）。
   - **思考强度（`reasoning_effort`）按场景区分**：
     - **需要精准的场景 → `"high"`**：课表解析（文字/OCR 及白板原图视觉直读）、个性化训练建议。
     - **需要快速反应的场景 → `"low"`**：能力文字解析、力量完成记录智能预填、准备状态恢复文案润色。

---

## 二、详细技术设计

### 2.1 模块 A：轻量错误诊断码与本机诊断日志（`AIDiagnostics.swift`）

在 `code/SlashWODCore/Sources/SlashWODCore/AI/AIDiagnostics.swift` 新增：

1. **`AIDiagnosticCode: String, Codable, Equatable, Hashable, Sendable`**（简短、可读、稳定）：
   - **传输与网络**：
     - `netOffline = "E-NET-OFFLINE"`（无网络 / 连接中断）
     - `netTimeout = "E-NET-TIMEOUT"`（请求超时）
     - `netRedirect = "E-NET-REDIRECT"`（后台会话发生重定向或响应 URL 变更）
     - `netSize = "E-NET-SIZE"`（HTTP 响应体超限）
     - `netURL = "E-NET-URL"`（其他 `URLError`）
   - **HTTP 与信封解析**：
     - `http401 = "E-HTTP-401"`、`http403 = "E-HTTP-403"`（认证/权限）
     - `http429 = "E-HTTP-429"`（限流）
     - `http5xx = "E-HTTP-5XX"`（服务端 5xx）
     - `httpOther = "E-HTTP-OTHER"`（400 等其他非 200 状态）
     - `envDecode = "E-ENV-DECODE"`（Chat Completions 外层 JSON 无法解码或 `choices.count != 1`）
     - `envFinish = "E-ENV-FINISH"`（`finish_reason != "stop"`，如 `length` / `content_filter`）
     - `envEmpty = "E-ENV-EMPTY"`（`content == nil`、纯空白/全空格——覆盖 DeepSeek JSON mode 空格填充特性、或超 1 MB）
   - **业务输出校验**：
     - `jsonDecode = "E-JSON-DECODE"`（模型返回的 `content` 无法按目标 JSON 解码，含字段类型不匹配或 `null` 值）
     - `jsonKeys = "E-JSON-KEYS"`（缺必填键或出现未定义额外键）
     - `advPart = "E-ADV-PART"`（建议 `parts` 含未知板块名或原课表为空的板块）
     - `advEmpty = "E-ADV-EMPTY"`（建议段落为空、超 4000 字或旧课表单位校验剔除后无剩余段落）
     - `advSync = "E-ADV-SYNC"`（异步返回 `originalContent` 与当前待练计划不一致）
     - `parseSchema = "E-PARSE-SCHEMA"`（课表解析校验失败）
     - `abilitySchema = "E-ABILITY-SCHEMA"`（能力解析校验失败）
     - `strengthSchema = "E-STRENGTH-SCHEMA"`（力量补记解析校验失败）
     - `recWording = "E-REC-WORDING"`（准备状态文案档位或白名单校验失败）
   - **配置 / 门禁 / 输入 / 取消**：
     - `cfgMissing = "E-CFG-MISSING"`（缺 API Key、模型配置无效或 Prompt 模板加载失败）
     - `authDisabled = "E-AUTH-DISABLED"`、`authConsent = "E-AUTH-CONSENT"`、`authService = "E-AUTH-SERVICE"`、`authTraining = "E-AUTH-TRAINING"`
     - `reqInput = "E-REQ-INPUT"`、`reqCancelled = "E-REQ-CANCELLED"`、`unknown = "E-UNKNOWN"`

2. **`AIGatewayFailure` 演进（兼容现有 `==` 与 `switch` 语法）**：
   - 将 `AIGatewayFailure` 改为 `public struct AIGatewayFailure: Error, Equatable, Hashable, Sendable`：
     - `public enum Kind: String, Equatable, Hashable, Sendable`（保留原有全部 16 个 case）。
     - `public let kind: Kind`、`public let diagnosticCode: AIDiagnosticCode?`。
     - 保留全部 16 个无参静态属性（如 `.invalidResponse`、`.offline` 等）用于兼容所有既有调用与断言，并新增带诊断码的便捷构造（如 `.invalidResponse(.advPart)`、`.generationFailed(.httpOther)` 或 `withCode(_:)`）。
     - `==`、`hash(into:)`、`~=` 按 `kind` 比较，确保既有 `switch error { case .offline: ... }` 和 `#expect(throws: AIGatewayFailure.invalidResponse)` 全部兼容，同时新增测试可直接验证 `failure.diagnosticCode` 与 `failure.message`。
     - `baseMessage: String` 保持原有中文提示；`message: String` 在 `diagnosticCode` 非空时返回 `"\(baseMessage)（\(code.rawValue)）"`，为空时返回 `baseMessage`。
     - 提供 `public static func retryableMatch(forDisplayMessage message: String) -> AIGatewayFailure?`，按基础文案前缀匹配（忽略末尾 `（E-...）`），供 `AdviceCoordinator.restore` 使用，保证带错误码的持久化失败记录在重启 App 后仍可手动重试。

3. **精准传递细分错误码**：
   - `AIOutputError` 扩展支持携带可选 `AIDiagnosticCode`（或新增 `case invalid(String, code: AIDiagnosticCode? = nil)`），在 `requireKeys` 传 `.jsonKeys`，`decodeAI` 捕获 `DecodingError` 时映射为 `.jsonDecode`（`AIOutputError` 自身透传）。
   - `AdviceValidator.validate`、`WorkoutParseValidator.validate`、`VisualWorkoutParseValidator.validate`、`AbilityParseValidator.validate`、`StrengthLogParseValidator.validate`、`RecoveryWordingValidator.validate` 分别在关键校验失败点传入精准的 `AIDiagnosticCode`（如 `advPart`、`advEmpty`、`parseSchema`、`abilitySchema`、`strengthSchema`、`recWording`）。
   - `ConsentAIGateway` 在 `catch` 校验错误时，优先提取 `AIOutputError` 携带的 `code` 构造成 `AIGatewayFailure.invalidResponse(code)`，并在每次请求失败时写入一条 `AIDiagnosticsLog` 记录。
   - `AdviceCoordinator.generate` 在 `originalContent != current.content` 时返回 `.invalidResponse(.advSync)`；`ReadinessCoordinator.updateWording` 失败时也附带错误码并写诊断日志（保留本地文案降级不变）。

4. **轻量本机诊断日志（`AIDiagnosticsLogger`）**：
   - 使用 `os.Logger(subsystem: "com.slashwod.SlashWOD", category: "AI")` 输出单行结构化非敏感日志（`.public` 仅用于纯枚举/数字字段：`purpose`、`model`、`effort`、`code`、`httpStatus`、`finishReason`、`durationMs`、`detailTag`；严禁打印请求/响应正文、课表文本、用户信息或 Key）。
   - 同时维护线程安全的本机近期记录缓冲（最近 50 条 `AIDiagnosticEvent`，并支持可选落盘 JSON Lines 文件 `ai-diagnostics.jsonl` 到应用私有目录，排除备份、超出上限自动裁剪，提供读取接口便于后续设置页查看或导出排障）。

---

### 2.2 模块 B：DeepSeek 全量替换（`DeepSeekAIGateway.swift` 及配套）

1. **服务身份与配置**：
   - `AIServiceIdentity`：
     - 新增 `public static let deepseek = deepseek(model: "deepseek-flash")` 与 `public static func deepseek(model: String) -> AIServiceIdentity`（`service: "deepseek-\(model)-api", scopeVersion: 1`）。
     - 移除 `AIServiceIdentity.jev` 与 `AIServiceIdentity.bailian`（仅在需要测试老收据不匹配升级触发重授权时直接构造 `AIServiceIdentity(service: "bailian-beijing-qwen3.8-max-api", scopeVersion: 1)`）。
   - `DeepSeekLocalConfiguration`（替代 `BailianLocalConfiguration`）：
     - `modelName(in bundle: Bundle = .main)` 读取 `SlashWODDeepSeekModel`，默认 `"deepseek-flash"`。
     - `bundled(in bundle: Bundle = .main)` 读取 `SlashWODDeepSeekAPIKey` 与 `SlashWODDeepSeekModel`（可选 `SlashWODDeepSeekVisionModel`，空则沿用 `model`）。
     - 沿用严格校验：模型名正则校验；拒绝空 Key、`"LOCAL_ONLY_REPLACE_ME"`、未展开 `"$("`、含换行符；`description` / `debugDescription` 脱敏。

2. **DeepSeek API 请求与响应规范（`DeepSeekBackend` + `DeepSeekRecoveryWordingService`）**：
   - 固定端点：`https://api.deepseek.com/chat/completions`（无重定向，不自动回退其他地址）。
   - 请求体字段（JSON）：
     - `model`: `configuration.model`（图片直读用 `configuration.visionModel`，默认同为 `deepseek-flash`）
     - `messages`: 标准 OpenAI 兼容格式；视觉直读为 `content: [{type:"text",...}, {type:"image_url", image_url:{url:"data:image/jpeg;base64,..."}}]`
     - `stream`: `false`
     - `thinking`: `{"type": "enabled"}`
     - `reasoning_effort`: 按用途自动映射：
       - `.parseWorkout`（文字与视觉）、`.advice` → `"high"`
       - `.parseAbility`、`.parseStrengthLog`、`.recoveryWording` → `"low"`
     - `response_format`: `{"type": "json_object"}`
     - **不发送** `enable_thinking`、`temperature`、`top_p`、`presence_penalty`、`frequency_penalty`；不设过小的 `max_tokens`（使用 DeepSeek 思考模式默认 64K 上限，避免思维链导致 JSON 截断）。
   - 响应解析与防护：
     - HTTP 响应体上限放宽至 `4_194_304`（4 MB，为 `reasoning_content` 留余量），单条最终 `content` 仍限 `1_048_576`（1 MB）。
     - 兼容解码 `choices[0].message.content`（允许响应中存在 `reasoning_content` 字段并自动忽略，不记入正文日志）。
     - `finish_reason != "stop"` → `AIGatewayFailure.invalidResponse(.envFinish)`（日志记录 `finish_reason` 枚举字面值）。
     - `content == nil` 或 `content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty` → `AIGatewayFailure.invalidResponse(.envEmpty)`（精准识别 DeepSeek JSON mode 纯空格输出）。
     - 后台 `URLSession` identifier 更新为 `"com.slashwod.ai.deepseek"`，staging 目录更新为 `"DeepSeekRequests"`；重定向或 URL 不一致报 `.invalidResponse(.netRedirect)`，超 4 MB 报 `.invalidResponse(.netSize)`。

3. **清理百炼与 Jev / OpenRouter 遗留代码与配置**：
   - 删除：`BailianAIGateway.swift`、`JevDecisionGateway.swift`、`JevParseAssembler.swift`、`JevSegmenter.swift`、`code/Prompts/jev-parse-workout.zh.json`、`code/Prompts/segment-rules.zh.json`，以及 Jev 专属测试 `JevGatewayTests.swift`、`JevHybridTests.swift`、`JevReplayTests.swift`、`JevSegmenterTests.swift`。
   - 替换：`BailianGatewayTests.swift` → `DeepSeekGatewayTests.swift`（覆盖 DeepSeek 端点、thinking + reasoning_effort 按场景 `high`/`low`、json_object、多模态图片、纯空格 content 诊断码、finish_reason 诊断码、重定向诊断码、错误码拼接与恢复重试）。
   - `SettingsCoordinator.swift`：保留 `AIConsentReceipt.companionService: String?` 的 `decodeIfPresent` 兼容字段（避免老用户升级解码失败），移除不再使用的 `sendsCourseTextToJev` 运行时分支。
   - 配置文件与构建脚本全部切为 DeepSeek：
     - `code/Config/AI.xcconfig`：`SLASHWOD_DEEPSEEK_MODEL = deepseek-flash`、`SLASHWOD_DEEPSEEK_API_KEY = LOCAL_ONLY_REPLACE_ME`
     - `code/Config/AI-Release.xcconfig`：仅 `#include "AI.xcconfig"`
     - `code/Config/Secrets.xcconfig.example`：`SLASHWOD_DEEPSEEK_API_KEY = LOCAL_ONLY_REPLACE_ME`
     - `code/project.yml` & `code/SlashWOD/Info.plist`：替换为 `SlashWODDeepSeekAPIKey`、`SlashWODDeepSeekModel`，移除百炼与 OpenRouter 键
     - `code/ci_scripts/ci_post_clone.sh` & `code/scripts/test-xcode-cloud-bootstrap.py`：切换为 `SLASHWOD_DEEPSEEK_API_KEY`
     - `code/scripts/testflight.sh`：改为校验 `SlashWODDeepSeekModel` 存在且无 OpenRouter 遗留键
   - 用户告知与授权 UI 同步更新为 DeepSeek：
     - `code/SlashWOD/Flows/AIConsentView.swift`
     - `code/SlashWODCore/Sources/SlashWODUI/Review/AIDataDisclosureView.swift`
     - `code/SlashWOD/Capture/QuickAIOnboardingSheet.swift`
     - `code/SlashWOD/Capture/CaptureServices.swift`
   - 提示词校验与说明更新：
     - `code/Prompts/README.md` 简要记录迁移至 DeepSeek（不改业务约束边界；确保全部 5 份 `.zh.txt` 保持合法并通过 `./code/scripts/evaluate-prompts.sh`）。

---

## 三、约束与验收标准

1. **严禁触碰机密文件**：不得写入或提交真实 API Key，不修改主工作区未提交文件；所有改动仅限 `.worktrees/076-deepseek-diagnostics`。
2. **禁止自行 `git commit` / `git push`**：Codex 仅完成编码、测试与自检，由协调 Agent 复核 diff 后验收。
3. **测试测行为而非源码字面量**：严格遵守 `AGENTS.md`，禁止读取 `.swift` 源码做字符串匹配断言。
4. **必须全部通过的自动化验收命令**：
   - `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh`（语义色检查、SwiftPM 全部测试套件、XcodeGen、iOS 构建、watchOS 构建全部通过）
   - `python3 code/scripts/test-xcode-cloud-bootstrap.py` 全部通过
   - `./code/scripts/evaluate-prompts.sh` 离线评估通过（不提交临时评估产物，仅验证通过后清理临时目录）
5. **真机待验收项（明确留给产品经理）**：
   - 在本机 `code/Config/Secrets.xcconfig` 填入真实 `SLASHWOD_DEEPSEEK_API_KEY` 后，真机实测 5 个 AI 功能（课表文字与原图识图、个人建议、能力解析、力量预填、准备状态文案）的实际响应速度、JSON 稳定性与错误码展示；
   - 升级覆盖安装后触发 DeepSeek 新服务身份的重新授权流程；
   - Xcode Cloud 云端工作流环境变量更新为 `SLASHWOD_DEEPSEEK_API_KEY`。

---

## 四、验证与交接记录

- `AIDiagnostics.swift`、网关、校验器和协调器已接通诊断码。诊断默认保留在本机内存，应用私有目录可选启用 JSON Lines，固定保留 50 条。日志使用已知模型名与固定结构标签，自定义模型标记为 `custom`。课表回退到离线 OCR 时，核对页会保留当次失败码。
- 基线 `a069082` 的 `AIGatewayFailure` 实际有 15 个 case。现有 15 种失败均保留，按 `kind` 比较，并支持恢复旧文案和带错误码的文案。
- `DeepSeekAIGateway.swift` 接管五项在线 AI 功能。切换会要求重新授权。当前 [DeepSeek 开放平台隐私政策](https://cdn.deepseek.com/policies/zh-CN/deepseek-open-platform-privacy-policy.html) 说明 API 输入与输出可能用于训练，因此五项功能沿用独立的供应商模型训练门禁。App 在快速开启、设置和数据说明中列明发送条件。
- 前台会话可直接拒绝重定向。后台会话由 iOS 自动处理重定向，App 通过响应 URL 和传输指标识别跳转，拒收响应并记录 `E-NET-REDIRECT`。见 [Apple 后台传输限制](https://developer.apple.com/documentation/foundation/downloading-files-in-the-background)。
- `SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh` 全部通过。SwiftPM 共 809 项测试通过，XcodeGen、iOS 与 watchOS 模拟器构建通过。另核对构建后的 iPhone 包使用 `deepseek-flash`，内嵌 Watch 包没有 DeepSeek 配置。
- `python3 code/scripts/test-xcode-cloud-bootstrap.py` 的 10 项测试通过。`./code/scripts/evaluate-prompts.sh /tmp/slashwod-076-eval` 的 100 项离线测试通过，临时目录已删除。
- 真机调用、覆盖安装的授权交互、后台任务行为，以及 Xcode Cloud 工作流中的实际 Secret 更新待验收。
