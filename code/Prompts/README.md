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

2026-10-21（053）：新增 [jev-parse-workout.zh.json](jev-parse-workout.zh.json) v1.0.0，仅用于 Jev 课表试验，不替换默认百炼模板。JSON 保存四类独立问题及固定 criteria；`{{SOURCE_ID}}` 在 instructions 中恰好出现一次，替换为 JSON 转义的来源 ID，课表全文独立放在 state，不递归展开。动作选项来自公开目录。来源文字不做本地翻译/改写。模板或模型变更须重跑 [Jev 虚构评估](../Fixtures/Evaluations/jev-053/README.md) 并校准阈值；当前不足与真实响应已保留。

2026-10-22（053 第 2 轮）：`jev-parse-workout.zh.json` 升为 **v2.0.0**。`segment` 用 `{{SEGMENT_ID}}` 指定整段；`omit`、`movement`、`bilingual_dup` 用 `{{SOURCE_ID}}` 指定来源行。段分类采用参考实验的 instructions / criteria，新增逐行 `omit` choice；不再生成 `part` 或 `new_segment` 题。动作与双语阈值保持第 1 轮数值。

### 切段词表维护

[segment-rules.zh.json](segment-rules.zh.json) **v2.0.0** 是 App 与 Python 评估共用的词表。产品经理只在数组中添加、删除或调整文字，不写正则；修改时递增小版本号（如 `2.0.1`），结构规则变化另评估主版本。

| 中文类别 | 匹配方式 | 示例 |
| --- | --- | --- |
| 段标题 | 整行只有标题，可有末尾冒号；WOD 可有数字编号 | `力量`、`WOD2：` |
| 训练格式 | 行内出现即是段开头 | `AMRAP`、`计时完成` |
| 段结尾 | 行内出现，下一行开段；词条末尾带冒号时限定为行首标签 | `时间上限`、`time cap`、`TC:` |
| 修饰词 | 记录不触发开段的表达；仅填入这里不会增加开段信号 | `EVERY`、`窗口内`、`时限内` |

代码统一处理大小写、全角／半角、前后及连续空白、中文／英文冒号；含空格的词条允许词间无空格。匹配只用副本，正文仍保留原文。词表均按字面文字处理，正则符号不会成为表达式。修饰词不否决同一行已有的明确格式（例如含 AMRAP 的行仍会开段），也不覆盖上一行的段结尾信号。

固定结构在 `JevSegmenter.swift`，有中文注释：轮次（含 round/rounds/rouna/rounas）、N 分钟循环、整行次数序列、N 组及后接冒号／逗号、For time OCR 容错。连续段开头并为一段，与 v2 参考一致。「热身」没有另加进切段标题；是否省略仍由整段/逐行问题判断。词表中的纯标题在本地省略，包含训练条件的行仍交模型判断。

维护步骤：例如在「段标题」加入 `体能补充`，`体能补充：` 即能开段且纯标题被省略。随后按 [评估说明](../Fixtures/Evaluations/jev-053/README.md) 跑 Swift 回归和虚构集评估；检查格式行未被误切、标题省略未吞掉条件。新增词导致旧期望变化时需说明原因，不能直接重写测试期望掩盖回归。`editingOnlyVocabularyAddsNewBoundary` 模拟只改 JSON 词表，证明此流程可用。

2026-10-22（053 第 3 轮）：模板升为 **v3.0.1**，仅保留 `segment` / `omit` / `bilingual_dup`，移除动作目录与 `movement` 题。按实际题数最多 2048 题一批（实测预算，非 API 硬上限），通常整份一次。分组与双语阈值不变；并行百炼沿用现有 `parse-workout.zh.txt` / schema / 请求，仅合并有效动作关联，15 秒内未完成或返回校验失败时留空。默认百炼、个人建议与能力解析不变。新评估保存在 `jev-053/round3/`。
