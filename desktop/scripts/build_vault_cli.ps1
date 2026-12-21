# Build the vault CLI as a single executable.
#
# Usage:
#   powershell -NoProfile -File scripts/build_vault_cli.ps1
#   powershell -NoProfile -File scripts/build_vault_cli.ps1 -Output dist\vault\vault.exe
#
# The same entry point works on macOS/Linux:
#   dart compile exe ../core/vault_access_core/bin/vault.dart
param(
    [string]$Output = '',
    [switch]$SkipPubGet
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$package = Join-Path $root '../core/vault_access_core'
if (-not $Output) {
    $Output = Join-Path $root 'dist/vault/vault.exe'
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
    dart compile exe bin/vault.dart -o $Output
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}

Write-Host "Built: $Output"
Write-Host 'Try:'
Write-Host ('  "{0}" help' -f $Output)
Write-Host ('  "{0}" status --json' -f $Output)
