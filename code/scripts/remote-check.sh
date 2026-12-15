#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$REPO_ROOT"

usage() {
    cat <<'EOF'
用法：
  ./code/scripts/remote-check.sh [模式] [选项]

模式（默认 all）：
  all        增量同步到远程 Mac 并执行完整 ./code/scripts/check.sh（语义色 + 单测 + iOS + watchOS）
  test       增量同步并仅执行语义色检查 + SwiftPM 单元测试
  ios        增量同步并仅执行 xcodegen + iOS Simulator 构建
  watchos    增量同步并仅执行 xcodegen + watchOS Simulator 构建
  sync-only  仅同步本地增量改动到远程 Mac（自动启用 --keep）

选项：
  --keep                  完成后保留远程 Mac 上的同步改动（默认自动还原保持干净）
  --force-clean           即使远程 Mac 当前存在未提交改动也强制重置（慎用）
  --space <name>          覆盖 REMOTE_MAC_SPACE
  --repo <path>           覆盖 REMOTE_MAC_REPO
  --prepare-only <dir>    仅在本地生成同步包与远端执行脚本，不调用 cua CLI（供受限沙箱 Agent 配合 Cua MCP 使用）
  --remote-head <sha>     配合 --prepare-only 指定远端当前 HEAD，用于判断是否打包增量 git bundle
  -h, --help              显示帮助

配置：
  默认读取仓库根目录的 .remote-mac.env（已被 .gitignore 忽略），可参考 .remote-mac.env.example。
EOF
}

# 保存调用前显式传入的环境变量，确保优先级：CLI 参数 > 环境变量 > .remote-mac.env
ENV_REMOTE_MAC_SPACE="${REMOTE_MAC_SPACE-}"
ENV_REMOTE_MAC_REPO="${REMOTE_MAC_REPO-}"
ENV_REMOTE_MAC_EXTRA_PATH="${REMOTE_MAC_EXTRA_PATH-}"
ENV_REMOTE_MAC_KEEP_CHANGES="${REMOTE_MAC_KEEP_CHANGES-}"
ENV_REMOTE_MAC_ALLOW_DIRTY="${REMOTE_MAC_ALLOW_DIRTY-}"

CONFIG_FILE="$REPO_ROOT/.remote-mac.env"
if [[ -f "$CONFIG_FILE" ]]; then
    # 仅解析简单的 KEY=VALUE 行，避免执行任意命令
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line#"${line%%[![:space:]]*}"}"
        [[ -z "$line" || "$line" == \#* ]] && continue
        if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            key="${BASH_REMATCH[1]}"
            val="${BASH_REMATCH[2]}"
            val="${val%\"}"
            val="${val#\"}"
            val="${val%\'}"
            val="${val#\'}"
            case "$key" in
                REMOTE_MAC_SPACE|REMOTE_MAC_REPO|REMOTE_MAC_EXTRA_PATH|REMOTE_MAC_KEEP_CHANGES|REMOTE_MAC_ALLOW_DIRTY)
                    printf -v "$key" '%s' "$val"
                    ;;
            esac
        fi
    done < "$CONFIG_FILE"
fi

[[ -n "$ENV_REMOTE_MAC_SPACE" ]] && REMOTE_MAC_SPACE="$ENV_REMOTE_MAC_SPACE"
[[ -n "$ENV_REMOTE_MAC_REPO" ]] && REMOTE_MAC_REPO="$ENV_REMOTE_MAC_REPO"
[[ -n "$ENV_REMOTE_MAC_EXTRA_PATH" ]] && REMOTE_MAC_EXTRA_PATH="$ENV_REMOTE_MAC_EXTRA_PATH"
[[ -n "$ENV_REMOTE_MAC_KEEP_CHANGES" ]] && REMOTE_MAC_KEEP_CHANGES="$ENV_REMOTE_MAC_KEEP_CHANGES"
[[ -n "$ENV_REMOTE_MAC_ALLOW_DIRTY" ]] && REMOTE_MAC_ALLOW_DIRTY="$ENV_REMOTE_MAC_ALLOW_DIRTY"

REMOTE_MAC_SPACE="${REMOTE_MAC_SPACE:-}"
REMOTE_MAC_REPO="${REMOTE_MAC_REPO:-}"
REMOTE_MAC_EXTRA_PATH="${REMOTE_MAC_EXTRA_PATH:-/opt/homebrew/bin:/usr/local/bin}"
KEEP_CHANGES="${REMOTE_MAC_KEEP_CHANGES:-0}"
FORCE_CLEAN="${REMOTE_MAC_ALLOW_DIRTY:-0}"

MODE="all"
MODE_SET=0
PREPARE_ONLY_DIR=""
REMOTE_HEAD_HINT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        all|test|ios|watchos|sync-only)
            if [[ "$MODE_SET" == "1" ]]; then
                echo "错误：重复指定模式：$1" >&2
                exit 2
            fi
            MODE="$1"
            MODE_SET=1
            shift
            ;;
        --keep)
            KEEP_CHANGES=1
            shift
            ;;
        --force-clean)
            FORCE_CLEAN=1
            shift
            ;;
        --space)
            REMOTE_MAC_SPACE="${2:-}"
            shift 2
            ;;
        --repo)
            REMOTE_MAC_REPO="${2:-}"
            shift 2
            ;;
        --prepare-only)
            PREPARE_ONLY_DIR="${2:-}"
            shift 2
            ;;
        --remote-head)
            REMOTE_HEAD_HINT="${2:-}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "错误：未知参数 $1（使用 --help 查看用法）" >&2
            exit 2
            ;;
    esac
