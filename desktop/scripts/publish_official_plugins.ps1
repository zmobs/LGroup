param(
    [string[]]$Plugin = @(
        'com.dobuilder.startup',
        'com.dobuilder.keyboard_music',
        'com.dobuilder.cleaner',
        'com.dobuilder.hosts',
        'com.dobuilder.sqlite_editor'
    ),
    [string]$Server = $env:DOBUILDER_SERVER_URL,
    [switch]$PackOnly
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $root 'dist\pluginctl\pluginctl.exe'
$artifacts = Join-Path $root 'dist\plugin-artifacts'

if (-not (Test-Path -LiteralPath $cli)) {
    & (Join-Path $root 'scripts\build_plugin_cli.ps1')
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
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

foreach ($id in $Plugin) {
    $directory = Join-Path $root "plugins\official\$id"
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
