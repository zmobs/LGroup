param(
    # 留空时枚举 -PluginRoot 下所有带 manifest.json 的目录。
    [string[]]$Plugin = @(),
    [string]$PluginRoot = '',
    [string]$Server = $env:DOBUILDER_SERVER_URL,
    [switch]$PackOnly,
    # 脚本 UI 必须在发布前跑一次真实 render；只有明确知道跳过原因时才关掉。
    [switch]$SkipUiRenderCheck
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

# 脚本 UI（uiKind=script）只校验 manifest + main.js 存在是不够的：真正的
# 组件树要跑过 onLoad + render 才能发现非法 token / 越界数值。这里在发布前
# 用与客户端同一套协议校验器跑一遍，任意插件失败就终止发布。
if (-not $SkipUiRenderCheck) {
    if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
        throw '脚本 UI render 校验需要 Flutter；没有 Flutter 时用 -SkipUiRenderCheck 显式跳过'
    }
    $env:DOBUILDER_PLUGIN_SOURCE_ROOT = (Resolve-Path -LiteralPath $PluginRoot).Path
    $env:DOBUILDER_SCRIPT_UI_RENDER_REQUIRED = '1'
    Write-Host '==> 脚本 UI render 校验'
    Push-Location $root
    try {
        flutter test test/plugin_script_ui_render_test.dart
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
    finally {
        Pop-Location
    }
}

$token = $env:DOBUILDER_MARKET_ADMIN_TOKEN
if ($null -eq $token) { $token = '' }
$token = $token.Trim()
if (-not $PackOnly -and [string]::IsNullOrWhiteSpace($token)) {
    $tokenFile = Join-Path $env:USERPROFILE '.config\dobuilder\market_token'
    if (Test-Path -LiteralPath $tokenFile) {
        $token = (Get-Content -LiteralPath $tokenFile -Raw).Trim()
    }
}
if (-not $PackOnly -and [string]::IsNullOrWhiteSpace($token)) {
    throw "Missing market admin token: set DOBUILDER_MARKET_ADMIN_TOKEN or write $env:USERPROFILE\.config\dobuilder\market_token"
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

    if ($PackOnly) {
        & $cli pack $directory --version $version --out $artifacts --json
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        continue
    }

    $env:DOBUILDER_MARKET_ADMIN_TOKEN = $token
    $cliArgs = @('ship', $directory, '--version', $version, '--json')
    if (-not [string]::IsNullOrWhiteSpace($Server)) {
        $cliArgs += @('--server', $Server)
    }
    & $cli @cliArgs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

Write-Host 'Done.'