done

if [[ "$MODE" == "sync-only" ]]; then
    KEEP_CHANGES=1
fi

if [[ -z "$REMOTE_MAC_REPO" ]]; then
    echo "错误：未配置 REMOTE_MAC_REPO。请复制 .remote-mac.env.example 为 .remote-mac.env 并填写配置。" >&2
    exit 2
fi

if [[ -z "$PREPARE_ONLY_DIR" ]]; then
    if [[ -z "$REMOTE_MAC_SPACE" ]]; then
        echo "错误：未配置 REMOTE_MAC_SPACE。请复制 .remote-mac.env.example 为 .remote-mac.env 并填写配置。" >&2
        exit 2
    fi
    if ! command -v cua >/dev/null 2>&1; then
        echo "错误：未找到 cua CLI，请确认已安装并在 PATH 中。" >&2
        exit 2
    fi
fi

LOCAL_HEAD="$(git rev-parse HEAD)"
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"

if [[ -n "$PREPARE_ONLY_DIR" ]]; then
    STAGE_DIR="$PREPARE_ONLY_DIR"
    rm -rf "$STAGE_DIR"
    mkdir -p "$STAGE_DIR"
else
    STAGE_DIR="$(mktemp -d "/tmp/slashwod-remote-local-${RUN_ID}.XXXXXX")"
    STAGE_TAR="${STAGE_DIR}.tar.gz"
    cleanup_local() {
        trap - EXIT INT TERM HUP
        rm -rf "$STAGE_DIR" "$STAGE_TAR"
    }
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap cleanup_local EXIT
fi

REMOTE_STAGE="/tmp/slashwod-remote-check-${RUN_ID}"
REMOTE_TAR="${REMOTE_STAGE}.tar.gz"

# 1. 如果直连模式，先探测远程 Mac 仓库状态（不修改任何文件）
REMOTE_ORIG_HEAD="$REMOTE_HEAD_HINT"
REMOTE_HAS_LOCAL_HEAD="0"
if [[ -z "$PREPARE_ONLY_DIR" ]]; then
    printf '▶ 检查远程 Mac（%s）仓库状态...\n' "$REMOTE_MAC_SPACE"
    PROBE_CMD="$(printf 'cd %q && LOCK_DIR="$(git rev-parse --git-dir)/slashwod-remote-check.lock" && if [ -d "$LOCK_DIR" ]; then LPID="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"; if [ -z "$LPID" ] || kill -0 "$LPID" 2>/dev/null; then echo "LOCKED=${LPID:-starting}"; else echo "LOCKED="; fi; else echo "LOCKED="; fi && printf "HEAD=%%s\\n" "$(git rev-parse HEAD)" && if git cat-file -e %q^{commit} 2>/dev/null; then echo "HAS_LOCAL=1"; else echo "HAS_LOCAL=0"; fi && if [ -n "$(git status --porcelain)" ]; then echo "DIRTY=1"; else echo "DIRTY=0"; fi' "$REMOTE_MAC_REPO" "$LOCAL_HEAD")"
    PROBE_OUT="$(cua sb exec "$REMOTE_MAC_SPACE" --timeout 30 "$PROBE_CMD" 2>/dev/null)" || {
        echo "错误：无法连接远程 Mac（$REMOTE_MAC_SPACE）或仓库路径不存在：$REMOTE_MAC_REPO" >&2
        echo "请确认远程 Mac 已启动 cua 宿主服务（cua host status），或检查 .remote-mac.env 配置。" >&2
        exit 1
    }
    REMOTE_LOCKED="$(printf '%s\n' "$PROBE_OUT" | sed -n 's/^LOCKED=//p' | tail -n 1)"
    if [[ -n "$REMOTE_LOCKED" ]]; then
        echo "✗ 远程 Mac 仓库已有另一个 remote-check 任务正在运行（PID=$REMOTE_LOCKED），已中止以防并发冲突。" >&2
        exit 3
    fi
    REMOTE_ORIG_HEAD="$(printf '%s\n' "$PROBE_OUT" | sed -n 's/^HEAD=//p' | tail -n 1)"
    REMOTE_HAS_LOCAL_HEAD="$(printf '%s\n' "$PROBE_OUT" | sed -n 's/^HAS_LOCAL=//p' | tail -n 1)"
    REMOTE_DIRTY="$(printf '%s\n' "$PROBE_OUT" | sed -n 's/^DIRTY=//p' | tail -n 1)"

    if [[ "$REMOTE_DIRTY" == "1" && "$FORCE_CLEAN" != "1" ]]; then
        echo "✗ 远程 Mac 仓库存在未提交改动，已中止以防覆盖：" >&2
        echo "  $REMOTE_MAC_REPO" >&2
        echo "  如确认可以丢弃远程未提交改动，请添加 --force-clean 重试。" >&2
        exit 2
    fi
