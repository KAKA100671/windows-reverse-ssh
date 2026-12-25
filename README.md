# windows-reverse-ssh

给一台**内网 Windows 电脑**一键装 OpenSSH 服务端，并常驻一条**反向 SSH 隧道**到一台有公网地址的 Linux 跳板机；之后从 Mac（或任何有 ssh 的机器）经跳板机远程进去——不用开路由器端口、不用远程桌面软件，还能**驱动桌面会话里的图形程序**（列窗口、点击、打字、截图）。

> One double-click on the Windows box: installs Win32-OpenSSH (localhost-only, key-only), registers a SYSTEM startup task that keeps a reverse tunnel to your Linux jump host, and writes a result file. Then `ssh win-a` from your Mac via `ProxyJump`. Includes small scripts to drive GUI apps in the interactive desktop session over ssh. Docs are in Chinese; the scripts are commented.

最值钱的部分是下面的 [踩过的坑](#踩过的坑)：每一条都是在真实机器上碰到的。

## 拓扑

```
 Mac ──ssh──▶ 跳板机 (公网, sshd :22)
                │  127.0.0.1:<port-a>  ◀── 反向隧道 ──┐
                │                                    │  (Windows 主动连出去，
                ▼                                    │   不需要任何入站端口)
          ProxyJump 到 127.0.0.1:<port-a> ═══════════▶ Windows (内网)
                                                     sshd 只听 127.0.0.1:22
                                                     开机任务(SYSTEM) 常驻 ssh -R
```

- Windows 的 sshd **只听 127.0.0.1**，局域网里谁也连不进来；唯一的入口是它自己连出去的那条隧道。
- 跳板机上隧道账号是 nologin 系统用户，**只许在 127.0.0.1 上听指定的口**，不能登 shell、不能做别的转发。
- 你从 Mac 用自己的跳板机账号 `ProxyJump`，再用密钥登 Windows。

## 目录

| 路径 | 做什么 |
|---|---|
| `windows/setup.ps1` | 主脚本：装 / 配 sshd、放公钥、生成隧道密钥、登记开机任务、出结果文件；`-Uninstall` 退回 |
| `windows/setup.bat` | 双击入口：自提权，把 `#PSSTART` 之后的内容写成带 BOM 的 ps1 再跑（由 `build-bat.sh` 生成，CRLF） |
| `windows/build-bat.sh` | 改完 `setup.ps1` 后重新生成 `setup.bat` |
| `jumphost/sshd_config.d/rtunnel.conf.example` | 跳板机 sshd 的 `Match User` 段 |
| `jumphost/authorized_keys.example` | 隧道账号 authorized_keys 写法（每台 Windows 一行） |
| `mac/ssh_config.example` | Mac 端 `~/.ssh/config` |
| `tools/rps.sh` | 把本地 ps1 用 `-EncodedCommand` 发到 Windows 的 ssh 会话里跑 |
| `tools/ui.sh` + `runner.ps1` + `lib.ps1` | 在 Windows **桌面会话**里跑脚本：列窗口、置前、点击、拖动、打字、截图，并取回结果 |
| `tools/install-ui-task.ps1` | 登记上面要用的交互式计划任务 |
| `tools/examples/` | 两个例子：截图列窗口、点记事本打字 |

## 前置条件

- **跳板机**：一台 Linux，有公网地址，OpenSSH 7.8+（要用 `PermitListen` / `permitlisten`），你有 root。
- **Windows**：Windows 10 / 11 或 Server 2019+，有管理员账号能点一次「是」。能出网连到跳板机的 ssh 口。
- **官方 OpenSSH 包**（强烈建议，原因见坑 1、2、4）：从微软官方仓库下载
  `https://github.com/PowerShell/Win32-OpenSSH/releases/latest/download/OpenSSH-Win64.zip`
  **本仓库不放 zip 本体**。脚本里的校验值对应 **v10.4.0.0p1**（`B67FF8BECD203502190EC42AC7787C24C2CD3325ED7700485FE7A1C83D2A7957`）；`latest` 换了版本就要改脚本配置区的 `$OpenSshZipSha256`（Windows 上 `Get-FileHash OpenSSH-Win64.zip`，Mac 上 `shasum -a 256 OpenSSH-Win64.zip`），留空表示不校验（不推荐）。
- **Mac**：系统自带的 ssh 即可；用 `tools/` 还要 `iconv`、`base64`（系统自带）。

## 第 1 步：跳板机端

```bash
# 1) 隧道账号：系统用户、不能登 shell
sudo useradd --system --create-home --home-dir /home/rtunnel --shell /usr/sbin/nologin rtunnel
sudo install -d -m 700 -o rtunnel -g rtunnel /home/rtunnel/.ssh
sudo install -m 600 -o rtunnel -g rtunnel /dev/null /home/rtunnel/.ssh/authorized_keys

# 2) sshd 限制：把 jumphost/sshd_config.d/rtunnel.conf.example 的内容（填好口）贴到 /etc/ssh/sshd_config 末尾
sudo sshd -t && sudo systemctl reload sshd      # 有的发行版服务名是 ssh

# 3) 核对对隧道账号真正生效的设置
sudo sshd -T -C user=rtunnel,host=x,addr=127.0.0.1 | grep -Ei 'permitlisten|allowtcpforwarding|permittty|passwordauthentication'

# 4) 记下跳板机主机公钥，填进 setup.ps1 的 $JumpHostKey（取前两段：类型 + 密钥）
awk '{print $1" "$2}' /etc/ssh/ssh_host_ed25519_key.pub
```

关于放哪：很多发行版的 `/etc/ssh/sshd_config` 开头有 `Include /etc/ssh/sshd_config.d/*.conf`。`Match` 块会一直生效到下一个 `Match` 或文件结束，放在被开头引入的文件里，行为取决于你的 OpenSSH 版本；**贴到主配置末尾最稳**，无论放哪都用上面第 3 步的 `sshd -T -C` 核对。

`PermitListen` 列出所有分出去的口；每台 Windows 在 authorized_keys 里再用 `permitlisten` 锁死到它自己那一个口（见 `jumphost/authorized_keys.example`），一台机器的密钥泄露了也占不了别人的口。

## 第 2 步：Windows 端

1. 编辑 `windows/setup.ps1` 顶部「配置区」：

   | 变量 | 填什么 |
   |---|---|
   | `$JumpHost` | 跳板机域名或 IP |
   | `$JumpSshPort` | 跳板机 sshd 端口，默认 22 |
   | `$TunnelUser` | 跳板机隧道账号，默认 `rtunnel` |
   | `$RemotePort` | 给这台电脑分的口（跳板机上只听 127.0.0.1），每台不同 |
   | `$JumpHostKey` | 第 1 步第 4 条拿到的主机公钥（`ssh-ed25519 AAAA…`） |
   | `$AuthorizedKeys` | 允许登录这台电脑的公钥（你 Mac 上的 `.pub` 整行），可多行 |
   | `$OpenSshZipSha256` | 官方包校验值，见前置条件 |

   没填的 `<占位>` 脚本会拒跑并列出来。
2. 在 Mac 上跑 `windows/build-bat.sh` 生成 `windows/setup.bat`（CRLF + `#PSSTART` 结构；也可以直接改 bat 里 `#PSSTART` 之后的同一段配置区）。
3. 把 `setup.bat` 和 `OpenSSH-Win64.zip` 放进同一个文件夹，打包发到 Windows 电脑上。
4. 在 Windows 上**先解压**（见坑 6），双击 `setup.bat`，UAC 弹窗点「是」。
5. 一分钟左右跑完，桌面出现 `rtunnel-setup-result.txt` 并自动用记事本打开，里面有：sshd 状态、**22 口在听什么（应只有 127.0.0.1）**、本机主机指纹、**隧道公钥**、睡眠设置、本机在听的端口。把它发回给管理跳板机的人。
6. 跳板机上把「隧道公钥」那一行按 `jumphost/authorized_keys.example` 的格式加进 `/home/rtunnel/.ssh/authorized_keys`。约 20 秒内隧道自动连上，跳板机上 `ss -ltn | grep 127.0.0.1:<port>` 能看到。

电脑设了插电睡眠的，睡着隧道就断，结果文件里会提示；要常在线就把睡眠改成「从不」。

## 第 3 步：Mac 端

把 `mac/ssh_config.example` 填好追加到 `~/.ssh/config`，然后：

```bash
ssh win-a                       # 进 Windows（默认 shell 是 cmd）
ssh win-a powershell -NoProfile -Command "Get-Service sshd"
scp ./file.txt win-a:C:/Users/<windows-user>/Desktop/
```

第一次连会问主机指纹，和结果文件里「本机 sshd 主机指纹」对一下再答 yes。

登录用的 Windows 账号：是管理员的，公钥认的是 `C:\ProgramData\ssh\administrators_authorized_keys`（脚本已放）；不是管理员的，脚本另放一份到该账号的 `.ssh\authorized_keys`。

## 远程驱动桌面里的图形程序

ssh 进去是**会话 0**，看不到任何桌面窗口，截图是黑的、点击无效。做法是登记一个「以桌面用户身份、交互式」的计划任务，每次把要做的事写成 `cmd.ps1` 传上去再触发它——它只在该用户已登录时运行，并且落在他的桌面会话里。

一次性准备（Windows 上的工作目录假设是 `C:\Users\<windows-user>\win-ui`）：

```bash
export WIN_HOST=win-a UI_DIR=C:/Users/<windows-user>/win-ui
ssh $WIN_HOST "mkdir C:\Users\<windows-user>\win-ui"
scp tools/lib.ps1 tools/runner.ps1 $WIN_HOST:$UI_DIR/
# 登记交互式任务（用 rps.sh 远程跑一段调用 install-ui-task.ps1 的脚本，或在 Windows 上用管理员 PowerShell 跑）
scp tools/install-ui-task.ps1 $WIN_HOST:$UI_DIR/
ssh $WIN_HOST "powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\<windows-user>\win-ui\install-ui-task.ps1 -User <windows-user> -Dir C:\Users\<windows-user>\win-ui"
```

ssh 登录账号和桌面账号不是同一个时，工作目录要两边都能读写（自己用 `icacls` 授权）。

日常用：

```bash
tools/ui.sh tools/examples/screenshot.ps1 shot.png     # 截全屏 + 列窗口，取回 out.txt 和 shot.png
tools/ui.sh my-steps.ps1 shot.png                       # 你自己的步骤，第一行 . "$PSScriptRoot\lib.ps1"
tools/rps.sh some-query.ps1                             # 不需要桌面的查询，直接在 ssh 会话里跑
```

`lib.ps1` 提供：`Get-Wins`（列顶层窗口：句柄、进程、标题、类名、位置）、`Activate`（还原并置前）、`Click x y [-Double]`、`Drag x1 y1 x2 y2`、`TypeText`（SendKeys 直接打字）、`PasteText`（经剪贴板）、`Keys '{ENTER}'`、`Shot 'name.png'`。坐标从截图上量（脚本已声明 DPI 感知，截图像素 = 点击坐标）。

## 踩过的坑

每条写成「问题 → 现象 → 解法」。脚本里对应位置也有注释。

1. **系统自带装法走公司更新服务器，卡死**
   - 现象：Win10 企业版上 `Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0` 一个多小时进度不动（初判：企业版的「功能按需安装」走了公司的更新服务器，没去微软）。
   - 解法：随包带微软官方 Win32-OpenSSH 的 `OpenSSH-Win64.zip`，脚本先找 bat 同目录，再找桌面 / 下载文件夹，**比对 sha256** 后解压进 `C:\Program Files\OpenSSH`，跑它自带的 `install-sshd.ps1`。完全不联网。找不到官方包才退回系统装法。

2. **系统装法报「拒绝访问」**
   - 现象：另一台机器上系统装法直接报拒绝访问；那台装了国产安全软件，初判是被拦（没逐个关软件验证）。
   - 解法：同样用官方包，不碰 Windows 组件服务。

3. **ssh-keygen 生成的私钥多一条桌面用户权限，去不掉**
   - 现象：隧道私钥、sshd 主机私钥生成后 ACL 里多了一条「当前桌面用户」，`icacls /grant:r` 去不掉。后果两个：SYSTEM 身份跑的 ssh 客户端**拒用私钥**——跳板机日志里看到 `Accepted key`，紧接着客户端自己断开；sshd 见主机私钥权限太宽**拒绝启动**。
   - 解法：先 `icacls <file> /reset`，再 `icacls <file> /inheritance:r /grant:r *S-1-5-18:F *S-1-5-32-544:F`（只留 SYSTEM 与 Administrators，用 SID 写，非英文系统组名不同也认），属主改 Administrators（`/setowner *S-1-5-32-544`）。**目录**要授 `(OI)(CI)F`，否则里面新建的文件（如 SYSTEM 写的 `tunnel.err`）不继承，管理员都读不了。

4. **系统自带 sshd 装上了但起不来**
   - 现象：服务启动报错误 1053；手动跑 `sshd.exe -d` 一个字都不打就退出。
   - 解法：换官方包。官方 `install-sshd.ps1` 会删掉旧 sshd 服务重新登记，并校正 `C:\ProgramData\ssh` 的权限。脚本里检测到 sshd 没在跑且有官方包时自动换。

5. **换成官方包后，sshd 用默认配置起来了：听 0.0.0.0、认密码**
   - 现象：之前系统 sshd 从没起来过、没有配置文件；装完官方包它按默认配置自己起来，**听 0.0.0.0:22 且允许密码登录**——我们「只听 127.0.0.1、只认密钥」的限制没写进去，而那台机器 Windows 防火墙还是全关的。
   - 解法：装完官方包后**再写一次配置并重启**（脚本里 `Set-SshdConfig` 在每次装完后都会跑）。结果文件打印「22 口在听: …」，不只 127.0.0.1 就醒目提示。

6. **在压缩包里直接双击 bat，找不到官方包**
   - 现象：Windows 资源管理器打开 zip 后双击里面的 bat，只把 bat 单独解到临时目录，旁边没有 `OpenSSH-Win64.zip`，脚本只能退回系统装法（又回到坑 1）。
   - 解法：说明里写「先解压」；脚本再到桌面、下载文件夹里递归找一遍同名且校验值对得上的包。

7. **远程 ssh 里起的后台进程，会话一断就被杀**
   - 现象：想改完 sshd 配置后「延迟几秒重启 sshd」（直接重启会把自己这条 ssh 断掉），用 `Start-Process` 起了个后台 PowerShell，ssh 会话结束时它跟着被杀，sshd 没重启。
   - 解法：建一次性 SYSTEM 计划任务：`schtasks /create /tn tmp-restart /tr "<命令>" /sc once /st 00:00 /ru SYSTEM /f`，然后 `schtasks /run /tn tmp-restart`，用完 `schtasks /delete /tn tmp-restart /f`。计划任务不属于 ssh 会话，不会被连带杀掉。（实测可行：Win10 企业版上这样重启 sshd 后，22 口从 0.0.0.0 改为只听 127.0.0.1。）

8. **远程跑 ps1：执行策略和引号**
   - 现象：`ssh win "powershell -File x.ps1"` 被执行策略拦；改成 `-Command "…"` 后经过 Mac shell → ssh → cmd → powershell 三层，引号、`$`、`|` 一层层被吃掉，极易坏。
   - 解法：`-ExecutionPolicy Bypass`；内联脚本一律用 `-EncodedCommand`（把脚本转 UTF-16LE 再 base64），见 `tools/rps.sh`。脚本很长（命令行约 32K 字符上限）就先 scp 上去再 `-File`。

9. **ssh 进去是会话 0，看不到桌面**
   - 现象：在 ssh 里截图是黑的、找不到窗口、点击无效。
   - 解法：用桌面用户身份登记**交互式**计划任务（`schtasks /ru <桌面用户> /it`，或 `New-ScheduledTaskPrincipal -LogonType Interactive`，见 `tools/install-ui-task.ps1`）跑脚本——只在该用户已登录时运行，落在他的桌面会话里。（实测：以管理员身份 ssh 进去后，给同一个已登录的桌面账号建 `/it` 任务不用填密码。）另外三个小坑：
     - 脚本含中文要存成 **UTF-8 带 BOM**，否则 Windows PowerShell 5.1 按 ANSI 读，中文乱码甚至语法错（`ui.sh` 上传前自动补 BOM；`build-bat.sh` 生成的 bat 也写出带 BOM 的 ps1）。
     - 先调 `SetProcessDPIAware`，否则屏幕缩放不是 100% 时截图尺寸和点击坐标对不上。
     - 剪贴板粘贴在某些自绘控件里无效，改用 SendKeys 直接打字（`TypeText`）。

10. **只听 127.0.0.1 意味着局域网也连不进；隧道要自己保活**
    - 现象：同一局域网里 `ssh <内网IP>` 连不上——这是故意的。隧道断了（网络抖动、跳板机重启）必须能自己回来。
    - 解法：开机任务以 **SYSTEM** 身份常驻（不依赖有人登录），里面是个循环：`ssh -N -R 127.0.0.1:<port>:127.0.0.1:22`，带 `ExitOnForwardFailure=yes`、`ServerAliveInterval=15`、`StrictHostKeyChecking=yes`（主机公钥预置在 `known_hosts`），断了 **20 秒后重连**；计划任务本身也设了失败重启。日志在 `C:\ProgramData\win-rtunnel\tunnel.log` / `tunnel.err`。需要退回时跑 `-Uninstall`。

## 退回 / 卸载

Windows 上管理员 PowerShell：

```powershell
powershell -ExecutionPolicy Bypass -File C:\ProgramData\win-rtunnel\setup.ps1 -Uninstall
```

会：停止并删除开机任务、结束重连循环和 ssh 进程、停止并禁用 sshd、从 `administrators_authorized_keys` 和各用户 `.ssh\authorized_keys` 里删掉配置区那几把公钥、删除 `C:\ProgramData\win-rtunnel`。**不删** OpenSSH 程序本身；`sshd_config` 的原文件留底在 `C:\ProgramData\ssh\sshd_config.bak-win-rtunnel`，需要时自己换回。

跳板机上删掉 authorized_keys 里那台电脑的一行，`PermitListen` 里去掉它的口，`sshd -t && systemctl reload sshd`。

## 安全说明

- Windows 端：sshd 只听 127.0.0.1、`PasswordAuthentication no`；防火墙里 OpenSSH 的入站规则被禁用（用不着）。能登进来的只有配置区里那几把公钥。
- 隧道私钥只有 SYSTEM 与 Administrators 能读。它在跳板机上能做的事只有「在 127.0.0.1 上听自己那个口」：`restrict` + `permitlisten` + `command="/usr/bin/false"` + `Match User` 里 `PermitOpen none`、`PermitTTY no`。私钥泄露的最坏情况是有人抢占这个口冒充这台电脑——所以 Mac 端第一次连要核对主机指纹，并用 `HostKeyAlias` 分开记每台的指纹。
- 跳板机隧道账号没有密码、shell 是 nologin。你自己登跳板机用的是另一个账号。
- 交互式任务以桌面用户身份运行脚本，能做该用户能做的一切；工作目录别给不相干的账号写权限。
- 本仓库不含任何真实主机、地址、端口或密钥；所有 `<…>` 都是占位，按上面说明填。

## License

MIT
