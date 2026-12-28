param(
  [string]$TestFile = 'test/ui_golden_test.dart'
)

$ErrorActionPreference = 'Stop'
$desktop = Join-Path $PSScriptRoot '..'
Push-Location $desktop
try {
  flutter test $TestFile --update-goldens
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
  Pop-Location
}
