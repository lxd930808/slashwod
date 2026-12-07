#!/bin/bash
set -euo pipefail
set +x

# Xcode Cloud 不可用时，应急上传 iOS App（内嵌 watchOS App）供 TestFlight 内部测试。
# 依赖本机 Xcode 已登录的账号和钥匙串中的 Apple Distribution 证书；不提交外部 Beta 审核。
if [[ "${SLASHWOD_EMERGENCY_LOCAL_UPLOAD:-}" != "1" ]]; then
    printf '%s\n' \
        'TestFlight 已统一由 Xcode Cloud 发布并管理构建号，日常请勿从本机直传。' \
        '仅当 Xcode Cloud 不可用且需要本机应急接管时，显式设置 SLASHWOD_EMERGENCY_LOCAL_UPLOAD=1 和 SLASHWOD_BUILD_NUMBER=<构建号>（纯数字）。' >&2
    exit 1
fi
BUILD_NUMBER="${SLASHWOD_BUILD_NUMBER:-}"
if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    printf '✗ 应急上传必须显式指定纯数字 SLASHWOD_BUILD_NUMBER（构建号）。\n' >&2
    exit 1
fi

remind_cloud_build_number() {
    printf '应急上传后，请在 App Store Connect → Xcode Cloud → Settings → Build Number 将 Next Build Number 调高到大于 %s，或在下一版提升 MARKETING_VERSION，以免云端构建撞号或被本机构建盖住。\n' "$BUILD_NUMBER"
}
remind_cloud_build_number

CODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$CODE_DIR"
OUT_DIR="$CODE_DIR/DerivedData/testflight/$BUILD_NUMBER"
ARCHIVE="$OUT_DIR/SlashWOD.xcarchive"
mkdir -p "$OUT_DIR"

printf '▶ 构建号 %s\n' "$BUILD_NUMBER"
xcodegen generate > "$OUT_DIR/xcodegen.log"

printf '▶ Archive（Release）\n'
xcodebuild -project SlashWOD.xcodeproj -scheme SlashWOD -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
    -derivedDataPath DerivedData/testflight/build -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" archive > "$OUT_DIR/archive.log" 2>&1 \
    || { tail -n 40 "$OUT_DIR/archive.log" >&2; exit 1; }

# 核验 DeepSeek 模型、发布包中的服务配置，以及 iOS 与内嵌 watchOS 的构建号。
APP_DIR="$ARCHIVE/Products/Applications/SlashWOD.app"
APP_PLIST="$APP_DIR/Info.plist"
WATCH_APP_DIR="$APP_DIR/Watch/SlashWODWatch.app"
WATCH_PLIST="$WATCH_APP_DIR/Info.plist"
MODEL="$(/usr/libexec/PlistBuddy -c 'Print :SlashWODDeepSeekModel' "$APP_PLIST" 2>/dev/null || true)"
if [[ ! "$MODEL" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]]; then
    printf '✗ 发布包缺少有效的 DeepSeek 模型，已停止上传。\n' >&2
    exit 1
fi
PROXY_URL="$(/usr/libexec/PlistBuddy -c 'Print :SlashWODAIProxyURL' "$APP_PLIST" 2>/dev/null || true)"
if [[ ! "$PROXY_URL" =~ ^https://[A-Za-z0-9.-]+ ]]; then
    printf '✗ 发布包缺少有效的 HTTPS AI 代理地址（SlashWODAIProxyURL），已停止上传。\n' >&2
    exit 1
fi
EMBEDDED_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SlashWODDeepSeekAPIKey' "$APP_PLIST" 2>/dev/null || true)"
if [[ -n "$EMBEDDED_KEY" && "$EMBEDDED_KEY" != "DISABLED_USE_PROXY" && "$EMBEDDED_KEY" != "LOCAL_ONLY_REPLACE_ME" ]]; then
    printf '✗ 发布包不得嵌入 DeepSeek API 密钥（SlashWODDeepSeekAPIKey），已停止上传。\n' >&2
    exit 1
fi
for LEGACY_KEY in SlashWODOpenRouterAPIKey SlashWODParseProvider SlashWODBailianAPIKey SlashWODBailianModel; do
    if /usr/libexec/PlistBuddy -c "Print :$LEGACY_KEY" "$APP_PLIST" >/dev/null 2>&1; then
        printf '✗ 发布包含旧 AI 服务配置，已停止上传。\n' >&2
        exit 1
    fi
done

for COMPONENT_PLIST in \
    "$APP_PLIST" \
    "$APP_DIR/PlugIns/SlashWODShareExtension.appex/Info.plist" \
    "$APP_DIR/PlugIns/SlashWODWidgets.appex/Info.plist" \
    "$WATCH_PLIST" \
    "$WATCH_APP_DIR/PlugIns/SlashWODWatchWidgets.appex/Info.plist"; do
    if [ ! -f "$COMPONENT_PLIST" ]; then
        printf '✗ 归档缺少必要组件：%s\n' "$COMPONENT_PLIST" >&2
        exit 1
    fi
    COMP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$COMPONENT_PLIST")"
    if [ "$COMP_BUILD" != "$BUILD_NUMBER" ]; then
        printf '✗ 组件构建号不一致（%s 期望 %s，实际 %s）\n' "$COMPONENT_PLIST" "$BUILD_NUMBER" "$COMP_BUILD" >&2
        exit 1
    fi
done
printf '✓ 双端归档核验通过：iOS 主应用 + 分享扩展 + 小组件、watchOS 应用 + 表盘小组件均已内嵌（构建号 %s）。\n' "$BUILD_NUMBER"

printf '▶ 上传 App Store Connect\n'
TEAM_ID="${SLASHWOD_TEAM_ID:-}"
if [[ -z "$TEAM_ID" && -f Config/Signing.local.xcconfig ]]; then
    TEAM_ID="$(awk -F= '/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=/{gsub(/\/\/.*$/, "", $2); gsub(/[[:space:]]/, "", $2); print $2; exit}' Config/Signing.local.xcconfig)"
fi
if [[ -z "$TEAM_ID" || "$TEAM_ID" == "YOUR_TEAM_ID" || ! "$TEAM_ID" =~ ^[A-Za-z0-9-]+$ ]]; then
    printf '✗ 缺少有效的 Apple Team ID：请在 Git 忽略的 code/Config/Signing.local.xcconfig 中设置 DEVELOPMENT_TEAM，或传入 SLASHWOD_TEAM_ID。\n' >&2
    exit 1
fi
EXPORT_OPTIONS="$OUT_DIR/ExportOptions.plist"
cp Config/ExportOptions.plist "$EXPORT_OPTIONS"
/usr/libexec/PlistBuddy -c "Set :teamID $TEAM_ID" "$EXPORT_OPTIONS"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$EXPORT_OPTIONS" \
    -exportPath "$OUT_DIR/export" -allowProvisioningUpdates > "$OUT_DIR/upload.log" 2>&1 \
    || { tail -n 40 "$OUT_DIR/upload.log" >&2; exit 1; }

printf '✓ 已上传构建 %s（版本 %s）\n日志：%s\n' "$BUILD_NUMBER" \
    "$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleShortVersionString' "$ARCHIVE/Info.plist")" "$OUT_DIR"
remind_cloud_build_number
