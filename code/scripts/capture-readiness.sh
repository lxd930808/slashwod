#!/bin/bash
set -euo pipefail
CODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
: "${SLASHWOD_AUDIT_DEVICE:?Set SLASHWOD_AUDIT_DEVICE to the isolated iPhone simulator UUID}"
OUT="$CODE_DIR/Fixtures/Readiness/Screenshots"
mkdir -p "$OUT"
APP="$CODE_DIR/DerivedData/iOS/Build/Products/Debug-iphonesimulator/SlashWOD.app"
xcrun simctl install "$SLASHWOD_AUDIT_DEVICE" "$APP"
xcrun simctl status_bar "$SLASHWOD_AUDIT_DEVICE" override --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 --batteryState charged --batteryLevel 100
for scenario in readiness-main readiness-short-sleep today-readiness-high today-readiness-low \
    readiness-partial readiness-load-only readiness-baseline readiness-adverse readiness-extreme readiness-trend readiness-consent; do
    for appearance in light dark; do
        for size in large accessibility-extra-large; do
            xcrun simctl ui "$SLASHWOD_AUDIT_DEVICE" appearance "$appearance"
            xcrun simctl ui "$SLASHWOD_AUDIT_DEVICE" content_size "$size"
            SIMCTL_CHILD_SLASHWOD_VISUAL_AUDIT="$scenario" xcrun simctl launch --terminate-running-process \
                "$SLASHWOD_AUDIT_DEVICE" com.slashwod.SlashWOD -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN > /dev/null
            sleep 2
            xcrun simctl io "$SLASHWOD_AUDIT_DEVICE" screenshot "$OUT/$scenario-$appearance-$size.png"
        done
    done
done
xcrun simctl ui "$SLASHWOD_AUDIT_DEVICE" appearance light
xcrun simctl ui "$SLASHWOD_AUDIT_DEVICE" content_size large
