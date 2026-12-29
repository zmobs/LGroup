param(
    # 留空时枚举 -PluginRoot 下所有带 manifest.json 的目录。
    [string[]]$Plugin = @(),
    [string]$PluginRoot = '',
    [string]$Server = $env:DOBUILDER_SERVER_URL,
    [switch]$PackOnly,
    # 脚本 UI 必须在发布前跑一次真实 render；只有明确知道跳过原因时才关掉。
    [switch]$SkipUiRenderCheck,
    # 要求每个插件都有 tests/*.test.mjs（迁移完成前默认不强制）。
    [switch]$RequireTests
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($PluginRoot)) {
    $PluginRoot = Join-Path $root '..\..\lg-plugin'
}
$cli = Join-Path $root 'dist\pluginctl\pluginctl.exe'
$artifacts = Join-Path $root 'dist\plugin-artifacts'

if (-not (Test-Path -LiteralPath (Join-Path $PluginRoot 'README.md'))) {
    throw "Plugin root not found: $PluginRoot（把 lg-plugin 检出到 LGroup 同级目录，或用 -PluginRoot 指定）"
}

if (-not (Test-Path -LiteralPath $cli)) {
    & (Join-Path $root 'scripts\build_plugin_cli.ps1')
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

# 脚本 UI 的 render 校验已经内置在 pluginctl 的 loadPluginPackage 里：
# 每个插件 validate / pack / ship 时真实执行 onLoad + render。这里只负责把
# 显式跳过开关翻译成环境变量，避免调用方各自记一套参数。
if ($SkipUiRenderCheck) {
    $env:DOBUILDER_SKIP_SCRIPT_UI_RENDER = '1'
    Write-Warning '已显式跳过脚本 UI render 校验（DOBUILDER_SKIP_SCRIPT_UI_RENDER=1）'
}
else {
    Remove-Item Env:\DOBUILDER_SKIP_SCRIPT_UI_RENDER -ErrorAction SilentlyContinue
}

# 凭据由 pluginctl 自动解析：管理台本机发布代理（推荐，管理台登录 owner 后自动可用）
# → 本机 pluginctl login 会话 → 应急 ADMIN_TOKEN（服务端需 MARKET_ALLOW_ADMIN_TOKEN=1）。
if (-not $PackOnly -and -not [string]::IsNullOrWhiteSpace($env:DOBUILDER_MARKET_ADMIN_TOKEN)) {
    Write-Warning '正在使用应急 ADMIN_TOKEN：服务端必须设置 MARKET_ALLOW_ADMIN_TOKEN=1 才会接受'
}

if ($Plugin.Count -eq 0) {
    $Plugin = @(
        Get-ChildItem -LiteralPath $PluginRoot -Directory |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.json') } |
            Sort-Object Name |
            ForEach-Object { $_.Name }
    )
}

foreach ($id in $Plugin) {
    $directory = Join-Path $PluginRoot $id
    $manifestPath = Join-Path $directory 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        throw "Plugin directory not found: $directory"
    }
    $manifest = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $version = [string]$manifest.version
    Write-Host "==> $id $version"

    & $cli validate $directory --json
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    $testArgs = @('test', $directory, '--json')
    if ($RequireTests) {
        $testArgs += '--require-tests'
    }
    & $cli @testArgs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    if ($PackOnly) {
        & $cli pack $directory --version $version --out $artifacts --json
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        continue
    }

    $cliArgs = @('ship', $directory, '--version', $version, '--json')
    if (-not [string]::IsNullOrWhiteSpace($Server)) {
        $cliArgs += @('--server', $Server)
    }
    & $cli @cliArgs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    # 发布后从市场重新解析、下载、校验摘要并解包重新校验，确认线上包可安装。
    & $cli smoke $id --version $version --json
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

Write-Host 'Done.'
