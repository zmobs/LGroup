#requires -Version 5.1
<#
.SYNOPSIS
    守望 GitHub Actions 的构建结果：没完成就等，完成后把「哪个 job 红了、
    哪一步、关键日志、Release 产物齐不齐」一次说清，并把结果投进
    DoBuilder 的「提醒中心」（默认），需要时也可弹桌面通知 / 推 webhook。

.DESCRIPTION
    以前看构建结果要人工开 Actions 页面翻日志。这个脚本把它变成可自动跑的检查：

      1. 解析要看的 run：-Run / -Sha / -Tag / -Branch，缺省看仓库最近的 run；
      2. run 没完成就轮询，完成后拉 jobs，列出每个 job 的结论与耗时；
      3. 失败的 job 拉日志，抽出分析错误 / 测试失败 / ##[error] 等关键行；
      4. 若 run 是出包 workflow，再核对 satellite-artifacts Release 里该 SHA 的
         macOS / Linux 产物是否都在；
      5. 写一条提醒进 DoBuilder 提醒中心：优先调 `remind` CLI（拿 JSON 回执），
         没有 CLI 时退回收件箱 JSON（失败必投，成功看 -NotifySuccess）；
         -Notify 另弹 Windows 通知，-Webhook 推到飞书 / 企业微信 / Slack / Discord。

    退出码：0 成功、1 失败、2 找不到 run / 参数问题、3 认证失败。

.EXAMPLE
    # 等当前 HEAD 这次推送的构建跑完，结果进提醒中心
    pwsh -File tool/watch_build.ps1

.EXAMPLE
    # 盯某个 run（例如别人贴给你的链接）
    pwsh -File tool/watch_build.ps1 -Run 48997795971

.EXAMPLE
    # 常驻看门：每 30 秒扫一遍，有新结束的 run 就报告并投递提醒中心
    pwsh -File tool/watch_build.ps1 -Loop -Interval 30

.EXAMPLE
    # 计划任务用的一次性巡检：只看上次之后新完成的 run
    pwsh -File tool/watch_build.ps1 -Once
