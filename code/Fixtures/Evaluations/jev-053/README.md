# 053 Jev 课表试验评估

076 迁移后，此目录仅保留历史评估资料。下列命令记录试验当时的操作，配套脚本已随旧网关移除。

## 第 3 轮：Jev 分类 + qwen 关联

`evaluate.py --live` 同时启动 Jev 与百炼，保留同次 qwen 完整响应作为独立解析基线，再按 App 纯函数规则合并。每例只调用一次百炼，不重复计费；分类和关联均未改人工标签。输出写 `round3/`，第 1 / 2 轮保持归档。当前命令如下：

```sh
python3 code/Fixtures/Evaluations/jev-053/evaluate.py --live
python3 code/Fixtures/Evaluations/jev-053/evaluate.py
python3 code/Fixtures/Evaluations/jev-053/evaluate-real.py <只读备份JSON路径> --live
python3 code/Fixtures/Evaluations/jev-053/evaluate-real.py <同一备份JSON路径>
python3 code/Fixtures/Evaluations/jev-053/test_evaluation.py
SLASHWOD_JEV_REAL_REPLAY=1 SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh
```

- Jev v3 模板仅段分类 / 行省略 / 双语三类问题，不发送动作目录；实际题数每批 ≤2048，题目独立，批次共享完整来源和段落。2048 已实测可用、4096 曾超 token 限额，并非 API 固定上限。
- qwen 请求白名单与 App 一致：sources 的 id / occurrence / text / unitStatus，以及公开可发送动作目录；使用原解析提示词、schema 和非思考 JSON 参数。不发送个人资料、能力、心率或热量。
- 合并前 qwen 整份须过原 validator，只取有效动作关联；仅 Jev `keep` 行可预填，未知动作 ID 整行丢弃；`duplicate` / `candidates` 不预填。失败或超过 15 秒降级为空动作，Jev 分组不变。Swift 用结构化取消终止 URLSession；Python 使用 15 秒网络超时并额外以实测耗时检查总期限，迟到结果不合并。
- `parallelSeconds` 是实际并行起止墙钟时间，含客户端开销；两家各自耗时另留 calls。Python 网络超时为 socket 期限，极端慢速流可能超过 App 总期限；本轮是否发生见 run / 汇总，不把理论上限当实测。
- 关联一致率分母是两侧至少一侧有效关联的行；另列 Jev keep 中 qwen 有效关联的一致率。因 Jev 省略而丢弃的行，与 duplicate / candidates 而丢弃的行分开。qwen 整份校验失败的降级数量单列，不把失败计成准确。
- 真实输入/输出写本 worktree `手机导出数据/eval-053/round3/`，Git 忽略；不会覆盖第 2 轮文件。053 只记汇总。Swift 回放检查 Python 与真实 App 拼装、合并和 validator 一致，真实断言不输出原文。
- 百炼按[官方北京原价](https://help.aliyun.com/zh/model-studio/qwen3-8-max)输入12、缓存输入1.5、输出36元/百万token估算（2026-10-22复核），非实际账单。Jev 使用响应 USD `usage.cost`。失败未返回 usage 的费用未知，不视作免费。

详见 [round3/comparison.md](round3/comparison.md) 和 [round3/run.json](round3/run.json)。

最终模板 v3.0.1：虚构分类40/40、真实最终323/335（第2轮320/335）。初版v3.0.0真实315/335出现回归，通用指令补明用途标题优先及不按文字长度省略后完整重跑两家；初次虚构响应/模板保存在 `round3/initial/`，真实初次结果留忽略目录的 `round3/initial/`。不挑选逐例最优响应，也未改人工标签。35份最终请求全部在15秒内完成；真实qwen最大13.417秒。完整成本含两轮见053，不只计算最终成功轮。

运行评估结束后再跑Swift回放；live期间checkpoint尚未补齐本地validator字段，不应被当作最终结果读取。`run.json`记录调用完成时文件指纹，`reportSHA256`单独记录最终离线报告版本，保留网络调用时的提示词和原始响应。

## 第 2 轮：按段分类

历史第 2 轮入口将结果写入 `round2/`，根目录第 1 轮响应、报告与校准表保持归档。第 2 轮只重新调用 Jev，百炼比较列复用第 1 轮同一份输入的响应，明确标注为历史基线；没有重调动作或双语阈值。

- `segment-rules.zh.json` 与 App 共用；`segments.py` 镜像 Swift 切段，`JevReplayTests` 核对实际拼装和 validator。
- `segment-cases.json`：48 组虚构输入，通过只读参考脚本的 `segments_rule2` 生成期望；包含归一化前后文本与参考 SHA-256。`generate-segment-fixtures.py --reference <参考segment_test.py路径>` 只抽取函数和三个正则常量，不执行参考文件的真实数据读取和网络代码。
- 每 8 行一批，每行 omit / movement / bilingual_dup 三题；每段只在含首行的批次增加一道 segment choice。所有批次带全量 sources 和 segments，同一份课表全部成功才拼装。
- [round2/comparison.md](round2/comparison.md)：虚构集 40/40 分类、10/10 完整分组；原始标签未改。泛称候选仍有遗漏，不扩大调整范围。

在仓库根目录执行：

```sh
# 以下命令当前运行第 3 轮；round2/ 为只读历史归档
python3 code/Fixtures/Evaluations/jev-053/evaluate.py --live
# 离线重算当前第 3 轮结果，无密钥或网络
python3 code/Fixtures/Evaluations/jev-053/evaluate.py
# 虚构输入验证提取、真值顺序、去重、上传白名单与失败中止
python3 code/Fixtures/Evaluations/jev-053/test_evaluation.py
# 全部 Swift 测试及 iOS/watchOS 构建，本 worktree 缓存
SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh
```

### 真实备份入口（只读、需显式 live）

```sh
python3 code/Fixtures/Evaluations/jev-053/evaluate-real.py <备份JSON路径> --live
# 同一路径去掉 --live 只重算已有响应；输入不同则拒绝套用旧结果
python3 code/Fixtures/Evaluations/jev-053/evaluate-real.py <备份JSON路径>
# 在普通全套验证之外启用本机真实响应的 Swift 回放，无网络
SLASHWOD_JEV_REAL_REPLAY=1 SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh
```

真实入口只从 `contents.trainings[].startSnapshot.content` 读取已确认课表，按 strengthAndSkill → wod → conditioning 拼接、拆非空行，行真值取所在部分；三部分原文完全相同即去重。不读待确认草稿，不拷贝整个快照。发送层白名单只有 id / occurrence / text 和公开动作目录，unitStatus / truth 只用于本地评分。personalProfile、能力、心率、热量和建议不进入请求。

真实原文、响应和逐份派生结果固定写在本 worktree 的 `手机导出数据/eval-053/`，先核查 Git 忽略和解析后的目录边界；不接受任意输出目录。命令输出和 053 只记汇总数字，无课表原文；不要把该目录移入 fixtures 或提交。两把 key 仍只读本 worktree `code/Config/Secrets.xcconfig`，不打印。

评分区分两种口径：`segmentOnly` 直接把段答案应用到所有行，用于对照参考 v2 的 98.8%；`final` 是完成纯标题省略、逐行 omit、双语去重及输出校验后的行结果，用于对照第 1 轮逐行 Jev 78.8%、qwen 76.1%。真实真值保留了用户确认文本中的标题/翻译，正确省略这些行也会拉低 final 分数，因此不能混用两个数字。真实动作没有人工真值，只统计唯一/候选行数，不宣称准确率。

已知限制：无开头行的英文 WOD 仍会并入前段；v2 是看过这 25 份真实课表后制定的，分数偏乐观，需要新样本和真机验收。默认 provider 保持 bailian。

## 第 1 轮归档（逐行）

以下第 1 轮归档的全部来源由 agent 编写，均为虚构；该轮不读取相册、个人档案、历史训练或健康数据。结果仅支持这次试验，不代表稳定质量排名。

- [comparison.md](comparison.md)：两家同输入、同校验口径的对比表、逐例错误和 holdout 结果。
- [cases.json](cases.json)：10 份 / 40 行；6 份 calibration、4 份 holdout。覆盖中英对照、英文独有条件、同 occurrence 重复/冲突、状态栏与热身、WOD1 力量、多动作、模糊变式、缩写、多段 WOD 和不同位置正常重复。
- [results.json](results.json)：真实成功响应的完整概率/文本、usage、延迟、组装输出与校验结果。Jev 每批 answers 合并只存一份，调用记录保留问题名及 model/usage。失败只留安全状态，不保存原始错误。
- [probe-results.json](probe-results.json)：最小调用与大小边界。重复分类题仅存计数；保留完整动作概率。2048 题成功，4096 题超 token 限额，不等于固定题数上限。
- [run.json](run.json)：输入和提示词 SHA-256；包含一次候选标签修订的理由与 hash。只是补全泛称倒立撑的公开变式集合，两家同样重算；未修改来源或响应。
- [calibration.json](calibration.json)：90 组阈值网格，不调用网络。优先减少错误唯一预填、无关候选，再提高整行匹配和合法候选召回。选 T1=0.90、T2=0.04、领先差=0.30；更换模型/模板要重新评估。

在仓库根目录运行：

```sh
# 最小真实探针；仅从 code/Config/Secrets.xcconfig 取 OpenRouter key
python3 code/Fixtures/Evaluations/jev-053/probe.py 2

# 当前 evaluate.py 已升级为第 3 轮；第 1 轮结果保持归档，不再覆盖

# 第 1 轮阈值网格留在 calibration.json；第 2 轮使用原阈值

# 用实际 Swift 拼装器和 validator 回放两家响应；不发请求
SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh
```

脚本只使用 Python 3 标准库，macOS CA 为 `/etc/ssl/cert.pem`，保持 TLS 校验；禁止重定向、不自动重试。两种 key 均只从本 worktree 的忽略文件读取，不接受环境变量或命令行 key。Jev 固定 `typesafe/jev-1.13`，百炼固定本次基线 `qwen3.8-max`、北京端点和既有非思考 JSON 请求方式。

评估脚本镜像纯拼装算法；`JevReplayTests` 比对 Swift/Python 的完整组装 JSON、校验接受/拒绝及有效动作引用，防止脚本与 App 行为偏离。百炼 occurrence_duplicate 响应丢失同 occurrence 的另一个来源，实际 validator 拒绝，整份按空结果评分。冲突 candidates 的模型关联经 validator 过滤后才计 none。

Jev 的 cost 是响应 USD 实值。百炼没有返回 usage.cost，报告根据官方北京价格及缓存 token 估算 CNY，非实际账单；不直接比较不同币种。延迟是单次客户端端到端耗时，含按行分批，无并发和重试；未做多轮统计。

第 1 轮问题（纯标题已在第 2 轮修复）：Jev 把两个纯标题保留为正式文字，泛称倒立撑少一个合法变式；单 choice 的概率不是多标签置信度，即使本集校准后能给多动作候选，也不保证所有组合都能召回。分组边界只在解析 JSON 中存在，现有核对页按三类文本框展示，053 没有改界面结构。