fi

# 2. 如果需要同步未推送的本地 commit，打包增量 git bundle
NEED_BUNDLE=0
if [[ "$REMOTE_HAS_LOCAL_HEAD" != "1" && -n "$REMOTE_ORIG_HEAD" && "$REMOTE_ORIG_HEAD" != "$LOCAL_HEAD" ]]; then
    if git cat-file -e "${REMOTE_ORIG_HEAD}^{commit}" 2>/dev/null \
        && git merge-base --is-ancestor "$LOCAL_HEAD" "$REMOTE_ORIG_HEAD" 2>/dev/null; then
        # 本地 HEAD 已是远端 HEAD 的祖先，远端对象库已包含该提交，无需打包 bundle
        NEED_BUNDLE=0
    else
        NEED_BUNDLE=1
    fi
fi

if [[ "$NEED_BUNDLE" == "1" ]]; then
    if [[ -n "$REMOTE_ORIG_HEAD" ]] && git cat-file -e "${REMOTE_ORIG_HEAD}^{commit}" 2>/dev/null; then
        if git merge-base --is-ancestor "$REMOTE_ORIG_HEAD" "$LOCAL_HEAD" 2>/dev/null; then
            git bundle create "$STAGE_DIR/commits.bundle" "${REMOTE_ORIG_HEAD}..HEAD" >/dev/null
        else
            MERGE_BASE="$(git merge-base "$REMOTE_ORIG_HEAD" "$LOCAL_HEAD" 2>/dev/null || true)"
            if [[ -n "$MERGE_BASE" && "$MERGE_BASE" != "$LOCAL_HEAD" ]]; then
                git bundle create "$STAGE_DIR/commits.bundle" "${MERGE_BASE}..HEAD" >/dev/null
            else
                git bundle create "$STAGE_DIR/commits.bundle" HEAD >/dev/null
            fi
        fi
    else
        git bundle create "$STAGE_DIR/commits.bundle" HEAD >/dev/null
    fi
fi

# 3. 打包所有已跟踪文件的未提交改动（含暂存、未暂存、删除、重命名、二进制）
git diff --binary HEAD > "$STAGE_DIR/tracked.patch"

