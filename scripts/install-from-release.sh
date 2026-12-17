#!/usr/bin/env bash
# MangoY Release 包本地安装 / 重签工具。
#
# 为什么需要它: CI (GitHub macOS runner) 没有、也不可能有你的 Apple 开发者证书,
# 所以 Release 上的 .app 是**未签名**的 (CI 用 xcodebuild 时显式关签名并剥掉 ad-hoc 签名)。
# 未签名的 bundle 从浏览器下载后带 com.apple.quarantine, Gatekeeper 会直接拒绝启动
# —— 表现是「无法打开, 因为无法验证开发者」, 而**不是**任何可归因的错误。
# 本脚本做的就是一次做完: 去隔离属性 → ad-hoc 签名 → 校验 → 启动。
#
# 签名为什么是 ad-hoc 就够: ad-hoc 签名不做身份认证, 只让系统认得"这个 bundle
# 被谁签过", 从而启动时不再触发 Gatekeeper 的发布者校验。它**不是**分发签名 ——
# 没有开发者身份、没有时间戳、不走公证。所以这个包适合自己和同事本机用,
# 不适合分发给陌生用户 (那需要 Apple Developer 证书 + notarization)。
#
# 用法:
#   scripts/install-from-release.sh MangoY.app                      # 就地处理并打开
#   scripts/install-from-release.sh MangoY-0.1.2-arm64.zip          # 解包后处理并打开
#   scripts/install-from-release.sh MangoY.zip -o ~/Applications     # 装到指定目录
#   scripts/install-from-release.sh MangoY.app --no-open             # 只装不启动
#   scripts/install-from-release.sh MangoY.app --no-launch-check     # 装完不验启动
#
# 通过条件: 隔离属性已清、ad-hoc 签名完成、codesign --verify --strict 通过 (退出码 0)。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

INPUT=""
OUTPUT=""
DO_OPEN=1
LAUNCH_CHECK=1

usage() {
    cat <<'EOF'
用法: scripts/install-from-release.sh <MangoY.app | MangoY-*.zip> [选项]

  -o, --output DIR   安装目录 (默认: .app 就地; zip 解到 ~/Applications)
      --no-open      处理完不启动
      --no-launch-check  处理完不验「起得来」, 只验签名
  -h, --help         本帮助

做了什么:
  1. zip → ditto 解包 (保执行位与符号链接; 不用 zip -r, 那会丢 Mach-O 的执行位)
  2. /usr/bin/xattr -cr 清掉全部扩展属性 (含 com.apple.quarantine)
  3. codesign --force --sign - ad-hoc 重签
  4. codesign --verify --strict 校验
  5. 检查同名副本 (启动台/Spotlight 只会挑其中一份, 不看版本)
  6. 启动并确认进程存活
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -o|--output)    OUTPUT="$2"; shift 2 ;;
        --no-open)      DO_OPEN=0; shift ;;
        --no-launch-check) LAUNCH_CHECK=0; shift ;;
        -h|--help)      usage; exit 0 ;;
        -*) echo "未知参数: $1 (--help 看用法)" >&2; exit 1 ;;
        *)  [[ -z "$INPUT" ]] || { echo "只能给一个输入" >&2; exit 1; }
            INPUT="$1"; shift ;;
    esac
done
[[ -n "$INPUT" ]] || { usage; exit 1; }
[[ -e "$INPUT" ]] || { echo "错误: 找不到 $INPUT" >&2; exit 1; }

