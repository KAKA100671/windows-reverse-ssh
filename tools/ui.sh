#!/bin/bash
# 在 Windows 桌面会话里跑一段 PowerShell（能看到窗口、能点、能截图），把输出 / 截图取回本机。
# 流程：上传 cmd.ps1 -> schtasks /run 交互式任务（runner.ps1）-> 等 done.txt -> 取回 out.txt [和指定文件]
# 用法：tools/ui.sh <local-cmd.ps1> [要取回的文件名，如 shot.png]
# 环境变量：
#   WIN_HOST  ~/.ssh/config 里的 Host 名（必填）
#   UI_DIR    Windows 上的工作目录，正斜杠写法，如 C:/Users/<windows-user>/win-ui（必填）
#   UI_TASK   交互式任务名，默认 win-ui
#   OUT_DIR   本机存放取回文件的目录，默认当前目录
#   TIMEOUT   最多等几秒，默认 60
# 前提：UI_DIR 里已放 lib.ps1 / runner.ps1，已用 install-ui-task.ps1 登记任务，桌面账号已登录（锁屏也行，注销不行）。
set -euo pipefail
: "${WIN_HOST:?set WIN_HOST}"; : "${UI_DIR:?set UI_DIR, e.g. C:/Users/<windows-user>/win-ui}"
UI_TASK="${UI_TASK:-win-ui}"; OUT_DIR="${OUT_DIR:-.}"; TIMEOUT="${TIMEOUT:-60}"
[ $# -ge 1 ] || { echo "usage: $0 <local-cmd.ps1> [fetch-file]" >&2; exit 2; }
WD="${UI_DIR//\//\\}"   # cmd 里用反斜杠

# 含中文的脚本没有 BOM 时，Windows PowerShell 5.1 按 ANSI 读会乱码：上传前补 BOM
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
if [ "$(head -c 3 "$1" | od -An -tx1 | tr -d ' \n')" = "efbbbf" ]; then cp "$1" "$tmp"; else { printf '\xEF\xBB\xBF'; cat "$1"; } > "$tmp"; fi

scp -q "$tmp" "$WIN_HOST:$UI_DIR/cmd.ps1"
ssh -o BatchMode=yes "$WIN_HOST" "del \"$WD\\done.txt\" \"$WD\\out.txt\" 2>nul & schtasks /run /tn $UI_TASK >nul"
done_=n
for _ in $(seq 1 $((TIMEOUT / 2))); do
  sleep 2
  if ssh -o BatchMode=yes "$WIN_HOST" "if exist \"$WD\\done.txt\" (echo y) else (echo n)" | grep -q y; then done_=y; break; fi
done
[ "$done_" = y ] || echo "!! no done.txt after ${TIMEOUT}s (desktop user not logged in? task name wrong?)" >&2
mkdir -p "$OUT_DIR"
scp -q "$WIN_HOST:$UI_DIR/out.txt" "$OUT_DIR/out.txt" 2>/dev/null && cat "$OUT_DIR/out.txt" || true
if [ -n "${2:-}" ]; then scp -q "$WIN_HOST:$UI_DIR/$2" "$OUT_DIR/$2" && echo "fetched $OUT_DIR/$2"; fi
