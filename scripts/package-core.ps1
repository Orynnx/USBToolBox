$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$core = Join-Path $projectRoot 'Core'
$asset = Join-Path $projectRoot 'UI\assets\core\arm64-v8a\hyperusbd'

# 契约：不在仓库里硬编码任何机器的 NDK 绝对路径。发现顺序：
# 1. 显式环境变量（ANDROID_NDK_ROOT / ANDROID_NDK_HOME）
# 2. %LOCALAPPDATA%\Android\Sdk\ndk 下版本号最高的安装
function Find-Ndk {
  $explicit = @($env:ANDROID_NDK_ROOT, $env:ANDROID_NDK_HOME) |
    Where-Object { $_ -and (Test-Path -LiteralPath $_) }
  if ($explicit) { return ($explicit | Select-Object -First 1) }
  $sdkNdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk\ndk'
  if (-not (Test-Path -LiteralPath $sdkNdk)) { return $null }
  $candidate = Get-ChildItem -LiteralPath $sdkNdk -Directory -ErrorAction SilentlyContinue |
    Where-Object {
      Test-Path -LiteralPath (
        Join-Path $_.FullName 'toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android35-clang.cmd'
      )
    } |
    Sort-Object { [version]($_.Name -replace '^([0-9.]+).*$', '$1') } -ErrorAction SilentlyContinue |
    Select-Object -Last 1
  return $candidate.FullName
}

$ndk = Find-Ndk
if (-not $ndk) {
  throw 'Android NDK not found. Set ANDROID_NDK_ROOT/HOME or install an NDK under %LOCALAPPDATA%\Android\Sdk\ndk.'
}
$linker = Join-Path $ndk 'toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android35-clang.cmd'
if (-not (Test-Path -LiteralPath $linker)) { throw "Android NDK linker not found: $linker" }
Write-Host "Using NDK: $ndk"
$env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER = $linker
Push-Location $core
try {
  cargo build --release --target aarch64-linux-android
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $asset) | Out-Null
  Copy-Item -LiteralPath (Join-Path $core 'target\aarch64-linux-android\release\hyperusbd') -Destination $asset -Force
} finally {
  Pop-Location
}
