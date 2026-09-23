# T10 离线评估记录

仅验证 App 侧校验、虚构样例覆盖、提示词文件加载；未执行真实模型调用，不能证明提示词效果或建议质量。

UTC: 2026-09-22T09:05:36Z
HEAD: bbfd8520407c3eeccaaf41c9affde040afb8d49a（含工作区修改，实际文件以 SHA-256 为准）
swift-driver version: 1.168.6 Apple Swift version 6.4 (swiftlang-6.4.0.34.1 clang-2100.3.34.1)
Target: arm64-apple-macosx27.0.0

命令：swift test --disable-sandbox --package-path SlashWODCore --filter AI
缓存显式设在 code/DerivedData/t10/cache；此补充检查不代替 check.sh 或 App 构建。
虚构场景：课表／建议既有边界；能力解析的缺单位、动作歧义、历史日期、1RM、器械 cal、部分选择、目标／注入指令、取消／撤权与新授权兼容。

退出码：0
```text
􁁛  Test run with 41 tests in 9 suites passed after 0.037 seconds.
```
完整输出：tests.log；输入与实现指纹：sha256.txt。