#>
[CmdletBinding()]
param(
    # run id（Actions 链接里 /runs/<id>）
    [Alias('RunId')]
    [string]$Run,

    # 按 commit SHA 找 run，缺省取当前 HEAD
    [string]$Sha,

    # 按分支找最近的 run
    [string]$Branch,

    # 按 tag 找最近的 run（build-agents 由 v* tag 触发）
    [string]$Tag,

    # 只关心某个 workflow（名字或文件名，例如 build-agents.yml）
    [string]$Workflow,

    # owner/repo；缺省按 DOBUILDER_GITHUB_REPO → github remote → ~/.config/dobuilder/github_repo
    [string]$Repo,

    [int]$Interval = 15,
    [int]$TimeoutMinutes = 30,

    # 只巡检一次（配合计划任务），不等待未完成的 run
    [switch]$Once,

    # 常驻：不断轮询，新完成的 run 报告一次
    [switch]$Loop,

    # 弹 Windows 桌面通知
    [switch]$Notify,

    # 成功也弹通知（默认只弹失败）
    [switch]$NotifySuccess,

    # 推送 webhook：飞书 / 企业微信 / Slack / Discord 自动套格式，其它按纯 JSON {text}
    [string]$Webhook,

    # 投递到 DoBuilder「提醒中心」的收件箱目录；缺省按应用数据目录推导
    [string]$ReminderDir,

    # 提醒中心 CLI（remind.exe）；给了就优先走 CLI 拿回执，失败再退回收件箱文件
    [string]$RemindCli,

    # 应用数据目录；缺省按 DOBUILDER_DATA_DIR → config.json → 默认目录解析
    [string]$DataDir,

    # 不往提醒中心投递（只留控制台/日志）
    [switch]$NoReminder,

    # 已报告过的 run 记在这里，避免计划任务重复报
    [string]$StateFile,

    # 常驻模式的日志文件（-Loop 时把输出追加进去，便于事后排查）
    [string]$LogFile,

    # 跳过 Release 产物核对
    [switch]$NoAssets,

    # 只输出一行结论（给脚本 / 计划任务用）
    [switch]$Quiet,

    # 把当前已结束的 run 全部记为「已报告」，之后只报新的（装计划任务时先跑一次）
    [switch]$Baseline
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

# Windows 自带的是 PowerShell 5.1，默认可能还是 TLS 1.0/1.1，先钉到 1.2。
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# ---------------------------------------------------------------- 基础工具

$script:GcmFromGit = $false

function Write-Log {
    param([string]$Message, [string]$Level = 'info')
    if ($Quiet -and $Level -eq 'info') { return }
    $prefix = switch ($Level) {
        'ok' { '  OK  ' }
        'bad' { ' FAIL ' }
        'warn' { ' WARN ' }
        default { ' ...  ' }
    }
    Write-Host ('[{0}] {1} {2}' -f (Get-Date -Format 'HH:mm:ss'), $prefix, $Message)
}

function Get-RepoSlug {
    if ($Repo) { return $Repo.Trim('/') }
    if ($env:DOBUILDER_GITHUB_REPO) { return $env:DOBUILDER_GITHUB_REPO.Trim('/') }

    $root = Split-Path -Parent $PSScriptRoot
    $remote = $null
    try { $remote = (& git -C $root remote get-url github 2>$null) } catch { }
    if (-not $remote) {
        $file = Join-Path $HOME '.config/dobuilder/github_repo'
        if (Test-Path $file) { $remote = (Get-Content -Raw $file).Trim() }
    }
    if (-not $remote) { return $null }
    # 配置文件可能带 BOM / 引号 / 整条 URL，统一收拾干净。
    $remote = ($remote -replace "^\uFEFF", '').Trim().Trim('"', "'") -replace '\.git$', ''
    if ($remote -match 'github\.com[:/]([^/]+)/([^/]+)$') { return "$($Matches[1])/$($Matches[2])" }
    if ($remote -match '^([^/\s]+)/([^/\s]+)$') { return "$($Matches[1])/$($Matches[2])" }
    return $null
}

function Get-Token {
    if ($env:DOBUILDER_GITHUB_TOKEN) { return $env:DOBUILDER_GITHUB_TOKEN.Trim() }
    $file = Join-Path $HOME '.config/dobuilder/github_token'
    if (Test-Path $file) {
        $token = (Get-Content -Raw $file).Trim()
        if ($token) { return $token }
    }
    # 兜底：复用 git 凭据管理器里已存好的 GitHub token（不落盘、不打印）。
    $env:GCM_INTERACTIVE = 'never'
    $env:GIT_TERMINAL_PROMPT = '0'
    try {
        $answer = ("protocol=https`nhost=github.com`n`n" | & git credential fill 2>$null)
        $line = $answer | Where-Object { $_ -like 'password=*' } | Select-Object -First 1
        if ($line) {
            $script:GcmFromGit = $true
            return ($line -replace '^password=', '')
        }
    } catch { }
    return $null
}

function Get-ApiHeaders {
    $headers = @{
        Accept     = 'application/vnd.github+json'
        'User-Agent' = 'dobuilder-watch'
    }
    if (-not $script:Token) { throw 'missing token' }
    $headers['Authorization'] = "Bearer $script:Token"
    return $headers
}

function Invoke-GhApi {
    param([string]$Path, [string]$Accept = 'application/vnd.github+json')
    $uri = "https://api.github.com/repos/$script:Slug$Path"
    $headers = Get-ApiHeaders
    $headers['Accept'] = $Accept
    try {
        return Invoke-RestMethod -Uri $uri -Headers $headers -TimeoutSec 30
    } catch {
        # StrictMode 下异常对象不一定有 Response（比如超时 / 解析失败），
        # 直接读属性会把「网络抖了一下」报成「找不到 Response 属性」。
        $status = 0
        $response = $null
        try { $response = $_.Exception.Response } catch { }
        if ($response) {
            try { $status = [int]$response.StatusCode } catch { $status = 0 }
        }
        if ($status -eq 401 -or $status -eq 403) {
            throw "GitHub API 拒绝访问（HTTP $status）：token 无效或没有 repo 权限"
        }
        if ($status -gt 0) {
            throw "GitHub API 返回 HTTP $status：$($_.Exception.Message)"
        }
        throw "GitHub API 请求失败：$($_.Exception.Message)"
    }
}

function Get-JobLog {
    param([long]$JobId)
    $uri = "https://api.github.com/repos/$script:Slug/actions/jobs/$JobId/logs"
    $response = Invoke-WebRequest -Uri $uri -Headers (Get-ApiHeaders) -MaximumRedirection 5 `
        -UseBasicParsing -TimeoutSec 120
    # GitHub 的日志响应不带 charset，Windows PowerShell 会按 Latin-1 解码，
    # 中文全变乱码；这里直接取原始字节按 UTF-8 解。
    $stream = $response.RawContentStream
    if ($stream) {
        $stream.Position = 0
        $reader = New-Object System.IO.StreamReader($stream, (New-Object System.Text.UTF8Encoding($false)))
        return $reader.ReadToEnd()
    }
    return [string]$response.Content
}

# 从日志里挑“能看出为什么红”的行：测试失败名、断言差异、分析错误、##[error]。
function Select-FailureLines {
    param([string]$Log, [int]$Max = 12)
    $patterns = @(
        '##\[error\]',
        '^\s*❌',
        '^\s*error - ',
        '^\s*Error: ',
        'tests passed,.*failed',
        '^\s*Expected:',
        '^\s*Actual:',
        '^\s*Which:',
        'Exception',
        'isn''t defined',
        'doesn''t exist'
    )
    # 通过的行和进度行不是失败原因，混进来会把真正的断言信息挤掉。
    $noise = @('^\s*[✅⏭✔]', '^\s*\d+:\d+ \+', '^##\[group\]', '##\[endgroup\]')
    $lines = New-Object System.Collections.Generic.List[string]
    $seen = New-Object System.Collections.Generic.HashSet[string]
    foreach ($raw in ($Log -split "`n")) {
        $line = ($raw -replace '^\d{4}-\d{2}-\d{2}T[\d:.]+Z\s?', '').Trim()
        if (-not $line) { continue }
        $skip = $false
        foreach ($pattern in $noise) { if ($line -match $pattern) { $skip = $true; break } }
        if ($skip) { continue }
        foreach ($pattern in $patterns) {
            if ($line -match $pattern) {
                if ($line.Length -gt 400) { $line = $line.Substring(0, 400) + '…' }
                if ($seen.Add($line)) { $lines.Add($line) }
                break
            }
        }
    }
    if ($lines.Count -eq 0) { return @() }
    return @($lines | Select-Object -Last $Max)
}

