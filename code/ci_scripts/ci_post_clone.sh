#!/bin/bash
set -euo pipefail
set +x

if [[ "${CI_XCODE_CLOUD:-}" != "TRUE" ]]; then
    echo "This script is for Xcode Cloud only. Locally, use code/scripts/check.sh." >&2
    exit 1
fi

CODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$CODE_DIR"
: "${CI_TEAM_ID:?Xcode Cloud did not provide CI_TEAM_ID}"
if [[ ! "$CI_TEAM_ID" =~ ^[A-Za-z0-9-]+$ ]]; then
    echo "Invalid CI_TEAM_ID." >&2
    exit 1
fi

# Keep credentials out of logs and reject xcconfig syntax in the secret value.
DEEPSEEK_KEY="${SLASHWOD_DEEPSEEK_API_KEY:-}"
if [[ -n "$DEEPSEEK_KEY" && ! "$DEEPSEEK_KEY" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "Invalid SLASHWOD_DEEPSEEK_API_KEY format; value not printed." >&2
    exit 1
fi
if [[ -z "$DEEPSEEK_KEY" || "$DEEPSEEK_KEY" == "LOCAL_ONLY_REPLACE_ME" ]]; then
    if [[ "${CI_XCODEBUILD_ACTION:-}" == "archive" ]]; then
        echo "Archive requires the SLASHWOD_DEEPSEEK_API_KEY Secret in workflow settings." >&2
        exit 1
    fi
    echo "No DeepSeek key configured: this build can compile, but AI will be unavailable."
    DEEPSEEK_KEY="LOCAL_ONLY_REPLACE_ME"
fi

if [[ -n "${SLASHWOD_BUILD_NUMBER:-}" ]]; then
    echo "Ignoring SLASHWOD_BUILD_NUMBER; Xcode Cloud manages the build number."
fi
BUILD_NUMBER="${CI_BUILD_NUMBER:-}"
if [[ -n "$BUILD_NUMBER" && ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    echo "Invalid CI_BUILD_NUMBER format; value not printed." >&2
    exit 1
fi

export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1
if ! command -v xcodegen >/dev/null 2>&1; then
    if ! command -v brew >/dev/null 2>&1; then
        echo "XcodeGen and Homebrew are missing from the cloud environment." >&2
        exit 1
    fi
    brew install xcodegen
fi

# Both files are ignored by Git and exist only in this temporary cloud checkout.
umask 077
printf 'DEVELOPMENT_TEAM = %s\n' "$CI_TEAM_ID" > Config/Signing.local.xcconfig
if [[ -n "$BUILD_NUMBER" ]]; then
    printf 'CURRENT_PROJECT_VERSION = %s\n' "$BUILD_NUMBER" >> Config/Signing.local.xcconfig
    echo "Xcode Cloud build number: $BUILD_NUMBER"
fi
printf 'SLASHWOD_DEEPSEEK_API_KEY = %s\n' "$DEEPSEEK_KEY" > Config/Secrets.xcconfig
unset DEEPSEEK_KEY

xcodegen --version
xcodegen generate --spec project.yml
if [[ ! -f SlashWOD.xcodeproj/project.pbxproj ]]; then
    echo "XcodeGen did not create code/SlashWOD.xcodeproj/project.pbxproj." >&2
    exit 1
fi
echo "Xcode Cloud project ready: code/SlashWOD.xcodeproj"
