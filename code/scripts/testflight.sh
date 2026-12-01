#!/bin/bash
set -euo pipefail

# 打包 iOS App（内嵌 watchOS App）并上传 App Store Connect，供 TestFlight 内部测试。
# 依赖本机 Xcode 已登录的账号和钥匙串中的 Apple Distribution 证书；不提交外部 Beta 审核。
# 构建号按时间生成，两端一致；不修改 project.yml 中的版本。
CODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$CODE_DIR"
BUILD_NUMBER="${SLASHWOD_BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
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
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist Config/ExportOptions.plist \
    -exportPath "$OUT_DIR/export" -allowProvisioningUpdates > "$OUT_DIR/upload.log" 2>&1 \
    || { tail -n 40 "$OUT_DIR/upload.log" >&2; exit 1; }

printf '✓ 已上传构建 %s（版本 %s）\n日志：%s\n' "$BUILD_NUMBER" \
    "$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleShortVersionString' "$ARCHIVE/Info.plist")" "$OUT_DIR"
