# Build logctl（本机日志查询）as a single executable.
#
# Usage:
#   powershell -NoProfile -File scripts/build_log_cli.ps1
#   powershell -NoProfile -File scripts/build_log_cli.ps1 -Output dist\logctl\logctl.exe
#
# macOS/Linux 等价命令：
#   dart compile exe ../core/log_cli/bin/logctl.dart
param(
    [string]$Output = '',
    [switch]$SkipPubGet
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$package = Join-Path $root '../core/log_cli'
if (-not $Output) {
    $Output = Join-Path $root 'dist/logctl/logctl.exe'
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
    dart compile exe bin/logctl.dart -o $Output
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}

Write-Host "Built: $Output"
Write-Host 'Try:'
Write-Host ('  "{0}" status' -f $Output)
Write-Host ('  "{0}" list --source install --since 7d' -f $Output)
