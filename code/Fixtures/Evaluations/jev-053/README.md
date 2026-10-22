# 053 Jev 课表试验评估

## 第 2 轮：按段分类

当前入口 `evaluate.py` 将新结果写入 `round2/`，根目录第 1 轮响应、报告与校准表保持归档。第 2 轮只重新调用 Jev，百炼比较列复用第 1 轮同一份输入的响应，明确标注为历史基线；没有重调动作或双语阈值。

- `segment-rules.zh.json` 与 App 共用；`segments.py` 镜像 Swift 切段，`JevReplayTests` 核对实际拼装和 validator。
- `segment-cases.json`：48 组虚构输入，通过只读参考脚本的 `segments_rule2` 生成期望；包含归一化前后文本与参考 SHA-256。`generate-segment-fixtures.py --reference <参考segment_test.py路径>` 只抽取函数和三个正则常量，不执行参考文件的真实数据读取和网络代码。
- 每 8 行一批，每行 omit / movement / bilingual_dup 三题；每段只在含首行的批次增加一道 segment choice。所有批次带全量 sources 和 segments，同一份课表全部成功才拼装。
- [round2/comparison.md](round2/comparison.md)：虚构集 40/40 分类、10/10 完整分组；原始标签未改。泛称候选仍有遗漏，不扩大调整范围。

在仓库根目录执行：

```sh
# 付费调用仅限固定虚构集；覆盖 round2/，保留第 1 轮
python3 code/Fixtures/Evaluations/jev-053/evaluate.py --live
# 离线重算第 2 轮结果，无密钥或网络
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

# 当前 evaluate.py 已升级为第 2 轮；第 1 轮结果保持归档，不再覆盖

# 第 1 轮阈值网格留在 calibration.json；第 2 轮使用原阈值

# 用实际 Swift 拼装器和 validator 回放两家响应；不发请求
SLASHWOD_CONSTRAINED_BUILD=1 ./code/scripts/check.sh
```

脚本只使用 Python 3 标准库，macOS CA 为 `/etc/ssl/cert.pem`，保持 TLS 校验；禁止重定向、不自动重试。两种 key 均只从本 worktree 的忽略文件读取，不接受环境变量或命令行 key。Jev 固定 `typesafe/jev-1.13`，百炼固定本次基线 `qwen3.8-max`、北京端点和既有非思考 JSON 请求方式。

评估脚本镜像纯拼装算法；`JevReplayTests` 比对 Swift/Python 的完整组装 JSON、校验接受/拒绝及有效动作引用，防止脚本与 App 行为偏离。百炼 occurrence_duplicate 响应丢失同 occurrence 的另一个来源，实际 validator 拒绝，整份按空结果评分。冲突 candidates 的模型关联经 validator 过滤后才计 none。

Jev 的 cost 是响应 USD 实值。百炼没有返回 usage.cost，报告根据官方北京价格及缓存 token 估算 CNY，非实际账单；不直接比较不同币种。延迟是单次客户端端到端耗时，含按行分批，无并发和重试；未做多轮统计。

第 1 轮问题（纯标题已在第 2 轮修复）：Jev 把两个纯标题保留为正式文字，泛称倒立撑少一个合法变式；单 choice 的概率不是多标签置信度，即使本集校准后能给多动作候选，也不保证所有组合都能召回。分组边界只在解析 JSON 中存在，现有核对页按三类文本框展示，053 没有改界面结构。