# ---------------------------------------------------------------- run 查询

function Find-RunBySha {
    param([string]$Commit)
    $runs = @()
    if ($Commit.Length -ge 40) {
        $encoded = [uri]::EscapeDataString($Commit)
        $data = Invoke-GhApi "/actions/runs?head_sha=$encoded&per_page=20"
        $runs = @($data.workflow_runs)
    }
    if ($runs.Count -eq 0 -and $Commit.Length -lt 40) {
        # head_sha 只认完整 SHA；短 SHA 就在最近的 run 里按前缀匹配。
        $recent = Invoke-GhApi '/actions/runs?per_page=50'
        $runs = @($recent.workflow_runs | Where-Object { $_.head_sha -like "$Commit*" })
    }
    if ($Workflow) {
        $runs = @($runs | Where-Object { $_.name -eq $Workflow -or $_.path -like "*$Workflow" })
    }
    return @($runs | Sort-Object { [datetime]$_.created_at } -Descending)
}

function Find-RecentRuns {
    param([int]$Count = 20)
    $query = "?per_page=$Count"
    if ($Branch) { $query += "&branch=$([uri]::EscapeDataString($Branch))" }
    $data = Invoke-GhApi "/actions/runs$query"
    $runs = @($data.workflow_runs)
    if ($Tag) { $runs = @($runs | Where-Object { $_.head_branch -eq $Tag }) }
    if ($Workflow) {
        $runs = @($runs | Where-Object { $_.name -eq $Workflow -or $_.path -like "*$Workflow" })
    }
    return @($runs | Sort-Object { [datetime]$_.created_at } -Descending)
}

function Wait-Run {
    param([object]$RunObject)
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $id = $RunObject.id
    $lastStatus = $null
    while ($true) {
        $current = Invoke-GhApi "/actions/runs/$id"
        if ($current.status -ne $lastStatus) {
            $lastStatus = $current.status
            Write-Log ("run #{0} {1}：{2}" -f $current.run_number, $current.name, $current.status)
        }
        if ($current.status -eq 'completed') { return $current }
        if ((Get-Date) -gt $deadline) {
            throw "等待超时（$TimeoutMinutes 分钟）：run $id 仍是 $($current.status)"
        }
        Start-Sleep -Seconds $Interval
    }
}

