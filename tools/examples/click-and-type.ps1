# 例：把记事本置前，点一下编辑区，打一行字，再截图核对。
# 坐标先用 screenshot.ps1 截图量；窗口按类名 / 标题找（标题含中文时本文件要带 BOM，ui.sh 会自动补）。
. "$PSScriptRoot\lib.ps1"
$w = Get-Wins | Where-Object { $_.Class -eq 'Notepad' -and $_.Vis } | Select-Object -First 1
if (-not $w) { 'no Notepad window'; return }
Activate $w.H
$r = $w.Rect.Split(',') | ForEach-Object { [int]$_ }
Click ([int](($r[0] + $r[2]) / 2)) ([int](($r[1] + $r[3]) / 2))
TypeText 'hello from ssh (100%)'
Keys '{ENTER}'
Shot 'shot.png'
