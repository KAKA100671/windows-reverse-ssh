#!/bin/bash
# 把本地一个 .ps1 发到 Windows 上用 ssh 会话（会话 0，看不到桌面）跑，输出按 UTF-8 回来。
# 用法：WIN_HOST=<ssh-config-host> tools/rps.sh <local.ps1>
# 为什么用 -EncodedCommand：经 cmd 再套 powershell -Command 的引号极易坏；UTF-16LE + base64 一次过，也绕开执行策略。
# 注意 Windows 命令行上限约 32K 字符，脚本太长就先 scp 上去再 -File 跑。
set -euo pipefail
: "${WIN_HOST:?set WIN_HOST to the Host name in ~/.ssh/config}"
[ $# -ge 1 ] || { echo "usage: WIN_HOST=<host> $0 <local.ps1>" >&2; exit 2; }
S=$(printf '%s\n' '$ProgressPreference="SilentlyContinue"; [Console]::OutputEncoding=[Text.Encoding]::UTF8'; cat "$1")
E=$(printf '%s' "$S" | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n')
# 去掉 PowerShell 进度流留下的 CLIXML 噪音
ssh -o BatchMode=yes "$WIN_HOST" "powershell -NoProfile -NonInteractive -EncodedCommand $E" 2>&1 \
  | grep -v '^#< CLIXML' | sed 's/<Objs Version.*//'
