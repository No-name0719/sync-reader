# 翻页动画逐帧抓拍（验收用）：截图 + 键盘翻页 + 再截图
#
# 用途：v1.1.0「揭开式」翻页的验收——340ms 的动画必须逐帧看，人工看一眼
#       静止画面看不出「目标页是不是钉在原地」。
#
# 约束（与 scripts/drive_app.ps1 同源）：
#  - 本机 2560x1440 / DPI 125%：必须先置 PER_MONITOR_AWARE_V2，否则窗口矩形
#    被 DPI 虚拟化（差 1.25 倍）。
#  - 合成按键前先 SetForegroundWindow，否则事件落到编辑器上。
#  - 只用 GDI CopyFromScreen（无外部依赖）。
param(
    [string]$Process = 'sync_reader',
    [string]$Out = '',
    [int]$Frames = 16,
    [int]$KeyAt = 3,
    [string]$Key = 'RIGHT',
    [int]$IntervalMs = 18,
    # 在 KeyAt 那一帧连续敲几次（测「动画中再次翻页」的连按）。
    [int]$Taps = 1,
    # 连按时每次之间的间隔（毫秒）。
    [int]$TapGapMs = 60
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (-not ('TurnCam' -as [type])) {
Add-Type @"
using System;
using System.Runtime.InteropServices;
public struct TurnCamRect { public int Left, Top, Right, Bottom; }
public static class TurnCam {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out TurnCamRect r);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
    public const uint KEYUP = 0x0002;

    public static void Tap(byte vk) {
        keybd_event(vk, 0, 0, UIntPtr.Zero);
        System.Threading.Thread.Sleep(12);
        keybd_event(vk, 0, KEYUP, UIntPtr.Zero);
    }
}
"@
}

# PER_MONITOR_AWARE_V2 = -4
[TurnCam]::SetProcessDpiAwarenessContext([IntPtr]::new(-4)) | Out-Null

$proc = Get-Process -Name $Process -ErrorAction Stop | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $proc) { throw "找不到进程 $Process 的窗口" }
$h = $proc.MainWindowHandle

$rect = New-Object TurnCamRect
[TurnCam]::GetWindowRect($h, [ref]$rect) | Out-Null
# 窗口可能超出屏幕（本机 125% 缩放下 1158 逻辑高 = 1448 物理 > 1440；
# 最大化时窗口矩形还会向外多 9px 的边框）——抓到屏幕外会得到黑边，
# 四边都按虚拟屏裁一次。
$screen = [System.Windows.Forms.SystemInformation]::VirtualScreen
$left = [Math]::Max($rect.Left, $screen.Left)
$top = [Math]::Max($rect.Top, $screen.Top)
$right = [Math]::Min($rect.Right, $screen.Right)
$bottom = [Math]::Min($rect.Bottom, $screen.Bottom)
$w = $right - $left
$hh = $bottom - $top
Write-Output "window=$left,$top ${w}x${hh}"

if ([string]::IsNullOrWhiteSpace($Out)) {
    $Out = Join-Path $PSScriptRoot '..\.shots\turn'
}
New-Item -ItemType Directory -Force -Path $Out | Out-Null
Get-ChildItem $Out -Filter 'frame-*.jpg' -ErrorAction SilentlyContinue | Remove-Item -Force

[TurnCam]::SetForegroundWindow($h) | Out-Null
Start-Sleep -Milliseconds 250

$vk = if ($Key -eq 'LEFT') { 0x25 } elseif ($Key -eq 'PAGEDOWN') { 0x22 } else { 0x27 }

$bmp = New-Object System.Drawing.Bitmap $w, $hh
$g = [System.Drawing.Graphics]::FromImage($bmp)
$codec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
$enc = New-Object System.Drawing.Imaging.EncoderParameters 1
$enc.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality, 85)

# Alt 一下消掉菜单态（VS Code 等会抢前台）。
[TurnCam]::Tap(0xA4)
Start-Sleep -Milliseconds 60
[TurnCam]::SetForegroundWindow($h) | Out-Null
Start-Sleep -Milliseconds 120

$sw = [System.Diagnostics.Stopwatch]::StartNew()
for ($i = 0; $i -lt $Frames; $i++) {
    $g.CopyFromScreen($left, $top, 0, 0, (New-Object System.Drawing.Size $w, $hh))
    $file = Join-Path $Out ('frame-{0:D2}.jpg' -f $i)
    $bmp.Save($file, $codec, $enc)
    Write-Output ("{0} t={1}ms" -f (Split-Path $file -Leaf), $sw.ElapsedMilliseconds)
    if ($i -eq $KeyAt) {
        [TurnCam]::SetForegroundWindow($h) | Out-Null
        for ($t = 0; $t -lt [Math]::Max(1, $Taps); $t++) {
            [TurnCam]::Tap([byte]$vk)
            if ($t -lt $Taps - 1) { Start-Sleep -Milliseconds $TapGapMs }
        }
    }
    if ($i -lt $Frames - 1) { Start-Sleep -Milliseconds $IntervalMs }
}
$g.Dispose()
$bmp.Dispose()
Write-Output "done out=$Out"
