#!/usr/bin/env pwsh
<#
.SYNOPSIS
    推送 + 触发 CI + 校验 LGroup 改名后的发布资产名。

.DESCRIPTION
    改名后需要确认 CI 真的产出 `LGroup-Agent-*` 资产，而不是旧的 `DoBuilder-Agent-*`。
    本脚本把「推送两个仓库 → 触发 build-agents / build-workers → 等待 → 校验
    Release 资产名」串成一步，避免手工点两次 Actions 再逐个核对。

    两种触发方式：
      - Tag      ：在两个仓库推同一个 `v*` tag（无需 token，两个 workflow 都监听 tags: ['v*']）
      - Dispatch ：调 REST API 手动触发（需要 GH_TOKEN，classic 要 repo+workflow，
                   fine-grained 要 Actions 读写）

.PARAMETER Mode
    触发方式：Tag 或 Dispatch，默认 Dispatch。

.PARAMETER Tag
    Mode=Tag 时使用的 tag 名；默认 `v<yyyy.MM.dd>-rename`。不要用正式版本号。

.PARAMETER Push
    先执行 `git push origin HEAD`。仓库落后/领先远端时 CI 只会构建远端提交，
    所以默认不自动推，需显式给出。

.PARAMETER Wait
    触发后轮询到两个 workflow 都结束。

.PARAMETER TimeoutMinutes
    等待上限，默认 45 分钟。

.PARAMETER Token
    GitHub token，默认取环境变量 GH_TOKEN；Mode=Dispatch 与资产校验都需要。

.PARAMETER NoVerify
    只触发，不校验 Release 资产。

.EXAMPLE
    # 推送 + 打 tag 触发 + 等待 + 校验
    powershell -NoProfile -File desktop\tool\verify_rename_ci.ps1 -Mode Tag -Push -Wait

.EXAMPLE
    # 只校验当前 Release 资产名（不触发任何构建）
    $env:GH_TOKEN='<pat>'
    powershell -NoProfile -File desktop\tool\verify_rename_ci.ps1 -Mode None

.NOTES
    与 AGENTS.md「构建结果守望」互补：watch_build.ps1 盯单个 run 的日志与产物齐套，
    本脚本盯「改名后资产名是否已切换」这条验收线。
#>
[CmdletBinding()]
param(
    [ValidateSet('Tag', 'Dispatch', 'None')]
    [string]$Mode = 'Dispatch',
    [string]$Tag = ('v{0}-rename' -f (Get-Date -Format 'yyyy.MM.dd')),
    [switch]$Push,
    [switch]$Wait,
    [int]$TimeoutMinutes = 45,
    [string]$Token = $env:GH_TOKEN,
    [switch]$NoVerify
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {
    # 老系统上没有 Tls12 枚举时忽略，交给调用方环境决定。
}

$desktopRoot = Split-Path $PSScriptRoot -Parent
$lgroupRoot = Split-Path $desktopRoot -Parent
$workspaceRoot = Split-Path $lgroupRoot -Parent
$workerRoot = Join-Path $workspaceRoot 'lg-agent-worker'

$lgroupRepo = 'zmobs/LGroup'
$workerRepo = 'zmobs/lg-agent-worker'
$releaseTag = 'satellite-artifacts'

$targets = @(
    [pscustomobject]@{
        Name      = 'LGroup'
        Slug      = $lgroupRepo
        Path      = $lgroupRoot
        Workflow  = 'build-agents.yml'
        Expected  = @('LGroup-Agent-macos-*.zip', 'LGroup-Agent-linux-app-*.tar.gz')
    },
    [pscustomobject]@{
        Name      = 'lg-agent-worker'
        Slug      = $workerRepo
        Path      = $workerRoot
        Workflow  = 'build-workers.yml'
        Expected  = @(
            'LGroup-Agent-macos-headless-*.zip',
            'LGroup-Agent-linux-*.tar.gz',
            'LGroup-Agent-windows-*.zip'
        )
    }
)

function Write-Step([string]$Text) {
    Write-Host ''
    Write-Host "==> $Text" -ForegroundColor Cyan
}

function Write-Ok([string]$Text) { Write-Host "    $Text" -ForegroundColor Green }
function Write-Warn([string]$Text) { Write-Host "    $Text" -ForegroundColor Yellow }
function Write-Bad([string]$Text) { Write-Host "    $Text" -ForegroundColor Red }

function Invoke-Git([string]$Repo, [string[]]$Args) {
    $output = & git -C $Repo @Args 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Args -join ' ') 失败（$Repo）：$output"
    }
    return $output
}