log()  { printf '%s\n' "$*"; }
step() { printf '\n\033[1m▸ %s\033[0m\n' "$*"; }
warn() { printf '\033[33m! %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

# ── 解包 / 定址 ────────────────────────────────────────────
# zip 用 ditto 而不是 zip/unzip: ditto 保留执行位与符号链接, unzip 在跨卷时会打掉权限位,
# 症状是 App 双击没反应 (Mach-O 丢了 +x)。
step "解包"
case "$INPUT" in
    *.app)
        SRC_APP="$(cd "$(dirname "$INPUT")" && pwd)/$(basename "$INPUT")"
        [[ -d "$SRC_APP" ]] || die "输入不是 .app 目录: $SRC_APP"
        [[ -n "$OUTPUT" ]] || OUTPUT="$(dirname "$SRC_APP")"
        mkdir -p "$OUTPUT"
        DST_APP="$OUTPUT/$(basename "$SRC_APP")"
        if [[ "$DST_APP" == "$SRC_APP" ]]; then
            log "  就地处理: $DST_APP"
        else
            rm -rf "$DST_APP"
            cp -pR "$SRC_APP" "$DST_APP"
            log "  已复制到: $DST_APP"
        fi
        ;;
    *.zip)
        # 默认装到 ~/Applications（不是 zip 同级的 Downloads —— 那里随时会被当临时文件清掉）。
        [[ -n "$OUTPUT" ]] || OUTPUT="$HOME/Applications"
        mkdir -p "$OUTPUT"
        log "  解包到: $OUTPUT"
        # ⚠️ 必须先解到**空的临时目录**再定位 bundle, 不能解进 $OUTPUT 之后用
        #    `find "$OUTPUT" -name '*.app' | head -1` —— 那句找的是"目录里**任意**
        #    一个 .app", 不是"刚解出来的这个"。$OUTPUT 里只要本来就有别的 app,
        #    就会拿着**别人的** app 去清属性 + 重签名, 报
        #    `codesign ... Operation not permitted` (macOS 14+ 的 App Management
        #    在拦"改别人签过的 bundle"), 而真正该装的那个包一个字节都没动。
        STAGE="$(mktemp -d)"
        trap 'rm -rf "$STAGE"' EXIT
        ditto -x -k "$INPUT" "$STAGE" >/dev/null
        SRC_APP="$(find "$STAGE" -maxdepth 2 -name '*.app' -type d | head -1)"
        [[ -n "$SRC_APP" ]] || die "压缩包里没找到 .app"
        DST_APP="$OUTPUT/$(basename "$SRC_APP")"
        rm -rf "$DST_APP"
        ditto "$SRC_APP" "$DST_APP"
        ;;
    *)
        die "只认 .app 或 .zip: $INPUT"
        ;;
esac
log "  bundle  : $DST_APP"

# ── 清隔离属性 ─────────────────────────────────────────────
# 用 /usr/bin/xattr 写死绝对路径: PATH 里的 xattr 可能被 pyenv shim / GNU coreutils 抢占,
# 那些实现不认 -r (Apple 的 xattr 把递归当成组合 flag 用), 一跑就 "option -r not recognized"。
# 用 -c -r 而不是 -d -r: 递归清**全部**扩展属性。浏览器下载还会打 com.apple.provenance,
# 只删 quarantine 留着 provenance, Gatekeeper 仍可能拦。
step "清扩展属性 (quarantine / provenance)"
/usr/bin/xattr -cr "$DST_APP" 2>/dev/null || true
if /usr/bin/xattr -p com.apple.quarantine "$DST_APP" >/dev/null 2>&1; then
    die "quarantine 没清掉 —— 这一步失败的话 Gatekeeper 一定会拦, 别往下走了"
fi
log "  已清 (quarantine 确认不存在)"

# ── ad-hoc 签名 ────────────────────────────────────────────
# 签名放在清属性**之后**: xattr 不影响签名有效性, 但反过来签名后再动文件属性没必要,
# 顺序固定下来, 将来加 notarize stapler 时不会出现"签完又改过 bundle"的中间态。
# MangoY 无 entitlements 文件（非沙箱、未开 hardened runtime），直接 ad-hoc 签。
step "ad-hoc 签名"
codesign --force --sign - --timestamp=none "$DST_APP" || die "签名失败"
codesign --verify --strict "$DST_APP" || die "签名校验失败 (--strict)"

