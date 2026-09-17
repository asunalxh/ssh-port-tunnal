# 生成全部平台的应用图标 / 托盘图标。
#
# 仅在 Windows 上可跑（依赖 System.Drawing）。产出：
#   windows/runner/resources/app_icon.ico   exe 与窗口图标（多尺寸 ICO）
#   assets/tray.ico / assets/tray.png       托盘图标
#   macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_<n>.png
#
# 用法：pwsh -File tool/gen_icons.ps1

Add-Type -AssemblyName System.Drawing

function Add-Arrow($g, [double]$x1, [double]$x2, [double]$y, [double]$th, $brush, [bool]$right) {
  $head = $th * 2.0
  $g.FillRectangle($brush, [float]$x1, [float]($y - $th / 2), [float]($x2 - $x1), [float]$th)
  if ($right) {
    $pts = @(
      (New-Object System.Drawing.PointF([float]$x2, [float]$y)),
      (New-Object System.Drawing.PointF([float]($x2 - $head), [float]($y - $head * 0.66))),
      (New-Object System.Drawing.PointF([float]($x2 - $head), [float]($y + $head * 0.66)))
    )
  } else {
    $pts = @(
      (New-Object System.Drawing.PointF([float]$x1, [float]$y)),
      (New-Object System.Drawing.PointF([float]($x1 + $head), [float]($y - $head * 0.66))),
      (New-Object System.Drawing.PointF([float]($x1 + $head), [float]($y + $head * 0.66)))
    )
  }
  $g.FillPolygon($brush, $pts)
}

# 渐变圆角方块 + 双向箭头，表示「端口双向转发」。
function New-AppIconBitmap([int]$size) {
  $bmp = New-Object System.Drawing.Bitmap($size, $size)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'
  $g.PixelOffsetMode = 'HighQuality'
  $rect = New-Object System.Drawing.Rectangle(0, 0, $size, $size)
  $c1 = [System.Drawing.Color]::FromArgb(255, 99, 91, 255)
  $c2 = [System.Drawing.Color]::FromArgb(255, 12, 190, 214)
  $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $c1, $c2, 45.0)
  $path = New-Object System.Drawing.Drawing2D.GraphicsPath
  $r = [int][Math]::Max(2, $size * 0.24)
  $path.AddArc(0, 0, $r, $r, 180, 90)
  $path.AddArc($size - $r, 0, $r, $r, 270, 90)
  $path.AddArc($size - $r, $size - $r, $r, $r, 0, 90)
  $path.AddArc(0, $size - $r, $r, $r, 90, 90)
  $path.CloseFigure()
  $g.FillPath($brush, $path)
  $white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)
  $th = $size * 0.105
  Add-Arrow $g ($size * 0.205) ($size * 0.795) ($size * 0.375) $th $white $true
  Add-Arrow $g ($size * 0.205) ($size * 0.795) ($size * 0.625) $th $white $false
  $g.Dispose()
  return $bmp
}

function Get-PngBytes([int]$size) {
  $bmp = New-AppIconBitmap $size
  $ms = New-Object System.IO.MemoryStream
  $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  return , $ms.ToArray()
}

# 多尺寸 ICO（Vista+ 允许内嵌 PNG 帧）
function Write-Ico([int[]]$sizes, [string]$outPath) {
  $frames = New-Object 'System.Collections.Generic.List[byte[]]'
  foreach ($s in $sizes) {
    [byte[]]$bytes = Get-PngBytes $s
    $frames.Add($bytes)
  }
  $ms = New-Object System.IO.MemoryStream
  $bw = New-Object System.IO.BinaryWriter($ms)
  $bw.Write([UInt16]0)
  $bw.Write([UInt16]1)
  $bw.Write([UInt16]$sizes.Count)
  $offset = 6 + 16 * $sizes.Count
  for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]
    $data = $frames[$i]
    $dim = if ($s -ge 256) { 0 } else { $s }
    $bw.Write([byte]$dim)
    $bw.Write([byte]$dim)
    $bw.Write([byte]0)
    $bw.Write([byte]0)
    $bw.Write([UInt16]1)
    $bw.Write([UInt16]32)
    $bw.Write([UInt32]$data.Length)
    $bw.Write([UInt32]$offset)
    $offset += $data.Length
  }
  foreach ($d in $frames) { $bw.Write($d) }
  $bw.Flush()
  [System.IO.File]::WriteAllBytes($outPath, $ms.ToArray())
  $bw.Dispose()
  $ms.Dispose()
}

$root = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path "$root\pubspec.yaml")) { throw "未找到项目根目录：$root" }

# Windows exe / 窗口
Write-Ico @(16, 24, 32, 48, 64, 128, 256) "$root\windows\runner\resources\app_icon.ico"

# 托盘
Write-Ico @(16, 20, 24, 32, 48, 64) "$root\assets\tray.ico"
$trayPng = New-AppIconBitmap 128
$trayPng.Save("$root\assets\tray.png", [System.Drawing.Imaging.ImageFormat]::Png)
$trayPng.Dispose()

# macOS AppIcon.appiconset（Contents.json 里引用的 7 个尺寸）
$macIcons = "$root\macos\Runner\Assets.xcassets\AppIcon.appiconset"
foreach ($s in @(16, 32, 64, 128, 256, 512, 1024)) {
  $bmp = New-AppIconBitmap $s
  $bmp.Save("$macIcons\app_icon_$s.png", [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
}

Write-Output "图标生成完成："
Get-ChildItem "$root\windows\runner\resources\app_icon.ico", "$root\assets\tray.ico", "$root\assets\tray.png" |
  ForEach-Object { "  {0,-18} {1,8:N0} bytes" -f $_.Name, $_.Length }
Get-ChildItem $macIcons -Filter *.png | Sort-Object Name |
  ForEach-Object { "  {0,-18} {1,8:N0} bytes" -f $_.Name, $_.Length }
