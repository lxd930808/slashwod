# 053 虚构集对比

只评价固定虚构课表；单轮调用，阈值在 calibration 子集选择，holdout 独立列出。

| 指标 | Jev 1.13 | qwen3.8-max |
| --- | --- | --- |
| 最终来源分类（含省略） | 38/40 (95.0%) | 37/40 (92.5%) |
| 双语保留/去重 | 4/4 (100.0%) | 3/4 (75.0%) |
| 整份课表分组完全匹配 | 9/10 (90.0%) | 7/10 (70.0%) |
| 明确动作唯一关联准确率 | 14/14 (100.0%) | 12/14 (85.7%) |
| none 召回率 | 12/12 (100.0%) | 12/12 (100.0%) |
| 多动作/变式候选完全匹配 | 1/2 (50.0%) | 2/2 (100.0%) |
| 校验通过课表 | 10/10 | 9/10 |
| 课表总延迟中位数 | 1.383 s | 2.920 s |
| usage.cost 总和 | $0.01545524 USD | 未返回（不能当作零） |
| 按官方原价估算总额 | — | ¥0.391608 CNY |

百炼估算：北京输入 ¥12/M、缓存输入 ¥1.5/M、输出 ¥36/M；非账单，未计免费额度/优惠，不与美元直接相减。
价格来源：https://help.aliyun.com/zh/model-studio/qwen3-8-max （2026-10-21 核查）。

分类按校验后最终来源评分，含双语省略；校验拒绝的整份课表按空结果计错。top1 仅明确单动作，候选另列。none 计非动作行及未解决冲突，过滤模型给冲突候选的无效关联。
分段按原始 groups 评分；现有 validator/UI 会把同类段落合为一个文本框，不新增界面分段。

## 逐例错误

- jev / bilingual (calibration): 无
- jev / english_condition (holdout): 无
- jev / occurrence_duplicate (holdout): 无
- jev / occurrence_conflict (calibration): 无
- jev / warmup_status (calibration): classification:4, classification:7, segments
- jev / wod1_strength (calibration): 无
- jev / multi_actions (calibration): 无
- jev / ambiguous (calibration): movement:1
- jev / abbreviations (holdout): 无
- jev / multi_wod (holdout): 无
- qwen / bilingual (calibration): classification:1, segments
- qwen / english_condition (holdout): movement:2
- qwen / occurrence_duplicate (holdout): classification:0, classification:1, segments, movement:0
- qwen / occurrence_conflict (calibration): 无
- qwen / warmup_status (calibration): 无
- qwen / wod1_strength (calibration): 无
- qwen / multi_actions (calibration): 无
- qwen / ambiguous (calibration): 无
- qwen / abbreviations (holdout): 无
- qwen / multi_wod (holdout): segments

## Holdout（4份，未用于阈值选择）

- jev: 分类 17/17；明确动作唯一关联 10/10。
- qwen: 分类 15/17；明确动作唯一关联 8/10。
