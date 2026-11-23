#!/bin/bash
set -euo pipefail
CODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$CODE_DIR"
: "${SLASHWOD_AUDIT_DEVICE:?Set SLASHWOD_AUDIT_DEVICE to an iOS 27+ simulator UUID}"
OUT="DerivedData/readiness-ui/$(date +%Y%m%d%H%M%S)"
mkdir -p "$OUT"
# 仅临时增加 UI 测试 target；退出时恢复正式工程，发布脚本也会重新生成。
trap 'xcodegen generate > "$OUT/restore-project.log" 2>&1' EXIT
xcodegen generate --spec project-readiness-audit.yml > "$OUT/xcodegen.log"
run_audit() {
    local name="$1" device="$2"
    shift 2
    xcodebuild test -project SlashWOD.xcodeproj -scheme ReadinessAudit \
        -destination "platform=iOS Simulator,id=$device" \
        -derivedDataPath DerivedData/ReadinessAuditBuild \
        -resultBundlePath "$OUT/$name.xcresult" \
        -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO "$@" > "$OUT/$name.log" 2>&1 \
        || { tail -n 50 "$OUT/$name.log" >&2; exit 1; }
    xcrun xcresulttool get test-results summary --path "$OUT/$name.xcresult" > "$OUT/$name-summary.json"
    xcrun xcresulttool export attachments --path "$OUT/$name.xcresult" \
        --output-path "$OUT/$name-attachments" > "$OUT/$name-export.log"
}
run_audit voiceover "$SLASHWOD_AUDIT_DEVICE" \
    -only-testing:ReadinessAuditUITests/ReadinessAuditTests/testAccessibilityVoiceOverTrendAndDailyReadouts
run_audit visual "${SLASHWOD_VISUAL_DEVICE:-$SLASHWOD_AUDIT_DEVICE}" \
    -only-testing:ReadinessAuditUITests/ReadinessAuditTests/testVisualMatrix \
    -only-testing:ReadinessAuditUITests/ReadinessAuditTests/testShortSleepNoticeAndTrack \
    -only-testing:ReadinessAuditUITests/ReadinessAuditTests/testTrendAndConsentInteractions
python3 - "$OUT" <<'PYTHON'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
for name, expected in [('voiceover', 1), ('visual', 3)]:
    result = json.loads((root / f'{name}-summary.json').read_text())
    if result['passedTests'] != expected or result['failedTests'] or result['skippedTests']:
        sys.exit('准备状态的四项 UI 验证必须全部通过；VoiceOver 跳过不算通过。')
PYTHON
printf '066 界面／VoiceOver 验证结果：%s\n' "$CODE_DIR/$OUT"
