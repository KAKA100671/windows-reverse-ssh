# 交互式计划任务跑的入口：在桌面会话里执行同目录的 cmd.ps1，输出写 out.txt，跑完写 done.txt。
# 由 install-ui-task.ps1 登记，ui.sh 每次上传新的 cmd.ps1 后 schtasks /run 触发。
$d = $PSScriptRoot
"start $(Get-Date -f s) session $([Diagnostics.Process]::GetCurrentProcess().SessionId)" | Out-File (Join-Path $d 'start.txt') -Encoding ascii
try { & (Join-Path $d 'cmd.ps1') *>&1 | Out-File (Join-Path $d 'out.txt') -Encoding utf8 } catch { $_ | Out-File (Join-Path $d 'out.txt') -Encoding utf8 }
'DONE' | Out-File (Join-Path $d 'done.txt') -Encoding ascii
