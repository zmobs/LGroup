# Build adminctl (LGroup admin CLI) as a single executable.
#
# Usage:
#   powershell -NoProfile -File scripts/build_admin_cli.ps1
#   powershell -NoProfile -File scripts/build_admin_cli.ps1 -Output dist\adminctl\adminctl.exe
#
# macOS/Linux equivalent:
#   dart compile exe ../core/admin_cli/bin/adminctl.dart
param(
    [string]$Output = '',
    [switch]$SkipPubGet
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$package = Join-Path $root '../core/admin_cli'
if (-not $Output) {
    $Output = Join-Path $root 'dist/adminctl/adminctl.exe'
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
    dart compile exe bin/adminctl.dart -o $Output
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}

Write-Host "Built: $Output"
Write-Host 'Try:'
Write-Host ('  "{0}" status' -f $Output)
Write-Host ('  "{0}" keys' -f $Output)