# 4. 打包未跟踪且非忽略的新增文件（排除本地 agent 私有目录）
: > "$STAGE_DIR/untracked.nul"
UNTRACKED_COUNT=0
while IFS= read -r -d '' relpath; do
    case "$relpath" in
        .codex/*|.claude/*|.worktrees/*) continue ;;
    esac
    printf '%s\0' "$relpath" >> "$STAGE_DIR/untracked.nul"
    UNTRACKED_COUNT=$((UNTRACKED_COUNT + 1))
done < <(git ls-files --others --exclude-standard -z)

if [[ "$UNTRACKED_COUNT" -gt 0 ]]; then
    tar -czf "$STAGE_DIR/untracked.tar.gz" --null -T "$STAGE_DIR/untracked.nul"
fi

# 5. 生成远端自包含执行脚本（CLI 与 Cua MCP 复用同一套逻辑）
cat > "$STAGE_DIR/meta.env" <<EOF
REMOTE_MAC_REPO=$(printf '%q' "$REMOTE_MAC_REPO")
REMOTE_MAC_EXTRA_PATH=$(printf '%q' "$REMOTE_MAC_EXTRA_PATH")
LOCAL_HEAD=$(printf '%q' "$LOCAL_HEAD")
MODE=$(printf '%q' "$MODE")
KEEP_CHANGES=$(printf '%q' "$KEEP_CHANGES")
FORCE_CLEAN=$(printf '%q' "$FORCE_CLEAN")
UNTRACKED_COUNT=$(printf '%q' "$UNTRACKED_COUNT")
EOF

cat > "$STAGE_DIR/run-on-mac.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

STAGE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$STAGE_DIR/meta.env"

export PATH="${REMOTE_MAC_EXTRA_PATH}:${PATH}"
cd "$REMOTE_MAC_REPO"

GIT_DIR_ABS="$(cd "$(git rev-parse --git-dir)" && pwd)"
LOCK_DIR="${GIT_DIR_ABS}/slashwod-remote-check.lock"
LOCK_ACQUIRED=0
RESTORE_NEEDED=0
CLEANED_UP=0

acquire_lock() {
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        printf '%s\n' "$$" > "$LOCK_DIR/pid"
        LOCK_ACQUIRED=1
        return 0
    fi
    local existing_pid=""
    if [[ -f "$LOCK_DIR/pid" ]]; then
        existing_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
    fi
    if [[ -n "$existing_pid" && "$existing_pid" =~ ^[0-9]+$ ]] && ! kill -0 "$existing_pid" 2>/dev/null; then
        local stale_dir="${LOCK_DIR}.stale.$$"
        if mv "$LOCK_DIR" "$stale_dir" 2>/dev/null; then
            rm -rf "$stale_dir" 2>/dev/null || true
            if mkdir "$LOCK_DIR" 2>/dev/null; then
                printf '%s\n' "$$" > "$LOCK_DIR/pid"
                LOCK_ACQUIRED=1
                return 0
            fi
        fi
    fi
    return 1
}

if ! acquire_lock; then
    HOLDER_PID="$(cat "$LOCK_DIR/pid" 2>/dev/null || echo unknown)"
    echo "✗ 远程 Mac 仓库已有另一个 remote-check 任务正在运行（PID=$HOLDER_PID），已中止以防并发冲突。" >&2
    rm -rf "$STAGE_DIR" 2>/dev/null || true
    exit 3
fi

cleanup_remote() {
    local exit_code=$?
    trap - EXIT INT TERM HUP
    if [[ "$CLEANED_UP" == "1" ]]; then
        exit "$exit_code"
    fi
    CLEANED_UP=1
    set +e
    if [[ "$RESTORE_NEEDED" == "1" && "$KEEP_CHANGES" != "1" ]]; then
        RESTORE_NEEDED=0
        cd "$REMOTE_MAC_REPO" 2>/dev/null || true
        git reset --hard -q HEAD 2>/dev/null || true
        if [[ -s "$STAGE_DIR/untracked.nul" ]]; then
            while IFS= read -r -d '' relpath; do
                rm -f -- "$relpath" 2>/dev/null || true
                parent="$(dirname "$relpath")"
                while [[ "$parent" != "." && "$parent" != "/" ]]; do
                    rmdir "$parent" 2>/dev/null || break
                    parent="$(dirname "$parent")"
                done
            done < "$STAGE_DIR/untracked.nul"
        fi
        if [[ -n "$ORIG_BRANCH" ]]; then
            git checkout -q "$ORIG_BRANCH" 2>/dev/null || true
            git reset --hard -q "$ORIG_HEAD" 2>/dev/null || true
        else
            git checkout --detach -q "$ORIG_HEAD" 2>/dev/null || true
        fi
        if [[ -z "$(git status --porcelain 2>/dev/null)" ]]; then
            printf '\n✓ 远程 Mac 工作区已自动还原保持干净（HEAD=%s）。\n' "$(git rev-parse --short HEAD)"
        else
            printf '\n! 警告：远程 Mac 工作区还原后仍有残留改动，请检查 git status。\n' >&2
        fi
    elif [[ "$RESTORE_NEEDED" == "1" && "$KEEP_CHANGES" == "1" ]]; then
        RESTORE_NEEDED=0
        printf '\nℹ 已按 --keep 保留远程 Mac 上的同步改动。\n'
    fi
    rm -rf "$STAGE_DIR" 2>/dev/null || true
    if [[ "$LOCK_ACQUIRED" == "1" ]]; then
        LOCK_ACQUIRED=0
        rm -rf "$LOCK_DIR" 2>/dev/null || true
    fi
    exit "$exit_code"
}
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup_remote EXIT

ORIG_BRANCH="$(git symbolic-ref --short -q HEAD || true)"
ORIG_HEAD="$(git rev-parse HEAD)"

if [[ -n "$(git status --porcelain)" && "$FORCE_CLEAN" != "1" ]]; then
    echo "✗ 远程 Mac 仓库存在未提交改动，已中止以防覆盖：$REMOTE_MAC_REPO" >&2
    exit 2
fi

RESTORE_NEEDED=1

if [[ "$FORCE_CLEAN" == "1" && -n "$(git status --porcelain)" ]]; then
    git reset --hard -q HEAD
fi

# 对齐到本机 HEAD commit（不改动远程本地分支指针）
if [[ -f "$STAGE_DIR/commits.bundle" ]]; then
    git fetch -q "$STAGE_DIR/commits.bundle" HEAD
    git checkout --detach -q FETCH_HEAD
elif [[ "$ORIG_HEAD" != "$LOCAL_HEAD" ]]; then
    if git cat-file -e "${LOCAL_HEAD}^{commit}" 2>/dev/null; then
        git checkout --detach -q "$LOCAL_HEAD"
    else
        echo "✗ 远程 Mac 缺少基线提交 $LOCAL_HEAD，且未附带 commits.bundle。" >&2
        exit 2
    fi
fi

# 应用增量补丁与新增文件（--index 确保已暂存的新增/重命名文件在还原时随 git reset --hard 彻底清理）
if [[ -s "$STAGE_DIR/tracked.patch" ]]; then
    git apply --index --whitespace=nowarn "$STAGE_DIR/tracked.patch"
fi
if [[ -f "$STAGE_DIR/untracked.tar.gz" ]]; then
    tar -xzf "$STAGE_DIR/untracked.tar.gz" -C "$REMOTE_MAC_REPO"
fi

CHANGED_FILES="$(git status --porcelain | wc -l | tr -d ' ')"
printf '✓ 增量同步完成（基线 %s，变更条目 %s）。\n' "$(git rev-parse --short HEAD)" "$CHANGED_FILES"

case "$MODE" in
    sync-only)
        git status -s
        ;;
    all)
        ./code/scripts/check.sh
        ;;
    test)
        cd "$REMOTE_MAC_REPO/code"
        mkdir -p DerivedData/check-logs
        printf '\n▶ 1/2：语义色源码检查\n'
        raw=""
        rc=0
        raw="$(rg --line-number --no-heading --color never \
            --glob '*.swift' --glob '!SlashWODColor.swift' --glob '!SlashWODColor+SwiftUI.swift' \
            '#colorLiteral\s*\(|\b(?:Color|UIColor|NSColor|CGColor)\s*(?:\.\s*init\s*)?\(\s*(?:red|white|hue|displayP3Red|srgbRed|gray|colorSpace)\s*:|\.\s*init\s*\(\s*(?:(?:red|white|hue|displayP3Red|srgbRed|gray|colorSpace)\s*:|\.(?:sRGB|sRGBLinear|displayP3)\s*,)' \
            SlashWOD SlashWODWatch SlashWODShareExtension SlashWODWidgets SlashWODWatchWidgets SlashWODCore/Sources/SlashWODUI)" || rc=$?
        if [[ "$rc" -eq 0 ]]; then
            matches="$(printf '%s\n' "$raw" | grep -Ev '^[^:]+:[0-9]+:[[:space:]]*//' || true)"
            if [[ -n "$matches" ]]; then
                printf '%s\n禁止直接硬编码 RGB 色值构造。\n' "$matches" >&2
                exit 1
            fi
        elif [[ "$rc" -ne 1 ]]; then
            exit "$rc"
        fi
        printf '✓ 1/2：语义色源码检查\n'
        printf '\n▶ 2/2：macOS 核心包与组件单元测试\n'
        if swift test --package-path SlashWODCore > DerivedData/check-logs/swift-test.log 2>&1; then
            printf '✓ 2/2：macOS 核心包与组件单元测试\n'
            sed -n '/Test run with/p' DerivedData/check-logs/swift-test.log
        else
            rc=$?
            printf '✗ 2/2：macOS 核心包与组件单元测试（退出码 %s）\n' "$rc" >&2
            tail -n 60 DerivedData/check-logs/swift-test.log >&2
            exit "$rc"
        fi
        ;;
    ios)
        cd "$REMOTE_MAC_REPO/code"
        mkdir -p DerivedData/check-logs
        printf '\n▶ 生成 Xcode 工程\n'
        xcodegen generate > DerivedData/check-logs/xcodegen.log 2>&1 || {
            tail -n 60 DerivedData/check-logs/xcodegen.log >&2
            exit 1
        }
        printf '✓ 生成 Xcode 工程\n'
        printf '\n▶ iOS App 构建\n'
        if xcodebuild -project SlashWOD.xcodeproj -scheme SlashWOD -configuration Debug \
            -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData/iOS \
            CODE_SIGNING_ALLOWED=NO build > DerivedData/check-logs/ios-build.log 2>&1; then
            printf '✓ iOS App 构建\n'
            sed -n '/BUILD SUCCEEDED/p' DerivedData/check-logs/ios-build.log
        else
            rc=$?
            printf '✗ iOS App 构建（退出码 %s）\n' "$rc" >&2
            tail -n 60 DerivedData/check-logs/ios-build.log >&2
            exit "$rc"
        fi
        ;;
    watchos)
        cd "$REMOTE_MAC_REPO/code"
        mkdir -p DerivedData/check-logs
        printf '\n▶ 生成 Xcode 工程\n'
        xcodegen generate > DerivedData/check-logs/xcodegen.log 2>&1 || {
            tail -n 60 DerivedData/check-logs/xcodegen.log >&2
            exit 1
        }
        printf '✓ 生成 Xcode 工程\n'
        printf '\n▶ watchOS App 构建\n'
        if xcodebuild -project SlashWOD.xcodeproj -scheme SlashWODWatch -configuration Debug \
            -destination 'generic/platform=watchOS Simulator' -derivedDataPath DerivedData/watchOS \
            CODE_SIGNING_ALLOWED=NO build > DerivedData/check-logs/watchos-build.log 2>&1; then
            printf '✓ watchOS App 构建\n'
            sed -n '/BUILD SUCCEEDED/p' DerivedData/check-logs/watchos-build.log
        else
            rc=$?
            printf '✗ watchOS App 构建（退出码 %s）\n' "$rc" >&2
            tail -n 60 DerivedData/check-logs/watchos-build.log >&2
            exit "$rc"
        fi
        ;;
    *)
        echo "错误：不支持的模式：$MODE" >&2
        exit 2
        ;;
