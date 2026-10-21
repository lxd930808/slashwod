# 053 Jev 课表试验评估

全部来源由 agent 编写，均为虚构；不读取相册、个人档案、历史训练或健康数据。结果仅支持这次试验，不代表稳定质量排名。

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

# 真实付费调用：固定虚构集，两家同输入；覆盖 results.json 与报告
python3 code/Fixtures/Evaluations/jev-053/evaluate.py --live

# 默认离线重算阈值/报告，不读密钥、不发请求
python3 code/Fixtures/Evaluations/jev-053/evaluate.py

# 用实际 Swift 拼装器和 validator 回放两家响应；不发请求
swift test --package-path code/SlashWODCore --filter Jev
```

脚本只使用 Python 3 标准库，macOS CA 为 `/etc/ssl/cert.pem`，保持 TLS 校验；禁止重定向、不自动重试。两种 key 均只从本 worktree 的忽略文件读取，不接受环境变量或命令行 key。Jev 固定 `typesafe/jev-1.13`，百炼固定本次基线 `qwen3.8-max`、北京端点和既有非思考 JSON 请求方式。

评估脚本镜像纯拼装算法；`JevReplayTests` 比对 Swift/Python 的完整组装 JSON、校验接受/拒绝及有效动作引用，防止脚本与 App 行为偏离。百炼 occurrence_duplicate 响应丢失同 occurrence 的另一个来源，实际 validator 拒绝，整份按空结果评分。冲突 candidates 的模型关联经 validator 过滤后才计 none。

Jev 的 cost 是响应 USD 实值。百炼没有返回 usage.cost，报告根据官方北京价格及缓存 token 估算 CNY，非实际账单；不直接比较不同币种。延迟是单次客户端端到端耗时，含按行分批，无并发和重试；未做多轮统计。

仍存在的问题：Jev 把两个纯标题保留为正式文字，泛称倒立撑少一个合法变式；单 choice 的概率不是多标签置信度，即使本集校准后能给多动作候选，也不保证所有组合都能召回。分组边界只在解析 JSON 中存在，现有核对页按三类文本框展示，053 没有改界面结构。
