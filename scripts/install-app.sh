#!/usr/bin/env bash
# 一条命令更新已安装的 Resound：打包 → 退出正在运行的 App → 换掉 /Applications/Resound.app → 原来开着就重新打开。
# 正在录音、或还有录音在转写/合并/识别说话人/生成摘要时拒绝安装，App 不受影响。
#
#   scripts/install-app.sh                 # 打包并安装
#   scripts/install-app.sh --no-build      # 用上次打好的包安装（刚才因为在录音没装成时用）
#   scripts/install-app.sh --dry-run       # 只检查能不能装，什么都不改
#   scripts/install-app.sh --even-if-busy  # 忙也照装：正在录的音、正在转写的内容会被打断
#
# 数据（~/Library/Application Support/Resound、vault）不会动。包先打到 build/install/，不碰 build/Resound.app。
# 环境变量 RESOUND_INSTALL_DIR 改安装目录，RESOUND_DATA_DIR 改读取 busy.json 的目录（测试用）。
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
DEST_DIR="${RESOUND_INSTALL_DIR:-/Applications}"
DEST="$DEST_DIR/Resound.app"
BUILT="$REPO/build/install/Resound.app"
BUSY_FILE="${RESOUND_DATA_DIR:-$HOME/Library/Application Support/Resound}/busy.json"
BUILD=1; DRY=0; FORCE=0
for a in "$@"; do
    case "$a" in
        --no-build) BUILD=0 ;;
        --dry-run) DRY=1 ;;
        --even-if-busy) FORCE=1 ;;
        *) echo "不认识的参数：$a"; exit 2 ;;
    esac
done
fail() { echo "❌ $*" >&2; exit 1; }

# App 主进程（不含 resound-cli），包括从 build/ 直接打开的那种：它们用的是同一份数据。
# -a：从 App 自己启动的脚本里也能找到它（pgrep 默认跳过祖先进程）。
app_pids() { pgrep -a -f '/Resound[^/]*\.app/Contents/MacOS/Resound$' 2>/dev/null | awk '{print $1}' || true; }
# 从安装目录启动的 MCP 进程（各个 agent 会话各有一个）。
mcp_pids() { pgrep -a -f "^$DEST/Contents/MacOS/resound-cli mcp serve" 2>/dev/null | awk '{print $1}' || true; }
field() { /usr/bin/plutil -extract "$1" raw -o - "$BUSY_FILE" 2>/dev/null || true; }

# 空 = 可以退出；否则是不能退出的原因。App 开着却读不到它的状态时，按「可能在录音」处理。
busy_reason() {
    local pids n rec proc
    pids="$(app_pids)"
    [ -n "$pids" ] || return 0
    n="$(printf '%s\n' "$pids" | wc -l | tr -d ' ')"
    if [ "$n" != 1 ] || [ "$(field pid)" != "$pids" ]; then
        echo "Resound 开着 $n 个，但读不到它是否在录音（可能是旧版本）；确认没在录音后，请手动退出它"
        return 0
    fi
    rec="$(field recording)"; proc="$(field processing)"
    if [ "$rec" = true ]; then echo "正在录音"
    elif [ "$rec" != false ] || ! [[ "$proc" =~ ^[0-9]+$ ]]; then echo "Resound 的状态文件读不懂：$BUSY_FILE"
    elif [ "$proc" -gt 0 ]; then echo "还有 $proc 项后台处理没做完（转写、合并、识别说话人或摘要）"
    fi
}
check_busy() {
    local why; why="$(busy_reason)"
    [ -n "$why" ] || return 0
    if [ "$FORCE" = 1 ]; then echo "⚠️ ${why}；--even-if-busy，继续安装"; return 0; fi
    fail "没有安装：${why}。${1:-结束后再运行一次}"
}
requirement() { codesign -d -r- "$1" 2>/dev/null | sed -n 's/^.*designated => //p'; }

[ -d "$DEST_DIR" ] || fail "安装目录不存在：$DEST_DIR"
check_busy   # 录音时连打包也不做：编译会抢 CPU，影响录音和实时转录

if [ "$DRY" = 1 ]; then
    echo "可以安装：$([ -e "$DEST" ] && echo 更新 || echo 新装) $DEST$([ -n "$(app_pids)" ] && echo '，会先退出 Resound，装好后重新打开')"
    exit 0
fi

if [ "$BUILD" = 1 ]; then
    mkdir -p "$(dirname "$BUILT")"
    RESOUND_BUNDLE_OUT="$BUILT" "$REPO/scripts/bundle-app.sh" release
fi
[ -d "$BUILT" ] || fail "没有打好的包：${BUILT}（去掉 --no-build 再运行）"
codesign --verify --strict "$BUILT" || fail "新包签名检查没通过"
if [ -e "$DEST" ] && [ "$(requirement "$DEST")" != "$(requirement "$BUILT")" ]; then
    echo "⚠️ 新包和已安装版本的签名身份不同，装好后可能要重新授权屏幕录制和麦克风"
fi

# 打包要几分钟，这期间可能开始了录音：退出前再查一次。
check_busy "包已经打好，结束后运行 scripts/install-app.sh --no-build"
WAS_RUNNING=0
if [ -n "$(app_pids)" ]; then
    WAS_RUNNING=1
    echo "▶︎ 退出正在运行的 Resound"
    for pid in $(app_pids); do
        osascript -l JavaScript -e "ObjC.import('AppKit'); const a = \$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid); a.isNil() || a.terminate" >/dev/null || true
    done
    for _ in $(seq 50); do [ -z "$(app_pids)" ] && break; sleep 0.2; done
    [ -z "$(app_pids)" ] || fail "Resound 10 秒内没有退出，没有安装。请从菜单栏退出后运行 scripts/install-app.sh --no-build"
fi

echo "▶︎ 安装到 $DEST"
STAGING="$DEST_DIR/.Resound.app.new"; PREVIOUS="$DEST_DIR/.Resound.app.old"
rm -rf "$STAGING" "$PREVIOUS"
ditto "$BUILT" "$STAGING"
MCP_PIDS="$(mcp_pids)"
if [ -e "$DEST" ]; then mv "$DEST" "$PREVIOUS"; fi
if ! mv "$STAGING" "$DEST" || ! codesign --verify --strict "$DEST"; then
    if [ -e "$PREVIOUS" ]; then rm -rf "$DEST"; mv "$PREVIOUS" "$DEST"; fi
    fail "安装没成功，已换回原来的版本"
fi
# 旧版的 MCP 进程要在旧程序文件删掉之前结束：文件没了它再读一次录音库，macOS 会拒绝，
# 而且同一个 agent 会话之后新起的 MCP 也会一起被拒。Claude Code 下次调用时会自动重连到新版。
# 新装的程序这时可能已经被某个会话启动了，所以只结束装之前就在跑的那些。
for pid in $MCP_PIDS; do kill "$pid" 2>/dev/null || true; done
for _ in $(seq 15); do
    left=0; for pid in $MCP_PIDS; do kill -0 "$pid" 2>/dev/null && left=1; done
    [ "$left" = 0 ] && break; sleep 0.2
done
rm -rf "$PREVIOUS"
if [ "$WAS_RUNNING" = 1 ]; then open "$DEST"; echo "✅ 已更新并重新打开 Resound"; else echo "✅ 已安装：$DEST"; fi
