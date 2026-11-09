# 构建 Windows 程序：
#   1. flutter build windows --release（注入 APP_VERSION，供应用内「检查更新」使用）
#   2. 组装绿色免安装目录并打 zip
#   3. 若安装了 Inno Setup，再生成安装包 ssh-tunnal-setup-win-x64-v<版本>.exe
#
# 用法：
#   pwsh -File tool/build_windows.ps1
#   pwsh -File tool/build_windows.ps1 -Version 1.3.0

param([string]$Version = "")

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

if (-not $Version) {
  $m = Select-String -Path 'pubspec.yaml' -Pattern '^version:\s*([0-9.]+)' | Select-Object -First 1
  $Version = $m.Matches[0].Groups[1].Value
}
Write-Host "版本：$Version"

$flutter = if (Test-Path "$root\flutter\bin\flutter.bat") {
  "$root\flutter\bin\flutter.bat"
} else {
  "flutter"
}

& $flutter build windows --release "--dart-define=APP_VERSION=$Version"

$rel = "build\windows\x64\runner\Release"
$stage = "dist\ssh-tunnal-win-x64"
Remove-Item dist -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Copy-Item "$rel\*" $stage -Recurse -Force
Copy-Item README.md "$stage\README.md" -Force
$zip = "dist\ssh-tunnal-win-x64-v$Version.zip"
Compress-Archive -Path $stage -DestinationPath $zip -CompressionLevel Optimal -Force
Write-Host "已生成 $zip"

$iscc = @(
  "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
  "C:\Program Files\Inno Setup 6\ISCC.exe",
  "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
  "$env:LOCALAPPDATA\Programs\InnoSetup\ISCC.exe"
) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1

if ($iscc) {
  & $iscc "/DMyAppVersion=$Version" "tool\installer.iss"
  Write-Host "已生成安装包：dist\ssh-tunnal-setup-win-x64-v$Version.exe"
} else {
  Write-Warning "未找到 ISCC.exe（Inno Setup），跳过安装包生成。"
  Write-Warning "安装 Inno Setup 后重试：https://jrsoftware.org/isdl.php"
}
