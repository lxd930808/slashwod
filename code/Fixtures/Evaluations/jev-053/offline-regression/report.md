# T10 离线评估记录

仅验证 App 侧校验、虚构样例覆盖、提示词文件加载；未执行真实模型调用，不能证明提示词效果或建议质量。

UTC: 2026-10-21T09:23:05Z
HEAD: ae3e16102b183c3488c1c68933e077b6b56f64d2（含工作区修改，实际文件以 SHA-256 为准）
swift-driver version: 1.168.6 Apple Swift version 6.4 (swiftlang-6.4.0.34.1 clang-2100.3.34.1)
Target: arm64-apple-macosx27.0.0

命令：swift test --disable-sandbox --package-path SlashWODCore --filter AI
缓存显式设在 code/DerivedData/t10/cache；此补充检查不代替 check.sh 或 App 构建。
虚构场景：正常、缺单位、资料不足、多图重复（含正常重复组）、数值冲突。

退出码：0
```text
􁁛  Test run with 49 tests in 10 suites passed after 0.044 seconds.
```
完整输出：tests.log；输入与实现指纹：sha256.txt。
