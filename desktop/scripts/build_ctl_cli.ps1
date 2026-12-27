# Build lgctl (LGroup primary CLI) as a single executable.
param(
    [string]$Output = '',
    [switch]$SkipPubGet
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$package = Join-Path $root '../core/ctl_core'
if (-not $Output) {
    $Output = Join-Path $root 'dist/lgctl/lgctl.exe'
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
    dart compile exe bin/lgctl.dart -o $Output
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}
Write-Host "Built: $Output"
Write-Host ('Try: "{0}" status --json' -f $Output)
