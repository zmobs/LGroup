# Uninstall the per-user Windows LGroup Hub daemon.
#
# Usage:
#   powershell -NoProfile -File core/hub_core/deploy/windows/uninstall.ps1
#   powershell -NoProfile -File core/hub_core/deploy/windows/uninstall.ps1 -Purge
param(
    [string]$DataDir = "",
    [string]$InstallDir = "",
    [string]$TaskName = "LGroupHub",
    [string]$StartupDir = "",
    [switch]$Purge
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($InstallDir)) {
    $InstallDir = Join-Path $env:LOCALAPPDATA "Programs\LGroupHub"
}
if ([string]::IsNullOrWhiteSpace($DataDir)) {
    $DataDir = Join-Path $env:APPDATA "DoBuilder\data"
}
if ([string]::IsNullOrWhiteSpace($StartupDir)) {
    $StartupDir = [Environment]::GetFolderPath("Startup")
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($null -ne $task) {
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch { }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Removed scheduled task: $TaskName"
} else {
    Write-Host "Scheduled task not found: $TaskName"
}

$shortcutPath = Join-Path $StartupDir "$TaskName.lnk"
if (Test-Path -LiteralPath $shortcutPath) {
    Remove-Item -LiteralPath $shortcutPath -Force
    Write-Host "Removed startup shortcut: $shortcutPath"
}

$hubExe = Join-Path $InstallDir "bin\lgroup-hub.exe"
if (Test-Path -LiteralPath $hubExe) {
    & $hubExe shutdown --data-dir $DataDir 2>$null | Out-Null
    Start-Sleep -Milliseconds 800
}
Get-Process -Name "lgroup-hub" -ErrorAction SilentlyContinue |
    Stop-Process -Force -ErrorAction SilentlyContinue

if (Test-Path -LiteralPath $InstallDir) {
    Remove-Item -LiteralPath $InstallDir -Recurse -Force
    Write-Host "Removed $InstallDir"
}

if ($Purge) {
    # Only remove the Hub subdirectory; desktop app data (diary, do_builder.db, ...) stays untouched.
    $hubData = Join-Path $DataDir "hub"
    if (Test-Path -LiteralPath $hubData) {
        Remove-Item -LiteralPath $hubData -Recurse -Force
        Write-Host "Purged Hub data: $hubData"
    }
} else {
    Write-Host "Hub data kept at $(Join-Path $DataDir 'hub') (use -Purge to delete hub.db and attachments)"
}
