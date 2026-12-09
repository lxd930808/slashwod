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

if [[ -n "${SLASHWOD_DEEPSEEK_API_KEY:-}" ]]; then
    echo "Ignoring SLASHWOD_DEEPSEEK_API_KEY; Release builds use SLASHWOD_AI_PROXY_URL and never embed API keys."
fi

# Validate HTTPS proxy URL without printing potentially sensitive values on invalid format.
PROXY_URL="${SLASHWOD_AI_PROXY_URL:-}"
if [[ -n "$PROXY_URL" ]]; then
    if [[ ! "$PROXY_URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$ ]] || [[ "$PROXY_URL" == *'$('* ]] || [[ "${PROXY_URL#https://}" == *//* ]]; then
        echo "Invalid SLASHWOD_AI_PROXY_URL format (must be an https:// URL without query/fragment); value not printed." >&2
        exit 1
    fi
fi
if [[ -z "$PROXY_URL" ]]; then
    if [[ "${CI_XCODEBUILD_ACTION:-}" == "archive" ]]; then
        echo "Archive requires SLASHWOD_AI_PROXY_URL in Xcode Cloud workflow environment settings." >&2
        exit 1
    fi
    echo "No AI proxy URL configured: this build can compile, but AI will be unavailable."
fi

# Optional HTTPS Box Channel URL (when empty, app falls back to local seeded box channels).
BOX_URL="${SLASHWOD_BOX_SERVER_URL:-}"
if [[ -n "$BOX_URL" ]]; then
    if [[ ! "$BOX_URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$ ]] || [[ "$BOX_URL" == *'$('* ]] || [[ "${BOX_URL#https://}" == *//* ]]; then
        echo "Invalid SLASHWOD_BOX_SERVER_URL format (must be an https:// URL without query/fragment); value not printed." >&2
        exit 1
    fi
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

# Generated files are ignored by Git and exist only in this temporary cloud checkout.
umask 077
printf 'DEVELOPMENT_TEAM = %s\n' "$CI_TEAM_ID" > Config/Signing.local.xcconfig
if [[ -n "$BUILD_NUMBER" ]]; then
    printf 'CURRENT_PROJECT_VERSION = %s\n' "$BUILD_NUMBER" >> Config/Signing.local.xcconfig
    echo "Xcode Cloud build number: $BUILD_NUMBER"
fi
if [[ -n "$PROXY_URL" ]]; then
    # Escape `://` as `:/$()/` so Xcode does not parse `//` as an xcconfig comment.
    # Avoid `${var/pat/repl}` backslash escapes: macOS / Xcode Cloud Bash 3.2 emits literal `\/`.
    printf 'SLASHWOD_AI_PROXY_URL = https:/$()/%s\n' "${PROXY_URL#https://}" > Config/Proxy.local.xcconfig
else
    printf 'SLASHWOD_AI_PROXY_URL =\n' > Config/Proxy.local.xcconfig
fi
if [[ -n "$BOX_URL" ]]; then
    printf 'SLASHWOD_BOX_SERVER_URL = https:/$()/%s\n' "${BOX_URL#https://}" >> Config/Proxy.local.xcconfig
else
    printf 'SLASHWOD_BOX_SERVER_URL =\n' >> Config/Proxy.local.xcconfig
fi
unset PROXY_URL BOX_URL

xcodegen --version
xcodegen generate --spec project.yml
if [[ ! -f SlashWOD.xcodeproj/project.pbxproj ]]; then
    echo "XcodeGen did not create code/SlashWOD.xcodeproj/project.pbxproj." >&2
    exit 1
fi
echo "Xcode Cloud project ready: code/SlashWOD.xcodeproj"
