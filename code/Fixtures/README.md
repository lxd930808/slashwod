# 虚构样例与离线评估

所有样例为人工构造，JSON 根字段 `fictional: true`。不使用真实个人资料、传感数据或训练照片。

| 样例 | 覆盖与预期 |
| --- | --- |
| [normal](T10/normal.json) | 明确 kg 的前蹲与已确认重复次数能力，四项已授权身体资料进入依据；不冒充 1RM |
| [missing-unit](T10/missing-unit.json) | 旧数据兼容：「前蹲 5×5，60」保留原文及 unspecified、缺少冻结单位；建议仅标资料不足 |
| [insufficient](T10/insufficient.json) | 前蹲有依据；双摇缺能力，仅双摇不足，不生成整体配速或完成时间 |
| [duplicate-images](T10/duplicate-images.json) | 两张虚构图片的同一处文字去重；另一处正常重复训练组保留 |
| [conflicting-values](T10/conflicting-values.json) | 同一处 60 kg / 65 kg 均保留为待核对候选，不进入已选课表文字 |

图片场景使用**虚构转录片段**，不是实际图片识别测试。source ID 与 occurrence 是固定测试来源证据，不从待测输出反向生成。正常 fixture 含虚构出生年月、性别、身高、体重，仅作授权字段覆盖。

每个文件包括来源输入、人工编写的模型样式响应及明确预期。反例在 `SlashWODCore/Tests/SlashWODCoreTests/AI/` 中以单字段变异生成，真正调用生产 Swift 校验器；不是另一套 Python 校验的自证。

从仓库根目录运行 `./code/scripts/evaluate-prompts.sh [报告目录]`，默认以 UTC 时间创建目录，输出 `report.md`、`tests.log`、`sha256.txt`，失败也留报告并以非零退出。指定已有目录会覆盖该目录的记录，保留历史请用新目录。报告纳入源码评审；目录中不记录请求凭证。检查采用工作区缓存和 SwiftPM `--disable-sandbox`，不联网、不调用模型，不代替标准 `check.sh`。

[交付记录](Evaluations/t10-v1-final/report.md)只证明校验和样例覆盖，不证明模型能稳定生成合法结果、识别质量或建议质量。真实调用后的提示词回归属 T09。

2026-10-13（051）：[default-unit-kg](T10/default-unit-kg.json) 与 [default-unit-lb](T10/default-unit-lb.json) 为人工响应夹具，验证冻结单位进入提示词请求及 v3 数值建议校验通过。CourseUnitTests 另覆盖数字紧邻单位、混合同段不传播；CaptureTests 覆盖确认前切换偏好、确认后冻结、持久化、同步与备份。未调用真实模型，不代表生成质量验收。