# ---------------------------------------------------------------- 产物核对

function Test-ReleaseAssets {
    param([string]$Commit, [string]$RunId = '')
    $expected = @(
        "DoBuilder-Agent-macos-$Commit.zip",
        "DoBuilder-Agent-macos-$Commit.zip.sha256",
        "DoBuilder-Agent-linux-$Commit.tar.gz",
        "DoBuilder-Agent-linux-$Commit.tar.gz.sha256"
    )
    # macOS 无头 agent 是 2026-12-13 才加的产物：历史 run 的 workflow 不会上传它，
    # 所以用「这次 run 有没有这个 actions artifact」决定要不要要求 Release 里也有，
    # 否则回看旧 run 会永远报「缺 2 个」。打包本身失败时 job 已经红了，不靠这里兜底。
    $headless = "DoBuilder-Agent-macos-headless-$Commit.zip"
    $windows = "DoBuilder-Agent-windows-$Commit.zip"
    if ($RunId) {
        try {
            $artifacts = Invoke-GhApi "/actions/runs/$RunId/artifacts"
            $has = @($artifacts.artifacts | Where-Object { $_.name -eq 'DoBuilder-Agent-macos-headless' })
            if ($has.Count -gt 0) { $expected += @($headless, "$headless.sha256") }
            # Windows 分身是后加的产物：同样按「本次 run 有没有出这个 artifact」决定，
            # 回看历史 run 时不会误报缺失。
            $hasWindows = @($artifacts.artifacts | Where-Object { $_.name -eq 'DoBuilder-Agent-windows' })
            if ($hasWindows.Count -gt 0) { $expected += @($windows, "$windows.sha256") }
        } catch {
            # 读不到 artifacts 就按老口径核对，不要把「权限/网络抖动」报成产物缺失。
        }
    }
    try {
        $release = Invoke-GhApi '/releases/tags/satellite-artifacts'
    } catch {
        return @{ ok = $false; detail = 'Release satellite-artifacts 还读不到'; missing = $expected }
    }
    $names = @($release.assets | ForEach-Object { $_.name })
    $missing = @($expected | Where-Object { $names -notcontains $_ })
    if ($missing.Count -eq 0) { return @{ ok = $true; detail = 'macOS / Linux / Windows 产物与校验文件齐全'; missing = @() } }
    return @{ ok = $false; detail = "缺 $($missing.Count) 个：$($missing -join '、')"; missing = $missing }
}

# ---------------------------------------------------------------- 报告

function Format-JobTable {
    param([object[]]$Jobs)
    # 失败的排前面，同组按开始时间：一眼就能看到哪个 job 红了。
    $sorted = @($Jobs | Sort-Object `
        @{ Expression = { if ($_.conclusion -in @('success', 'skipped')) { 1 } else { 0 } } }, `
        @{ Expression = { if ($_.started_at) { [datetime]$_.started_at } else { [datetime]::MinValue } } })
    $rows = foreach ($job in $sorted) {
        $seconds = 0
        if ($job.started_at -and $job.completed_at) {
            $seconds = [int](([datetime]$job.completed_at) - ([datetime]$job.started_at)).TotalSeconds
        }
        [pscustomobject]@{
            job        = $job.name
            conclusion = $job.conclusion
            seconds    = $seconds
        }
    }
    return $rows
}

