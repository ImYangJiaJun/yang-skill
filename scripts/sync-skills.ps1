# 把本仓库的 skills/* 以 Junction 方式挂载到各 Agent 工具的技能目录。
#
# 用法：
#   pwsh -File scripts/sync-skills.ps1                      # 全部目标
#   pwsh -File scripts/sync-skills.ps1 -Targets claude,agents
#   pwsh -File scripts/sync-skills.ps1 -WhatIf              # 只看会做什么
#   pwsh -File scripts/sync-skills.ps1 -Remove              # 移除本仓库建立的链接
#
# 约定：仓库是唯一事实源，工具目录只放 Junction，不放副本。

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet("claude", "agents", "gemini", "codex")]
    [string[]]$Targets = @("claude", "agents", "gemini"),

    [string]$Repo = (Split-Path -Parent $PSScriptRoot),

    [switch]$Remove
)

$ErrorActionPreference = "Stop"

$targetRoots = @{
    claude = Join-Path $HOME ".claude\skills"
    agents = Join-Path $HOME ".agents\skills"
    gemini = Join-Path $HOME ".gemini\config\skills"
    codex  = Join-Path $HOME ".codex\skills"
}

$skillsDir = Join-Path $Repo "skills"
if (-not (Test-Path $skillsDir)) {
    throw "找不到技能目录: $skillsDir"
}

$skills = Get-ChildItem $skillsDir -Directory
if ($skills.Count -eq 0) {
    throw "$skillsDir 下没有任何技能"
}

$created = 0
$removed = 0
$skipped = 0

foreach ($target in $Targets) {
    $root = $targetRoots[$target]
    if (-not (Test-Path $root)) {
        Write-Host "[skip] 目标目录不存在: $root" -ForegroundColor DarkYellow
        $skipped++
        continue
    }

    foreach ($skill in $skills) {
        $link = Join-Path $root $skill.Name
        $existing = Get-Item $link -Force -ErrorAction SilentlyContinue

        if ($Remove) {
            if ($null -eq $existing) { continue }
            if ($existing.LinkType -ne "Junction") {
                Write-Host "[keep] $link 不是 Junction，跳过删除" -ForegroundColor DarkYellow
                $skipped++
                continue
            }
            if ($PSCmdlet.ShouldProcess($link, "移除 Junction")) {
                Remove-Item $link -Force
                Write-Host "[removed] $link" -ForegroundColor Cyan
                $removed++
            }
            continue
        }

        if ($null -ne $existing) {
            if ($existing.LinkType -eq "Junction" -and $existing.Target -eq $skill.FullName) {
                Write-Host "[ok] $link 已指向本仓库" -ForegroundColor DarkGray
                continue
            }
            Write-Host "[warn] $link 已存在且不是指向本仓库，跳过（请人工确认）" -ForegroundColor Yellow
            $skipped++
            continue
        }

        if ($PSCmdlet.ShouldProcess($link, "创建 Junction -> $($skill.FullName)")) {
            New-Item -ItemType Junction -Path $link -Target $skill.FullName | Out-Null
            Write-Host "[created] $link -> $($skill.FullName)" -ForegroundColor Green
            $created++
        }
    }
}

Write-Host ""
Write-Host ("完成：新建 {0}，移除 {1}，跳过 {2}" -f $created, $removed, $skipped) -ForegroundColor Green
