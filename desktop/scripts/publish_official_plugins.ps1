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

# 日常发布用本机 owner 登录态：先跑一次
#   pluginctl login --email <owner 邮箱>
# 部署级 ADMIN_TOKEN 只作为服务端显式开启的应急通道（MARKET_ALLOW_ADMIN_TOKEN=1）。
$sessionFile = Join-Path $env:USERPROFILE '.config\dobuilder\market_session.json'
$hasEmergencyToken = -not [string]::IsNullOrWhiteSpace($env:DOBUILDER_MARKET_ADMIN_TOKEN)
if (-not $PackOnly -and -not (Test-Path -LiteralPath $sessionFile) -and -not $hasEmergencyToken) {
    throw "未登录插件市场：先运行 pluginctl login --email <owner 邮箱>（owner 账号 + 认证器验证码）"
}
if (-not $PackOnly -and $hasEmergencyToken) {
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
}

Write-Host 'Done.'
