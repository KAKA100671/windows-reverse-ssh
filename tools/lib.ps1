# 在 Windows 桌面会话里驱动图形程序的小函数库：列窗口、置前、点击、拖动、按键、打字、截图。
# 用法：在 cmd.ps1 第一行写  . "$PSScriptRoot\lib.ps1"
# 必须跑在用户的桌面会话里（由 ui.sh 触发交互式计划任务 runner.ps1），ssh 会话（会话 0）里调用看不到桌面。
# 文件含中文时存成 UTF-8 带 BOM：Windows PowerShell 5.1 读无 BOM 的文件按 ANSI 解，中文会乱、甚至语法错。

$script:UiDir = $PSScriptRoot
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
Add-Type -Name U -Namespace W -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
public delegate bool EnumProc(IntPtr h, IntPtr l);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(int f, int x, int y, int d, int e);
[DllImport("user32.dll")] public static extern void keybd_event(byte k, byte s, int f, int e);
public struct RECT { public int L, T, R, B; }
'@
# 不先声明 DPI 感知，屏幕缩放 125% / 150% 时截图尺寸和点击坐标都对不上
[W.U]::SetProcessDPIAware() | Out-Null

# 列顶层窗口（可按进程号过滤）：句柄、进程、是否可见 / 最小化、标题、类名、位置
function Get-Wins([int[]]$pids) {
  $res = New-Object System.Collections.ArrayList
  $cb = [W.U+EnumProc]{ param($h,$l)
    $p = 0; [W.U]::GetWindowThreadProcessId($h,[ref]$p) | Out-Null
    if (-not $pids -or $pids -contains $p) {
      $t = New-Object Text.StringBuilder 256; [W.U]::GetWindowText($h,$t,256) | Out-Null
      $c = New-Object Text.StringBuilder 256; [W.U]::GetClassName($h,$c,256) | Out-Null
      $r = New-Object W.U+RECT; [W.U]::GetWindowRect($h,[ref]$r) | Out-Null
      [void]$res.Add([pscustomobject]@{ H=$h; Pid=$p; Vis=[W.U]::IsWindowVisible($h); Min=[W.U]::IsIconic($h); Title=$t.ToString(); Class=$c.ToString(); Rect="$($r.L),$($r.T),$($r.R),$($r.B)" })
    }; $true }
  [W.U]::EnumWindows($cb,[IntPtr]::Zero) | Out-Null; $res
}

# 把窗口还原并置前（先按一下 Alt，绕过「后台进程不许抢前台」的限制）
function Activate($h) {
  if ([W.U]::IsIconic($h)) { [W.U]::ShowWindow($h,9) | Out-Null }
  [W.U]::keybd_event(0x12,0,0,0); [W.U]::SetForegroundWindow($h) | Out-Null; [W.U]::keybd_event(0x12,0,2,0)
  Start-Sleep -Milliseconds 600
}

# 左键单击 / 双击屏幕坐标（坐标从截图上量）
function Click([int]$x,[int]$y,[switch]$Double) {
  [W.U]::SetCursorPos($x,$y) | Out-Null; Start-Sleep -Milliseconds 150
  [W.U]::mouse_event(2,0,0,0,0); [W.U]::mouse_event(4,0,0,0,0)
  if ($Double) { Start-Sleep -Milliseconds 80; [W.U]::mouse_event(2,0,0,0,0); [W.U]::mouse_event(4,0,0,0,0) }
  Start-Sleep -Milliseconds 700
}

# 按住左键从 (x1,y1) 拖到 (x2,y2)，分步移动，自绘控件才认得出是拖动
function Drag([int]$x1,[int]$y1,[int]$x2,[int]$y2,[int]$steps=15) {
  [W.U]::SetCursorPos($x1,$y1) | Out-Null; Start-Sleep -Milliseconds 300
  [W.U]::mouse_event(2,0,0,0,0)
  for ($i = 1; $i -le $steps; $i++) {
    [W.U]::SetCursorPos([int]($x1 + ($x2-$x1)*$i/$steps), [int]($y1 + ($y2-$y1)*$i/$steps)) | Out-Null
    Start-Sleep -Milliseconds 40
  }
  [W.U]::mouse_event(4,0,0,0,0); Start-Sleep -Milliseconds 700
}

# 直接打字（SendKeys）。实测有的自绘控件里剪贴板粘贴无效，打字可以。
# 会转义 SendKeys 的特殊字符 + ^ % ~ ( ) { } [ ]。
function TypeText([string]$s) {
  $e = [regex]::Replace($s, '[+^%~(){}\[\]]', { param($m) '{' + $m.Value + '}' })
  [System.Windows.Forms.SendKeys]::SendWait($e); Start-Sleep -Milliseconds 300
}

# 经剪贴板粘贴（长文本、输入法字符用这个；粘不进的控件改用 TypeText）
function PasteText([string]$s) {
  [System.Windows.Forms.Clipboard]::SetText($s); Start-Sleep -Milliseconds 100
  [System.Windows.Forms.SendKeys]::SendWait('^v'); Start-Sleep -Milliseconds 300
}

# 发 SendKeys 语法的按键，如 '{ENTER}' '{ESC}' '^a' '%{F4}'
function Keys([string]$k) { [System.Windows.Forms.SendKeys]::SendWait($k); Start-Sleep -Milliseconds 400 }

# 截全部屏幕（多屏拼起来）存到工作目录，ui.sh 第二个参数写同名文件即可取回
function Shot([string]$name='shot.png') {
  $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Left,$b.Top,0,0,$bmp.Size)
  $bmp.Save((Join-Path $script:UiDir $name),[System.Drawing.Imaging.ImageFormat]::Png); $g.Dispose(); $bmp.Dispose()
  "screen $($b.Width)x$($b.Height) at $($b.Left),$($b.Top) -> $name"
}
