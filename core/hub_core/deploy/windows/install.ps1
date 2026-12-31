# Install the LGroup Hub daemon for Windows (per-user, login autostart).
#
# Same lifecycle model as the headless agent daemon: per-user logon autostart
# (NOT a Windows Service, because Session 0 cannot access the user's data
# directory cleanly). Primary mechanism is a scheduled task at logon; if Task
# Scheduler registration is denied on a locked-down machine, the script falls
# back to a shortcut in the current user's Startup folder (still interactive,
# still per-user). The binary comes from scripts/build_hub_cli.ps1 and uses the
# bin/ + lib/ bundle layout (lgroup-hub.exe loads ../lib/sqlite3.dll relatively).
#
# Usage:
#   powershell -NoProfile -File core/hub_core/deploy/windows/install.ps1 -Binary desktop\dist\hub
#   powershell -NoProfile -File core/hub_core/deploy/windows/install.ps1 -Binary desktop\dist\hub -DataDir D:\data -NoStart
#   powershell -NoProfile -File core/hub_core/deploy/windows/install.ps1 -Binary desktop\dist\hub -NoAutostart
param(
    [Parameter(Mandatory = $true)][string]$Binary,
    [string]$DataDir = "",
    [string]$InstallDir = "",
    [string]$TaskName = "LGroupHub",
    [string]$StartupDir = "",
    [switch]$NoAutostart,
    [switch]$NoStart,
    [string]$RelayUrl = "",
    [string]$RelayToken = "",
    [switch]$BackupEnabled,
    [string]$BackupUrl = "",
    [string]$BackupToken = "",
    [int]$BackupInterval = 0,
    [string]$BlobStageUrl = "",
    [string]$BlobStageToken = "",
    [int]$BlobStageThreshold = 0,
    [int]$LanInboundPort = 0,
    [string]$PrimaryTerminalId = ""
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($InstallDir)) {
    $InstallDir = Join-Path $env:LOCALAPPDATA "Programs\LGroupHub"
}
if ([string]::IsNullOrWhiteSpace($DataDir)) {
    # Matches the desktop app / HubPaths.defaultDataDirectory default on Windows.
    $DataDir = Join-Path $env:APPDATA "DoBuilder\data"
}
if ([string]::IsNullOrWhiteSpace($StartupDir)) {
    $StartupDir = [Environment]::GetFolderPath("Startup")
}
$displayName = "LGroup Hub"

$RelayUrl = $RelayUrl.Trim()
$RelayToken = $RelayToken.Trim()
$BackupUrl = $BackupUrl.Trim()
$BackupToken = $BackupToken.Trim()
$BlobStageUrl = $BlobStageUrl.Trim()
$BlobStageToken = $BlobStageToken.Trim()
$PrimaryTerminalId = $PrimaryTerminalId.Trim()
if ($RelayUrl -ne "" -and $RelayUrl -notmatch '^wss?://.+') {
    throw "-RelayUrl must be a ws:// or wss:// URL."
}
if ($BackupUrl -ne "" -and $BackupUrl -notmatch '^https?://.+') {
    throw "-BackupUrl must be a http:// or https:// URL."
}
if ($BlobStageUrl -ne "" -and $BlobStageUrl -notmatch '^https?://.+') {
    throw "-BlobStageUrl must be a http:// or https:// URL."
}
if ($BackupInterval -lt 0) {
    throw "-BackupInterval must be a positive integer."
}
if ($BlobStageThreshold -lt 0) {
    throw "-BlobStageThreshold must be a positive integer."
}
if ($LanInboundPort -lt 0 -or $LanInboundPort -gt 65535) {
    throw "-LanInboundPort must be a valid port (0-65535)."
}

function Quote-Arg([string]$value) {
    return '"' + ($value -replace '"', '\"') + '"'
}

$sourceBin = Join-Path $Binary "bin"
$sourceLib = Join-Path $Binary "lib"
$sourceExe = Join-Path $sourceBin "lgroup-hub.exe"
if (-not (Test-Path -LiteralPath $sourceExe)) {
    # Also accept a flat directory: lgroup-hub.exe + lib\ side by side.
    if (Test-Path -LiteralPath (Join-Path $Binary "lgroup-hub.exe")) {
        $sourceBin = $Binary
        $sourceLib = Join-Path $Binary "lib"
        $sourceExe = Join-Path $sourceBin "lgroup-hub.exe"
    } else {
        throw "lgroup-hub.exe not found under $Binary (run scripts/build_hub_cli.ps1 first)"
    }
}
if (-not (Test-Path -LiteralPath (Join-Path $sourceLib "sqlite3.dll"))) {
    throw "lib\sqlite3.dll not found under $Binary (native assets bundle incomplete)"
}

New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir "bin"), (Join-Path $InstallDir "lib"), $DataDir | Out-Null

$targetExe = Join-Path $InstallDir "bin\lgroup-hub.exe"
$targetLib = Join-Path $InstallDir "lib"

