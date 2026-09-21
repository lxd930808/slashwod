# 024 验证证据

2026-09-21；全部能力值为本轮手动录入的虚构样例，无真实健康数据。

- `default-check.txt`：原样执行 `./code/scripts/check.sh`，默认路径完整结果（396 个测试＋iOS／watchOS 构建）。详细临时日志在 `code/DerivedData/check-logs/`。
- `ability-ui.json`：iPhone 17 Pro／iOS 26.5 模拟器运行语义树。依次为纠错后、删除当前后未设置且历史保留、主动选择历史为当前、最大辅助字号下滚动可达操作。
- `ability-current.jpg`、`ability-large-type.jpg`：上述档案的普通和最大辅助字号截图；已人工查看。大字截图中顶部标题属于滚动遮罩区域，正文与按钮可以滚动查看。

实际 UI 流程：我的→能力档案→填写新能力→内置前蹲→50 kg／5 次→核对确认；纠错为 55 kg；新建 60 kg／5 次；删除当前 60 kg 后「未设置」、55 kg 仅为历史；主动选择并二次确认 55 kg 为当前；重启后保留。末尾新增的纠错改选动作入口仅构建与现有 T13 跨组测试覆盖，未运行该入口的模拟器端到端操作。

训练镜像与 Watch UI 未在模拟器配对运行；真实 HealthKit／WC、锁屏、后台、断连、磁盘失败、Watch 字号／VoiceOver 和 Action 按钮均转 T21。单元测试／通用构建不替代真机验证。新发现的续练 session 身份接续问题见 `codingplan/024-缺口补齐.md`。

## AC-12 续练身份接续（2026-09-21）

- [ac12-default-check.txt](ac12-default-check.txt)：最终默认 `./code/scripts/check.sh`，403 个测试通过、两端构建成功。
- 新增测试：`ContinuationSyncTests.swift`；覆盖跨端身份、镜像早到、记录回传及隔离、历史入口拒绝和故障恢复。
- 本次未做配对真机或新增界面截图；仍须 T21。完整实现、验证边界及末轮发现的两项独立未补缺口见 `codingplan/024-缺口补齐.md`。
