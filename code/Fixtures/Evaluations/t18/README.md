# T18 验证证据

- `default-check.txt`：实际运行 `./code/scripts/check.sh` 的完整 stdout/stderr，未设置 `SLASHWOD_CONSTRAINED_BUILD`；脚本自动识别 seatbelt，完整执行语义色、Swift 包测试、XcodeGen、iOS 与 watchOS 构建，无跳过步骤。
- `ui-consent.json`：XcodeBuildMCP 在 iPhone 17 Pro／iOS 26.5 模拟器上逐项开启再关闭四项开关的运行时快照。每步记录完整四项状态；App 没有配置 AI 服务，无真实 AI 请求。
- `ui-policy-unit.json`：最终界面选择 P-05 的两种策略，以及 kg → lb → kg 的运行时状态。
- `profile.jpg`、`settings.jpg`、`policy-and-unit.jpg`：最终个人资料、四项授权和 P-05／单位区域；`export.jpg`：实际系统导出面板。
- 图片为模拟器界面截屏，只含空白／虚构测试资料。不是设计稿、真机证据，也不包含健康数据或密钥。

验证范围：设置与个人资料导航、五项未填写与不填性别、全空完成保存、开关独立、服务留存文案与导出系统面板。核心测试检查请求白名单、晚到隔离、单位副作用、P-05 两种策略、文件授权收据持久化及备份合并。

未验证：指定 iPhone 15／iOS 27 与 Watch Ultra 2／watchOS 27 真机、动态字体所有档位／VoiceOver、系统文件选择器实际保存后再选择同一文件导入的完整往返、真实供应商调用及 P-01 留存删除事实。运行时 UI 快照工具只识别 App 本体，系统 Files 面板须另验；截图可证明导出面板已打开，不能据此声称文件已保存。