EXE_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$DST_APP/Contents/Info.plist" 2>/dev/null || true)"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DST_APP/Contents/Info.plist" 2>/dev/null || true)"
VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DST_APP/Contents/Info.plist" 2>/dev/null || echo '?')"
[[ "$BUNDLE_ID" == "moofs.mangoy" ]] || warn "bundle id 是 '$BUNDLE_ID' (期望 moofs.mangoy) —— 确认你下的是不是 MangoY"
log "  OK: $BUNDLE_ID $VER  (executable=$EXE_NAME, ad-hoc)"

# ── 同名副本 (LaunchServices 只按"注册顺序"挑一个, 不看版本) ──────────
# 上一版残留装在 /Applications, 新包装进 ~/Applications, 两个 bundle id 相同 ⇒
# 启动台 / Spotlight / `open -b` 命中的是旧的那个, 只有 `open <全路径>` 才新。
# 判据用 mdfind (Spotlight 索引) 而不是全盘 find; 只**报告不删**, 把选择留给人。
step "同名副本 (启动台会挑哪一个)"
COPIES=()
if [[ -n "$BUNDLE_ID" ]]; then
    while IFS= read -r hit; do
        [[ -n "$hit" ]] || continue
        [[ "$(cd "$hit" 2>/dev/null && pwd -P)" == "$(cd "$DST_APP" && pwd -P)" ]] && continue
        case "$hit" in
            */.Trash/*|/private/tmp/*|/private/var/folders/*) continue ;;
            */build/*|*/Build/*) continue ;;
        esac
        [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
             "$hit/Contents/Info.plist" 2>/dev/null || true)" == "$BUNDLE_ID" ]] || continue
        COPIES+=("$hit")
    done < <(mdfind "kMDItemCFBundleIdentifier == '$BUNDLE_ID'" 2>/dev/null || true)
fi
if [[ ${#COPIES[@]} -gt 0 ]]; then
    warn "机器上还有 ${#COPIES[@]} 份同款 App —— **启动台 / Spotlight 会挑其中一份, 不看版本**:"
    for c in "${COPIES[@]}"; do
        v="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
             "$c/Contents/Info.plist" 2>/dev/null || echo '?')"
        warn "    $c  (v$v)"
    done
    warn "  只该留一份, 装在 ~/Applications（本脚本的默认位置）; 或者永远用全路径打开:"
    warn "    open \"$DST_APP\""
fi

# ── 启动验证 ───────────────────────────────────────────────
# 签名过 ≠ 起得来: 资源错位、缺 dylib、Info.plist 的 CFBundleExecutable 被改错,
# 都不会让 codesign 报错, 只让双击没反应。所以真起一次, 看进程在不在。
if [[ "$LAUNCH_CHECK" == 1 && -n "$EXE_NAME" ]]; then
    step "启动验证 (起得来才算装好)"
    open "$DST_APP" || die "open 失败"
    UP=0
    for _ in $(seq 1 20); do
        sleep 1
        if pgrep -f "$DST_APP/Contents/MacOS/$EXE_NAME" >/dev/null 2>&1; then
            UP=1
            break
        fi
    done
    if [[ "$UP" == 1 ]]; then
        log "  OK: 进程已存活"
    else
        die "open 之后 20 秒内没看到进程 —— 包起不来。别急着发朋友, 先自己看一眼"
    fi
fi

if [[ "$DO_OPEN" == 1 && "$LAUNCH_CHECK" == 0 ]]; then
    step "启动"
    open "$DST_APP"
fi

step "完成"
log "  安装位置: $DST_APP"
log "  AI 功能需在 App 内「设置 → 模型」配置 DeepSeek API Key（也可不配，画布/搜索/图谱离线可用）"
log "  再开一次:  open \"$DST_APP\""
