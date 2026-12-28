param(
  [ValidateSet('all', 'left', 'right')]
  [string]$Region = 'all',
  [string]$Rect = '',
  [string]$BaselineDir = (Join-Path $PSScriptRoot '..\test\visual_baselines'),
  [string]$OutDir = (Join-Path $PSScriptRoot '..\build\visual_smoke'),
  [double]$Tolerance = 0.002,
  [switch]$UpdateBaseline,
  [string]$Lgctl = (Join-Path $PSScriptRoot '..\dist\lgctl\lgctl.exe'),
  [switch]$Launch,
  [string]$AppPath = '',
  [string]$DataDir = '',
  [switch]$KeepRunning,
  [string]$JsonPath = '',
  [string]$ReportDir = '',
  [switch]$AllowMissingBaseline,
  [int]$ReadyTimeoutSeconds = 60,
  [int]$SettleSeconds = 3
)

$ErrorActionPreference = 'Stop'

function Resolve-FullPath([string]$Path) {
  if ([System.IO.Path]::IsPathRooted($Path)) {
    return [System.IO.Path]::GetFullPath($Path)
  }
  return [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $Path))
}

function Write-JsonFile([string]$Path, [object]$Value) {
  if (-not $Path) { return }
  $parent = Split-Path -Parent $Path
  if ($parent -and -not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
  }
  $json = ConvertTo-Json -InputObject $Value -Depth 8
  [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-LgctlJson([string[]]$Arguments, [int]$Attempts = 3) {
  $lastText = ''
  for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
    $raw = & $Lgctl @Arguments 2>$null
    $code = $LASTEXITCODE
    $text = ($raw -join "`n")
    $lastText = $text
    if ($code -eq 0) {
      try {
        $envelope = $text | ConvertFrom-Json
        if ($envelope.ok) {
          return @{ ok = $true; data = $envelope.data; raw = $text }
        }
      }
      catch {
      }
    }
    if ($attempt -lt $Attempts) {
      Start-Sleep -Seconds 1
    }
  }
  return @{ ok = $false; raw = $lastText }
}

$Lgctl = Resolve-FullPath $Lgctl
if (-not (Test-Path -LiteralPath $Lgctl)) {
  Write-Error "lgctl not found: $Lgctl"
  exit 2
}
if ($Rect -and $Region -ne 'all') {
  Write-Error "Rect can only be used with Region=all"
  exit 64
}
$BaselineDir = Resolve-FullPath $BaselineDir
$OutDir = Resolve-FullPath $OutDir
if ($JsonPath) {
  $JsonPath = Resolve-FullPath $JsonPath
  if (Test-Path -LiteralPath $JsonPath) {
    Remove-Item -LiteralPath $JsonPath -Force -ErrorAction SilentlyContinue
  }
}
if ($ReportDir) {
  $ReportDir = Resolve-FullPath $ReportDir
  $staleSummary = Join-Path $ReportDir 'visual_summary.md'
  if (Test-Path -LiteralPath $staleSummary) {
    Remove-Item -LiteralPath $staleSummary -Force -ErrorAction SilentlyContinue
  }
}

New-Item -ItemType Directory -Path $BaselineDir -Force | Out-Null
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$regionTag = if ($Rect) { 'rect' } else { $Region }
$baseline = Join-Path $BaselineDir "$regionTag.png"
$actual = Join-Path $OutDir "$regionTag.png"
$diff = Join-Path $OutDir "$regionTag-diff.png"
$shotRegionArgs = @('--region', $Region)
if ($Rect) {
  $shotRegionArgs = @('--region', 'all', '--rect', $Rect)
}
$rectValue = if ($Rect) { $Rect } else { $null }
$ctlDataDir = ''
$launchedProcess = $null
$autoDataDir = $false
$entries = @()
$visualSummaryPath = ''
$exitCode = 0

function Stop-LaunchedApp {
  param([object]$Process)
  if ($null -eq $Process) { return }
  try {
    $alive = Get-Process -Id $Process.Id -ErrorAction SilentlyContinue
    if ($alive) {
      & taskkill /PID $Process.Id /T /F 2>$null | Out-Null
      Start-Sleep -Milliseconds 500
      $still = Get-Process -Id $Process.Id -ErrorAction SilentlyContinue
      if ($still) {
        Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
      }
    }
  }
  catch {
  }
}

try {
  if ($Launch) {
    if (-not $AppPath) {
      $AppPath = Join-Path $PSScriptRoot '..\build\windows\x64\runner\Debug\lgroup.exe'
    }
    $AppPath = Resolve-FullPath $AppPath
    if (-not (Test-Path -LiteralPath $AppPath)) {
      Write-Error "app not found: $AppPath (build debug first, e.g. flutter build windows --debug)"
      exit 2
    }
    if (-not $DataDir) {
      $DataDir = Join-Path ([System.IO.Path]::GetTempPath()) ("lgroup_visual_smoke_" + [Guid]::NewGuid().ToString('N'))
      $autoDataDir = $true
    }
    $dataRoot = Resolve-FullPath $DataDir
    $appDataDir = Join-Path $dataRoot 'appdata'
    $ctlDataDir = Join-Path $appDataDir 'DoBuilder\data'
    $endpointFile = Join-Path $ctlDataDir 'ctl\endpoint.json'
    New-Item -ItemType Directory -Path $appDataDir -Force | Out-Null
    if (Test-Path -LiteralPath $endpointFile) {
      Remove-Item -LiteralPath $endpointFile -Force -ErrorAction SilentlyContinue
    }
    $originalAppData = $env:APPDATA
    try {
      $env:APPDATA = $appDataDir
      $launchedProcess = Start-Process -FilePath $AppPath -PassThru
    }
    finally {
      $env:APPDATA = $originalAppData
    }
    $deadline = (Get-Date).AddSeconds($ReadyTimeoutSeconds)
    $ready = $false
    while ((Get-Date) -lt $deadline) {
      if ($launchedProcess.HasExited) { break }
      if (Test-Path -LiteralPath $endpointFile) {
        $statusResult = Invoke-LgctlJson -Arguments @('--data-dir', $ctlDataDir, 'status', '--json') -Attempts 1
        if ($statusResult.ok) {
          $ready = $true
          break
        }
      }
      Start-Sleep -Milliseconds 500
    }
    if (-not $ready) {
      Write-Error "应用未在 $ReadyTimeoutSeconds 秒内就绪（endpoint: $endpointFile）"
      exit 4
    }
    if ($SettleSeconds -gt 0) {
      Start-Sleep -Seconds $SettleSeconds
    }
  }

  $ctlArgs = @()
  if ($ctlDataDir) {
    $ctlArgs = @('--data-dir', $ctlDataDir)
  }

  if ($UpdateBaseline) {
    $result = Invoke-LgctlJson -Arguments ($ctlArgs + @('debug', 'screenshot') + $shotRegionArgs + @('--path', $actual, '--json'))
    if (-not $result.ok) {
      Write-Error "screenshot failed: $($result.raw)"
      exit 1
    }
    Copy-Item -LiteralPath $actual -Destination $baseline -Force
    $entries += @{
      region = $regionTag
      rect = $rectValue
      matched = $null
      skipped = $false
      reason = 'baseline-updated'
      actual = $actual
      baseline = $baseline
      diffPath = $null
      diffPixels = $null
      diffRatio = $null
      capturedAt = (Get-Date).ToUniversalTime().ToString('o')
    }
    Write-Output "baseline updated: $baseline"
  }
  elseif (-not (Test-Path -LiteralPath $baseline)) {
    if ($AllowMissingBaseline) {
      $result = Invoke-LgctlJson -Arguments ($ctlArgs + @('debug', 'screenshot') + $shotRegionArgs + @('--path', $actual, '--json'))
      if (-not $result.ok) {
        Write-Error "screenshot failed: $($result.raw)"
        exit 1
      }
      $entries += @{
        region = $regionTag
        rect = $rectValue
        matched = $null
        skipped = $true
        reason = 'baseline-missing'
        actual = $actual
        baseline = $baseline
        diffPath = $null
        diffPixels = $null
        diffRatio = $null
        capturedAt = (Get-Date).ToUniversalTime().ToString('o')
      }
      Write-Output "SKIP region=$regionTag reason=baseline-missing actual=$actual"
    }
    else {
      Write-Error "baseline missing: $baseline (run with -UpdateBaseline first while the target UI is on screen)"
      exit 3
    }
  }
  else {
    $toleranceText = $Tolerance.ToString([System.Globalization.CultureInfo]::InvariantCulture)
    $result = Invoke-LgctlJson -Arguments ($ctlArgs + @('debug', 'screenshot') + $shotRegionArgs + @('--path', $actual, '--baseline', $baseline, '--diffPath', $diff, '--tolerance', $toleranceText, '--json'))
    if (-not $result.ok) {
      Write-Error "screenshot compare failed: $($result.raw)"
      exit 1
    }
    $data = $result.data
    $shotActual = $actual
    if ($data.PSObject.Properties.Name -contains 'path' -and $data.path) {
      $shotActual = [string]$data.path
    }
    $shotDiff = $null
    if ($data.PSObject.Properties.Name -contains 'diffPath' -and $data.diffPath) {
      $shotDiff = [string]$data.diffPath
    }
    $entries += @{
      region = $regionTag
      rect = $rectValue
      matched = [bool]$data.matched
      skipped = $false
      reason = [string]$data.reason
      actual = $shotActual
      baseline = $baseline
      diffPath = $shotDiff
      diffPixels = $data.diffPixels
      diffRatio = $data.diffRatio
      capturedAt = (Get-Date).ToUniversalTime().ToString('o')
    }
    if ($data.matched) {
      Write-Output "PASS region=$regionTag diffPixels=$($data.diffPixels) diffRatio=$($data.diffRatio)"
    }
    else {
      Write-Output "FAIL region=$regionTag reason=$($data.reason) diffPath=$($data.diffPath)"
      $exitCode = 1
    }
  }
}
finally {
  if (-not $KeepRunning) {
    Stop-LaunchedApp -Process $launchedProcess
    if ($autoDataDir -and $DataDir -and (Test-Path -LiteralPath $DataDir)) {
      for ($i = 0; $i -lt 5; $i++) {
        try {
          Remove-Item -LiteralPath $DataDir -Recurse -Force -ErrorAction Stop
          break
        }
        catch {
          Start-Sleep -Milliseconds 500
        }
      }
    }
  }
}

if ($ReportDir) {
  $visualDir = Join-Path $ReportDir 'screenshots\visual'
  New-Item -ItemType Directory -Path $visualDir -Force | Out-Null
  foreach ($entry in $entries) {
    if ($entry.actual -and (Test-Path -LiteralPath $entry.actual)) {
      Copy-Item -LiteralPath $entry.actual -Destination (Join-Path $visualDir "$($entry.region).png") -Force
    }
    if ($entry.diffPath -and (Test-Path -LiteralPath $entry.diffPath)) {
      Copy-Item -LiteralPath $entry.diffPath -Destination (Join-Path $visualDir "$($entry.region)-diff.png") -Force
    }
  }
  $md = New-Object System.Text.StringBuilder
  [void]$md.AppendLine('## 实机截图冒烟')
  [void]$md.AppendLine('')
  foreach ($entry in $entries) {
    $label = $entry.region
    if ($entry.rect) { $label = "$label (rect $($entry.rect))" }
    $status = '已采集'
    if ($entry.skipped) {
      $status = "跳过（$($entry.reason)）"
    }
    elseif ($entry.matched -eq $true) {
      $status = '匹配'
    }
    elseif ($entry.matched -eq $false) {
      $status = '存在差异'
    }
    $line = "- 区域 ``$label``：$status"
    if ($null -ne $entry.diffPixels) { $line += "，差异像素 $($entry.diffPixels)" }
    if ($null -ne $entry.diffRatio) { $line += "，占比 $([math]::Round([double]$entry.diffRatio * 100, 3))%" }
    if ($entry.reason -and -not $entry.skipped) { $line += "（$($entry.reason)）" }
    [void]$md.AppendLine($line)
  }
  $visualSummaryPath = Join-Path $ReportDir 'visual_summary.md'
  [System.IO.File]::WriteAllText($visualSummaryPath, $md.ToString(), (New-Object System.Text.UTF8Encoding($false)))
}

if ($JsonPath) {
  Write-JsonFile $JsonPath -Value @($entries)
}

exit $exitCode
