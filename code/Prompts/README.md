# AI 提示词

- [recovery-wording.zh.txt](recovery-wording.zh.txt)：066 准备状态文案（v1.0.0），独立默认关闭的 `recoveryWording` 同意项。仅发送近 7 天恢复均值与基线偏离度及本地既定档位；模型在该档位允许的短句中调整语气。客户端同时核对档位和短句白名单，拒绝改档或夹带相反建议。课表 `advice` 路径保持独立。虚构工程试验见 [Readiness](../Fixtures/Readiness/)，没有真实模型调用。

- [parse-strength-log.zh.txt](parse-strength-log.zh.txt)：057 力量补记优先、课表补齐的实际完成草稿（v1.1.0，064 增强格式容错）；模型直接理解口语、中文／全角数字并输出结构化草稿，不要求重量与原文字面一致。独立 Schema，沿用 abilityParsing 授权，只发该部分文字、默认单位和力量目录。百分比与 1RM 在本机处理，必须核对保存。

- [parse-workout.zh.txt](parse-workout.zh.txt)：课表来源归类、多日课表按 `targetDate` 筛选、双语和互补多图合并、截图杂字过滤、多行段落整理、保留缺单位原文及冲突候选、内置动作自动预填与歧义候选（v1.5.0）。
- [parse-ability.zh.txt](parse-ability.zh.txt)：能力描述／选中补记提取、动作歧义、缺单位、历史日期与器械指标（v1.0.4），只返回待确认候选；035 补充技巧 preset 到契约字段的映射，兼容 max 模型；058 禁止省略号摘录，App 对单项不合格只略去该项。
- [advice.zh.txt](advice.zh.txt)：按有内容的部分各写一段自然语言建议，须含可执行的具体数值（v3.2.0）；资料不足时给一般说明，保留授权边界。
- [Schemas/](Schemas/)：独立 JSON Schema 2020-12 输出契约，课表／能力解析版本 1、建议版本 3；解析仍检查来源与上下文，文字建议检查格式、非空、长度、部分归属及旧课表未记录默认单位且单位未明确部分的显式数值重量（不能穷尽自然语言语义）。schema 不是客户端校验的替代品。

负责人：T10 实现由 Codex；任务中安排的 Claude review 尚待执行。规则来源是需求文档，不能靠改提示词放宽产品边界。仅使用虚构样例，没有凭证或真实训练／个人资料。034 新增独立能力文字解析用途及 `parse-ability` 提示词；原课表／推荐授权不自动覆盖新用途。AI 不直接写入能力档案，必须经过用户核对确认。

加载、变量和接线说明见 [code/README.md](../README.md#t10-提示词与输出校验)。每次请求重新读取 UTF-8 文件，`{{OUTPUT_SCHEMA}}` 为唯一占位符，用户数据单独作为 JSON 消息。两端 App 的文件夹资源来自此目录，无第二份提示词副本；修改文字后重新构建即可生效，不支持远程热更新。

修改任一提示词、schema 或校验后运行 `./code/scripts/evaluate-prompts.sh`，留存报告和 SHA-256；最新交付评估见 [t10-v1-final](../Fixtures/Evaluations/t10-v1-final/report.md)。这只是离线约束回归，**未执行真实模型调用，提示词效果未验证**。

2026-09-21：用户确认解析先宽松后严格，允许来源子集与多行 keep；真实模型虚构样例和旧失败响应回放见 [025 评估](../Fixtures/Evaluations/ai-parse-025/README.md)。此前未调用模型的说明仅适用于原 T10 交付。

2026-09-21：按用户决定简化为一段文字，真实模型虚构输入评估见 [029 评估](../Fixtures/Evaluations/ai-advice-029/README.md)。旧 v1 建议仍可读取，不再要求新建议返回依据编号。

2026-09-22：能力解析采用同样的文件加载、Schema 注入和用户数据隔离规范；真实百炼虚构样例、首轮失败结果及修订版回归见 [034 评估](../Fixtures/Evaluations/ai-ability-034/README.md)。只改 `.txt` 文案后重新构建即可改变请求，不需要改 Swift 中的提示词副本。

2026-09-29：043 改为 `version: 3, parts: { strengthAndSkill?, wod?, conditioning? }`。省略无内容部分；未知部分、空文本、空 parts 或 null 值失败。历史 v1/v2 校验和存储继续兼容。两组真实虚构百炼响应及离线回放见 [043 评估](../Fixtures/Evaluations/advice-043/README.md)。

2026-10-13（051）：建议请求 content 各部分新增 defaultWeightUnit，按确认时偏好解释无单位重量；数字后明确单位优先且不影响同段其他重量。解析保持原文，确认由 App 固化。离线评估见 CourseUnitTests、AdvicePartsTests 和 CaptureTests；没有真实调用百炼，模型生成质量待后续单独评估。

2026-11-23（072）：互补照片里的相同训练保留清晰、条件完整的一份进入 `keep`，省略冗余残缺来源。`duplicate` 仅用于同一 `occurrence` 且原文与单位状态完全一致的来源。实质冲突或无法辨别的重复组用 `candidates`。App 预填推荐候选，用户可直接确认或继续核对。

2026-12-01（076）：五项 AI 功能使用 DeepSeek Chat Completions 的思考模式和 JSON Output。课表解析（含原图）及个人建议使用 high，能力文字、力量补记和准备状态文案使用 low。提示词与业务授权范围沿用各功能的既有契约。
