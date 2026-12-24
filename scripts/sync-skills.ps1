<#
.SYNOPSIS
    把本仓库 skills/* 以 Junction 方式挂载到各 Agent 工具的技能目录。

.DESCRIPTION
    约定：仓库是唯一事实源，各工具目录只放 Junction，不放副本。
    安装时只创建指向本仓库技能目录的 Junction；已存在的其他路径一律跳过，不会覆盖。
    -Remove 只删除指向本仓库技能目录的 Junction；其他路径（含普通目录、指向别处的 Junction）一律保留。

.PARAMETER Targets
    目标工具列表，可选 claude、agents、gemini、codex，默认 claude,agents,gemini。
    codex 目录优先取环境变量 CODEX_HOME，未设置时使用 $HOME/.codex/skills。

.PARAMETER Repo
    本仓库根目录，默认为脚本所在目录的上级。

.PARAMETER CreateTargets
    目标技能目录不存在时自动创建；未指定时跳过该目标并提示。

.PARAMETER Remove
    移除本仓库创建的 Junction。

.EXAMPLE
    pwsh -File scripts/sync-skills.ps1

.EXAMPLE
    pwsh -File scripts/sync-skills.ps1 -Targets codex

.EXAMPLE
    # 在 PowerShell 会话中一次指定多个目标
    ./scripts/sync-skills.ps1 -Targets claude,agents,codex -CreateTargets

.EXAMPLE
    pwsh -File scripts/sync-skills.ps1 -CreateTargets -WhatIf

.EXAMPLE
    pwsh -File scripts/sync-skills.ps1 -Remove
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet("claude", "agents", "gemini", "codex")]
    [string[]]$Targets = @("claude", "agents", "gemini"),

    [string]$Repo = "",

    [switch]$CreateTargets,

    [switch]$Remove
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($Repo)) {
    $scriptDir = $PSScriptRoot
    if ([string]::IsNullOrWhiteSpace($scriptDir)) {
        $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    }
    $Repo = Split-Path -Parent $scriptDir
}

function Normalize-Path {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $full = $full.TrimEnd([char[]]@('\', '/'))
    if ($full -eq '') { return [System.IO.Path]::DirectorySeparatorChar.ToString() }
    if ($full -match '^[A-Za-z]:$') { return $full + [System.IO.Path]::DirectorySeparatorChar }
    return $full
}

function Get-JunctionTarget {
    param($Item)

    if ($null -eq $Item) { return @() }

    $result = @()
    foreach ($propName in @("LinkTarget", "Target")) {
        $prop = $Item.PSObject.Properties[$propName]
        if ($null -eq $prop -or $null -eq $prop.Value) { continue }
        foreach ($entry in @($prop.Value)) {
            if ($null -eq $entry) { continue }
            $text = [string]$entry
            if (-not [string]::IsNullOrWhiteSpace($text)) { $result += $text }
        }
        if ($result.Count -gt 0) { break }
    }
    return $result
}

function Test-JunctionPointsTo {
    param($LinkItem, [string]$ExpectedPath)

    if ($null -eq $LinkItem) { return $false }
    $linkTypeProp = $LinkItem.PSObject.Properties['LinkType']
    if ($null -eq $linkTypeProp -or [string]$linkTypeProp.Value -ne 'Junction') { return $false }

    $expected = Normalize-Path $ExpectedPath
    if ($expected -eq '') { return $false }

    $comparison = [System.StringComparison]::Ordinal
    if ([System.IO.Path]::DirectorySeparatorChar -eq '\') {
        $comparison = [System.StringComparison]::OrdinalIgnoreCase
    }

    foreach ($target in Get-JunctionTarget $LinkItem) {
        if ([string]::Equals((Normalize-Path $target), $expected, $comparison)) { return $true }
    }
    return $false
}

$codexHome = Join-Path $HOME ".codex"
if (-not [string]::IsNullOrWhiteSpace($env:CODEX_HOME)) {
    $codexHome = $env:CODEX_HOME
}

$targetRoots = @{
    claude = Join-Path $HOME ".claude\skills"
    agents = Join-Path $HOME ".agents\skills"
    gemini = Join-Path $HOME ".gemini\config\skills"
    codex  = Join-Path $codexHome "skills"
}

$skillsDir = Join-Path $Repo "skills"
if (-not (Test-Path -LiteralPath $skillsDir -PathType Container)) {
    throw "找不到技能目录: $skillsDir"
}

$skills = @(Get-ChildItem -LiteralPath $skillsDir -Directory | Where-Object {
    Test-Path -LiteralPath (Join-Path $_.FullName "SKILL.md") -PathType Leaf
})
if ($skills.Count -eq 0) {
    throw "$skillsDir 下没有任何包含 SKILL.md 的技能目录"
}

if (-not $Remove -and -not $CreateTargets) {
    $rootExists = $false
    foreach ($target in $Targets) {
        if (Test-Path -LiteralPath $targetRoots[$target] -PathType Container) {
            $rootExists = $true
            break
        }
    }
    if (-not $rootExists) {
        Write-Host "[warn] 所选目标目录均不存在，请确认路径，或加 -CreateTargets 自动创建。" -ForegroundColor Yellow
    }
}

$created = 0
$removed = 0
$skipped = 0

foreach ($target in $Targets) {
    $root = $targetRoots[$target]

    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        if ($Remove) {
            Write-Host "[skip] 目标目录不存在: $root" -ForegroundColor DarkYellow
            $skipped++
            continue
        }
        if (-not $CreateTargets) {
            Write-Host "[skip] 目标目录不存在: $root（可加 -CreateTargets 自动创建）" -ForegroundColor DarkYellow
            $skipped++
            continue
        }
        if ($PSCmdlet.ShouldProcess($root, "创建目标目录")) {
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            Write-Host "[created] 目标目录 $root" -ForegroundColor Green
        } else {
            continue
        }
        if (-not (Test-Path -LiteralPath $root -PathType Container)) {
            Write-Host "[skip] 目标目录仍不存在: $root" -ForegroundColor DarkYellow
            $skipped++
            continue
        }
    }

    foreach ($skill in $skills) {
        $link = Join-Path $root $skill.Name
        $expectedTarget = $skill.FullName
        $existing = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue

        if ($Remove) {
            if ($null -eq $existing) { continue }
            if (-not (Test-JunctionPointsTo -LinkItem $existing -ExpectedPath $expectedTarget)) {
                Write-Host "[keep] $link 未指向本仓库技能目录，跳过删除（请人工确认）" -ForegroundColor Yellow
                $skipped++
                continue
            }
            if ($PSCmdlet.ShouldProcess($link, "移除 Junction -> $expectedTarget")) {
                [System.IO.Directory]::Delete((Normalize-Path $link))
                Write-Host "[removed] $link" -ForegroundColor Cyan
                $removed++
            }
            continue
        }

        if ($null -ne $existing) {
            if (Test-JunctionPointsTo -LinkItem $existing -ExpectedPath $expectedTarget) {
                Write-Host "[ok] $link 已指向本仓库" -ForegroundColor DarkGray
                continue
            }
            Write-Host "[warn] $link 已存在且未指向本仓库技能目录，跳过（请人工确认）" -ForegroundColor Yellow
            $skipped++
            continue
        }

        if ($PSCmdlet.ShouldProcess($link, "创建 Junction -> $expectedTarget")) {
            New-Item -ItemType Junction -Path $link -Target $expectedTarget | Out-Null
            Write-Host "[created] $link -> $expectedTarget" -ForegroundColor Green
            $created++
        }
    }
}

Write-Host ""
Write-Host ("完成：新建 {0}，移除 {1}，跳过 {2}" -f $created, $removed, $skipped) -ForegroundColor Green