function Report-Run {
    param([object]$RunObject)
    $run = $RunObject
    $jobs = @((Invoke-GhApi "/actions/runs/$($run.id)/jobs?per_page=100").jobs)
    $rows = Format-JobTable -Jobs $jobs

    $icon = if ($run.conclusion -eq 'success') { 'OK' } else { 'FAIL' }
    $head = "[$icon] #{0} {1} · {2} · {3} · {4}" -f `
        $run.run_number, $run.name, $run.event, $run.head_branch, $run.head_sha.Substring(0, 7)
    if (-not $Quiet) {
        Write-Host ''
        Write-Host $head
        Write-Host ("      {0}" -f $run.html_url)

        foreach ($row in $rows) {
            $mark = if ($row.conclusion -eq 'success') { '✅' } elseif ($row.conclusion -eq 'skipped') { '⏭️' } else { '❌' }
            $padding = ' ' * [Math]::Max(0, 18 - $row.job.Length)
            Write-Host ("      {0} {1}{2}{3} ({4}s)" -f $mark, $row.job, $padding, $row.conclusion, $row.seconds)
        }
    }

    $failedJobs = @($jobs | Where-Object { $_.conclusion -notin @('success', 'skipped', $null) })
    foreach ($job in $failedJobs) {
        $badSteps = @($job.steps | Where-Object { $_.conclusion -and $_.conclusion -notin @('success', 'skipped') })
        $stepText = if ($badSteps.Count) { ($badSteps | ForEach-Object { "第 $($_.number) 步 $($_.name)" }) -join '、' } else { '无具体失败步骤' }
        if (-not $Quiet) {
            Write-Host ''
            Write-Host ("      ❌ {0}：{1}" -f $job.name, $stepText)
        }
        try {
            $log = Get-JobLog -JobId $job.id
            $lines = @(Select-FailureLines -Log $log)
            if ($Quiet) { continue }
            if ($lines.Count) {
                foreach ($line in $lines) { Write-Host ("         {0}" -f $line) }
            } else {
                Write-Host '         （日志里没抓到关键字，请点上面的链接看完整日志）'
            }
        } catch {
            if (-not $Quiet) { Write-Host ("         （日志拉取失败：{0}）" -f $_.Exception.Message) }
        }
    }

    $assetLine = $null
    if (-not $NoAssets -and $run.name -match 'Build satellite') {
        $assets = Test-ReleaseAssets -Commit $run.head_sha -RunId $run.id
        $mark = if ($assets.ok) { '✅' } else { '❌' }
        $assetLine = "      {0} 产物（$($run.head_sha.Substring(0,7))）：{1}" -f $mark, $assets.detail
        if (-not $Quiet) { Write-Host $assetLine }
        if (-not $assets.ok -and $run.conclusion -eq 'success') {
            Write-Log '构建成功但产物不齐，按 SHA 复用会落空' 'warn'
        }
    }

    # 一行摘要给静默模式 / webhook 用
    $summary = "[{0}] #{1} {2} @{3} {4}" -f $icon, $run.run_number, $run.name, $run.head_branch, $run.head_sha.Substring(0, 7)
    if ($failedJobs.Count) {
        $summary += '：失败 ' + (($failedJobs | ForEach-Object { $_.name }) -join '、')
    }
    if ($assetLine) { $summary += '；' + $assetLine.Trim() }

    return [pscustomobject]@{
        run        = $run
        jobs       = $jobs
        failedJobs = $failedJobs
        ok         = ($run.conclusion -eq 'success')
        summary    = $summary
        url        = $run.html_url
    }
}

# ---------------------------------------------------------------- 通知

function Send-Toast {
    param([string]$Title, [string]$Text)
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $icon = New-Object System.Windows.Forms.NotifyIcon
        $icon.Icon = [System.Drawing.SystemIcons]::Information
        $icon.Visible = $true
        $icon.Text = 'DoBuilder 构建守望'
        $icon.ShowBalloonTip(12000, $Title, $Text, [System.Windows.Forms.ToolTipIcon]::Info)
        Start-Sleep -Seconds 2
        $icon.Visible = $false
        $icon.Dispose()
        return $true
    } catch {
        Write-Log ("桌面通知失败：{0}" -f $_.Exception.Message) 'warn'
        return $false
    }
}

function Send-Webhook {
    param([string]$Url, [string]$Text)
    if (-not $Url) { return }
    $payload = $null
    if ($Url -match 'open\.feishu\.cn|open\.larksuite\.com') {
        $payload = @{ msg_type = 'text'; content = @{ text = $Text } } | ConvertTo-Json -Depth 5
    } elseif ($Url -match 'qyapi\.weixin\.qq\.com') {
        $payload = @{ msgtype = 'text'; text = @{ content = $Text } } | ConvertTo-Json -Depth 5
    } elseif ($Url -match 'hooks\.slack\.com') {
        $payload = @{ text = $Text } | ConvertTo-Json -Depth 5
    } elseif ($Url -match 'discord\.com/api/webhooks') {
        $payload = @{ content = $Text } | ConvertTo-Json -Depth 5
    } else {
        $payload = @{ text = $Text } | ConvertTo-Json -Depth 5
    }
    try {
        Invoke-RestMethod -Uri $Url -Method Post -ContentType 'application/json; charset=utf-8' `
            -Body ([System.Text.Encoding]::UTF8.GetBytes($payload)) -TimeoutSec 20 | Out-Null
        Write-Log 'webhook 已推送'
    } catch {
        Write-Log ("webhook 推送失败：{0}" -f $_.Exception.Message) 'warn'
    }
}

