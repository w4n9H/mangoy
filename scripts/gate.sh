#!/bin/bash
# MangoY 门禁: ① MangoYCore 单测 (swift test) ② App 构建 (xcodebuild)。
# 用法: scripts/gate.sh          → 全绿退出 0，任一红退出非 0
#       MANGOY_GATE_KEEP=1        → 保留 /tmp 下的 DerivedData 便于看产物
#
# 为什么不用 `set -e`: 两步都要跑完才能一次报全（只跑一步就退出 = 下一轮还得再撞一次红）。
# 为什么 DEVELOPER_DIR 要自己挑: 本机 xcode-select 指向 CommandLineTools，xcodebuild 直接不可用；
#   与 mangox 的 scripts/smoke/run.sh 同一套顺序（env > /Applications/Xcode.app > 当前指向），
#   两套门禁挑不同工具链的话，验的就不是同一个 SDK。
# 为什么不用 `| grep -q`: `set -o pipefail` 下 grep -q 命中即退会让上游写进关闭的管道而非零退出，
#   把"命中"变成"红"。判命中一律 `grep -cE … >/dev/null`（必须读完才数得出来）。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

if [[ -n "${DEVELOPER_DIR:-}" ]]; then
    DEV="$DEVELOPER_DIR"
elif [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    DEV=/Applications/Xcode.app/Contents/Developer
else
    DEV="$(xcode-select -p 2>/dev/null)"
fi
export DEVELOPER_DIR="$DEV"

LOG="${MANGOY_GATE_LOG:-/tmp/mangoy-gate.log}"
# 产物留在项目内的隐藏目录 `.build-app/`（Spotlight 不索引隐藏目录；`.metadata_never_index`
# 对普通目录在近版 macOS 已无效），并保留 `build -> .build-app` 软链让旧路径与脚本继续可用。
# 门禁验的二进制和手动打开必须是同一个，否则「门禁绿了但界面没变」的假象每次都要重新排查。
DD="${MANGOY_GATE_DD:-$ROOT/.build-app}"
APP="$DD/Build/Products/Debug/mangoy.app"
: > "$LOG"
FAILED=0

echo "toolchain: $DEVELOPER_DIR"

# ── step1: Core 单测 ───────────────────────────────────────────────
{
    echo "===== step1: swift test (MangoYCore) ====="
} >> "$LOG"
swift test --package-path MangoYCore >> "$LOG" 2>&1
RC_TEST=$?
# SPM 编 Package.swift 时自带 sandbox-exec；Agent 沙箱 / 受限 CI 里这一步会报
# "sandbox_apply: Operation not permitted" —— 那是环境的限制，不是清单写错。
# 本包零外部依赖，manifest 只 import PackageDescription，故降级重试是安全等价，且**只在命中该错误时**才降级。
if [[ $RC_TEST -ne 0 ]] && grep -cE 'sandbox_apply: Operation not permitted' "$LOG" >/dev/null; then
    {
        echo "===== step1 retry: --disable-sandbox (环境不支持 SPM manifest sandbox) ====="
    } >> "$LOG"
    swift test --package-path MangoYCore --disable-sandbox >> "$LOG" 2>&1
    RC_TEST=$?
fi
CASES=$(grep -cE '^Test Case .* passed' "$LOG")
FAILS=$(grep -cE '^Test Case .* failed|error:' "$LOG")
if [[ $RC_TEST -eq 0 ]]; then
    echo "step1 PASS  swift test · ${CASES} cases"
else
    echo "step1 FAIL  swift test rc=${RC_TEST} · ${CASES} cases passed · ${FAILS} failure lines"
    FAILED=1
fi

# ── step2: App 构建 ────────────────────────────────────────────────
{
    echo "===== step2: xcodebuild (mangoy.app) ====="
} >> "$LOG"
xcodebuild -project mangoy.xcodeproj -scheme mangoy -configuration Debug \
    -derivedDataPath "$DD" \
    -IDEPackageSupportDisableManifestSandbox=YES \
    build >> "$LOG" 2>&1
RC_BUILD=$?
# 告警只数 step2 段的：整份日志一起数会把 step1 的编译告警算到 App 头上（会误导）。
WARNS=$(awk '/^===== step2:/{flag=1} flag' "$LOG" | grep -cE 'warning:')
if [[ $RC_BUILD -eq 0 ]]; then
    echo "step2 PASS  xcodebuild build · warnings=${WARNS}"
else
    echo "step2 FAIL  xcodebuild rc=${RC_BUILD}"
    FAILED=1
fi

# ── 汇总 ──────────────────────────────────────────────────────────
if [[ $FAILED -ne 0 ]]; then
    echo "---- 失败摘要（完整日志: ${LOG}）----"
    # 只抓"带文件位置的 error"与失败的用例：`error:` 裸行会有 SPM manifest 的环境噪音
    # （sandbox 降级前的第一次尝试），那不是本次要修的东西。
    grep -E '^(/|Test Case .* failed)|: error: ' "$LOG" | head -20
    exit 1
fi

echo "GATE GREEN  (log: $LOG)"
echo "app: $APP"
