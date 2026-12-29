param(
  [string]$CefRoot = '',
  [string]$BuildDir = '',
  [string]$Configuration = 'Release',
  [string]$CMake = '',
  [string]$InstallDir = '',
  [switch]$Download
)

$ErrorActionPreference = 'Stop'

$desktopRoot = Split-Path -Parent $PSScriptRoot
$nativeDir = Join-Path $desktopRoot 'native\cef_host'
if (-not (Test-Path -LiteralPath (Join-Path $nativeDir 'CMakeLists.txt'))) {
  throw "Cannot locate native cef_host project from $nativeDir"
}

if ([string]::IsNullOrWhiteSpace($BuildDir)) {
  $BuildDir = Join-Path $env:LOCALAPPDATA 'Temp\deveco\cef-host-build'
}

$cefVersion = '158.0.3'
$cefUrl = 'https://cef-builds.spotifycdn.com/cef_binary_158.0.3%2Bg8c29be2%2Bchromium-158.0.8127.18_windows64_minimal.tar.bz2'
$cefSha256 = 'a5659888cca36e3b7fde841c05c67f923065c3bb2d62609ba379c7f79986a02b'
$cefUnpackRoot = 'cef_binary_158.0.3+g8c29be2+chromium-158.0.8127.18_windows64_minimal'

if ($Download) {
  $workDir = Join-Path $env:LOCALAPPDATA 'Temp\deveco\cef-sdk'
  New-Item -ItemType Directory -Force -Path $workDir | Out-Null
  $archive = Join-Path $workDir 'cef_win64_minimal.tar.bz2'
  if (-not (Test-Path -LiteralPath $archive) -or (Get-Item -LiteralPath $archive).Length -eq 0) {
    Write-Host "Downloading CEF $cefVersion runtime..."
    & curl.exe -L --fail --retry 5 -o $archive $cefUrl
    if ($LASTEXITCODE -ne 0) { throw "Download failed ($LASTEXITCODE)" }
  }
  $hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($hash -ne $cefSha256) {
    throw "SHA256 mismatch: expected $cefSha256, got $hash"
  }
  $extractDir = Join-Path $workDir 'extract'
  $expectedRoot = Join-Path $extractDir $cefUnpackRoot
  if (-not (Test-Path -LiteralPath (Join-Path $expectedRoot 'include'))) {
    New-Item -ItemType Directory -Force -Path $extractDir | Out-Null
    Write-Host "Extracting to $extractDir"
    & tar.exe -xjf $archive -C $extractDir
    if ($LASTEXITCODE -ne 0) { throw "Extract failed ($LASTEXITCODE)" }
  }
  $CefRoot = $expectedRoot
}

if ([string]::IsNullOrWhiteSpace($CefRoot)) {
  if ($env:CEF_ROOT) {
    $CefRoot = $env:CEF_ROOT
  } else {
    $defaultRoot = Join-Path $env:LOCALAPPDATA "Temp\deveco\cef-sdk\extract\$cefUnpackRoot"
    if (Test-Path -LiteralPath (Join-Path $defaultRoot 'include')) {
      $CefRoot = $defaultRoot
    }
  }
}
if ([string]::IsNullOrWhiteSpace($CefRoot) -or -not (Test-Path -LiteralPath (Join-Path $CefRoot 'include'))) {
  throw "CEF_ROOT not found. Pass -CefRoot <extracted CEF 158.0.3 dir> or -Download."
}
$CefRoot = (Resolve-Path -LiteralPath $CefRoot).Path
Write-Host "CEF_ROOT: $CefRoot"

if ([string]::IsNullOrWhiteSpace($CMake)) {
  $candidates = @()
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (Test-Path -LiteralPath $vswhere) {
    $vsPath = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -property installationPath
    if ($vsPath) {
      $candidates += (Join-Path $vsPath 'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe')
    }
  }
  $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe')
  $candidates += (Join-Path $env:ProgramFiles 'Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe')
  foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) {
      $CMake = $candidate
      break
    }
  }
  if ([string]::IsNullOrWhiteSpace($CMake)) {
    $cmd = Get-Command cmake.exe -ErrorAction SilentlyContinue
    if ($cmd) { $CMake = $cmd.Source }
  }
}
if ([string]::IsNullOrWhiteSpace($CMake) -or -not (Test-Path -LiteralPath $CMake)) {
  throw 'cmake.exe not found. Pass -CMake <path>.'
}

Write-Host "Configuring $nativeDir"
& $CMake -S $nativeDir -B $BuildDir -G 'Visual Studio 17 2022' -A x64 "-DCEF_ROOT=$CefRoot"
if ($LASTEXITCODE -ne 0) { throw "CMake configure failed ($LASTEXITCODE)" }

Write-Host "Building lgroup_cef_host ($Configuration)"
& $CMake --build $BuildDir --config $Configuration --target lgroup_cef_host
if ($LASTEXITCODE -ne 0) { throw "CMake build failed ($LASTEXITCODE)" }

$hostExe = Join-Path $CefRoot "$Configuration\lgroup_cef_host.exe"
if (-not (Test-Path -LiteralPath $hostExe)) {
  throw "Host executable not found: $hostExe"
}
Write-Host "Built: $hostExe"

if (-not [string]::IsNullOrWhiteSpace($InstallDir)) {
  $targetRelease = Join-Path $InstallDir 'Release'
  if (-not (Test-Path -LiteralPath $targetRelease)) {
    throw "InstallDir has no Release directory: $InstallDir"
  }
  $target = Join-Path $targetRelease 'lgroup_cef_host.exe'
  Copy-Item -LiteralPath $hostExe -Destination $target -Force
  Write-Host "Installed to component: $target"
  Write-Host 'Note: keep <InstallDir>\Resources next to it; the host copies resources beside itself on first launch.'
}

Write-Host ''
Write-Host 'Done: CEF host built.'