# ------------------------------------------------------------ 提醒中心投递

# 应用数据目录可能被用户改过（config.json 的 dataDirectory），按同样的规则解析。
function Get-DataDir {
    if ($DataDir) { return $DataDir }
    if ($env:DOBUILDER_DATA_DIR) { return $env:DOBUILDER_DATA_DIR }
    $root = Join-Path $env:APPDATA 'DoBuilder'
    $data = Join-Path $root 'data'
    $config = Join-Path $root 'config.json'
    if (Test-Path $config) {
        try {
            $cfg = Get-Content -Raw $config | ConvertFrom-Json
            if ($cfg.dataDirectory) { $data = [string]$cfg.dataDirectory }
        } catch {
            # 配置读坏了就按默认目录投递，提醒中心会把它当未知来源的提醒导入。
        }
    }
    return $data
}

function Get-ReminderDir {
    if ($ReminderDir) { return $ReminderDir }
    return (Join-Path (Get-DataDir) 'reminder_inbox')
}

# 提醒内容第一行给列表看（提醒面板默认只显示一行），第二行留给 Actions 链接。
function Format-ReminderMessage {
    param([object]$Result)
    $run = $Result.run
    $head = if ($Result.ok) { '构建通过' } else { '构建失败' }
    $name = [string]$run.name
    if ($name.Length -gt 20) { $name = $name.Substring(0, 20) + '…' }
    $line = '{0} #{1} {2}' -f $head, $run.run_number, $name
    if (-not $Result.ok) {
        $jobs = @($Result.failedJobs | ForEach-Object { $_.name })
        if ($jobs.Count -gt 0) { $line += '：' + ($jobs -join '、') }
    }
    $line += '（{0}）' -f $run.head_sha.Substring(0, 7)
    return $line
}

# 优先调 remind CLI（有回执、能复用界面同一条数据链路）；CLI 不在时退回收件箱文件。
function Send-Reminder {
    param([object]$Result)
    $id = 'build:{0}:{1}' -f $script:Slug, $Result.run.id
    $title = Format-ReminderMessage -Result $Result
    $severity = if ($Result.ok) { 'info' } else { 'error' }

    if ($RemindCli -and (Test-Path $RemindCli)) {
        try {
            $arguments = @(
                '--data-dir', (Get-DataDir),
                'add',
                '--title', $title,
                '--body', ([string]$Result.summary),
                '--url', $Result.url,
                '--severity', $severity,
                '--source', 'build-watch',
                '--dedupe', $id,
                '--json'
            )
            $output = & $RemindCli @arguments 2>&1
            $last = @($output) | Where-Object { $_ -match '^\s*\{' } | Select-Object -Last 1
            if ($last) {
                $reply = $last | ConvertFrom-Json
                if ($reply.ok) {
                    Write-Log ("已投递提醒中心（CLI）：{0}" -f $id)
                    return
                }
                Write-Log ("CLI 投递失败（{0}），改用收件箱文件" -f $reply.error) 'warn'
            } else {
                Write-Log 'CLI 没有返回 JSON 回执，改用收件箱文件' 'warn'
            }
        } catch {
            Write-Log ("调用 remind CLI 失败（{0}），改用收件箱文件" -f $_.Exception.Message) 'warn'
        }
    }

    try {
        $dir = Get-ReminderDir
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $file = Join-Path $dir ('{0}.json' -f $Result.run.id)
        if (Test-Path $file) { return }
        $payload = [ordered]@{
            id          = $id
            message     = ("{0}`n{1}" -f $title, $Result.url)
            scheduledAt = (Get-Date).ToString('o')
            source      = 'build-watch'
            url         = $Result.url
            severity    = $severity
        }
        [IO.File]::WriteAllText($file, ($payload | ConvertTo-Json -Depth 3), [Text.UTF8Encoding]::new($false))
        Write-Log ("已投递提醒中心（收件箱）：{0}" -f $file)
    } catch {
        Write-Log ("投递提醒中心失败：{0}" -f $_.Exception.Message) 'warn'
    }
}

