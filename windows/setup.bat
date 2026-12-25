@echo off
rem win-rtunnel setup. Unzip first; keep OpenSSH-Win64.zip next to this file. Double-click, then click Yes.
net session >nul 2>&1 || (powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs" & exit /b)
set "RTUNNEL_SRC=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText('%~f0',[Text.Encoding]::UTF8); $s=$t.Substring($t.IndexOf('#'+'PSSTART')); $p=Join-Path $env:TEMP 'win-rtunnel-setup.ps1'; [IO.File]::WriteAllText($p,$s,(New-Object Text.UTF8Encoding $true)); & $p"
exit /b
#PSSTART
# win-rtunnel：给一台内网 Windows 电脑装 OpenSSH 服务端 + 常驻反向 SSH 隧道到 Linux 跳板机
# One-shot setup: OpenSSH server (localhost only, key only) + persistent reverse SSH tunnel to a Linux jump host.
#
# 做什么：
#   1. 装 / 开 OpenSSH 服务端：优先用微软官方 Win32-OpenSSH 包 OpenSSH-Win64.zip（放在 setup.bat 同目录，
#      或桌面 / 下载文件夹里），装进 C:\Program Files\OpenSSH，不走 Windows 更新；没有官方包才用系统自带装法。
#      sshd 只听 127.0.0.1:22（局域网连不进来），只认密钥、不认密码。
#   2. 把你的公钥放进去（管理员账号用 administrators_authorized_keys；桌面账号不是管理员时另放一份到他的 .ssh）。
#   3. 生成本机隧道密钥，登记开机任务（SYSTEM 身份）常驻一条反向隧道：
#        跳板机 127.0.0.1:<RemotePort>  ->  本机 127.0.0.1:22
#      断了 20 秒后自动重连。
#   4. 把结果（隧道公钥、主机指纹、22 口在听什么、在听的端口）写到桌面 rtunnel-setup-result.txt 并用记事本打开。
#
# 怎么用：先改下面「配置区」，再跑 build-bat.sh 生成 setup.bat（或直接改 setup.bat 里 #PSSTART 之后同样的配置区）。
#         在目标电脑上解压后双击 setup.bat，弹窗点「是」。
# 退回：管理员 PowerShell 里跑
#         powershell -ExecutionPolicy Bypass -File C:\ProgramData\win-rtunnel\setup.ps1 -Uninstall
#       （停并删开机任务、停隧道、停并禁用 sshd、删放进去的公钥和 C:\ProgramData\win-rtunnel；OpenSSH 程序本身留着）

param([switch]$Uninstall)

# ======================= 配置区（按 README 填） =======================
$JumpHost      = '<jumphost.example.com>'        # 跳板机域名或 IP
$JumpSshPort   = 22                               # 跳板机 sshd 端口
$TunnelUser    = 'rtunnel'                        # 跳板机上的隧道账号（nologin，只许转发）
$RemotePort    = '<remote-port>'                  # 跳板机上给这台电脑占的口（只听 127.0.0.1），每台电脑一个，如 22001
# 跳板机主机公钥（跳板机上 cat /etc/ssh/ssh_host_ed25519_key.pub 的前两段），用于严格校验，防中间人
$JumpHostKey   = '<ssh-ed25519 jumphost-host-public-key>'
# 允许登录这台电脑的公钥（你 Mac 上的 ~/.ssh/<key>.pub 整行），可写多行
$AuthorizedKeys = @(
    '<ssh-ed25519 your-mac-public-key you@mac>'
)
# 官方包校验值：对应 Win32-OpenSSH v10.4.0.0p1 的 OpenSSH-Win64.zip。换版本要改成新包的 sha256（Get-FileHash 可得）；
# 留空 = 不校验（不推荐）
$OpenSshZipSha256 = 'B67FF8BECD203502190EC42AC7787C24C2CD3325ED7700485FE7A1C83D2A7957'
$ResultName    = 'rtunnel-setup-result.txt'       # 结果文件名（写到桌面）
# ======================================================================

$ErrorActionPreference = 'Continue'
$Dir         = Join-Path $env:ProgramData 'win-rtunnel'
$TaskName    = 'win-rtunnel'
$Marker      = 'win-rtunnel'
$SshDir      = Join-Path $env:ProgramData 'ssh'
$AdminKeys   = Join-Path $SshDir 'administrators_authorized_keys'
$OsshPF      = Join-Path $env:ProgramFiles 'OpenSSH'
$Report      = New-Object System.Collections.Generic.List[string]
function Say([string]$s) { Write-Host $s; $Report.Add($s) | Out-Null }

# OpenSSH 程序：先认系统自带的，没有再认官方包装的
function Ossh([string]$exe) {
    foreach ($d in @((Join-Path $env:SystemRoot 'System32\OpenSSH'), $OsshPF)) { $f = Join-Path $d $exe; if (Test-Path $f) { return $f } }
    return (Join-Path $OsshPF $exe)
}

# 只给 SYSTEM 与 Administrators 完全控制（用 SID，非英文系统组名不同也认）
function Lock-Acl([string]$path) {
    # 实测：ssh-keygen 生成的私钥会多一条「当前桌面用户」的权限，icacls /grant:r 去不掉；
    # SYSTEM 跑的 ssh 客户端见到别的用户能读私钥就拒用（跳板机日志里 Accepted key 之后客户端自己断开），
    # sshd 见到主机私钥权限不对就拒绝启动。所以先 /reset 清掉，再只给 SYSTEM 与 Administrators，属主改 Administrators。
    & icacls $path /reset | Out-Null
    # 目录要带 (OI)(CI)，里面新建的文件才继承得到；不带时 SYSTEM 写的 tunnel.err 管理员都读不了
    $f = if (Test-Path $path -PathType Container) { '(OI)(CI)F' } else { 'F' }
    & icacls $path /inheritance:r /grant:r "*S-1-5-18:$f" "*S-1-5-32-544:$f" | Out-Null
    & icacls $path /setowner '*S-1-5-32-544' | Out-Null
}

# 从文件里删掉我们放进去的公钥行
function Remove-OurKeys([string]$file) {
    if (-not (Test-Path $file)) { return }
    $keep = @(Get-Content $file | Where-Object { $AuthorizedKeys -notcontains $_.Trim() })
    Set-Content $file $keep -Encoding ascii
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host '需要管理员权限：请双击 setup.bat，弹窗里点「是」。 (Run as administrator)'; Read-Host '按回车关闭'; exit 1 }

if ($Uninstall) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    # 停掉还在跑的重连循环和 ssh（只认带本目录路径的进程）
    $esc = [regex]::Escape($Dir)
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='ssh.exe'" |
        Where-Object { $_.CommandLine -match $esc } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Stop-Service sshd -ErrorAction SilentlyContinue; Set-Service sshd -StartupType Disabled -ErrorAction SilentlyContinue
    Remove-OurKeys $AdminKeys
    Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special } | ForEach-Object { Remove-OurKeys (Join-Path $_.LocalPath '.ssh\authorized_keys') }
    Remove-Item -Recurse -Force $Dir -ErrorAction SilentlyContinue
    Write-Host '已退回：开机任务已删、隧道已停、sshd 已停并禁用、公钥已移除。'
    Write-Host "sshd_config 原文件留底在 $SshDir\sshd_config.bak-$Marker（需要时自己换回）。"
    Read-Host '按回车关闭'; exit 0
}

