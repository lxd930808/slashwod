#!/bin/bash
set -euo pipefail

CODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$CODE_DIR"
LOG_DIR="$CODE_DIR/DerivedData/check-logs"
mkdir -p "$LOG_DIR"

# 受限 coding-agent 环境不能写用户级缓存，也不能创建工具自身的嵌套 sandbox。
# 显式启用或检测到 Codex seatbelt 时仅调整工具缓存/子进程选项；不跳过测试、构建或改变宿主访问权限。
SWIFT_CHECK_OPTIONS=(--package-path SlashWODCore)
XCODE_CHECK_OPTIONS=(CODE_SIGNING_ALLOWED=NO)
CONSTRAINED_BUILD="${SLASHWOD_CONSTRAINED_BUILD:-auto}"
if [[ "$CONSTRAINED_BUILD" == "auto" && "${CODEX_SANDBOX:-}" == "seatbelt" ]]; then
    CONSTRAINED_BUILD=1
    echo '检测到受限环境：使用仓库内缓存，执行完整检查。'
fi
if [[ "$CONSTRAINED_BUILD" == "1" ]]; then
    export CLANG_MODULE_CACHE_PATH="$CODE_DIR/DerivedData/ModuleCache"
    export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
    SWIFT_CHECK_OPTIONS+=(--disable-sandbox --cache-path "$CODE_DIR/DerivedData/SwiftPMCache")
    XCODE_CHECK_OPTIONS+=(-IDEDisablePackageManifestCaching=YES -IDEPackageSupportDisableManifestSandbox=YES
        'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox')
fi

run_step() {
    local label="$1"
    local log="$2"
    shift 2
    printf '\n▶ %s\n' "$label"
    if "$@" > "$log" 2>&1; then
        printf '✓ %s\n' "$label"
        sed -n '/Test run with/p; /BUILD SUCCEEDED/p; /Created project at/p' "$log"
    else
        local result=$?
        printf '✗ %s（退出码 %s）\n' "$label" "$result" >&2
        tail -n 60 "$log" >&2
        printf '完整日志：%s\n' "$log" >&2
        exit "$result"
    fi
}

check_colors() {
    # 忽略单行注释，仅拦截直接硬编码 RGB/色值构造；允许语义色 token、系统色与普通数值常量。
    local raw="" result=0 matches=""
    raw="$(rg --line-number --no-heading --color never \
        --glob '*.swift' --glob '!SlashWODColor.swift' --glob '!SlashWODColor+SwiftUI.swift' \
        '#colorLiteral\s*\(|\b(?:Color|UIColor|NSColor|CGColor)\s*(?:\.\s*init\s*)?\(\s*(?:red|white|hue|displayP3Red|srgbRed|gray|colorSpace)\s*:|\.\s*init\s*\(\s*(?:(?:red|white|hue|displayP3Red|srgbRed|gray|colorSpace)\s*:|\.(?:sRGB|sRGBLinear|displayP3)\s*,)' \
        SlashWOD SlashWODWatch SlashWODShareExtension SlashWODWidgets SlashWODWatchWidgets SlashWODCore/Sources/SlashWODUI)" || result=$?
    case "$result" in
        0)
            matches="$(printf '%s\n' "$raw" | grep -Ev '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
            if [[ -n "$matches" ]]; then
                printf '%s\n禁止直接硬编码 RGB 色值构造；请优先使用 SlashWODColor 语义 token。\n' "$matches" >&2
                return 1
            fi
            echo '语义色源码检查通过。'
            ;;
        1) echo '语义色源码检查通过。' ;;
        *) return "$result" ;;
    esac
}

run_step "1/4：语义色源码检查" "$LOG_DIR/colors.log" check_colors

run_step "2/4：macOS 核心包与组件单元测试" "$LOG_DIR/swift-test.log" \
    swift test "${SWIFT_CHECK_OPTIONS[@]}"

run_step "生成 Xcode 工程" "$LOG_DIR/xcodegen.log" xcodegen generate

run_step "3/4：iOS App 构建" "$LOG_DIR/ios-build.log" \
    xcodebuild -project SlashWOD.xcodeproj -scheme SlashWOD -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData/iOS \
    "${XCODE_CHECK_OPTIONS[@]}" build

run_step "4/4：watchOS App 构建" "$LOG_DIR/watchos-build.log" \
    xcodebuild -project SlashWOD.xcodeproj -scheme SlashWODWatch -configuration Debug \
    -destination 'generic/platform=watchOS Simulator' -derivedDataPath DerivedData/watchOS \
    "${XCODE_CHECK_OPTIONS[@]}" build

printf '\n✓ 自检全部通过：语义色检查、包测试、iOS 构建、watchOS 构建。\n日志：%s\n' "$LOG_DIR"
