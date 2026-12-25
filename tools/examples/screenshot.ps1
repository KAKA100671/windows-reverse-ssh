# 例：截一张全屏，并列出有标题的顶层窗口。tools/ui.sh tools/examples/screenshot.ps1 shot.png
. "$PSScriptRoot\lib.ps1"
Shot 'shot.png'
Get-Wins | Where-Object { $_.Vis -and $_.Title } | Select-Object H, Pid, Min, Title, Class, Rect | Format-Table -AutoSize | Out-String -Width 250
