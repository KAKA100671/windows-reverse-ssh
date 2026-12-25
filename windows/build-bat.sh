#!/bin/bash
# 由 setup.ps1 生成 setup.bat（CRLF、UTF-8 无 BOM）。改完 setup.ps1 的配置区后跑一次。
# bat 双击后：没管理员权限就自提权重跑 -> 把 #PSSTART 之后的内容写成带 BOM 的 UTF-8 ps1（PowerShell 5.1 才认中文）-> 跑它。
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="$here/setup.ps1"
out="${1:-$here/setup.bat}"
{
  printf '%s\r\n' '@echo off'
  printf '%s\r\n' 'rem win-rtunnel setup. Unzip first; keep OpenSSH-Win64.zip next to this file. Double-click, then click Yes.'
  printf '%s\r\n' 'net session >nul 2>&1 || (powershell -NoProfile -Command "Start-Process -FilePath '"'"'%~f0'"'"' -Verb RunAs" & exit /b)'
  printf '%s\r\n' 'set "RTUNNEL_SRC=%~dp0"'
  printf '%s\r\n' 'powershell -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText('"'"'%~f0'"'"',[Text.Encoding]::UTF8); $s=$t.Substring($t.IndexOf('"'"'#'"'"'+'"'"'PSSTART'"'"')); $p=Join-Path $env:TEMP '"'"'win-rtunnel-setup.ps1'"'"'; [IO.File]::WriteAllText($p,$s,(New-Object Text.UTF8Encoding $true)); & $p"'
  printf '%s\r\n' 'exit /b'
  printf '%s\r\n' '#PSSTART'
  # 去掉源文件的 BOM，统一成 CRLF
  perl -pe 's/^\xEF\xBB\xBF// if $. == 1; s/\r?\n\z/\r\n/' "$src"
} > "$out"
echo "wrote $out"