# 三种出口统一在这里判断：失败必发，成功只在 -NotifySuccess 时发。
function Send-ResultNotifications {
    param([object]$Result)
    $report = (-not $Result.ok) -or $NotifySuccess
    if (-not $report) { return }
    if (-not $NoReminder) { Send-Reminder -Result $Result }
    if ($Notify) {
        $title = if ($Result.ok) { 'DoBuilder 构建通过' } else { 'DoBuilder 构建失败' }
        Send-Toast -Title $title -Text $Result.summary | Out-Null
    }
    if ($Webhook) {
        Send-Webhook -Url $Webhook -Text ("{0}`n{1}" -f $Result.summary, $Result.url)
    }
}

# ---------------------------------------------------------------- 状态

function Get-StatePath {
    if ($StateFile) { return $StateFile }
    $dir = Join-Path $env:LOCALAPPDATA 'DoBuilder/ci-watch'
    return (Join-Path $dir 'state.json')
}

function Read-ReportedRuns {
    $path = Get-StatePath
    if (-not (Test-Path $path)) { return @{} }
    try {
        $data = Get-Content -Raw $path | ConvertFrom-Json
        $map = @{}
        foreach ($property in $data.PSObject.Properties) { $map[$property.Name] = $property.Value }
        return $map
    } catch { return @{} }
}

function Save-ReportedRuns {
    param([hashtable]$Map)
    $path = Get-StatePath
    $dir = Split-Path -Parent $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $Map | ConvertTo-Json -Depth 3 | Set-Content -Path $path -Encoding utf8
}

function Mark-Reported {
    param([long]$RunId, [string]$Conclusion)
    $map = Read-ReportedRuns
    $map["$RunId"] = $Conclusion
    # 只留最近 200 条，state 文件别无限长
    if ($map.Count -gt 200) {
        $keep = $map.GetEnumerator() | Sort-Object { [long]$_.Key } -Descending | Select-Object -First 200
        $map = @{}
        foreach ($entry in $keep) { $map[$entry.Key] = $entry.Value }
    }
    Save-ReportedRuns -Map $map
}

# ---------------------------------------------------------------- 主流程

$script:Slug = Get-RepoSlug
if (-not $script:Slug) {
    Write-Host '错误：解析不到仓库 owner/repo。' -ForegroundColor Red
    Write-Host '      用 -Repo owner/repo，或设 DOBUILDER_GITHUB_REPO，'
    Write-Host '      或写入 ~/.config/dobuilder/github_repo / 加一个名为 github 的 remote。'
    exit 2
}
$script:Token = Get-Token
if (-not $script:Token) {
    Write-Host '错误：没有可用的 GitHub token（DOBUILDER_GITHUB_TOKEN / ~/.config/dobuilder/github_token / git 凭据）。' -ForegroundColor Red
    exit 3
}
if (-not $Quiet) {
    $source = if ($script:GcmFromGit) { 'git 凭据' } else { '配置的 token' }
    Write-Log ("仓库 {0}，token 来自{1}" -f $script:Slug, $source)
}

if ($Baseline) {
    # 安装计划任务时先把历史 run 记为已看过，否则第一次巡检会把陈年失败全报一遍。
    # 注意循环变量别叫 $run：脚本参数 [string]$Run 是同一作用域的强类型变量，
    # foreach 赋值会被强制转成字符串，取 .status 直接炸。
    $history = @(Find-RecentRuns -Count 30)
    $count = 0
    foreach ($item in $history) {
        if ($item.status -eq 'completed') {
            Mark-Reported -RunId $item.id -Conclusion $item.conclusion
            $count++
        }
    }
    Write-Log ("已把 {0} 条历史 run 记为已报告，之后只报新结果" -f $count)
    exit 0
}

function Invoke-CheckOnce {
    param([object[]]$Runs)

    $reported = Read-ReportedRuns
    $seen = 0
    $failed = $false
    foreach ($run in $Runs) {
        if ($run.status -ne 'completed') { continue }
        if ($reported.ContainsKey("$($run.id)")) { continue }
        $seen++
        $result = Report-Run -RunObject $run
        Mark-Reported -RunId $run.id -Conclusion $run.conclusion
        if (-not $result.ok) { $failed = $true }
        Send-ResultNotifications -Result $result
    }
    if ($seen -eq 0 -and -not $Quiet) { Write-Log '没有新结束的 run' }
    return $failed
}