function Get-AheadCount([string]$Repo) {
    $raw = & git -C $Repo rev-list --count '@{u}..HEAD' 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($raw)) { return $null }
    return [int]$raw.Trim()
}

function Get-GitHubHeaders {
    if ([string]::IsNullOrWhiteSpace($Token)) {
        throw '缺少 GitHub token：请设置 $env:GH_TOKEN，或用 -Token 传入。'
    }
    return @{
        Authorization          = "Bearer $Token"
        Accept                 = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
}

function Invoke-GitHub([string]$Uri, [string]$Method = 'Get', $Body = $null) {
    $params = @{
        Method  = $Method
        Uri     = $Uri
        Headers = Get-GitHubHeaders
    }
    if ($null -ne $Body) {
        $params.ContentType = 'application/json'
        $params.Body = ($Body | ConvertTo-Json -Compress)
    }
    return Invoke-RestMethod @params
}

# ---------------------------------------------------------------- 1) 推送状态
Write-Step '检查仓库推送状态'
foreach ($t in $targets) {
    if (-not (Test-Path -LiteralPath $t.Path)) {
        throw "找不到仓库目录：$($t.Path)"
    }
    $ahead = Get-AheadCount $t.Path
    $branch = (& git -C $t.Path rev-parse --abbrev-ref HEAD).Trim()
    if ($null -eq $ahead) {
        Write-Warn "$($t.Name)：没有配置 upstream，无法判断领先远端多少（分支 $branch）"
    } elseif ($ahead -eq 0) {
        Write-Ok "$($t.Name)：已与 origin/$branch 同步"
    } else {
        Write-Warn "$($t.Name)：领先 origin/$branch $ahead 个提交"
    }

    if ($Push -and $ahead -ne 0) {
        Invoke-Git $t.Path @('push', 'origin', "HEAD:$branch") | Out-Null
        Write-Ok "$($t.Name)：已 push"
    }
}

foreach ($t in $targets) {
    $ahead = Get-AheadCount $t.Path
    if ($ahead -gt 0) {
        Write-Warn "$($t.Name) 仍有未推送的提交；CI 会基于远端旧提交构建，请补 -Push 或手工 push。"
    }
}

# ---------------------------------------------------------------- 2) 触发
if ($Mode -ne 'None') {
    Write-Step "触发 workflow（$Mode）"
    foreach ($t in $targets) {
        if ($Mode -eq 'Dispatch') {
            Invoke-GitHub -Method Post `
                -Uri "https://api.github.com/repos/$($t.Slug)/actions/workflows/$($t.Workflow)/dispatches" `
                -Body @{ ref = 'main' } | Out-Null
            Write-Ok "$($t.Slug) / $($t.Workflow) 已触发（workflow_dispatch）"
            continue
        }

        $exists = & git -C $t.Path tag --list $Tag
        if ([string]::IsNullOrWhiteSpace($exists)) {
            Invoke-Git $t.Path @('tag', $Tag) | Out-Null
            Write-Ok "$($t.Name)：已创建 tag $Tag"
        } else {
            Write-Warn "$($t.Name)：tag $Tag 已存在，直接推送"
        }
        Invoke-Git $t.Path @('push', 'origin', $Tag) | Out-Null
        Write-Ok "$($t.Name)：已推送 tag $Tag"
    }
}

# ---------------------------------------------------------------- 3) 等待
if ($Wait -and $Mode -ne 'None') {
    Write-Step "等待构建结束（上限 $TimeoutMinutes 分钟）"
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $state = @{}
    foreach ($t in $targets) { $state[$t.Name] = 'pending' }

    while ($state.Values -contains 'pending') {
        if ((Get-Date) -gt $deadline) {
            Write-Bad '等待超时，仍有未结束的构建。'
            foreach ($t in $targets) {
                if ($state[$t.Name] -eq 'pending') {
                    Write-Warn "$($t.Name)：$($t.Workflow) 仍在运行，请到 Actions 页面查看。"
                }
            }
            exit 2
        }
        Start-Sleep -Seconds 30
        foreach ($t in $targets) {
            if ($state[$t.Name] -ne 'pending') { continue }
            $runs = (Invoke-GitHub "https://api.github.com/repos/$($t.Slug)/actions/runs?per_page=20").workflow_runs
            $run = $runs | Where-Object { $_.path -like "*$($t.Workflow)" } | Select-Object -First 1
            if ($null -eq $run) {
                Write-Warn "$($t.Name)：还没找到对应的 run"
                continue
            }
            if ($run.status -ne 'completed') {
                Write-Warn "$($t.Name)：$($run.status)  $($run.html_url)"
                continue
            }
            $state[$t.Name] = $run.conclusion
            if ($run.conclusion -eq 'success') {
                Write-Ok "$($t.Name)：success  $($run.html_url)"
            } else {
                Write-Bad "$($t.Name)：$($run.conclusion)  $($run.html_url)"
            }
        }
    }
}

# ---------------------------------------------------------------- 4) 校验资产名
if ($NoVerify) { exit 0 }

Write-Step "校验 Release「$releaseTag」的资产名"
$failed = $false
foreach ($t in $targets) {
    Write-Host ''
    Write-Host "  $($t.Slug)" -ForegroundColor White
    try {
        $release = Invoke-GitHub "https://api.github.com/repos/$($t.Slug)/releases/tags/$releaseTag"
    } catch {
        Write-Bad "读不到 Release $releaseTag：$($_.Exception.Message)"
        $failed = $true
        continue
    }

    $names = @($release.assets | ForEach-Object { $_.name })
    if ($names.Count -eq 0) {
        Write-Bad '该 Release 下没有任何资产。'
        $failed = $true
        continue
    }

    $newOnes = @($names | Where-Object { $_ -like 'LGroup-Agent-*' })
    $oldOnes = @($names | Where-Object { $_ -like 'DoBuilder-Agent-*' })

    if ($newOnes.Count -gt 0) {
        Write-Ok "新命名资产 $($newOnes.Count) 个："
        $newOnes | Sort-Object | ForEach-Object { Write-Host "      $_" -ForegroundColor Green }
    } else {
        Write-Bad '没有找到任何 LGroup-Agent-* 资产（改名未生效，或构建还没上传）。'
        $failed = $true
    }
    if ($oldOnes.Count -gt 0) {
        Write-Warn "旧命名资产 $($oldOnes.Count) 个（历史 SHA 的产物，可选清理）："
        $oldOnes | Sort-Object | ForEach-Object { Write-Host "      $_" -ForegroundColor DarkGray }
    }

    foreach ($pattern in $t.Expected) {
        $hit = @($newOnes | Where-Object { $_ -like $pattern })
        if ($hit.Count -gt 0) {
            Write-Ok "命中 $pattern"
        } else {
            Write-Bad "缺少 $pattern"
            $failed = $true
        }
    }
}

Write-Step '结论'
if ($failed) {
    Write-Bad '资产名校验未通过，见上面的红色项。'
    exit 1
}
Write-Ok '资产名已全部切换为 LGroup-Agent-*。'
exit 0
