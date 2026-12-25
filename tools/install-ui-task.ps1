# 登记「在桌面会话里跑 runner.ps1」的交互式计划任务（一次性，经 rps.sh 远程跑或在目标电脑上用管理员 PowerShell 跑）。
#   -User  桌面上登录的账号（如 .\<windows-user> 或 <COMPUTER>\<windows-user>）
#   -Dir   工作目录（放 lib.ps1 / runner.ps1 / cmd.ps1 的地方），桌面账号要能读写
# 交互式任务只在该账号已登录时才跑，并落在他的桌面会话里；不存密码。
# 删除：Unregister-ScheduledTask -TaskName win-ui -Confirm:$false
param(
    [Parameter(Mandatory=$true)][string]$User,
    [Parameter(Mandatory=$true)][string]$Dir,
    [string]$TaskName = 'win-ui'
)
New-Item -ItemType Directory -Force -Path $Dir | Out-Null
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$action    = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Dir\runner.ps1`""
$principal = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew
# 没有触发器，只靠 schtasks /run 手动触发
Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $principal -Settings $settings -Description 'win-ui: run cmd.ps1 in the desktop session' -Force | Out-Null
Get-ScheduledTask $TaskName | Select-Object -ExpandProperty Principal | Format-List UserId, LogonType, RunLevel | Out-String