# Stop existing scheduled task / running daemon before replacing binaries.
$existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($null -ne $existingTask) {
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch { }
}
if (Test-Path -LiteralPath $targetExe) {
    & $targetExe shutdown --data-dir $DataDir 2>$null | Out-Null
}
Start-Sleep -Milliseconds 800
Get-Process -Name "lgroup-hub" -ErrorAction SilentlyContinue |
    Stop-Process -Force -ErrorAction SilentlyContinue

Copy-Item -LiteralPath $sourceExe -Destination $targetExe -Force
Copy-Item -Path (Join-Path $sourceLib "*") -Destination $targetLib -Recurse -Force

# Restrict install directory to current user (best effort).
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
try {
    & icacls $InstallDir /inheritance:r /grant:r "${currentUser}:(OI)(CI)F" | Out-Null
} catch {
    Write-Warning "Could not tighten ACL on $InstallDir : $_"
}

$arguments = @("serve", "--data-dir", "`"$DataDir`"")
if ($RelayUrl -ne "") { $arguments += @("--relay-url", (Quote-Arg $RelayUrl)) }
if ($RelayToken -ne "") { $arguments += @("--relay-token", (Quote-Arg $RelayToken)) }
if ($BackupEnabled) { $arguments += @("--backup-enabled") }
if ($BackupUrl -ne "") { $arguments += @("--backup-url", (Quote-Arg $BackupUrl)) }
if ($BackupToken -ne "") { $arguments += @("--backup-token", (Quote-Arg $BackupToken)) }
if ($BackupInterval -gt 0) { $arguments += @("--backup-interval", "$BackupInterval") }
if ($BlobStageUrl -ne "") { $arguments += @("--blob-stage-url", (Quote-Arg $BlobStageUrl)) }
if ($BlobStageToken -ne "") { $arguments += @("--blob-stage-token", (Quote-Arg $BlobStageToken)) }
if ($BlobStageThreshold -gt 0) { $arguments += @("--blob-stage-threshold", "$BlobStageThreshold") }
if ($LanInboundPort -gt 0) { $arguments += @("--lan-inbound-port", "$LanInboundPort") }
if ($PrimaryTerminalId -ne "") { $arguments += @("--primary-terminal-id", (Quote-Arg $PrimaryTerminalId)) }
$autostartMode = "none"

if (-not $NoAutostart) {
    $taskRegistered = $false
    try {
        $action = New-ScheduledTaskAction -Execute $targetExe -Argument ($arguments -join " ") -WorkingDirectory $InstallDir
        $trigger = New-ScheduledTaskTrigger -AtLogOn
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries `
            -DontStopIfGoingOnBatteries -StartWhenAvailable `
            -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) `
            -ExecutionTimeLimit ([TimeSpan]::Zero)
        $principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Limited

        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
            -Settings $settings -Principal $principal -Description $displayName -Force | Out-Null
        $taskRegistered = $true
        $autostartMode = "task"
        # Avoid double autostart if an older install used the Startup shortcut fallback.
        $staleShortcut = Join-Path $StartupDir "$TaskName.lnk"
        if (Test-Path -LiteralPath $staleShortcut) {
            Remove-Item -LiteralPath $staleShortcut -Force -ErrorAction SilentlyContinue
        }
        Write-Host "Registered scheduled task: $TaskName (starts at logon, current user only)"
    } catch {
        Write-Warning "Scheduled task registration failed ($($_.Exception.Message)); falling back to Startup folder shortcut."
    }
    if (-not $taskRegistered) {
        if ($null -ne $existingTask) {
            try {
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
            } catch {
                Write-Warning "Could not remove stale scheduled task ${TaskName}: $($_.Exception.Message)"
            }
        }
        try {
            New-Item -ItemType Directory -Force -Path $StartupDir | Out-Null
            $shortcutPath = Join-Path $StartupDir "$TaskName.lnk"
            $shell = New-Object -ComObject WScript.Shell
            $shortcut = $shell.CreateShortcut($shortcutPath)
            $shortcut.TargetPath = $targetExe
            $shortcut.Arguments = $arguments -join " "
            $shortcut.WorkingDirectory = $InstallDir
            $shortcut.Description = $displayName
            $shortcut.Save()
            $autostartMode = "startup-shortcut"
            Write-Host "Registered logon Startup shortcut: $shortcutPath"
        } catch {
            throw "Failed to register logon autostart (scheduled task and Startup shortcut both failed): $_"
        }
    }
}

if (-not $NoStart -and -not $NoAutostart) {
    if ($autostartMode -eq "task") {
        Start-ScheduledTask -TaskName $TaskName
    } else {
        Start-Process -FilePath $targetExe -ArgumentList ($arguments -join " ") -WorkingDirectory $InstallDir -WindowStyle Hidden | Out-Null
    }
    $ready = $false
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        Start-Sleep -Milliseconds 250
        & $targetExe status --data-dir $DataDir 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $ready = $true
            break
        }
    }
    if (-not $ready) {
        throw "Hub did not become ready after start (check $DataDir\hub\logs\hub.log)"
    }
    Write-Host "Hub daemon is running (data dir: $DataDir)"
}

Write-Host "Installed LGroup Hub to $InstallDir"
Write-Host "  binary: $targetExe"
Write-Host "  data:   $DataDir"
Write-Host "  autostart: $autostartMode"
