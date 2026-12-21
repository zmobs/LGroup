# 把同版本 worker 产物打进主终端 Windows 发布目录的 worker/windows/。
#
# 用法（先 flutter build windows --release）：
#   powershell -NoProfile -File scripts/package_worker_windows.ps1 `
#     -Target build/windows/x64/runner/Release
#
# 可选：
#   -WorkerSource DIR  指定已构建的 worker 目录（默认按 worker_release.json）
#   -Build             产物不存在时调用 worker 的 build_agent_windows.ps1
#   -Version LABEL     写进 manifest 的构建标签（默认 0.1.0+<shortsha>）
#   -AllowDirty        允许 worker 工作区有未提交改动（仅本地调试）
#   -Verify            只校验目标目录里已有的 manifest 与文件哈希
#
# 产物布局：<Target>/worker/windows/{三件套, manifest.json}
param(
    [Parameter(Mandatory = $true)]
    [string]$Target,
    [string]$WorkerSource = '',
    [switch]$Build,
    [string]$Version = '',
    [switch]$AllowDirty,
    [switch]$Verify
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
$lockPath = Join-Path $PSScriptRoot 'worker_release.json'
if (-not (Test-Path -LiteralPath $lockPath)) {
    throw "missing worker_release.json: $lockPath"
}
$lock = Get-Content -LiteralPath $lockPath -Raw | ConvertFrom-Json
# worker 仓可能在不同位置：环境变量 > 工作区兄弟目录 > 旧的仓内目录布局。
$workerCandidates = @()
if ($env:DOBUILDER_WORKER_DIR) { $workerCandidates += $env:DOBUILDER_WORKER_DIR }
$workerCandidates += (Join-Path (Split-Path (Split-Path $repoRoot -Parent) -Parent) 'lg-agent-worker')
$workerCandidates += (Join-Path $repoRoot ([string]$lock.repo))
$workerRepo = $workerCandidates |
    Where-Object { Test-Path -LiteralPath (Join-Path $_ 'agent') } |
    Select-Object -First 1
if (-not $workerRepo) {
    $workerRepo = $workerCandidates[0]
    Write-Warning "worker 仓不存在：$workerRepo（只用 -WorkerSource 或 -Verify）"
}
$targetRoot = if ([System.IO.Path]::IsPathRooted($Target)) {
    $Target
} else {
    Join-Path $repoRoot $Target
}
$targetDir = Join-Path $targetRoot ([string]$lock.windows.target)
$manifestPath = Join-Path $targetDir 'manifest.json'
$files = @($lock.windows.files)

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-Package([string]$Dir, [string[]]$Names) {
    $manifestFile = Join-Path $Dir 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestFile)) {
        throw "missing worker manifest: $manifestFile"
    }
    $manifest = Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json
    if ([string]$manifest.platform -ne 'windows') {
        throw "manifest.platform is not windows: $($manifest.platform)"
    }
    if ([string]$manifest.protocol -ne [string]$lock.protocol) {
        throw "worker control protocol mismatch: $($manifest.protocol) != $($lock.protocol)"
    }
    foreach ($name in $Names) {
        $file = Join-Path $Dir $name
        if (-not (Test-Path -LiteralPath $file)) {
            throw "missing worker file: $file"
        }
        $property = $manifest.files.PSObject.Properties[$name]
        $expected = if ($null -eq $property) { '' } else { [string]$property.Value }
        if ([string]::IsNullOrWhiteSpace($expected)) {
            throw "manifest has no hash for $name"
        }
        $actual = Get-Sha256 $file
        if ($actual -ne $expected.ToLowerInvariant()) {
            throw "worker file hash mismatch: $name"
        }
    }
    Write-Host "worker verified: $Dir (commit=$($manifest.workerCommit), version=$($manifest.version))"
}

if ($Verify) {
    Test-Package $targetDir $files
    return
}

if (-not $WorkerSource) {
    $WorkerSource = Join-Path $workerRepo ([string]$lock.windows.source)
}
if (-not (Test-Path -LiteralPath $WorkerSource)) {
    if ($Build) {
        $buildScript = Join-Path $workerRepo 'tool/build_agent_windows.ps1'
        if (-not (Test-Path -LiteralPath $buildScript)) {
            throw "worker build script not found: $buildScript"
        }
        Write-Host "building worker: $buildScript"
        & $buildScript
        if ($LASTEXITCODE -ne 0) {
            throw "worker build failed: $LASTEXITCODE"
        }
    } else {
        throw "worker artifacts not found: $WorkerSource (build first or pass -Build)"
    }
}

# 版本锁定：默认要求 worker 工作区干净且 commit 与 lock 一致；本地调试可 -AllowDirty。
$actualCommit = ''
try {
    $actualCommit = (git -C $workerRepo rev-parse HEAD 2>$null).Trim()
} catch {
    Write-Warning "read worker commit failed: $($_.Exception.Message)"
}
$dirty = $false
try {
    $dirty = ((git -C $workerRepo status --porcelain 2>$null) -join '').Trim().Length -gt 0
} catch {
    # 不是 git 仓库时只依赖文件哈希。
}
if ($actualCommit -and $actualCommit -ne [string]$lock.commit) {
    $message = "worker commit mismatch: $actualCommit != $($lock.commit)"
    if (-not $AllowDirty) { throw $message }
    Write-Warning $message
}
if ($dirty -and -not $AllowDirty) {
    throw "worker 工作区有未提交改动；提交后更新 worker_release.json，或本地调试加 -AllowDirty"
}

foreach ($name in $files) {
    $source = Join-Path $WorkerSource $name
    if (-not (Test-Path -LiteralPath $source)) {
        throw "worker artifact missing ${name}: $source"
    }
}

New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
$hashes = [ordered]@{}
foreach ($name in $files) {
    $source = Join-Path $WorkerSource $name
    Copy-Item -LiteralPath $source -Destination (Join-Path $targetDir $name) -Force
    $hashes[$name] = Get-Sha256 (Join-Path $targetDir $name)
}

$shortSha = if ($actualCommit.Length -ge 7) { $actualCommit.Substring(0, 7) } else { $actualCommit }
if (-not $Version) {
    $Version = "0.1.0+$shortSha"
}
$manifest = [ordered]@{
    platform       = 'windows'
    protocol       = [string]$lock.protocol
    workerCommit   = if ($actualCommit) { $actualCommit } else { [string]$lock.commit }
    version        = $Version
    files          = $hashes
    packagedAt     = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}
$json = $manifest | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($manifestPath, $json, (New-Object System.Text.UTF8Encoding($false)))

$exe = Get-ChildItem -LiteralPath $targetRoot -Filter '*.exe' -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -ne 'dobuilder-agent.exe' -and $_.Name -ne 'dobuilder-runtime.exe' } |
    Select-Object -First 1
if ($null -eq $exe) {
    Write-Warning "no primary exe in target: $targetRoot (point -Target at Release)"
} else {
    Write-Host "primary executable: $($exe.FullName)"
}

Test-Package $targetDir $files
Write-Host "written: $manifestPath"
