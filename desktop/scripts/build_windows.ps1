# Build the primary Windows app and bundle the pinned worker artifacts.
#
# Usage:
#   powershell -NoProfile -File scripts/build_windows.ps1
#
# Options:
#   -WorkerSource DIR   use already built worker artifacts
#   -SkipWorkerBuild    do not build worker when artifacts are missing
#
# Output:
#   build/windows/x64/runner/Release/lgroup.exe
#   build/windows/x64/runner/Release/worker/windows/{exe,dll,manifest.json}（有 worker 时）
param(
    [string]$WorkerSource = '',
    [switch]$SkipWorkerBuild
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
# 兄弟目录优先，其次环境变量覆盖（CI 里 worker 可能检出在别处）。
$workerRepo = if ($env:DOBUILDER_WORKER_DIR) {
    $env:DOBUILDER_WORKER_DIR
} else {
    Join-Path (Split-Path (Split-Path $repoRoot -Parent) -Parent) 'lg-agent-worker'
}

Push-Location $repoRoot
try {
    # 仓库搬过目录后 CMakeCache 里的绝对路径会失效，先自检清理，否则 cmake 直接报错。
    $cache = Join-Path $repoRoot 'build/windows/x64/CMakeCache.txt'
    if (Test-Path -LiteralPath $cache) {
        $fwd = $repoRoot.Replace('\', '/')
        if (-not (Select-String -LiteralPath $cache -SimpleMatch $fwd -Quiet)) {
            Write-Host 'Stale CMake cache from another path, cleaning build/windows/x64'
            Remove-Item -LiteralPath (Join-Path $repoRoot 'build/windows/x64') -Recurse -Force
        }
    }

    # 原生插件安装需要客户端内置市场公钥；公钥不敏感，通过环境变量注入，
    # 默认值留空（此时原生插件无法安装，纯声明式 / QuickJS 插件不受影响）。
    if (-not $env:DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY) {
        $keyFile = Join-Path $env:USERPROFILE '.config/dobuilder/plugin_public_key'
        if (Test-Path -LiteralPath $keyFile) {
            $env:DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY =
                (Get-Content -LiteralPath $keyFile -Raw).Trim()
        }
    }
    $defines = @()
    foreach ($name in @(
        'DOBUILDER_PLUGIN_MARKET_PUBLIC_KEY',
        'DOBUILDER_PLUGIN_MARKET_KEY_FINGERPRINTS'
    )) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $defines += "--dart-define=$name=$($value.Trim())"
        }
    }

    Write-Host 'flutter build windows --release'
    & flutter build windows --release @defines
    if ($LASTEXITCODE -ne 0) {
        throw "flutter build windows failed: $LASTEXITCODE"
    }

    if (-not $WorkerSource) {
        $WorkerSource = Join-Path $workerRepo 'dist/windows'
    }
    if (-not (Test-Path -LiteralPath $WorkerSource)) {
        if ($SkipWorkerBuild) {
            Write-Warning "worker artifacts not found: $WorkerSource；跳过 worker 打包（产物不含分身）"
            $WorkerSource = ''
        }
        else {
            $buildScript = Join-Path $workerRepo 'tool/build_agent_windows.ps1'
            if (-not (Test-Path -LiteralPath $buildScript)) {
                throw "worker build script not found: $buildScript"
            }
            Write-Host "building worker: $buildScript"
            & $buildScript
            if ($LASTEXITCODE -ne 0) {
                throw "worker build failed: $LASTEXITCODE"
            }
            $WorkerSource = Join-Path $workerRepo 'dist/windows'
        }
    }

    $release = Join-Path $repoRoot 'build/windows/x64/runner/Release'
    if ($WorkerSource) {
        & (Join-Path $PSScriptRoot 'package_worker_windows.ps1') `
            -Target $release `
            -WorkerSource $WorkerSource
        if ($LASTEXITCODE -ne 0) {
            throw "package worker failed: $LASTEXITCODE"
        }
    }
    Write-Host "release ready: $release"
}
finally {
    Pop-Location
}
