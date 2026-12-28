# Build the LGroup Hub daemon bundle (bin + lib layout, preserving native asset paths).
#
# Usage:
#   powershell -NoProfile -File scripts/build_hub_cli.ps1
#   powershell -NoProfile -File scripts/build_hub_cli.ps1 -OutputDir dist\hub
#
# Output defaults to desktop\dist\hub:
#   bin\lgroup-hub.exe
#   lib\sqlite3.dll
# The install script (core/hub_core/deploy/windows/install.ps1) takes this directory.
# Note: sqlite3 3.x ships a build hook, which `dart compile exe` does not support;
# we must use `dart build cli` (which bundles the native sqlite3 library under lib/).
param(
    [string]$OutputDir = '',
    [switch]$SkipPubGet
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$package = Join-Path $root '../core/hub_core'
if (-not $OutputDir) {
    $OutputDir = Join-Path $root 'dist/hub'
}
$tmpBundle = Join-Path $root 'build/hub_cli_bundle'

if (Test-Path $tmpBundle) {
    Remove-Item -Recurse -Force $tmpBundle
}

Push-Location $package
try {
    if (-not $SkipPubGet) {
        dart pub get
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
    dart build cli -o $tmpBundle
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}

$bundle = Join-Path $tmpBundle 'bundle'
$sourceExe = Join-Path $bundle 'bin/lgroup_hub.exe'
if (-not (Test-Path $sourceExe)) {
    throw "Build artifact not found: $sourceExe"
}
if (Test-Path $OutputDir) {
    Remove-Item -Recurse -Force $OutputDir
}
$outBin = Join-Path $OutputDir 'bin'
$outLib = Join-Path $OutputDir 'lib'
New-Item -ItemType Directory -Force -Path $outBin, $outLib | Out-Null
Copy-Item -LiteralPath $sourceExe -Destination (Join-Path $outBin 'lgroup-hub.exe') -Force
$sourceLib = Join-Path $bundle 'lib'
if (Test-Path $sourceLib) {
    Copy-Item -Path (Join-Path $sourceLib '*') -Destination $outLib -Recurse -Force
}

Write-Host "Built: $(Join-Path $outBin 'lgroup-hub.exe')"
Write-Host 'Install example:'
Write-Host "  powershell -NoProfile -File core/hub_core/deploy/windows/install.ps1 -Binary `"$OutputDir`""
