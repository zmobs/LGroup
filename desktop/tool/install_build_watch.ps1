#requires -Version 5.1
<#
.SYNOPSIS
    给「构建结果」装一个常驻守望：有新结束的 GitHub Actions run 就报告，
    并把结果投进 DoBuilder 的「提醒中心」，不用再自己去开 Actions 页面。

.DESCRIPTION
    两种装法，默认先试计划任务、没管理员权限就退到启动项：

      Task      Windows 计划任务，每 N 分钟巡检一次（需要管理员权限）
      Startup   登录启动项，常驻一个隐藏的 -Loop 进程（不需要管理员）
      Auto      先试 Task，被拒绝（Access is denied）就自动用 Startup

    两种装法都会先把历史 run 记为「已看过」，第一次不会补报陈年失败。
    默认只报失败（写提醒中心），要成功也报加 -NotifySuccess；
    想再弹 Windows 桌面通知加 -DesktopNotify。

.EXAMPLE
    pwsh -File tool/install_build_watch.ps1 -RunNow

.EXAMPLE
    pwsh -File tool/install_build_watch.ps1 -Mode Startup -EveryMinutes 1 -RunNow

.EXAMPLE
    pwsh -File tool/install_build_watch.ps1 -Webhook https://open.feishu.cn/open-apis/bot/v2/hook/xxx

.EXAMPLE
    pwsh -File tool/install_build_watch.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    # Auto / Task / Startup
    [ValidateSet('Auto', 'Task', 'Startup')]
    [string]$Mode = 'Auto',

    # 巡检间隔（分钟）
    [int]$EveryMinutes = 5,

    # 失败时同时推 webhook（飞书 / 企业微信 / Slack / Discord，脚本自动套格式）
    [string]$Webhook,

    # 成功也投递（默认只投失败）
    [switch]$NotifySuccess,

    # 除了投提醒中心，再弹 Windows 桌面通知
    [switch]$DesktopNotify,

    # 提醒中心收件箱目录；缺省按应用数据目录（含 config.json 自定义目录）推导
    [string]$ReminderDir,

    # remind CLI 路径；缺省自动用 dist/remind/remind.exe（存在时）
    [string]$RemindCli,

    # 不往提醒中心投递（只留日志 / 只推 webhook 时用）
    [switch]$NoReminder,

    # 安装后立刻跑起来
    [switch]$RunNow,

    # 不把历史 run 记为已看过（第一次巡检会补报最近 30 条）
    [switch]$NoBaseline,

    [string]$TaskName = 'DoBuilder CI Watch',

    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$watcher = Join-Path $root 'tool/watch_build.ps1'
$powershell = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
$startupDir = [Environment]::GetFolderPath('Startup')
$startupCmd = Join-Path $startupDir 'DoBuilder CI Watch.cmd'
$stateDir = Join-Path $env:LOCALAPPDATA 'DoBuilder/ci-watch'
$logFile = Join-Path $stateDir 'watch.log'

function Remove-WatchEntries {
    $removed = $false
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task) {
        try {
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
            Write-Host "已删除计划任务「$TaskName」。"
            $removed = $true
        } catch {
            Write-Host "删除计划任务失败（需要管理员权限）：$($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    if (Test-Path $startupCmd) {
        Remove-Item -LiteralPath $startupCmd -Force
        Write-Host '已删除启动项。'
        $removed = $true
    }
    if (-not $removed) { Write-Host '没有找到已安装的守望，无需卸载。' }
}

if ($Uninstall) {
    Remove-WatchEntries
    exit 0
}

if (-not (Test-Path $watcher)) {
    Write-Host "错误：找不到 $watcher" -ForegroundColor Red
    exit 2
}
if (-not (Test-Path $powershell)) {
    Write-Host "错误：找不到 Windows PowerShell：$powershell" -ForegroundColor Red
    exit 2
}

# -Once：只巡检不等待；其余开关原样透传。
$commonArgs = @()
if ($DesktopNotify) { $commonArgs += '-Notify' }
if ($NoReminder) { $commonArgs += '-NoReminder' }
if ($ReminderDir) { $commonArgs += @('-ReminderDir', $ReminderDir) }
if (-not $RemindCli) {
    # 有编译好的 remind.exe 就走 CLI（带 JSON 回执）；没有则守望自行退回文件收件箱。
    $candidate = Join-Path $root 'dist/remind/remind.exe'
    if (Test-Path $candidate) { $RemindCli = $candidate }
}
if ($RemindCli) { $commonArgs += @('-RemindCli', $RemindCli) }
if ($NotifySuccess) { $commonArgs += '-NotifySuccess' }
if ($Webhook) { $commonArgs += @('-Webhook', $Webhook) }

