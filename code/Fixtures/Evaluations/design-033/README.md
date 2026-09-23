# 033 设计核对验证材料

- [逐页核对表](../../../../docs/界面核对/033-设计稿逐页核对.md)
- [完整标准检查输出](check-output.txt)：2026-09-22，444 个具名测试通过，iOS / watchOS generic Simulator 构建成功。参数化测试分支另计，不叠加多次运行。
- `watch/`：9 个状态 × 2 个字体环境的 18 张静态 PNG，由生产 `WatchWorkoutView`、虚构课表和假设备渲染。

这些是 **macOS ImageRenderer 完整内容图**，不是 Watch 模拟器／真机截图。205 pt 宽、2× 导出用于检查窄屏布局；图高随滚动内容增长，不表示整张图同时在手表一屏内显示。默认与 accessibility3 环境用于确认可渲染、宽度保持 410 px；macOS 字体呈现不能替代 watchOS 动态字体验收。当前完成样例为本地保存未完成，正确保留重试，不伪装健康写入成功。

复验（从仓库根目录）：

```sh
SLASHWOD_DESIGN_SNAPSHOTS="$PWD/code/Fixtures/Evaluations/design-033/watch" ./code/scripts/check.sh
```

没有真实模型调用、真实训练数据或照片上传。两端真实设备安装、训练生命周期、权限与后台均未在本轮复测。

## 解锁后 iOS 运行验证

设备：iPhone 17 Pro / iOS 26.5。目录中的 32 张截图（含首轮与更新后的版本）全部使用 Debug Simulator 隔离虚构数据；PNG 是 1206×2622 原图，JPG 是 XcodeBuildMCP 缩小为 368×800 的图。不是原设计同尺寸像素对照。

| 页面／状态 | 截图 |
| --- | --- |
| 空首页 | [最终标签栏](ios/00-home-final.jpg)、[首轮](ios/00-home.png) |
| 录入满额与移除 | [5 张满额／已有草稿](ios/01-capture-full.jpg)、[移除后恢复添加](ios/01-capture-removed.jpg) |
| 解析中 | [隔离静态进度页](ios/02-parsing.jpg)（未发起网络请求） |
| 核对内容 | [合成中文草稿](ios/03-review.jpg) |
| 待练 | [未连接 Watch](ios/05-pending.png) |
| 建议失败 | [失败状态](ios/05-advice-failed.jpg) |
| 手机训练中 | [虚构镜像](ios/07-live.jpg)、[暂停断连](ios/08-live-paused.jpg)、[结束确认固定底部按钮](ios/09-end-confirm.jpg) |
| 保存失败 | [待处理详情](ios/10-save-failed.jpg) |
| 统计 | [最终标签栏月历](ios/11-stats-final.jpg)、[首轮月历](ios/11-stats.jpg)、[辅助大字体](ios/11-stats-accessibility.jpg) |
| 某日记录 | [正常与中断两次训练](ios/12-day-list.jpg) |
| 训练详情 | [指标、曲线与分段](ios/13-detail.jpg) |
| 补记 | [固定底部保存按钮](ios/14-notes.jpg) |
| 我的 | [最终版](ios/16-profile-final.jpg)、[最终版辅助字号](ios/16-profile-final-accessibility.jpg)、[首轮](ios/16-profile.jpg) |
| 个人资料 | [普通字号](ios/17-profile-info.jpg)、[辅助大字体](ios/17-profile-info-accessibility.jpg) |
| 能力文字录入 | [输入页](ios/19-description.jpg)、[缺单位禁用](ios/19-review-missing-unit.jpg)、[明确设为当前](ios/19-review-current.png) |
| 补记候选核对 | [默认选择](ios/15-notes-review.jpg)、[替换当前预览](ios/15-notes-review-current.jpg)、[辅助字号](ios/15-notes-review-accessibility.jpg) |
| 能力详情 | [当前能力和历史](ios/18-ability-detail.jpg) |
| 设置 | [授权与 AI 开关](ios/20-settings.jpg) |

实际操作通过：页面前进／返回；5 张满额禁用拍照／相册，继续草稿后移除一张恢复添加；补记“只保存补记”保存并返回详情；能力单位 kg→lb→kg 且原始值保留；保存失败“稍后处理”返回仍保留入口。大字体检查使用 `accessibility-extra-large`，已恢复原值 `large`。未执行真实拍照、真实模型请求、真实磁盘故障或 Watch 联机训练。

复验时在 **Debug iOS Simulator** 的启动环境设置 `SLASHWOD_VISUAL_AUDIT`：

- `empty`：空资料和空训练。
- `populated`：合成能力历史、正常／中断／本地保存失败记录。
- `pending`：在上述样例上增加未连接 Watch 的课表。
- `capture`：增加 5 张绘制的虚构图片和预置中文草稿。
- `abilities`：能力描述页预填缺单位、明确技巧等虚构文字；补记预填一项完整、一项缺次数。
- `parsing`：打开录入后只展示真实进度页布局，不创建网络请求；可操作“改为手动填写”。
- `advice-failed`：未同步且建议失败的课表；无授权，因此不提供真实 AI 重试。
- `live` / `live-paused`：由原状态转换器产生虚构训练／暂停状态，交给手机镜像投影；所有发送均本地拒绝，无真实 Watch 或 HealthKit 会话。

每次启动写入新的 App 临时子目录，不读取／改写实际训练库；关闭真实 AI 配置加载、Watch 服务激活及后台健康重试。Release 和真机不编译此样例。取消环境变量并重新启动即可返回正常数据；本轮已恢复正常运行。请勿用样例模式验收真实同步／健康写入。

最新标准检查见 check-output.txt：444 个具名测试、iOS / watchOS 构建成功。最终版经 XcodeBuildMCP 再构建、安装和实际 UI 操作：

- 缺单位阻断确认，选 kg 后恢复；完整描述候选确认保存并退出。
- 描述默认仅历史，显式选择“同时设为当前能力”才替换当前；新历史不自动变为当前。
- 补记先独立保存，再提取候选；硬拉缺次数默认不选，勾选后整批按钮禁用；取消勾选并明确更新前蹲后，当前 5 次值为 60 kg，单次最大仍为 90 kg。
- 手机浏览其他部分不改变阶段；取消结束返回原训练状态；半屏确认两个按钮完整可见。暂停状态计时灰色、继续按钮琥珀色。
- 新标签栏三入口切换、二级页隐藏／返回恢复；辅助大字体下可见和可操作。

尚未执行云端能力文字 AI、真实 Watch 联机或同尺寸设计像素对照，不能把这些截图声明为一比一验收。原生导航、系统授权及设备安全区仍按平台呈现。旧截图保留为修正过程证据，最终根页以 `*-final` 为准。
