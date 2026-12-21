# 把 dobuilder-version 编译成单文件，方便主终端本机直接巡检分身版本。
#
# 用法:
#   powershell -NoProfile -File scripts/build_version_cli.ps1
#   powershell -NoProfile -File scripts/build_version_cli.ps1 -Output dist\version\dobuilder-version.exe
#
# 产物默认在 dist\version\dobuilder-version.exe；同一份源码也能在 macOS/Linux 上
# `dart compile exe ../core/satellite_core/bin/dobuilder_version.dart` 出对应平台的二进制。
param(
    [string]$Output = '',
    [switch]$SkipPubGet
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$package = Join-Path $root '../core/satellite_core'
if (-not $Output) {
    $Output = Join-Path $root 'dist/version/dobuilder-version.exe'
}

$outputDir = Split-Path -Parent $Output
if (-not (Test-Path $outputDir)) {
    New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
}

Push-Location $package
try {
    if (-not $SkipPubGet) {
        dart pub get
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
    dart compile exe bin/dobuilder_version.dart -o $Output
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}

Write-Host "已生成：$Output"
Write-Host '试试：'
Write-Host ('  "{0}" check' -f $Output)
Write-Host ('  "{0}" check --json' -f $Output)