if (-not $NoBaseline) {
    # 先把历史 run 标记为已报告，否则第一次巡检会把最近 30 条陈年结果全报一遍。
    Write-Host '把历史 run 记为已看过…'
    & $powershell -NoProfile -ExecutionPolicy Bypass -File $watcher -Baseline
    if ($LASTEXITCODE -ne 0) {
        Write-Host '警告：基线写入失败（可能是没有 token / 仓库解析不到），第一次可能补报历史结果。' -ForegroundColor Yellow
    }
}

function Install-Task {
    $argument = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Once {1}' -f `
        $watcher, ($commonArgs -join ' ')
    $action = New-ScheduledTaskAction -Execute $powershell -Argument $argument -WorkingDirectory $root

    $interval = New-TimeSpan -Minutes ([Math]::Max(1, $EveryMinutes))
    $logon = New-ScheduledTaskTrigger -AtLogOn
    $repeat = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) `
        -RepetitionInterval $interval -RepetitionDuration (New-TimeSpan -Days 3650)

    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 15)

    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive

    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($logon, $repeat) `
        -Settings $settings -Principal $principal -Force | Out-Null

    Write-Host ''
    Write-Host "已安装计划任务「$TaskName」：每 $EveryMinutes 分钟巡检一次。" -ForegroundColor Green
    Write-Host ("  下次运行：{0}" -f (Get-ScheduledTaskInfo -TaskName $TaskName).NextRunTime)
    if ($RunNow) {
        Start-ScheduledTask -TaskName $TaskName
        Start-Sleep -Seconds 5
        Write-Host ("  已触发一次巡检，最近结果码：{0}" -f (Get-ScheduledTaskInfo -TaskName $TaskName).LastTaskResult)
    }
}

function Install-Startup {
    # 启动项里放一个 .cmd，登录后拉起隐藏的常驻守望；不需要管理员权限。
    $intervalSeconds = [Math]::Max(30, $EveryMinutes * 60)
    $arguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Loop -Interval {1} {2} -LogFile "{3}"' -f `
        $watcher, $intervalSeconds, ($commonArgs -join ' '), $logFile
    $content = @(
        '@echo off',
        'rem DoBuilder 构建守望：登录后常驻，构建结果写进 DoBuilder 的提醒中心。',
        'rem 卸载：powershell -NoProfile -ExecutionPolicy Bypass -File "tool\install_build_watch.ps1" -Uninstall',
        ('start "" "{0}" {1}' -f $powershell, $arguments)
    ) -join "`r`n"

    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
    # .cmd 里有中文注释，写 UTF-8（带 BOM 的话 cmd 会把第一行认坏，这里不带 BOM）。
    [IO.File]::WriteAllText($startupCmd, $content + "`r`n", [Text.UTF8Encoding]::new($false))

    Write-Host ''
    Write-Host "已安装启动项：$startupCmd" -ForegroundColor Green
    Write-Host ("  登录后常驻巡检，间隔约 {0}s；日志：{1}" -f $intervalSeconds, $logFile)

    if ($RunNow) {
        Start-Process -FilePath $powershell -WindowStyle Hidden -ArgumentList (
            '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -Loop -Interval {1} {2} -LogFile "{3}"' -f `
                $watcher, $intervalSeconds, ($commonArgs -join ' '), $logFile
        ) | Out-Null
        Start-Sleep -Seconds 3
        $running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
            Where-Object { $_.CommandLine -like '*watch_build.ps1*' })
        Write-Host ("  已启动常驻进程：{0} 个" -f $running.Count)
    }
}

$installed = $false
if ($Mode -in @('Auto', 'Task')) {
    try {
        Install-Task
        $installed = $true
    } catch {
        if ($Mode -eq 'Task') {
            Write-Host "计划任务安装失败：$($_.Exception.Message)" -ForegroundColor Red
            Write-Host '提示：用管理员身份的 shell 重跑，或改用 -Mode Startup（不需要管理员）。' -ForegroundColor Yellow
            exit 1
        }
        Write-Host "计划任务需要管理员权限（$($_.Exception.Message)），改用启动项。" -ForegroundColor Yellow
    }
}
if (-not $installed) { Install-Startup }

Write-Host ''
Write-Host ("  手动查看一次：powershell -NoProfile -File {0} -Sha <sha>" -f $watcher)
Write-Host ("  卸载：powershell -NoProfile -File {0} -Uninstall" -f $PSCommandPath)
