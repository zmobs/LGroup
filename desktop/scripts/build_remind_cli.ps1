# 把 remind CLI 编译成单文件，方便外部应用直接调用，不用装 Dart SDK。
#
# 用法:
#   powershell -NoProfile -File scripts/build_remind_cli.ps1
#   powershell -NoProfile -File scripts/build_remind_cli.ps1 -Output dist\remind\remind.exe
#
# 产物默认在 dist\remind\remind.exe；同一份源码也能在 macOS/Linux 上
# `dart compile exe ../core/reminder_core/bin/remind.dart` 出对应平台的二进制。
param(
    [string]$Output = '',
    [switch]$SkipPubGet
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$package = Join-Path $root '../core/reminder_core'
if (-not $Output) {
    $Output = Join-Path $root 'dist/remind/remind.exe'
}

$outputDir = Split-Path -Parent $Output
if (-not (Test-Path $outputDir)) {
    New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
}

Push-Location $package
try {
    if (-not $SkipPubGet) {
        dart pub get
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }
    dart compile exe bin/remind.dart -o $Output
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}
finally {
    Pop-Location
}

Write-Host "已生成：$Output"
Write-Host '试试：'
Write-Host ('  "{0}" dirs' -f $Output)
Write-Host ('  "{0}" add --title "构建失败 #57" --url https://github.com/x --severity error --json' -f $Output)