try {
    if ($Loop) {
        # 常驻守望是长进程，单次网络抖动不该让它退出；日志落文件便于回头查。
        $transcript = $false
        if ($LogFile) {
            $dir = Split-Path -Parent $LogFile
            if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            try { Start-Transcript -Path $LogFile -Append | Out-Null; $transcript = $true } catch { }
        }
        Write-Log ("常驻守望：每 {0}s 扫一次 {1}（Ctrl+C 退出）" -f $Interval, $script:Slug)
        while ($true) {
            try {
                $runs = @(if ($Sha) { Find-RunBySha -Commit $Sha } else { Find-RecentRuns -Count 10 })
                Invoke-CheckOnce -Runs $runs | Out-Null
            } catch {
                Write-Log ("本轮巡检失败，{0}s 后重试：{1}" -f $Interval, $_.Exception.Message) 'warn'
            }
            Start-Sleep -Seconds $Interval
        }
        if ($transcript) { Stop-Transcript | Out-Null }
    }

    if ($Run) {
        $runObject = Invoke-GhApi "/actions/runs/$Run"
        $final = Wait-Run -RunObject $runObject
        $result = Report-Run -RunObject $final
        Mark-Reported -RunId $final.id -Conclusion $final.conclusion
        if ($Quiet) { Write-Output $result.summary }
        Send-ResultNotifications -Result $result
        exit ($(if ($result.ok) { 0 } else { 1 }))
    }

    if ($Once) {
        # 函数返回空数组时赋值会得到 $null，统一用 @() 兜住。
        $runs = @(if ($Sha) { Find-RunBySha -Commit $Sha } elseif ($Tag) { Find-RecentRuns -Count 20 } else { Find-RecentRuns -Count 10 })
        $failed = Invoke-CheckOnce -Runs $runs
        if ($Quiet) { Write-Output ($(if ($failed) { 'failed' } else { 'ok' })) }
        exit ($(if ($failed) { 1 } else { 0 }))
    }

    # 默认：等当前 HEAD（或 -Sha / -Tag / -Branch）这次构建跑完
    $target = $Sha
    if (-not $target -and -not $Tag -and -not $Branch) {
        $root = Split-Path -Parent $PSScriptRoot
        $target = (& git -C $root rev-parse HEAD).Trim()
        Write-Log ("按当前 HEAD {0} 找 run" -f $target.Substring(0, 7))
    }

    $candidates = @()
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    while ($true) {
        $candidates = @(if ($target) {
            Find-RunBySha -Commit $target
        } elseif ($Tag) {
            Find-RecentRuns -Count 20 | Where-Object { $_.head_branch -eq $Tag }
        } else {
            Find-RecentRuns -Count 10
        })
        if ($candidates.Count -gt 0) { break }
        if ($target -and $target.Length -lt 40) {
            Write-Host ("错误：最近 50 条 run 里没有 {0} 开头的提交；确认已推送、构建已触发。" -f $target) -ForegroundColor Red
            exit 2
        }
        if ((Get-Date) -gt $deadline) {
            Write-Host ("错误：{0} 分钟内没找到对应的 run（可能还没触发构建）" -f $TimeoutMinutes) -ForegroundColor Red
            exit 2
        }
        Write-Log '还没有对应的 run，10s 后再找…'
        Start-Sleep -Seconds 10
    }

    $pending = @($candidates | Where-Object { $_.status -ne 'completed' })
    if ($pending.Count -eq 0) {
        # 已经跑完了：不再等，直接报最新那次
        $result = Report-Run -RunObject $candidates[0]
        if ($Quiet) { Write-Output $result.summary }
        Send-ResultNotifications -Result $result
        exit ($(if ($result.ok) { 0 } else { 1 }))
    }

    $final = Wait-Run -RunObject $pending[0]
    $result = Report-Run -RunObject $final
    if ($Quiet) { Write-Output $result.summary }
    Send-ResultNotifications -Result $result
    exit ($(if ($result.ok) { 0 } else { 1 }))
} catch {
    Write-Host ("错误：{0}" -f $_.Exception.Message) -ForegroundColor Red
    exit 2
}
