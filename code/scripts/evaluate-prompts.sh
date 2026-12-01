#!/bin/bash
set -euo pipefail
CODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# 可指定留存目录；默认生成不覆盖历史的独立目录。没有任何网络/模型调用。
REPORT_DIR="${1:-$CODE_DIR/Fixtures/Evaluations/$(date -u +%Y%m%dT%H%M%SZ)}"
mkdir -p "$REPORT_DIR"
REPORT_DIR="$(cd "$REPORT_DIR" && pwd)"
cd "$CODE_DIR"
export CLANG_MODULE_CACHE_PATH="$CODE_DIR/DerivedData/t10/cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CODE_DIR/DerivedData/t10/cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
{
    echo '# T10 离线评估记录'
    echo
    echo '仅验证 App 侧校验、虚构样例覆盖、提示词文件加载；未执行真实模型调用，不能证明提示词效果或建议质量。'
    echo
    echo "UTC: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "HEAD: $(git rev-parse HEAD)（含工作区修改，实际文件以 SHA-256 为准）"
    swift --version 2>&1
    echo
    echo "命令：swift test --disable-sandbox --package-path SlashWODCore --filter 'AI|DeepSeekGatewayTests|RecoveryWordingTests'"
    echo '缓存显式设在 code/DerivedData/t10/cache；此补充检查不代替 check.sh 或 App 构建。'
    echo '虚构场景：正常、缺单位、资料不足、多图重复（含正常重复组）、数值冲突。'
} > "$REPORT_DIR/report.md"
# 记录模板、schema、样例、校验、领域契约和测试版本，避免只记录提示词版本号。
shasum -a 256 Prompts/*.txt Prompts/Schemas/*.json Fixtures/T10/*.json \
    SlashWODCore/Sources/SlashWODCore/AI/*.swift SlashWODCore/Sources/SlashWODCore/Domain/*.swift \
    SlashWODCore/Sources/SlashWODCore/Abilities/MovementCatalog.swift \
    SlashWODCore/Sources/SlashWODCore/Abilities/Resources/movements.json \
    SlashWODCore/Tests/SlashWODCoreTests/AI/*.swift scripts/evaluate-prompts.sh > "$REPORT_DIR/sha256.txt"
status=0
swift test --disable-sandbox --package-path SlashWODCore --filter 'AI|DeepSeekGatewayTests|RecoveryWordingTests' > "$REPORT_DIR/tests.log" 2>&1 || status=$?
{
    echo
    echo "退出码：$status"
    echo '```text'
    sed -n '/Test run with/p; /Test.*failed/p; /error:/p' "$REPORT_DIR/tests.log"
    echo '```'
    echo '完整输出：tests.log；输入与实现指纹：sha256.txt。'
} >> "$REPORT_DIR/report.md"
cat "$REPORT_DIR/report.md"
exit "$status"
