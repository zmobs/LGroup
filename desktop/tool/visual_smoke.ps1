param(
  [ValidateSet('all', 'left', 'right')]
  [string]$Region = 'all',
  [string]$BaselineDir = (Join-Path $PSScriptRoot '..\test\visual_baselines'),
  [string]$OutDir = (Join-Path $PSScriptRoot '..\build\visual_smoke'),
  [double]$Tolerance = 0.002,
  [switch]$UpdateBaseline,
  [string]$Lgctl = (Join-Path $PSScriptRoot '..\dist\lgctl\lgctl.exe')
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Lgctl)) {
  Write-Error "lgctl not found: $Lgctl"
  exit 2
}
New-Item -ItemType Directory -Path $BaselineDir -Force | Out-Null
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$baseline = Join-Path $BaselineDir "$Region.png"
$actual = Join-Path $OutDir "$Region.png"
$diff = Join-Path $OutDir "$Region-diff.png"

if ($UpdateBaseline) {
  $raw = & $Lgctl debug screenshot --region $Region --path $actual --json
  if ($LASTEXITCODE -ne 0) { Write-Error "screenshot failed: $raw"; exit 1 }
  $envelope = $raw | ConvertFrom-Json
  if (-not $envelope.ok) { Write-Error "screenshot failed: $raw"; exit 1 }
  Copy-Item -LiteralPath $actual -Destination $baseline -Force
  Write-Output "baseline updated: $baseline"
  exit 0
}

if (-not (Test-Path -LiteralPath $baseline)) {
  Write-Error "baseline missing: $baseline (run with -UpdateBaseline first while the target UI is on screen)"
  exit 3
}

$raw = & $Lgctl debug screenshot --region $Region --path $actual --baseline $baseline --diffPath $diff --tolerance $Tolerance --json
if ($LASTEXITCODE -ne 0) { Write-Error "screenshot compare failed: $raw"; exit 1 }
$envelope = $raw | ConvertFrom-Json
if (-not $envelope.ok) {
  Write-Error "screenshot compare failed: $($envelope.error.message)"
  exit 1
}
$data = $envelope.data
if ($data.matched) {
  Write-Output "PASS region=$Region diffPixels=$($data.diffPixels) diffRatio=$($data.diffRatio)"
  exit 0
}
Write-Output "FAIL region=$Region reason=$($data.reason) diffPath=$($data.diffPath)"
exit 1
