# 025：宽松解析与双语整理评估

全部 JSON 是虚构课程，未保存用户原图、OCR 正文、真实训练资料或密钥。

## 真实模型调用

2026-09-21，北京百炼兼容接口，qwen3.8-flash，非流式、enable_thinking=false、response_format=json_object。修订提示词为 parse-workout.zh v1.1.0。

| 样例 | 模型实际输出与生产校验回放 |
| --- | --- |
| synthetic-response.json | 旧提示词的失败响应；只选 4/11 行且多行 keep。新校验可保留完整已选正文进入草稿，不强迫恢复杂字与热身。 |
| bilingual-live.json | 新提示词真实调用：双语训练保留中文一份，英文独有 Rest 90 seconds 保留，截图状态栏和页面标题省略。仍保留 Part A/B 标签，可在核对页编辑，不作为失败。 |
| conflicting-values-live.json | 新提示词真实调用：60/65 kg 保留为 candidates，不填入正文。 |
| missing-unit-live.json | 新提示词真实调用：保留缺单位原文，不补 kg/lb。 |

三次新调用均 finish_reason=stop。前两次额外返回 $schema/$id，最初严格字段校验失败；据“先宽松后严格”改为解析阶段忽略不展示的额外字段，再回放通过。不能把三份样例通过等同于所有图片效果保证；双语是否等价、跨位置冲突识别仍由模型整理并交用户核对。

## 验证

- LiveParseDiagnosisTests：旧失败响应、来源子集、多行 keep、双语单份＋独有条件、不可丢掉已选 OCR 候选、三份新真实响应回放、额外模型文字／单位／元数据不进入草稿。
- CaptureTests.relaxedBilingualDraftStillRequiresExplicitValidConfirmation：通过生产网关校验进入草稿、重启恢复、确认前不覆盖待练或同步、全空不可确认、用户修改后才确认同步。
- 完整 Swift 包：421 项（48＋55＋22＋118＋178）通过；既有冲突候选、保存失败与建议门禁继续通过。
- 提示词离线复验与输入／实现哈希：[offline-final/report.md](offline-final/report.md)、[offline-final/sha256.txt](offline-final/sha256.txt)。此脚本自身不联网；真实调用证据是上面三个 live.json 文件。
- 临时原文快照与 Debug 打印代码已移除；保留先前用户四个签名／配置文件改动。

真机原图的修复后体验由用户继续验收，状态见 [025 任务](../../../../codingplan/025-真机图片解析失败排查.md)。