# 配置区没填完就停
$unfilled = @($JumpHost, [string]$RemotePort, $JumpHostKey) + $AuthorizedKeys | Where-Object { $_ -match '^<.*>$' }
if ($unfilled) { Write-Host "配置区还有没填的占位：`n  $($unfilled -join "`n  ")`n请先按 README 填好再跑。"; Read-Host '按回车关闭'; exit 1 }
if ([string]$RemotePort -notmatch '^\d+$') { Write-Host "RemotePort 不是数字: $RemotePort"; Read-Host '按回车关闭'; exit 1 }

Say ("win-rtunnel 配置结果  {0:yyyy-MM-dd HH:mm:ss}（本机时间）" -f (Get-Date))
$cs = Get-CimInstance Win32_ComputerSystem
$os = Get-CimInstance Win32_OperatingSystem
$deskUser = $cs.UserName                     # 桌面上登录着的人（提升权限后仍是他）
Say "电脑名: $($env:COMPUTERNAME)   系统: $($os.Caption) $($os.Version)"
Say "桌面登录账号: $deskUser   运行本脚本的账号: $env:USERDOMAIN\$env:USERNAME"

# 桌面账号是不是管理员
$deskIsAdmin = $false; $sid = $null
try { $sid = (New-Object Security.Principal.NTAccount($deskUser)).Translate([Security.Principal.SecurityIdentifier]).Value } catch {}
if ($sid) {
    # Get-LocalGroupMember 碰到失效成员会报错，改用 net localgroup 兜底
    try { $deskIsAdmin = [bool](Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | Where-Object { $_.SID.Value -eq $sid }) }
    catch {
        $adminGroup = (New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')).Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
        $deskIsAdmin = [bool]((& net localgroup $adminGroup) -match [regex]::Escape($deskUser.Split('\')[-1]))
    }
}
Say "桌面账号是管理员: $deskIsAdmin"

# 用官方包装 sshd（它的 install-sshd.ps1 会先删掉已有的 sshd 服务再登记成自己的，并校正 ProgramData\ssh 权限）
function Install-OfficialSshd([string]$zip) {
    Write-Host '正在用官方包安装 OpenSSH 服务端（不联网，约 1 分钟）...'
    try {
        Stop-Service sshd -Force -ErrorAction SilentlyContinue
        $tmpx = Join-Path $env:TEMP 'win-rtunnel-openssh'
        Remove-Item $tmpx -Recurse -Force -ErrorAction SilentlyContinue
        Expand-Archive -Path $zip -DestinationPath $tmpx -Force
        New-Item -ItemType Directory -Force -Path $OsshPF | Out-Null
        Copy-Item (Join-Path $tmpx 'OpenSSH-Win64\*') $OsshPF -Recurse -Force
        Get-ChildItem $OsshPF -Recurse -File | Unblock-File -ErrorAction SilentlyContinue
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $OsshPF 'install-sshd.ps1') | Out-Null
        if (Get-Service sshd -ErrorAction SilentlyContinue) { Say "OpenSSH 服务端: 用官方包装好（$OsshPF）" }
        else { Say '【失败】官方包装完没看到 sshd 服务' }
    } catch { Say "【失败】官方包安装失败: $($_.Exception.Message)" }
}

# 只听本机、只认密钥；主机私钥收紧。
# 装完官方包后要再跑一次：实测官方包装完会用默认配置自己起来，听 0.0.0.0:22、认密码。
function Set-SshdConfig {
    $cfg = Join-Path $SshDir 'sshd_config'
    $def = Join-Path $OsshPF 'sshd_config_default'
    if (-not (Test-Path $cfg) -and (Test-Path $def)) { Copy-Item $def $cfg }
    if (-not (Test-Path (Join-Path $SshDir 'ssh_host_ed25519_key'))) { & (Ossh 'ssh-keygen.exe') -A | Out-Null }
    # 实测：ssh-keygen -A 生成的主机私钥也会多一条桌面用户权限，sshd 会拒绝启动；一律收紧
    Get-ChildItem $SshDir -Filter 'ssh_host_*_key' -ErrorAction SilentlyContinue | ForEach-Object { Lock-Acl $_.FullName }
    if (Test-Path $cfg) {
        if (-not (Test-Path "$cfg.bak-$Marker")) { Copy-Item $cfg "$cfg.bak-$Marker" }
        $lines = Get-Content $cfg | Where-Object { $_ -notmatch '^\s*(ListenAddress|PasswordAuthentication|PubkeyAuthentication)\b' -and $_ -notmatch "^# $Marker" }
        $head = @("# ${Marker}: localhost only, key only (original saved as sshd_config.bak-$Marker)",
                  'ListenAddress 127.0.0.1', 'PasswordAuthentication no', 'PubkeyAuthentication yes')
        Set-Content $cfg ($head + $lines) -Encoding ascii
    } else { Say '【失败】没有 sshd_config，没法限制只听本机' }
}

# ---------- 1. OpenSSH 服务端 ----------
# 实测（Win10 企业版）：系统自带装法 Add-WindowsCapability 走公司更新服务器，一个多小时不动；
# 另一台装了安全软件的机器报「拒绝访问」。所以有官方包就先用官方包。
function Test-Zip([string]$p) {
    if (-not ($p -and (Test-Path $p))) { return $false }
    if (-not $OpenSshZipSha256) { return $true }
    return ((Get-FileHash $p -Algorithm SHA256).Hash -eq $OpenSshZipSha256.ToUpper())
}
$zip = if ($env:RTUNNEL_SRC) { Join-Path $env:RTUNNEL_SRC 'OpenSSH-Win64.zip' } else { '' }
if ($zip -and (Test-Path $zip) -and -not (Test-Zip $zip)) { Say "【注意】$zip 校验值对不上（换了版本？改配置区 OpenSshZipSha256），不用它" }
# 在压缩包里直接双击 bat 时，Windows 只把 bat 解到临时目录，旁边没有官方包；再到桌面、下载里找一遍
if (-not (Test-Zip $zip)) {
    $zip = Get-ChildItem "$env:USERPROFILE\Desktop","$env:USERPROFILE\Downloads" -Recurse -Filter 'OpenSSH-Win64.zip' -ErrorAction SilentlyContinue |
        Where-Object { Test-Zip $_.FullName } | Select-Object -First 1 -ExpandProperty FullName
}
$haveZip = [bool](Test-Zip $zip)
Say ("官方包: {0}  可用: {1}" -f $zip, $haveZip)

if (Get-Service sshd -ErrorAction SilentlyContinue) { Say 'OpenSSH 服务端: 原来就装了' }
elseif ($haveZip) { Install-OfficialSshd $zip }
else {
    $cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cap) { Say '【失败】这台系统查不到 OpenSSH 组件，也没找到可用的 OpenSSH-Win64.zip' }
    else {
        Write-Host '正在用系统自带装法安装 OpenSSH 服务端（要联网，可能很久）...'
        try { Add-WindowsCapability -Online -Name $cap.Name -ErrorAction Stop | Out-Null; Say 'OpenSSH 服务端: 系统装法装好' }
        catch { Say "【失败】OpenSSH 服务端安装失败: $($_.Exception.Message)（放一份官方包到 bat 同目录再跑）" }
    }
}

if (Get-Service sshd -ErrorAction SilentlyContinue) {
    Start-Service sshd -ErrorAction SilentlyContinue    # 第一次起会生成 sshd_config 与主机密钥
    Set-SshdConfig
    Set-Service sshd -StartupType Automatic
    Restart-Service sshd -ErrorAction SilentlyContinue
    # 实测：系统自带的 sshd 起不来（错误 1053，sshd.exe -d 一个字不打就退）。起不来又有官方包就换官方包。
    if ((Get-Service sshd).Status -ne 'Running' -and $haveZip -and -not (Test-Path (Join-Path $OsshPF 'sshd.exe'))) {
        Say 'sshd 起不来，换官方包重装'
        Install-OfficialSshd $zip
        Start-Service sshd -ErrorAction SilentlyContinue    # 让它生成配置
        Set-SshdConfig                                      # 再写一次我们的限制
        Set-Service sshd -StartupType Automatic -ErrorAction SilentlyContinue
        Restart-Service sshd -ErrorAction SilentlyContinue
    }
    # 只听本机，不需要入站放行
    Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
    $hk = Join-Path $SshDir 'ssh_host_ed25519_key.pub'
    Say "sshd 状态: $((Get-Service sshd).Status)"
    $l22 = (Get-NetTCPConnection -State Listen -LocalPort 22 -ErrorAction SilentlyContinue | ForEach-Object LocalAddress | Sort-Object -Unique) -join ' '
    Say "22 口在听: $l22   （应只有 127.0.0.1）"
    if ($l22 -match '0\.0\.0\.0|::') { Say '【注意】sshd 听到了本机以外，配置没写进去，查 C:\ProgramData\ssh\sshd_config' }
    if (Test-Path $hk) { Say ("本机 sshd 主机指纹: " + (& (Ossh 'ssh-keygen.exe') -lf $hk)) }
}

# ---------- 2. 放公钥 ----------
New-Item -ItemType Directory -Force -Path $SshDir | Out-Null
foreach ($k in $AuthorizedKeys) {
    if (-not (Test-Path $AdminKeys) -or -not (Select-String -Path $AdminKeys -SimpleMatch $k -Quiet)) { Add-Content $AdminKeys $k -Encoding ascii }
}
Lock-Acl $AdminKeys
if ($sid -and -not $deskIsAdmin) {
    $prof = (Get-CimInstance Win32_UserProfile | Where-Object { $_.SID -eq $sid }).LocalPath
    if ($prof) {
        $ud = Join-Path $prof '.ssh'; New-Item -ItemType Directory -Force -Path $ud | Out-Null
        $uk = Join-Path $ud 'authorized_keys'
        foreach ($k in $AuthorizedKeys) {
            if (-not (Test-Path $uk) -or -not (Select-String -Path $uk -SimpleMatch $k -Quiet)) { Add-Content $uk $k -Encoding ascii }
        }
        & icacls $uk /inheritance:r /grant:r "*${sid}:F" '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
        Say "公钥已放进普通账号目录: $uk"
    }
}
Say '登录公钥: 已放好'

# ---------- 3. 反向隧道 ----------
New-Item -ItemType Directory -Force -Path $Dir | Out-Null
Lock-Acl $Dir
if ($PSCommandPath) { Copy-Item $PSCommandPath (Join-Path $Dir 'setup.ps1') -Force }   # 退回时用
$key = Join-Path $Dir 'tunnel_key'
$keygen = Ossh 'ssh-keygen.exe'
$ssh    = Ossh 'ssh.exe'
if (-not (Test-Path $ssh)) { Say '【失败】没有 OpenSSH 客户端 ssh.exe' }
if (-not (Test-Path $key)) { & $keygen -q -t ed25519 -N '""' -C "rtunnel-$($env:COMPUTERNAME)" -f $key | Out-Null }
Lock-Acl $key
$khName = if ([int]$JumpSshPort -eq 22) { $JumpHost } else { "[$JumpHost]:$JumpSshPort" }
Set-Content (Join-Path $Dir 'known_hosts') "$khName $JumpHostKey" -Encoding ascii

$loop = @"
`$log = '$Dir\tunnel.log'
while (`$true) {
    Add-Content `$log ("{0:s} start tunnel" -f (Get-Date))
    & '$ssh' -N -p $JumpSshPort -i '$key' -o UserKnownHostsFile='$Dir\known_hosts' -o StrictHostKeyChecking=yes -o BatchMode=yes ``
        -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 ``
        -R 127.0.0.1:${RemotePort}:127.0.0.1:22 $TunnelUser@$JumpHost 2>> '$Dir\tunnel.err'
    Add-Content `$log ("{0:s} tunnel down, exit {1}; retry in 20s" -f (Get-Date), `$LASTEXITCODE)
    Start-Sleep -Seconds 20
}
"@
Set-Content (Join-Path $Dir 'run-tunnel.ps1') $loop -Encoding UTF8

$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$action    = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Dir\run-tunnel.ps1`""
$trigger   = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
    -Description 'win-rtunnel: reverse SSH tunnel to jump host (undo: setup.ps1 -Uninstall)' -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName
Say "开机任务 ${TaskName}: 已登记并启动（跳板机加上下面的公钥后约 20 秒内自动连上）"
Say ''
Say '==== 隧道公钥（整行加到跳板机隧道账号的 authorized_keys；是公钥，不是密码）===='
Say (Get-Content "$key.pub")
Say ''

# ---------- 4. 摸底：睡眠设置、在听的端口 ----------
$standby = (& powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE) -match '当前交流电源设置索引|Current AC Power Setting Index'
Say "睡眠（插电）设置: $($standby -join ' ')   （0x00000000 = 从不睡眠；电脑睡了隧道就断）"
Say ''
Say '==== 本机在听的端口 ===='
Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Sort-Object LocalPort -Unique | ForEach-Object {
    $p = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
    Say ("{0,-16}:{1,-6} {2}  {3}" -f $_.LocalAddress, $_.LocalPort, $p.ProcessName, $p.Path)
}

# 管理员身份的桌面可能不是登录人的桌面：再写一份到登录人桌面
$out = Join-Path ([Environment]::GetFolderPath('Desktop')) $ResultName
Set-Content $out $Report -Encoding UTF8
if ($sid) {
    $prof = (Get-CimInstance Win32_UserProfile | Where-Object { $_.SID -eq $sid }).LocalPath
    if ($prof -and (Test-Path "$prof\Desktop")) { Set-Content "$prof\Desktop\$ResultName" $Report -Encoding UTF8 }
}
Start-Process notepad.exe $out
Write-Host ''
Write-Host "完成。结果在桌面 $ResultName，已用记事本打开，整份发回给管理跳板机的人即可。"
Read-Host '按回车关闭'