esac
EOF
chmod +x "$STAGE_DIR/run-on-mac.sh"

PATCH_BYTES="$(wc -c < "$STAGE_DIR/tracked.patch" | tr -d ' ')"
if [[ -n "$PREPARE_ONLY_DIR" ]]; then
    printf '✓ 已生成本地同步包：%s（patch=%sB，untracked=%s，bundle=%s）\n' \
        "$STAGE_DIR" "$PATCH_BYTES" "$UNTRACKED_COUNT" "$( [[ -f "$STAGE_DIR/commits.bundle" ]] && echo yes || echo no )"
    exit 0
fi

# 6. 打包为单个归档上传并在远程 Mac 流式执行
tar -czf "$STAGE_TAR" -C "$STAGE_DIR" .
TAR_BYTES="$(wc -c < "$STAGE_TAR" | tr -d ' ')"
printf '▶ 上传增量同步包到 %s（归档=%sB，patch=%sB，新增文件=%s）...\n' "$REMOTE_MAC_SPACE" "$TAR_BYTES" "$PATCH_BYTES" "$UNTRACKED_COUNT"
cua sb cp "$STAGE_TAR" "${REMOTE_MAC_SPACE}:${REMOTE_TAR}" >/dev/null

printf '▶ 在远程 Mac（%s）执行模式：%s\n' "$REMOTE_MAC_SPACE" "$MODE"
REMOTE_RUN_CMD="$(printf 'mkdir -p %q && tar -xzf %q -C %q && rm -f %q && bash %q' "$REMOTE_STAGE" "$REMOTE_TAR" "$REMOTE_STAGE" "$REMOTE_TAR" "$REMOTE_STAGE/run-on-mac.sh")"
cua sb exec -i "$REMOTE_MAC_SPACE" -- bash -c "$REMOTE_RUN_CMD"
