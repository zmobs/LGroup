param(
  [ValidateSet('unit', 'visual')]
  [string]$Suite = 'unit',
  [string]$ReportDir = '',
  [string]$ServerUrl = $env:DOBUILDER_SERVER_URL,
  [string]$Token = $env:ARTIFACT_TOKEN,
  [string]$AppId = 'lgroup-desktop',
  [string]$Platform = 'windows'
)

$ErrorActionPreference = 'Stop'

if (-not $ServerUrl -or -not $Token) {
  Write-Host '跳过测试报告上传：未配置 DOBUILDER_SERVER_URL 或 ARTIFACT_TOKEN'
  exit 0
}

$desktopRoot = Split-Path -Parent $PSScriptRoot
if (-not $ReportDir) {
  $ReportDir = Join-Path $desktopRoot 'build\test_reports'
}

$pubspec = Join-Path $desktopRoot 'pubspec.yaml'
$versionText = ''
if (Test-Path -LiteralPath $pubspec) {
  $match = Select-String -Path $pubspec -Pattern '^version:\s*([^\s#]+)' | Select-Object -First 1
  if ($match) {
    $versionText = $match.Matches[0].Groups[1].Value.Trim()
  }
}
$version = $versionText
$build = ''
if ($versionText -match '^(.+)\+([^.]+)$') {
  $version = $Matches[1]
  $build = $Matches[2]
}
if (-not $version) {
  Write-Warning '无法从 pubspec.yaml 读取版本号，跳过测试报告上传'
  exit 0
}

$gitSha = if ($env:GITHUB_SHA) { $env:GITHUB_SHA.Trim() } else {
  (git -C $desktopRoot rev-parse HEAD 2>$null | Select-Object -First 1)
}
if (-not $gitSha) {
  $gitSha = 'local'
}
$runId = if ($env:GITHUB_RUN_ID) { $env:GITHUB_RUN_ID.Trim() } else { 'local' }
$runUrl = ''
if ($env:GITHUB_SERVER_URL -and $env:GITHUB_REPOSITORY -and $env:GITHUB_RUN_ID) {
  $runUrl = "$($env:GITHUB_SERVER_URL)/$($env:GITHUB_REPOSITORY)/actions/runs/$($env:GITHUB_RUN_ID)"
}
$commitMessage = ''
try {
  $commitMessage = (git -C $desktopRoot log -1 --pretty=%s 2>$null | Select-Object -First 1)
  if (-not $commitMessage) {
    $commitMessage = ''
  }
} catch {
  $commitMessage = ''
}
if ($commitMessage.Length -gt 500) {
  $commitMessage = $commitMessage.Substring(0, 500)
}

$summary = $null
$junitXml = ''
$html = ''
$generatedAt = (Get-Date).ToUniversalTime().ToString('o')

function Read-TextOrEmpty([string]$Path) {
  if (Test-Path -LiteralPath $Path) {
    return [System.IO.File]::ReadAllText($Path)
  }
  return ''
}

if ($Suite -eq 'unit') {
  $summaryPath = Join-Path $ReportDir 'summary.json'
  if (-not (Test-Path -LiteralPath $summaryPath)) {
    Write-Host "跳过测试报告上传：缺少 $summaryPath"
    exit 0
  }
  $summary = Get-Content -LiteralPath $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
  $junitXml = Read-TextOrEmpty (Join-Path $ReportDir 'junit.xml')
  $html = Read-TextOrEmpty (Join-Path $ReportDir 'index.html')
} else {
  $visualPath = Join-Path $ReportDir 'visual_smoke.json'
  if (-not (Test-Path -LiteralPath $visualPath)) {
    Write-Host "跳过视觉冒烟报告上传：缺少 $visualPath"
    exit 0
  }
  $parsed = Get-Content -LiteralPath $visualPath -Raw -Encoding UTF8 | ConvertFrom-Json
  $entries = @($parsed)
  $passed = 0
  $failed = 0
  $skipped = 0
  $failedCases = @()
  foreach ($entry in $entries) {
    if ($entry.skipped -eq $true) {
      $skipped++
      continue
    }
    if ($entry.matched -eq $true) {
      $passed++
      continue
    }
    $failed++
    $message = [string]$entry.reason
    if ($null -ne $entry.diffPixels) {
      $message = "$message diffPixels=$($entry.diffPixels)"
    }
    $failedCases += [ordered]@{
      suite   = 'visual'
      name    = [string]$entry.region
      status  = 'failure'
      message = $message.Trim()
    }
  }
  $summary = [ordered]@{
    success      = ($failed -eq 0)
    total        = $entries.Count
    passed       = $passed
    failed       = $failed
    errors       = 0
    skipped      = $skipped
    durationMs   = 0
    generatedAt  = $generatedAt
    warnings     = @()
    failedCases  = $failedCases
    screenshots  = @()
  }
}

$payload = [ordered]@{
  appId         = $AppId
  platform      = $Platform
  version       = $version
  build         = $build
  gitSha        = $gitSha
  workflowRunId = $runId
  runUrl        = $runUrl
  suite         = $Suite
  commitMessage = $commitMessage
  generatedAt   = $generatedAt
  summary       = $summary
}
if ($junitXml) {
  $payload['junitXml'] = $junitXml
}
if ($html) {
  $payload['html'] = $html
}

$base = $ServerUrl.TrimEnd('/')
$json = $payload | ConvertTo-Json -Depth 24 -Compress
try {
  $response = Invoke-RestMethod -Method Post `
    -Uri "$base/api/test-reports/upload" `
    -Headers @{ Authorization = "Bearer $Token" } `
    -ContentType 'application/json; charset=utf-8' `
    -Body ([System.Text.Encoding]::UTF8.GetBytes($json)) `
    -TimeoutSec 30
  $id = if ($response.report) { $response.report.id } else { '' }
  Write-Host "测试报告已上传：version=$version build=$build suite=$Suite id=$id"
} catch {
  Write-Warning "测试报告上传失败（不阻塞构建）：$($_.Exception.Message)"
}
exit 0
