param(
  [string[]]$TestPath = @(),
  [string]$Name = '',
  [string]$ReportDir = (Join-Path $PSScriptRoot '..\build\test_reports'),
  [switch]$VisualSmoke,
  [switch]$UpdateVisualBaseline,
  [ValidateSet('all', 'left', 'right')]
  [string]$VisualRegion = 'all',
  [string]$VisualRect = '',
  [string]$VisualBaselineDir = '',
  [string]$AppPath = '',
  [string]$Lgctl = (Join-Path $PSScriptRoot '..\dist\lgctl\lgctl.exe'),
  [switch]$Open,
  [switch]$SkipClean
)

$ErrorActionPreference = 'Stop'

function Resolve-FullPath([string]$Path) {
  if ([System.IO.Path]::IsPathRooted($Path)) {
    return [System.IO.Path]::GetFullPath($Path)
  }
  return [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $Path))
}

$desktopRoot = Split-Path -Parent $PSScriptRoot
$reportDirFull = Resolve-FullPath $ReportDir
$lgctlFull = Resolve-FullPath $Lgctl

Push-Location -LiteralPath $desktopRoot
try {
  if (-not $SkipClean -and (Test-Path -LiteralPath $reportDirFull)) {
    Remove-Item -LiteralPath $reportDirFull -Recurse -Force
  }
  New-Item -ItemType Directory -Path $reportDirFull -Force | Out-Null

  $jsonPath = Join-Path $reportDirFull 'flutter_test.json'
  $testArgs = @('test', '--reporter', 'expanded', '--file-reporter', "json:$jsonPath")
  if ($Name) {
    $testArgs += @('--plain-name', $Name)
  }
  if ($TestPath.Count -gt 0) {
    $testArgs += $TestPath
  }
  Write-Host "Running: flutter $($testArgs -join ' ')"
  & flutter @testArgs
  $testExit = $LASTEXITCODE

  $visualExit = 0
  $visualJson = Join-Path $reportDirFull 'visual_smoke.json'
  if ($VisualSmoke) {
    $smokeArgs = @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass',
      '-File', (Join-Path $PSScriptRoot 'visual_smoke.ps1'),
      '-Region', $VisualRegion,
      '-Lgctl', $lgctlFull,
      '-JsonPath', $visualJson,
      '-ReportDir', $reportDirFull,
      '-Launch'
    )
    if ($VisualRect) {
      $smokeArgs += @('-Rect', $VisualRect)
    }
    if ($VisualBaselineDir) {
      $smokeArgs += @('-BaselineDir', (Resolve-FullPath $VisualBaselineDir))
    }
    if ($AppPath) {
      $smokeArgs += @('-AppPath', (Resolve-FullPath $AppPath))
    }
    if ($UpdateVisualBaseline) {
      $smokeArgs += '-UpdateBaseline'
    }
    Write-Host "Running visual smoke: region=$VisualRegion"
    & powershell @smokeArgs
    $visualExit = $LASTEXITCODE
  }

  $reportExit = 0
  if (Test-Path -LiteralPath $jsonPath) {
    $reportArgs = @(
      'run', 'tool/test_report.dart',
      '--input', $jsonPath,
      '--output', $reportDirFull,
      '--test-root', (Join-Path $desktopRoot 'test')
    )
    if (Test-Path -LiteralPath $visualJson) {
      $reportArgs += @('--visual', $visualJson)
    }
    & dart @reportArgs
    $reportExit = $LASTEXITCODE
  }
  else {
    Write-Error "测试事件日志未生成：$jsonPath（flutter test 可能未启动）"
    $reportExit = 2
  }

  $indexPath = Join-Path $reportDirFull 'index.html'
  if (-not $SkipClean) {
    if (Test-Path -LiteralPath $indexPath) {
      Write-Host "HTML report: $indexPath"
      if ($Open) {
        Invoke-Item -LiteralPath $indexPath
      }
    }
  }

  if ($testExit -ne 0) {
    exit $testExit
  }
  if ($visualExit -ne 0) {
    exit $visualExit
  }
  exit $reportExit
}
finally {
  Pop-Location
}
