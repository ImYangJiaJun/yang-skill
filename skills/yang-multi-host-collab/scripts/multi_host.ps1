# Native Windows PowerShell 5.1+ implementation of the yang-multi-host-collab helper.
# Zero Python/Perl/Node dependency. POSIX platform entries report unsupported for Phase 1.
# State, queue and calibration data live outside the repository (YANG_MULTI_HOST_HOME).

$ErrorActionPreference = 'Stop'
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch { }

$script:MhVersion = '1.0.0'

function Fail-Mh {
    param([int]$Code, [string]$Message, $Detail = $null)
    $ex = New-Object System.Exception($Message)
    $ex.Data['mh_code'] = $Code
    if ($null -ne $Detail) { $ex.Data['mh_detail'] = $Detail }
    throw $ex
}

function Get-MhErrorFromException {
    param($Exception)
    $ex = $Exception
    while ($null -ne $ex) {
        if ($null -ne $ex.Data -and $ex.Data.Contains('mh_code')) {
            return @{ Code = [int]$ex.Data['mh_code']; Message = [string]$ex.Message; Detail = $ex.Data['mh_detail'] }
        }
        $ex = $ex.InnerException
    }
    return @{ Code = 2; Message = [string]$Exception.Message; Detail = $null }
}

function Get-MhProp {
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Get-MhArray {
    param($Value)
    if ($null -eq $Value) { return @() }
    if ($Value -is [System.Array]) { return @($Value) }
    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string]) -and -not ($Value -is [System.Collections.IDictionary])) {
        $list = New-Object System.Collections.ArrayList
        foreach ($v in $Value) { [void]$list.Add($v) }
        return ,@($list.ToArray())
    }
    return @($Value)
}

function ConvertTo-MhBool {
    param($Value, [bool]$Default = $false)
    if ($null -eq $Value) { return $Default }
    if ($Value -is [bool]) { return $Value }
    $s = ([string]$Value).Trim().ToLowerInvariant()
    if ($s -in @('1', 'true', 'yes', 'y', 'on')) { return $true }
    if ($s -in @('0', 'false', 'no', 'n', 'off', '')) { return $false }
    return $Default
}

function Get-MhHomeDir {
    $candidate = $env:YANG_MULTI_HOST_HOME
    if ([string]::IsNullOrWhiteSpace($candidate)) {
        if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
            $candidate = Join-Path $env:LOCALAPPDATA 'yang-skill\multi-host'
        } elseif (-not [string]::IsNullOrWhiteSpace($env:XDG_STATE_HOME)) {
            $candidate = Join-Path $env:XDG_STATE_HOME 'yang-skill/multi-host'
        } else {
            $candidate = Join-Path $HOME '.local/state/yang-skill/multi-host'
        }
    }
    if (-not (Test-Path -LiteralPath $candidate)) {
        New-Item -ItemType Directory -Force -Path $candidate | Out-Null
    }
    return (Resolve-Path -LiteralPath $candidate).ProviderPath
}

function Ensure-MhDir {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Force -Path $Path | Out-Null
    }
    return $Path
}

function Read-MhTextFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Fail-Mh 2 "file not found: $Path" }
    return [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $Path).ProviderPath, (New-Object System.Text.UTF8Encoding($false)))
}

function Write-MhTextFile {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir) { [void](Ensure-MhDir $dir) }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-MhJsonFile {
    param([string]$Path)
    $text = Read-MhTextFile $Path
    try {
        if ([string]::IsNullOrWhiteSpace($text)) { return $null }
        return ($text | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        Fail-Mh 2 "invalid JSON file: $Path ($($_.Exception.Message))"
    }
}

function Write-MhJsonFile {
    param([string]$Path, $Object)
    $text = ($Object | ConvertTo-Json -Depth 14)
    Write-MhTextFile -Path $Path -Text $text
}

function Get-MhConfig {
    $defaults = @{
        protected_branches = @('master')
        reserve_mib = 3072
        max_heavy_per_host = 1
        default_jobs = 6
        disk_reserve_mib = 2048
        default_timeout_sec = 1800
        active_poll_ms = 1000
        retain_failed_worktrees = $true
        handoff_ack_timeout_sec = 120
        handoff_ready_timeout_sec = 90
        handoff_require_config = $false
        cleanup_idle_min = 30
        cleanup_auto = $true
        prefer_local = $true
        reuse_idle_windows = $true
        window_estimate_mib = 1024
        passive_wait_sec = 0
    }
    $path = Join-Path (Get-MhHomeDir) 'config.json'
    if (Test-Path -LiteralPath $path) {
        $cfg = Read-MhJsonFile $path
        if ($null -ne $cfg) {
            foreach ($key in @($defaults.Keys)) {
                $val = Get-MhProp $cfg $key $null
                if ($null -ne $val) { $defaults[$key] = $val }
            }
        }
    }
    return $defaults
}

function Get-MhProtectedBranchList {
    param($Cfg)
    $list = Get-MhArray (Get-MhProp $Cfg 'protected_branches' @('master'))
    $out = New-Object System.Collections.ArrayList
    foreach ($b in $list) {
        if ($null -ne $b -and -not [string]::IsNullOrWhiteSpace([string]$b)) { [void]$out.Add(([string]$b).Trim()) }
    }
    if ($out.Count -eq 0) { [void]$out.Add('master') }
    return ,@($out.ToArray())
}

function Get-MhNormalizedBranch {
    param([string]$Branch)
    $b = ([string]$Branch).Trim()
    $b = $b -replace '^refs/heads/', ''
    return $b
}

function Test-MhProtectedBranch {
    param([string]$Branch, $Cfg)
    $b = Get-MhNormalizedBranch $Branch
    foreach ($p in (Get-MhProtectedBranchList $Cfg)) {
        if ([string]::Equals($b, $p, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-MhNormalizedCommand {
    param([string]$Command)
    if ($null -eq $Command) { return '' }
    return ([regex]::Replace($Command.Trim(), '\s+', ' '))
}

function Get-MhCoreCommand {
    param([string]$Command)
    if ($null -eq $Command) { return '' }
    $c = ([regex]::Replace($Command.Trim(), '\s+', ' '))
    for ($k = 0; $k -lt 16; $k++) {
        $before = $c
        $c = [regex]::Replace($c, '(?i)^set\s+"[^"]*"\s*&&\s*', '')
        $c = [regex]::Replace($c, '(?i)^set\s+[^"&;]+?\s*&&\s*', '')
        $c = [regex]::Replace($c, '(?i)^\$env:[A-Za-z_][A-Za-z0-9_]*\s*=\s*"[^"]*"\s*;\s*', '')
        $c = [regex]::Replace($c, '(?i)^\$env:[A-Za-z_][A-Za-z0-9_]*\s*=\s*''[^'']*''\s*;\s*', '')
        $c = [regex]::Replace($c, '(?i)^\$env:[A-Za-z_][A-Za-z0-9_]*\s*=\s*[^;\s]+\s*;\s*', '')
        $c = [regex]::Replace($c, '(?i)^cd\s+"[^"]*"\s*(?:&&|;)\s*', '')
        $c = [regex]::Replace($c, '(?i)^cd\s+[^&;]+?\s*(?:&&|;)\s*', '')
        $c = [regex]::Replace($c, '^(?:export\s+)?[A-Za-z_][A-Za-z0-9_]*=(?:"[^"]*"|''[^'']*''|\S+)\s+', '')
        if ($c -eq $before) { break }
    }
    return ([regex]::Replace($c.Trim(), '\s+', ' '))
}

# ---------------------------------------------------------------------------
# Process / external CLI invocation
# ---------------------------------------------------------------------------

function Quote-MhArg {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '""' }
    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append([char]34)
    $bs = 0
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $c = $Value[$i]
        if ($c -eq [char]92) { $bs++ }
        elseif ($c -eq [char]34) {
            if ($bs -gt 0) { [void]$sb.Append(('\' * (2 * $bs + 1))) } else { [void]$sb.Append('\') }
            [void]$sb.Append([char]34)
            $bs = 0
        } else {
            if ($bs -gt 0) { [void]$sb.Append(('\' * (2 * $bs))); $bs = 0 }
            [void]$sb.Append($c)
        }
    }
    if ($bs -gt 0) { [void]$sb.Append(('\' * (2 * $bs))) }
    [void]$sb.Append([char]34)
    return $sb.ToString()
}

function Resolve-MhCommandPath {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath)) { Fail-Mh 2 'empty command' }
    if (Test-Path -LiteralPath $FilePath) { return (Resolve-Path -LiteralPath $FilePath).ProviderPath }
    $cmd = Get-Command $FilePath -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $cmd) { Fail-Mh 2 "command not found: $FilePath" }
    if ($cmd.Path) { return $cmd.Path }
    if ($cmd.Source) { return $cmd.Source }
    return $FilePath
}

function Invoke-MhExe {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$StdInText = $null,
        [int]$TimeoutMs = 120000,
        [string]$WorkingDirectory = $null,
        [hashtable]$EnvOverrides = $null
    )
    $path = Resolve-MhCommandPath $FilePath
    $argsList = @($Arguments)
    $lower = $path.ToLowerInvariant()
    if ($lower.EndsWith('.ps1')) {
        $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $path) + $argsList
        $path = 'powershell.exe'
    } elseif ($lower.EndsWith('.cmd') -or $lower.EndsWith('.bat')) {
        $cmdLine = (Quote-MhArg $path) + ' ' + (($argsList | ForEach-Object { Quote-MhArg ([string]$_) }) -join ' ')
        $argsList = @('/d', '/s', '/c', ('"' + $cmdLine + '"'))
        $path = $env:ComSpec
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $path
    $psi.Arguments = (($argsList | ForEach-Object { Quote-MhArg ([string]$_) }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) { $psi.WorkingDirectory = $WorkingDirectory }
    if ($null -ne $EnvOverrides) {
        foreach ($key in $EnvOverrides.Keys) { $psi.EnvironmentVariables[[string]$key] = [string]$EnvOverrides[$key] }
    }
    $p = [System.Diagnostics.Process]::Start($psi)
    try {
        if ($null -ne $StdInText) {
            $p.StandardInput.Write($StdInText)
            $p.StandardInput.Close()
        } else {
            $p.StandardInput.Close()
        }
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutMs)) {
            try { $p.Kill() } catch { }
            Fail-Mh 2 "command timed out after ${TimeoutMs}ms: $FilePath"
        }
        $p.WaitForExit()
        $out = ''
        $err = ''
        try { $out = $outTask.Result } catch { $out = '' }
        try { $err = $errTask.Result } catch { $err = '' }
        return [ordered]@{ ExitCode = [int]$p.ExitCode; StdOut = [string]$out; StdErr = [string]$err }
    } finally {
        try { $p.Dispose() } catch { }
    }
}

function Get-MhOrcaCli {
    if (-not [string]::IsNullOrWhiteSpace($env:YANG_ORCA_CLI)) { return $env:YANG_ORCA_CLI }
    return 'orca'
}

function Invoke-MhOrcaRaw {
    param([string[]]$Arguments, [int]$TimeoutMs = 120000)
    return (Invoke-MhExe -FilePath (Get-MhOrcaCli) -Arguments $Arguments -TimeoutMs $TimeoutMs)
}

function Invoke-MhOrcaJson {
    param([string[]]$Arguments, [int]$TimeoutMs = 120000)
    $r = Invoke-MhOrcaRaw -Arguments $Arguments -TimeoutMs $TimeoutMs
    $text = ([string]$r.StdOut).Trim()
    $obj = $null
    try {
        if ($text.Length -gt 0) { $obj = $text | ConvertFrom-Json -ErrorAction Stop }
    } catch { $obj = $null }
    if ($null -eq $obj) {
        $preview = ''
        if ($text.Length -gt 0) { $preview = $text.Substring(0, [Math]::Min(300, $text.Length)) }
        Fail-Mh 2 "orca returned non-JSON output (exit $($r.ExitCode)): $preview" @{ Stderr = $r.StdErr }
    }
    return @{ Ok = (ConvertTo-MhBool (Get-MhProp $obj 'ok' $false)); Raw = $obj; ExitCode = $r.ExitCode; StdErr = $r.StdErr }
}

function Invoke-MhGit {
    param([string]$RepoPath, [string[]]$Arguments, [int]$TimeoutMs = 120000, [hashtable]$EnvOverrides = $null)
    $all = @('-C', $RepoPath) + @($Arguments)
    $envs = @{ GIT_TERMINAL_PROMPT = '0' }
    if ($null -ne $EnvOverrides) { foreach ($k in $EnvOverrides.Keys) { $envs[[string]$k] = [string]$EnvOverrides[$k] } }
    return (Invoke-MhExe -FilePath 'git' -Arguments $all -TimeoutMs $TimeoutMs -EnvOverrides $envs)
}

# ---------------------------------------------------------------------------
# Classification / estimates / guard
# ---------------------------------------------------------------------------

function Get-MhCommandProfile {
    param([string]$Command, $Cfg = $null)
    $cmd = Get-MhNormalizedCommand $Command
    $lc = (Get-MhCoreCommand $Command).ToLowerInvariant()
    $mem = 4096; $target = 2048; $eco = 'generic'; $kind = 'command'
    if ($lc -match '^cargo\s+test(\s|$)') {
        $eco = 'rust'; $kind = 'test'
        if ($lc -match '--no-run') { $mem = 4608; $target = 5120; $kind = 'compile-test' }
        else { $mem = 6144; $target = 5120; $kind = 'run-test' }
    } elseif ($lc -match '^cargo\s+(check|clippy)(\s|$)') {
        $eco = 'rust'; $mem = 2048; $target = 2048; $kind = 'check'
    } elseif ($lc -match '^cargo\s+(build|install|rustc)(\s|$)') {
        $eco = 'rust'; $mem = 4608; $target = 5120; $kind = 'build'
    } elseif ($lc -match '^(npm|pnpm|yarn|npx|bun)\s+') {
        $eco = 'node'; $mem = 4096; $target = 3072; $kind = 'node'
    } elseif ($lc -match '^node\s+') {
        $eco = 'node'; $mem = 2048; $target = 1024; $kind = 'node'
    } elseif ($lc -match '^go\s+(test|build|vet)(\s|$)') {
        $eco = 'go'; $mem = 3072; $target = 2048; $kind = 'go'
    } elseif ($lc -match '^dotnet\s+') {
        $eco = 'dotnet'; $mem = 4096; $target = 3072; $kind = 'dotnet'
    } elseif ($lc -match '^(mvn|gradle|gradlew)(\s|$)') {
        $eco = 'java'; $mem = 4096; $target = 3072; $kind = 'java'
    } elseif ($lc -match '^(pytest|python|python3)\s+') {
        $eco = 'python'; $mem = 2048; $target = 1024; $kind = 'python'
    } elseif ($lc -match '^(docker\s+build|docker\s+compose\s+build)') {
        $eco = 'docker'; $mem = 4096; $target = 2048; $kind = 'docker'
    }
    return [ordered]@{
        estimateMiB = $mem
        estimateTargetMiB = $target
        estimateSource = 'rule'
        ecosystem = $eco
        commandKind = $kind
        commandKey = $cmd
    }
}

function Test-MhKnownCommandLine {
    param([string]$Text)
    $t = $Text.Trim()
    if ($t.Length -eq 0) { return $false }
    $rx = '(?im)^\s*(cargo|rustc|npm|pnpm|yarn|npx|bun|node|go|dotnet|mvn|gradle|gradlew|pytest|python|python3|docker|tsc|vite|webpack|esbuild)\b'
    if ($t -match $rx) { return $true }
    # A command embedded after a short Chinese instruction is still a pure-command candidate.
    if ($t -match '(?i)\b(cargo\s+(check|test|build|clippy)|npm\s+(run|test|ci|install)|pnpm\s+(run|test|install)|go\s+(test|build|vet)|dotnet\s+(build|test)|mvn\s+|gradle\s+|pytest\b)') { return $true }
    return $false
}

function Get-MhRouteDecision {
    param([string]$Request, [string]$RepoPath = $null, $Cfg = $null)
    $text = ([string]$Request).Trim()
    if ($text.Length -eq 0) { Fail-Mh 2 'route requires --request or --request-file' }
    $lc = $text.ToLowerInvariant()
    $ecosystem = 'unknown'
    if (-not [string]::IsNullOrWhiteSpace($RepoPath)) {
        $rp = $RepoPath
        if (Test-Path -LiteralPath $rp) {
            if (Test-Path -LiteralPath (Join-Path $rp 'Cargo.toml')) { $ecosystem = 'rust' }
            elseif (Test-Path -LiteralPath (Join-Path $rp 'package.json')) { $ecosystem = 'node' }
            elseif (Test-Path -LiteralPath (Join-Path $rp 'go.mod')) { $ecosystem = 'go' }
            elseif (Test-Path -LiteralPath (Join-Path $rp 'pom.xml')) { $ecosystem = 'java' }
            elseif (Test-Path -LiteralPath (Join-Path $rp 'build.gradle')) { $ecosystem = 'java' }
            elseif (Test-Path -LiteralPath (Join-Path $rp 'pyproject.toml')) { $ecosystem = 'python' }
            elseif (Test-Path -LiteralPath (Join-Path $rp 'Dockerfile')) { $ecosystem = 'docker' }
        }
    }

    $reason = ''
    $kind = 'unknown'
    if ($lc -match '(?i)(\bdeploy\w*\b|\brelease\b|部署|上线|发布|git\s+push\b[^\r\n]*\bmaster\b|推送[^\r\n]*master|合并[^\r\n]*master\s*并推送)') {
        $kind = 'confirm'; $reason = 'confirmation_gate'
    } elseif ($lc -match '(?i)(批量|多个任务|多个子任务|分别分发|并行分发|批量分发|\bbatch\b)') {
        $kind = 'batch'; $reason = 'multiple_tasks_requested'
    } elseif ($lc -match '(?i)(修复|排查|实现|开发|重构|设计|优化|分析|改动|修改代码|新增功能|定位|\bfix\b|\bimplement\b|\brefactor\b|\bdebug\b|\bdesign\b|\binvestigate\b|\banalyze\b)') {
        $kind = 'needs-reasoning'; $reason = 'reasoning_verb'
    } elseif (Test-MhKnownCommandLine $text) {
        $kind = 'pure-command'; $reason = 'known_build_or_test_command'
    } else {
        $kind = 'unknown'; $reason = 'needs_classification'
    }

    $command = $null
    if ($kind -eq 'pure-command') {
        $m = [regex]::Match($text, '(?i)(cargo\s+(?:check|test|build|clippy)[^\r\n;]*|npm\s+(?:run\s+\S+|test|ci|install)[^\r\n;]*|pnpm\s+(?:run\s+\S+|test|install)[^\r\n;]*|yarn\s+(?:run\s+\S+|test|install)[^\r\n;]*|go\s+(?:test|build|vet)[^\r\n;]*|dotnet\s+(?:build|test)[^\r\n;]*|mvn\s+[^\r\n;]*|gradle\s+[^\r\n;]*|pytest[^\r\n;]*|python(?:3)?\s+[^\r\n;]*|docker\s+build[^\r\n;]*|node\s+[^\r\n;]*|npx\s+[^\r\n;]*|bun\s+[^\r\n;]*|tsc\b[^\r\n;]*|vite\b[^\r\n;]*|webpack\b[^\r\n;]*|esbuild\b[^\r\n;]*)')
        if ($m.Success) { $command = $m.Groups[1].Value.Trim() }
        else { $command = $text }
    }

    $route = 'ask'
    if ($kind -eq 'pure-command') { $route = 'dispatch' }
    elseif ($kind -eq 'needs-reasoning') { $route = 'handoff' }
    elseif ($kind -eq 'batch') { $route = 'batch' }
    elseif ($kind -eq 'confirm') { $route = 'confirm' }

    $profile = $null
    if ($null -ne $command) {
        $profile = Get-MhCommandProfile -Command $command -Cfg $Cfg
        if ($ecosystem -eq 'unknown') { $ecosystem = $profile.ecosystem }
    }

    return [ordered]@{
        kind = $kind
        route = $route
        reasonCode = $reason
        ecosystem = $ecosystem
        command = $command
        needsConfirmation = ($kind -eq 'confirm')
        profile = $profile
    }
}

function Get-MhGuardDecision {
    param([string]$Action, [string]$Branch, [bool]$Confirmed, [bool]$AutoCreated, [bool]$Merged, $Cfg)
    $act = ([string]$Action).Trim().ToLowerInvariant()
    $valid = @('commit', 'merge', 'push', 'pull', 'create', 'worktree', 'delete', 'force', 'reset', 'deploy')
    if ($valid -notcontains $act) { Fail-Mh 2 "unknown guard action: $Action" }
    $branchNorm = Get-MhNormalizedBranch $Branch
    $isProtected = $false
    if ($act -ne 'deploy') {
        if ([string]::IsNullOrWhiteSpace($branchNorm)) { Fail-Mh 2 "guard action '$act' requires --branch" }
        $isProtected = Test-MhProtectedBranch -Branch $branchNorm -Cfg $Cfg
    }
    $decision = 'deny'; $code = 12; $reasonCode = ''; $message = ''
    if ($act -eq 'deploy') {
        if ($Confirmed) { $decision = 'allow'; $code = 0; $reasonCode = 'confirmed_by_user'; $message = 'User confirmed deployment/release in this turn.' }
        else { $decision = 'stop'; $code = 10; $reasonCode = 'confirmation_required'; $message = 'Deployment/release requires explicit confirmation in the current turn.' }
    } elseif ($isProtected) {
        if ($act -in @('commit', 'merge')) {
            $decision = 'allow'; $code = 0; $reasonCode = 'protected_local_only'; $message = "Local $act on protected branch is allowed; push is not automatic."
        } elseif ($act -eq 'push') {
            if ($Confirmed) { $decision = 'allow'; $code = 0; $reasonCode = 'confirmed_by_user'; $message = 'User confirmed pushing the protected branch in this turn.' }
            else { $decision = 'stop'; $code = 10; $reasonCode = 'confirmation_required'; $message = 'Pushing a protected branch requires showing pending commits/diff and explicit confirmation in the current turn.' }
        } elseif ($act -in @('force', 'reset', 'delete')) {
            $decision = 'deny'; $code = 12; $reasonCode = 'protected_history_forbidden'; $message = "Action '$act' on a protected branch is never automated."
        } else {
            $decision = 'deny'; $code = 12; $reasonCode = 'protected_branch_action_forbidden'; $message = "Action '$act' directly targeting a protected branch is not automated."
        }
    } else {
        if ($act -eq 'delete') {
            if ($AutoCreated -or $Merged) {
                $decision = 'allow'; $code = 0; $reasonCode = 'non_protected_deletable'; $message = 'Deleting a non-protected automation-created or proven-merged branch is allowed.'
            } else {
                $decision = 'stop'; $code = 10; $reasonCode = 'unproven_branch_delete'; $message = 'Ordinary unmerged branches are preserved; pass --auto-created or --merged only when provable.'
            }
        } else {
            $decision = 'allow'; $code = 0; $reasonCode = 'non_protected_auto'; $message = "Non-protected branch action '$act' is allowed automatically."
        }
    }
    return [ordered]@{
        action = $act
        branch = $branchNorm
        protected = $isProtected
        decision = $decision
        allowed = ($decision -eq 'allow')
        exitCode = $code
        reasonCode = $reasonCode
        message = $message
    }
}

# ---------------------------------------------------------------------------
# Config-sensitive helpers
# ---------------------------------------------------------------------------

function Test-MhDiskPresent {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    return (Test-Path -LiteralPath $Path)
}

function Get-MhDiskFreeMiB {
    param([string]$Path)
    try {
        if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
        $full = $Path
        if (-not [System.IO.Path]::IsPathRooted($full)) { $full = (Get-Location).ProviderPath }
        $drive = [System.IO.Path]::GetPathRoot($full)
        if ([string]::IsNullOrWhiteSpace($drive)) { return $null }
        $name = $drive.TrimEnd('\').TrimEnd(':')
        $d = Get-PSDrive -Name $name -ErrorAction Stop
        if ($null -ne $d.Free) { return [math]::Round([double]$d.Free / 1MB, 1) }
    } catch { }
    return $null
}

function Get-MhSensitiveHit {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    if ($Text -match '(?m)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----') { return 'private_key_block' }
    if ($Text -match '\bAKIA[0-9A-Z]{16}\b') { return 'aws_access_key' }
    if ($Text -match '\bgh[pousr]_[A-Za-z0-9]{20,}\b') { return 'github_token' }
    if ($Text -match '\bsk-[A-Za-z0-9_-]{20,}\b') { return 'api_token' }
    $rx = [regex]::new('(?im)^\s*([A-Za-z0-9_.-]*(?:password|passwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|credential)[A-Za-z0-9_.-]*)\s*[:=]\s*["'']?([^\s"''#,;]+)')
    foreach ($m in $rx.Matches($Text)) {
        $v = $m.Groups[2].Value.Trim()
        if ($v.Length -ge 12 -and $v -notmatch '(?i)^(\$\{|<|%|env|none|null|example|placeholder|changeme|your[_-]|test|dummy|postgres|mysql|root|localhost)') {
            return ('sensitive_assignment:' + $m.Groups[1].Value)
        }
    }
    return $null
}

function Get-MhTemplateCandidates {
    param([string]$TargetName = 'config.toml')
    if ($TargetName -eq 'config.toml') {
        return @('config.example.toml', 'config.toml.example', 'config.sample.toml', 'config.template.toml', 'config/config.example.toml', 'config.example.json', 'config.example.yaml', 'config.example.yml')
    }
    return @(($TargetName + '.example'), ($TargetName + '.sample'), ($TargetName + '.template'))
}

function Get-MhHashSha256Hex {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-MhToolchainCheckLocal {
    param([string]$Path, [string]$Ecosystem)
    $commands = @()
    if ($Ecosystem -eq 'rust') { $commands = @('cargo', 'rustc') }
    elseif ($Ecosystem -eq 'node') { $commands = @('node', 'npm') }
    elseif ($Ecosystem -eq 'go') { $commands = @('go') }
    elseif ($Ecosystem -eq 'dotnet') { $commands = @('dotnet') }
    elseif ($Ecosystem -eq 'java') { $commands = @('java') }
    elseif ($Ecosystem -eq 'python') { $commands = @('python') }
    elseif ($Ecosystem -eq 'docker') { $commands = @('docker') }
    $missing = New-Object System.Collections.ArrayList
    $versions = New-Object System.Collections.ArrayList
    foreach ($c in $commands) {
        $cmd = Get-Command $c -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $cmd) { [void]$missing.Add($c); continue }
        $ver = ''
        try {
            $r = Invoke-MhExe -FilePath $cmd.Source -Arguments @('--version') -TimeoutMs 8000
            if ($r.ExitCode -eq 0) {
                $line = (([string]$r.StdOut) -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -First 1
                if ($line) { $ver = $line.Trim() }
            }
        } catch { }
        if ($ver.Length -eq 0) { $ver = $c }
        [void]$versions.Add($ver)
    }
    return [ordered]@{
        ok = ($missing.Count -eq 0)
        commands = $commands
        missing = @($missing.ToArray())
        versions = @($versions.ToArray())
        toolchain = (@($versions.ToArray()) -join '; ')
    }
}

function Get-MhEcosystemLocal {
    param([string]$Path)
    if (Test-Path -LiteralPath (Join-Path $Path 'Cargo.toml')) { return 'rust' }
    if (Test-Path -LiteralPath (Join-Path $Path 'package.json')) { return 'node' }
    if (Test-Path -LiteralPath (Join-Path $Path 'go.mod')) { return 'go' }
    if (Test-Path -LiteralPath (Join-Path $Path 'pom.xml')) { return 'java' }
    if (Test-Path -LiteralPath (Join-Path $Path 'build.gradle')) { return 'java' }
    if (Test-Path -LiteralPath (Join-Path $Path 'pyproject.toml')) { return 'python' }
    if (Test-Path -LiteralPath (Join-Path $Path 'Dockerfile')) { return 'docker' }
    $csproj = @(Get-ChildItem -LiteralPath $Path -Filter '*.csproj' -File -ErrorAction SilentlyContinue)
    if ($csproj.Count -gt 0) { return 'dotnet' }
    return 'generic'
}

function Invoke-MhPreflightLocal {
    param([hashtable]$InputObj)
    $path = [string]$InputObj['path']
    $hostLabel = [string]$InputObj['host']
    if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path -PathType Container)) {
        Fail-Mh 2 "preflight path does not exist: $path"
    }
    $path = (Resolve-Path -LiteralPath $path).ProviderPath
    $steps = New-Object System.Collections.ArrayList
    $blocked = New-Object System.Collections.ArrayList
    $eco = Get-MhEcosystemLocal $path
    $requireConfig = ConvertTo-MhBool $InputObj['requireConfig'] $false
    $requireFiles = @(Get-MhArray $InputObj['requireFiles'])
    $taskId = [string]$InputObj['taskId']
    $purpose = [string]$InputObj['purpose']
    if ([string]::IsNullOrWhiteSpace($purpose)) { $purpose = 'task dependency' }

    [void]$steps.Add([ordered]@{ step = 'repo'; status = 'ok'; detail = "path exists: $path" })

    $tool = $null
    if ($eco -ne 'generic') {
        $tool = Get-MhToolchainCheckLocal -Path $path -Ecosystem $eco
        $tStatus = 'ok'
        if (-not $tool.ok) {
            $tStatus = 'missing'
            $missing = @($tool.missing)
            [void]$blocked.Add([ordered]@{ kind = 'toolchain_missing'; host = $hostLabel; path = $path; ecosystem = $eco; missingCommands = $missing; purpose = 'toolchain required for ' + $eco })
        }
        [void]$steps.Add([ordered]@{ step = 'toolchain'; status = $tStatus; ecosystem = $eco; detail = $tool.toolchain; missing = @($tool.missing) })
    } else {
        [void]$steps.Add([ordered]@{ step = 'toolchain'; status = 'skipped'; ecosystem = 'generic'; detail = 'no known ecosystem marker in path' })
    }

    $cfgPath = Join-Path $path 'config.toml'
    $testConfig = [ordered]@{ path = $cfgPath; status = 'not_required'; sourceTemplate = $null; sha256 = $null }
    if (Test-Path -LiteralPath $cfgPath -PathType Leaf) {
        $bytes = [System.IO.File]::ReadAllBytes($cfgPath)
        $testConfig.status = 'present'
        $testConfig.sha256 = Get-MhHashSha256Hex $bytes
        [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'present'; path = $cfgPath; detail = 'config.toml already exists; left untouched' })
    } elseif ($requireConfig) {
        $templateRel = $null
        foreach ($cand in (Get-MhTemplateCandidates 'config.toml')) {
            $full = Join-Path $path $cand
            if (Test-Path -LiteralPath $full -PathType Leaf) { $templateRel = $cand; break }
        }
        if ($null -eq $templateRel) {
            $testConfig.status = 'missing'
            [void]$blocked.Add([ordered]@{ kind = 'test_config_missing'; host = $hostLabel; path = $cfgPath; missingFiles = @('config.toml'); templateSearched = @('config.example.toml', 'config.toml.example', 'config.sample.toml', 'config.template.toml'); purpose = $purpose; taskId = $taskId })
            [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'missing'; path = $cfgPath; detail = 'config.toml missing and no safe template/example found' })
        } else {
            $tplPath = Join-Path $path $templateRel
            $tplBytes = [System.IO.File]::ReadAllBytes($tplPath)
            $tplText = [System.Text.Encoding]::UTF8.GetString($tplBytes)
            $hit = Get-MhSensitiveHit $tplText
            if ($null -ne $hit) {
                $testConfig.status = 'unsafe_template'
                $testConfig.sourceTemplate = $templateRel
                [void]$blocked.Add([ordered]@{ kind = 'test_config_unsafe_template'; host = $hostLabel; path = $cfgPath; template = $templateRel; reason = $hit; purpose = $purpose; taskId = $taskId })
                [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'unsafe_template'; path = $cfgPath; detail = "template $templateRel looks sensitive ($hit); not copied" })
            } else {
                [System.IO.File]::WriteAllBytes($cfgPath, $tplBytes)
                $testConfig.status = 'created'
                $testConfig.sourceTemplate = $templateRel
                $testConfig.sha256 = Get-MhHashSha256Hex $tplBytes
                [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'created'; path = $cfgPath; sourceTemplate = $templateRel; sha256 = $testConfig.sha256; detail = 'test-only config created from template; not committed' })
            }
        }
    } else {
        [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'not_required'; path = $cfgPath; detail = 'no config requirement for this task' })
    }

    $missingReq = New-Object System.Collections.ArrayList
    if ($requireFiles.Count -gt 0) {
        foreach ($rel in $requireFiles) {
            $r = [string]$rel
            if ([string]::IsNullOrWhiteSpace($r)) { continue }
            $full = $r
            if (-not [System.IO.Path]::IsPathRooted($full)) { $full = Join-Path $path $r }
            if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { [void]$missingReq.Add($r) }
        }
    }
    if ($missingReq.Count -gt 0) {
        [void]$blocked.Add([ordered]@{ kind = 'sensitive_file_missing'; host = $hostLabel; path = $path; missingFiles = @($missingReq.ToArray()); purpose = $purpose; taskId = $taskId })
        [void]$steps.Add([ordered]@{ step = 'required_files'; status = 'missing'; missing = @($missingReq.ToArray()); detail = 'required dependency file(s) missing; do not copy secrets automatically' })
    } else {
        [void]$steps.Add([ordered]@{ step = 'required_files'; status = 'ok'; detail = 'no required dependency file is missing' })
    }

    $blockedArr = @($blocked.ToArray())
    return [ordered]@{
        ok = ($blockedArr.Count -eq 0)
        host = $hostLabel
        path = $path
        ecosystem = $eco
        toolchain = if ($null -ne $tool) { $tool.toolchain } else { '' }
        steps = @($steps.ToArray())
        blocked = $blockedArr
        testConfig = $testConfig
    }
}

# ---------------------------------------------------------------------------
# Payload framing for Orca terminals
# ---------------------------------------------------------------------------

function ConvertTo-MhPayloadEnvelope {
    param([string]$Body, $InputObject)
    $inJson = ''
    if ($null -ne $InputObject) { $inJson = ($InputObject | ConvertTo-Json -Depth 12 -Compress) }
    $inB64 = ''
    if ($inJson.Length -gt 0) { $inB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($inJson)) }
    $template = @'
$ErrorActionPreference = 'Stop'
$MH_INPUT = $null
if ('__INPUT_B64__'.Length -gt 0) {
    $MH_INPUT = (([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('__INPUT_B64__'))) | ConvertFrom-Json)
}
function Send-MhOut {
    param($obj)
    $json = $obj | ConvertTo-Json -Depth 14 -Compress
    $b = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($json))
    $i = 0
    while ($i -lt $b.Length) {
        $len = [Math]::Min(48, $b.Length - $i)
        [Console]::Out.WriteLine('MH_CHUNK:' + $b.Substring($i, $len))
        $i += $len
    }
    [Console]::Out.WriteLine('MH_DONE:ok')
}
try {
__BODY__
} catch {
    $err = [ordered]@{ ok = $false; fatal = $true; error = [ordered]@{ message = $_.Exception.Message; line = $_.InvocationInfo.ScriptLineNumber } }
    Send-MhOut $err
}
'@
    return $template.Replace('__INPUT_B64__', $inB64).Replace('__BODY__', $Body)
}

function New-MhTerminalCommandText {
    param([string]$PayloadScript)
    $bytes = [System.Text.Encoding]::Unicode.GetBytes($PayloadScript)
    $b64 = [Convert]::ToBase64String($bytes)
    return ('powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand ' + $b64)
}

function New-MhPayloadChunks {
    param($Object)
    $json = $Object | ConvertTo-Json -Depth 14 -Compress
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($json))
    return $b64
}

function Get-MhTerminalTail {
    param($HostInfo, [string]$Handle)
    $args = @('terminal', 'read', '--terminal', $Handle, '--limit', '500', '--json')
    if (-not [string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
        $args = @('terminal', 'read', '--environment', $HostInfo['envName'], '--terminal', $Handle, '--limit', '500', '--json')
    }
    $r = Invoke-MhOrcaRaw -Arguments $args -TimeoutMs 30000
    $text = ([string]$r.StdOut).Trim()
    if ($text.Length -eq 0) { return [ordered]@{ ok = $false; tail = @(); error = $r.StdErr } }
    $obj = $null
    try { $obj = $text | ConvertFrom-Json -ErrorAction Stop } catch { return [ordered]@{ ok = $false; tail = @(); error = $text } }
    if (-not (Get-MhProp $obj 'ok' $false)) { return [ordered]@{ ok = $false; tail = @(); error = (Get-MhProp $obj 'error') } }
    $term = Get-MhProp (Get-MhProp $obj 'result') 'terminal'
    $tail = @(Get-MhArray (Get-MhProp $term 'tail' @()))
    return [ordered]@{ ok = $true; tail = $tail; raw = $obj }
}

function Read-MhPayloadFromTail {
    param([string[]]$Tail)
    $chunks = New-Object System.Text.StringBuilder
    $done = $false
    foreach ($line in @($Tail)) {
        $s = [string]$line
        foreach ($m in [regex]::Matches($s, 'MH_CHUNK:([A-Za-z0-9+/=]+)')) { [void]$chunks.Append($m.Groups[1].Value) }
        if ($s -match 'MH_DONE:') { $done = $true }
    }
    if (-not $done) { return $null }
    if ($chunks.Length -eq 0) { return [ordered]@{ ok = $false; fatal = $true; error = [ordered]@{ message = 'payload finished without data' } } }
    try {
        $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($chunks.ToString()))
        return ($json | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        return [ordered]@{ ok = $false; fatal = $true; error = [ordered]@{ message = ('could not decode payload result: ' + $_.Exception.Message) } }
    }
}

function Close-MhTerminal {
    param($HostInfo, [string]$Handle)
    $args = @('terminal', 'close', '--terminal', $Handle, '--json')
    if (-not [string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
        $args = @('terminal', 'close', '--environment', $HostInfo['envName'], '--terminal', $Handle, '--json')
    }
    try { [void](Invoke-MhOrcaRaw -Arguments $args -TimeoutMs 30000) } catch { }
}

function Start-MhHostPayload {
    param($HostInfo, [string]$WorktreePath, [string]$PayloadScript, [string]$Title = 'mh')
    if ([string]::IsNullOrWhiteSpace($WorktreePath)) { Fail-Mh 2 'host payload requires a worktree path' }
    $cmdText = New-MhTerminalCommandText $PayloadScript
    $args = @('terminal', 'create')
    if (-not [string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
        $args += @('--environment', $HostInfo['envName'])
    }
    $args += @('--worktree', ('path:' + $WorktreePath), '--title', $Title, '--command', $cmdText, '--json')
    $r = Invoke-MhOrcaJson -Arguments $args -TimeoutMs 60000
    if (-not $r.Ok) { Fail-Mh 2 'orca terminal create failed' @{ host = $HostInfo['name']; error = (Get-MhProp $r.Raw 'error') } }
    $term = Get-MhProp (Get-MhProp $r.Raw 'result') 'terminal'
    $handle = [string](Get-MhProp $term 'handle' '')
    if ([string]::IsNullOrWhiteSpace($handle)) { Fail-Mh 2 'orca terminal create returned no handle' }
    return $handle
}

function Get-MhHostPayloadIfDone {
    param($HostInfo, [string]$Handle)
    $rr = Get-MhTerminalTail -HostInfo $HostInfo -Handle $Handle
    if (-not $rr.ok) { return $null }
    return (Read-MhPayloadFromTail -Tail $rr.tail)
}

function Invoke-MhHostPayload {
    param($HostInfo, [string]$WorktreePath, [string]$PayloadScript, [int]$TimeoutSec = 180, [string]$Title = 'mh')
    $handle = Start-MhHostPayload -HostInfo $HostInfo -WorktreePath $WorktreePath -PayloadScript $PayloadScript -Title $Title
    try {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
            $res = Get-MhHostPayloadIfDone -HostInfo $HostInfo -Handle $handle
            if ($null -ne $res) { return $res }
            Start-Sleep -Milliseconds 800
        }
        Fail-Mh 2 ("timed out waiting for host payload after ${TimeoutSec}s") @{ host = $HostInfo['name']; handle = $handle }
    } finally {
        Close-MhTerminal -HostInfo $HostInfo -Handle $handle
    }
}

# ---------------------------------------------------------------------------
# Argus probes
# ---------------------------------------------------------------------------

function Find-MhArgusExe {
    if (-not [string]::IsNullOrWhiteSpace($env:YANG_ARGUS_EXE)) { return $env:YANG_ARGUS_EXE }
    $candidates = New-Object System.Collections.ArrayList
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) { [void]$candidates.Add((Join-Path $env:ProgramFiles 'Argus\argus.exe')) }
    if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) { [void]$candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'Argus\argus.exe')) }
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
    $cmd = Get-Command 'argus.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $cmd) { return $cmd.Source }
    return $null
}

function Get-MhArgusOverviewViaFiles {
    param([string]$Exe, [int]$TimeoutMs = 9000)
    if ([string]::IsNullOrWhiteSpace($Exe) -or -not (Test-Path -LiteralPath $Exe)) { throw (New-Object System.Exception('argus.exe not found')) }
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('yang-mh-argus-' + [Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Force -Path $dir)
    try {
        $in = Join-Path $dir 'rpc-in.jsonl'
        $out = Join-Path $dir 'rpc-out.jsonl'
        $err = Join-Path $dir 'rpc-err.txt'
        $lines = @(
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"yang-multi-host-collab","version":"1.0"}}}',
            '{"jsonrpc":"2.0","method":"notifications/initialized"}',
            '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_overview","arguments":{}}}'
        )
        [System.IO.File]::WriteAllBytes($in, [System.Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n"))
        $p = Start-Process -FilePath $Exe -ArgumentList '--mcp' -RedirectStandardInput $in -RedirectStandardOutput $out -RedirectStandardError $err -NoNewWindow -PassThru
        $finished = $p.WaitForExit($TimeoutMs)
        if (-not $finished) {
            try { $p.Kill() } catch { }
            throw (New-Object System.Exception('argus get_overview timed out'))
        }
        $text = ''
        if (Test-Path -LiteralPath $out) { $text = [System.IO.File]::ReadAllText($out, [System.Text.Encoding]::UTF8) }
        $text = $text.TrimStart([char]0xFEFF)
        $resp = $null
        foreach ($ln in ($text -split "`r?`n")) {
            $t = ([string]$ln).Trim()
            if ($t.Length -eq 0) { continue }
            $o = $null
            try { $o = $t | ConvertFrom-Json -ErrorAction Stop } catch { continue }
            $rid = Get-MhProp $o 'id' $null
            if ($null -ne $rid -and ([string]$rid) -eq '2') { $resp = $o; break }
        }
        if ($null -eq $resp) {
            $errTail = ''
            if (Test-Path -LiteralPath $err) { $errTail = ([System.IO.File]::ReadAllText($err)).Trim() }
            if ($errTail.Length -gt 160) { $errTail = $errTail.Substring(0, 160) }
            throw (New-Object System.Exception('argus get_overview returned no response' + $(if ($errTail.Length -gt 0) { ': ' + $errTail } else { '' })))
        }
        $rpcErr = Get-MhProp $resp 'error' $null
        if ($null -ne $rpcErr) { throw (New-Object System.Exception('argus error: ' + [string](Get-MhProp $rpcErr 'message' ''))) }
        $content = Get-MhArray (Get-MhProp (Get-MhProp $resp 'result') 'content' @())
        if ($content.Count -eq 0) { throw (New-Object System.Exception('argus get_overview returned no content')) }
        $payloadText = [string](Get-MhProp $content[0] 'text' '')
        if ([string]::IsNullOrWhiteSpace($payloadText)) { throw (New-Object System.Exception('argus get_overview returned empty text')) }
        return ($payloadText | ConvertFrom-Json -ErrorAction Stop)
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-MhArgusOverviewLocal {
    param([int]$TimeoutMs = 9000)
    return (Get-MhArgusOverviewViaFiles -Exe (Find-MhArgusExe) -TimeoutMs $TimeoutMs)
}

function Convert-MhArgusOverview {
    param($Overview, [string]$DiskPath = $null, [string]$Warning = $null)
    $mem = Get-MhProp $Overview 'memory' $null
    $cpu = Get-MhProp $Overview 'cpu' $null
    $procs = Get-MhProp $Overview 'processes' $null
    $hist = Get-MhProp $Overview 'history' $null
    $avail = Get-MhProp $mem 'availableMiB' $null
    if ($null -eq $avail) { throw (New-Object System.Exception('argus overview has no memory.availableMiB')) }
    $disk = $null
    if (-not [string]::IsNullOrWhiteSpace($DiskPath)) { $disk = Get-MhDiskFreeMiB $DiskPath }
    return [ordered]@{
        source = 'argus'
        availableMiB = [math]::Round([double]$avail, 1)
        totalMiB = if ($null -ne (Get-MhProp $mem 'totalMiB' $null)) { [math]::Round([double](Get-MhProp $mem 'totalMiB'), 1) } else { $null }
        usedPercent = if ($null -ne (Get-MhProp $mem 'usedPercent' $null)) { [math]::Round([double](Get-MhProp $mem 'usedPercent'), 1) } else { $null }
        cpuPercent = if ($null -ne (Get-MhProp $cpu 'usagePercent' $null)) { [math]::Round([double](Get-MhProp $cpu 'usagePercent'), 1) } else { $null }
        logicalProcessors = Get-MhProp $cpu 'logicalProcessors' $null
        processCount = Get-MhProp $procs 'count' $null
        diskFreeMiB = $disk
        historyFrom = Get-MhProp $hist 'from' $null
        warning = $Warning
    }
}

function Get-MhOrcaDiagnosticsFallback {
    param($HostInfo)
    $args = @('diagnostics', 'memory', '--json')
    if (-not [string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
        $args = @('diagnostics', 'memory', '--environment', $HostInfo['envName'], '--json')
    }
    $r = Invoke-MhOrcaJson -Arguments $args -TimeoutMs 60000
    if (-not $r.Ok) { throw (New-Object System.Exception('orca diagnostics memory failed')) }
    $hostData = Get-MhProp (Get-MhProp $r.Raw 'result') 'host' $null
    $availBytes = Get-MhProp $hostData 'availableMemory' (Get-MhProp $hostData 'freeMemory' $null)
    if ($null -eq $availBytes) { throw (New-Object System.Exception('orca diagnostics host has no memory data')) }
    $availMiB = [math]::Round([double]$availBytes / 1MB, 1)
    $usedPct = Get-MhProp $hostData 'memoryUsagePercent' $null
    $cpuPct = Get-MhProp $hostData 'totalCpu' $null
    return [ordered]@{
        source = 'orca-diagnostics'
        availableMiB = $availMiB
        totalMiB = if ($null -ne (Get-MhProp $hostData 'totalMemory' $null)) { [math]::Round([double](Get-MhProp $hostData 'totalMemory') / 1MB, 1) } else { $null }
        usedPercent = if ($null -ne $usedPct) { [math]::Round([double]$usedPct, 1) } else { $null }
        cpuPercent = if ($null -ne $cpuPct) { [math]::Round([double]$cpuPct, 1) } else { $null }
        logicalProcessors = Get-MhProp $hostData 'cpuCoreCount' $null
        processCount = $null
        diskFreeMiB = $null
        historyFrom = $null
        warning = 'Argus unavailable; fallback to orca diagnostics memory (point-in-time heavy probe)'
    }
}

function New-MhArgusProbeBody {
    $body = @'
$exe = $null
if ($env:YANG_ARGUS_EXE) { $exe = $env:YANG_ARGUS_EXE }
if (-not $exe) {
    $cands = @()
    if ($env:ProgramFiles) { $cands += (Join-Path $env:ProgramFiles 'Argus\argus.exe') }
    if (${env:ProgramFiles(x86)}) { $cands += (Join-Path ${env:ProgramFiles(x86)} 'Argus\argus.exe') }
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { $exe = $c; break } }
}
if (-not $exe) {
    $cmd = Get-Command 'argus.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $exe = $cmd.Source }
}
if (-not $exe) { throw 'argus.exe not found on target host' }
$dir = Join-Path ([System.IO.Path]::GetTempPath()) ('yang-mh-argus-' + [Guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Force -Path $dir)
try {
    $inFile = Join-Path $dir 'rpc-in.jsonl'
    $outFile = Join-Path $dir 'rpc-out.jsonl'
    $errFile = Join-Path $dir 'rpc-err.txt'
    $rpcLines = @(
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"yang-multi-host-collab","version":"1.0"}}}',
        '{"jsonrpc":"2.0","method":"notifications/initialized"}',
        '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_overview","arguments":{}}}'
    )
    [System.IO.File]::WriteAllBytes($inFile, [System.Text.Encoding]::UTF8.GetBytes(($rpcLines -join "`n") + "`n"))
    $p = Start-Process -FilePath $exe -ArgumentList '--mcp' -RedirectStandardInput $inFile -RedirectStandardOutput $outFile -RedirectStandardError $errFile -NoNewWindow -PassThru
    $finished = $p.WaitForExit(12000)
    if (-not $finished) { try { $p.Kill() } catch { }; throw 'argus get_overview timed out' }
    $respText = ''
    if (Test-Path -LiteralPath $outFile) { $respText = [System.IO.File]::ReadAllText($outFile, [System.Text.Encoding]::UTF8) }
    $respText = $respText.TrimStart([char]0xFEFF)
    $resp = $null
    foreach ($rln in ($respText -split "`r?`n")) {
        $rt = ([string]$rln).Trim()
        if ($rt.Length -eq 0) { continue }
        $ro = $null
        try { $ro = $rt | ConvertFrom-Json -ErrorAction Stop } catch { continue }
        $rid = $null
        if ($null -ne $ro.PSObject.Properties['id']) { $rid = $ro.id }
        if ($null -ne $rid -and ([string]$rid) -eq '2') { $resp = $ro; break }
    }
    if ($null -eq $resp) { throw 'argus get_overview returned no response' }
    $rpcErr = $null
    if ($null -ne $resp.PSObject.Properties['error']) { $rpcErr = $resp.error }
    if ($null -ne $rpcErr) { throw ('argus error: ' + [string]$rpcErr.message) }
    $content = @($resp.result.content)
    if ($content.Count -eq 0) { throw 'argus overview has no content' }
    $ov = ([string]$content[0].text) | ConvertFrom-Json -ErrorAction Stop
    $disk = $null
    $pth = [string]$MH_INPUT.diskPath
    if ($pth.Length -gt 0) {
        try {
            $root = [System.IO.Path]::GetPathRoot($pth)
            $name = $root.TrimEnd('\').TrimEnd(':')
            $d = Get-PSDrive -Name $name -ErrorAction Stop
            if ($null -ne $d.Free) { $disk = [math]::Round([double]$d.Free / 1MB, 1) }
        } catch { }
    }
    $out = [ordered]@{
        ok = $true
        source = 'argus'
        availableMiB = [math]::Round([double]$ov.memory.availableMiB, 1)
        totalMiB = if ($null -ne $ov.memory.totalMiB) { [math]::Round([double]$ov.memory.totalMiB, 1) } else { $null }
        usedPercent = if ($null -ne $ov.memory.usedPercent) { [math]::Round([double]$ov.memory.usedPercent, 1) } else { $null }
        cpuPercent = if ($null -ne $ov.cpu.usagePercent) { [math]::Round([double]$ov.cpu.usagePercent, 1) } else { $null }
        logicalProcessors = if ($null -ne $ov.cpu.logicalProcessors) { $ov.cpu.logicalProcessors } else { $null }
        processCount = if ($null -ne $ov.processes.count) { $ov.processes.count } else { $null }
        diskFreeMiB = $disk
        historyFrom = if ($null -ne $ov.history.from) { $ov.history.from } else { $null }
    }
    Send-MhOut $out
} finally {
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
}
'@
    return $body
}

function Get-MhHostResources {
    param($HostInfo, [string]$WorktreeHint = $null)
    $hostLabel = [string]$HostInfo['name']
    if ([string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
        try {
            $ov = Get-MhArgusOverviewLocal
            return (Convert-MhArgusOverview -Overview $ov -DiskPath $WorktreeHint -Warning $null)
        } catch { }
        try { return (Get-MhOrcaDiagnosticsFallback -HostInfo $HostInfo) } catch { return $null }
    }
    # Remote Windows host: probe Argus over an Orca terminal.
    try {
        if (-not [string]::IsNullOrWhiteSpace($WorktreeHint)) {
            $envPayload = ConvertTo-MhPayloadEnvelope -Body (New-MhArgusProbeBody) -InputObject @{ diskPath = $WorktreeHint }
            $res = Invoke-MhHostPayload -HostInfo $HostInfo -WorktreePath $WorktreeHint -PayloadScript $envPayload -TimeoutSec 45 -Title 'mh-argus'
            if ($null -ne $res -and (Get-MhProp $res 'ok' $false) -and $null -ne (Get-MhProp $res 'availableMiB' $null)) {
                return $res
            }
        }
    } catch { }
    try { return (Get-MhOrcaDiagnosticsFallback -HostInfo $HostInfo) } catch { return $null }
}

# ---------------------------------------------------------------------------
# Host / project discovery
# ---------------------------------------------------------------------------

function Convert-MhProjectSetups {
    param($SetupsRaw)
    $out = New-Object System.Collections.ArrayList
    foreach ($s in @(Get-MhArray $SetupsRaw)) {
        [void]$out.Add([ordered]@{
            projectId = [string](Get-MhProp $s 'projectId' '')
            repoId = [string](Get-MhProp $s 'repoId' '')
            displayName = [string](Get-MhProp $s 'displayName' '')
            path = [string](Get-MhProp $s 'path' '')
            setupState = [string](Get-MhProp $s 'setupState' '')
            kind = [string](Get-MhProp $s 'kind' '')
        })
    }
    return ,@($out.ToArray())
}

function Get-MhHostsFromProbeFile {
    param([string]$ProbeFile)
    $data = Read-MhJsonFile $ProbeFile
    $hosts = New-Object System.Collections.ArrayList
    foreach ($h in @(Get-MhArray (Get-MhProp $data 'hosts' @()))) {
        $name = [string](Get-MhProp $h 'name' (Get-MhProp $h 'host' ''))
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $kind = [string](Get-MhProp $h 'kind' '')
        if ([string]::IsNullOrWhiteSpace($kind)) { $kind = if ($name -eq 'local') { 'local' } else { 'environment' } }
        $envName = $null
        if ($kind -eq 'environment') { $envName = $name }
        $projects = @()
        foreach ($p in @(Get-MhArray (Get-MhProp $h 'projects' @()))) {
            $projects += [ordered]@{
                projectId = [string](Get-MhProp $p 'projectId' '')
                repoId = [string](Get-MhProp $p 'repoId' '')
                displayName = [string](Get-MhProp $p 'displayName' (Get-MhProp $p 'name' ''))
                path = [string](Get-MhProp $p 'path' '')
                setupState = [string](Get-MhProp $p 'setupState' 'ready')
                kind = [string](Get-MhProp $p 'kind' 'git')
            }
        }
        [void]$hosts.Add([ordered]@{
            name = $name
            kind = $kind
            id = [string](Get-MhProp $h 'id' $name)
            envName = $envName
            platform = [string](Get-MhProp $h 'platform' 'win32')
            selector = [string](Get-MhProp $h 'selector' '')
            availableMiB = Get-MhProp $h 'availableMiB' $null
            totalMiB = Get-MhProp $h 'totalMiB' $null
            usedPercent = Get-MhProp $h 'usedPercent' $null
            cpuPercent = Get-MhProp $h 'cpuPercent' $null
            processCount = Get-MhProp $h 'processCount' $null
            diskFreeMiB = Get-MhProp $h 'diskFreeMiB' $null
            source = 'probe-file'
            warning = $null
            projects = $projects
        })
    }
    return ,@($hosts.ToArray())
}

function Get-MhLocalHostEntry {
    param([string]$RepoPath = '')
    $entry = [ordered]@{
        name = 'local'
        kind = 'local'
        id = 'local'
        envName = $null
        platform = 'win32'
        selector = '--host local'
        availableMiB = $null
        totalMiB = $null
        usedPercent = $null
        cpuPercent = $null
        processCount = $null
        diskFreeMiB = $null
        source = $null
        warning = $null
        projects = @()
        inventoryWarnings = @()
    }
    $hint = $RepoPath
    if ([string]::IsNullOrWhiteSpace($hint) -and -not [string]::IsNullOrWhiteSpace($env:YANG_MH_LOCAL_REPO_HINT)) { $hint = $env:YANG_MH_LOCAL_REPO_HINT }
    try {
        $res = Get-MhHostResources -HostInfo $entry -WorktreeHint $hint
        if ($null -ne $res) {
            foreach ($k in @('availableMiB', 'totalMiB', 'usedPercent', 'cpuPercent', 'processCount', 'diskFreeMiB', 'source', 'warning')) {
                $v = Get-MhProp $res $k $null
                if ($null -ne $v -or $k -eq 'warning') { $entry[$k] = $v }
            }
        }
    } catch { }
    return $entry
}

function Get-MhHostInventoryLive {
    param([switch]$IncludeResources, [string]$WorktreeHintForRemote = $null, [switch]$NoResources)
    $hl = Invoke-MhOrcaJson -Arguments @('host', 'list', '--json') -TimeoutMs 30000
    if (-not $hl.Ok) { Fail-Mh 2 'orca host list failed' @{ error = (Get-MhProp $hl.Raw 'error') } }
    $rawHosts = @(Get-MhArray (Get-MhProp (Get-MhProp $hl.Raw 'result') 'hosts' @()))
    $hosts = New-Object System.Collections.ArrayList
    foreach ($h in $rawHosts) {
        $kind = [string](Get-MhProp $h 'kind' 'environment')
        $id = [string](Get-MhProp $h 'id' '')
        $rawName = [string](Get-MhProp $h 'name' '')
        $name = $rawName
        $envName = $null
        if ($kind -eq 'local') { $name = 'local'; $envName = $null }
        else { $envName = if ($rawName.Length -gt 0) { $rawName } else { $id } }
        $platform = [string](Get-MhProp $h 'platform' '')
        $setupArgs = @('project', 'setups')
        if ($envName) { $setupArgs += @('--environment', $envName) }
        $setupArgs += '--json'
        $projects = @()
        try {
            $sr = Invoke-MhOrcaJson -Arguments $setupArgs -TimeoutMs 60000
            if ($sr.Ok) { $projects = Convert-MhProjectSetups (Get-MhProp (Get-MhProp $sr.Raw 'result') 'setups' @()) }
        } catch { }
        $entry = [ordered]@{
            name = $name
            kind = $kind
            id = $id
            envName = $envName
            platform = $platform
            selector = [string](Get-MhProp $h 'selector' $name)
            availableMiB = $null
            totalMiB = $null
            usedPercent = $null
            cpuPercent = $null
            processCount = $null
            diskFreeMiB = $null
            source = $null
            warning = $null
            projects = $projects
        }
        if ($kind -ne 'local' -and [string]::IsNullOrWhiteSpace($platform)) {
            try {
                $el = Invoke-MhOrcaJson -Arguments @('environment', 'list', '--json') -TimeoutMs 30000
                foreach ($e in @(Get-MhArray (Get-MhProp (Get-MhProp $el.Raw 'result') 'environments' @()))) {
                    if ([string](Get-MhProp $e 'id' '') -eq $id) { $entry.platform = [string](Get-MhProp $e 'hostPlatform' $platform); break }
                }
            } catch { }
        }
        if (-not $NoResources) {
            $hint = $WorktreeHintForRemote
            if (-not $hint) {
                $first = $projects | Select-Object -First 1
                if ($null -ne $first) { $hint = [string]$first.path }
            }
            $res = Get-MhHostResources -HostInfo $entry -WorktreeHint $hint
            if ($null -ne $res) {
                foreach ($k in @('availableMiB', 'totalMiB', 'usedPercent', 'cpuPercent', 'processCount', 'diskFreeMiB', 'source', 'warning', 'historyFrom')) {
                    $v = Get-MhProp $res $k $null
                    if ($null -ne $v) { $entry[$k] = $v } elseif ($k -eq 'warning') { $entry[$k] = $null }
                }
            } else {
                $entry['warning'] = 'resource probe failed'
            }
        }
        [void]$hosts.Add($entry)
    }
    return ,@($hosts.ToArray())
}

function Get-MhInventory {
    param($Opts, [switch]$IncludeResources)
    if ($Opts.ContainsKey('probe-file')) { return (Get-MhHostsFromProbeFile -ProbeFile ([string]$Opts['probe-file'])) }
    if ($IncludeResources) { return (Get-MhHostInventoryLive -IncludeResources) }
    return (Get-MhHostInventoryLive)
}

function Find-MhProjectOnHost {
    param($HostInfo, [string]$Selector)
    if ([string]::IsNullOrWhiteSpace($Selector)) { return $null }
    $sel = $Selector.Trim()
    foreach ($p in @(Get-MhArray (Get-MhProp $HostInfo 'projects' @()))) {
        $pidv = [string](Get-MhProp $p 'projectId' '')
        $dn = [string](Get-MhProp $p 'displayName' '')
        $path = [string](Get-MhProp $p 'path' '')
        if ([string]::Equals($pidv, $sel, [System.StringComparison]::OrdinalIgnoreCase)) { return $p }
        if ([string]::Equals($dn, $sel, [System.StringComparison]::OrdinalIgnoreCase)) { return $p }
        if ([string]::Equals(($path -replace '\\', '/').TrimEnd('/'), ($sel -replace '\\', '/').TrimEnd('/'), [System.StringComparison]::OrdinalIgnoreCase)) { return $p }
    }
    return $null
}

function Find-MhLocalProjectId {
    param([string]$LocalRepo)
    $resolved = (Resolve-Path -LiteralPath $LocalRepo).ProviderPath
    try {
        $r = Invoke-MhGit -RepoPath $resolved -Arguments @('remote', 'get-url', 'origin') -TimeoutMs 15000
        if ($r.ExitCode -eq 0) {
            $url = ([string]$r.StdOut).Trim()
            $norm = $url -replace '\.git$', ''
            $m = [regex]::Match($norm, '^(?:https?://|ssh://git@|git@)([^/:]+)[:/](.+)$')
            if ($m.Success) { return ('git:' + $m.Groups[1].Value + '/' + $m.Groups[2].Value.Trim('/')) }
        }
    } catch { }
    try {
        $hl = Invoke-MhOrcaJson -Arguments @('project', 'setups', '--json') -TimeoutMs 30000
        if ($hl.Ok) {
            foreach ($s in @(Convert-MhProjectSetups (Get-MhProp (Get-MhProp $hl.Raw 'result') 'setups' @()))) {
                $sp = ([string]$s.path -replace '\\', '/').TrimEnd('/')
                if ([string]::Equals($sp, ($resolved -replace '\\', '/').TrimEnd('/'), [System.StringComparison]::OrdinalIgnoreCase)) { return [string]$s.projectId }
            }
        }
    } catch { }
    return $null
}

# ---------------------------------------------------------------------------
# Local / remote preflight
# ---------------------------------------------------------------------------

function New-MhPreflightRemoteBody {
    $body = @'
$path = [string]$MH_INPUT.path
$hostLabel = [string]$MH_INPUT.host
if (-not (Test-Path -LiteralPath $path -PathType Container)) { throw "preflight path does not exist: $path" }
$path = (Resolve-Path -LiteralPath $path).ProviderPath
$steps = New-Object System.Collections.ArrayList
$blocked = New-Object System.Collections.ArrayList
$eco = 'generic'
if (Test-Path -LiteralPath (Join-Path $path 'Cargo.toml')) { $eco = 'rust' }
elseif (Test-Path -LiteralPath (Join-Path $path 'package.json')) { $eco = 'node' }
elseif (Test-Path -LiteralPath (Join-Path $path 'go.mod')) { $eco = 'go' }
elseif (Test-Path -LiteralPath (Join-Path $path 'pom.xml')) { $eco = 'java' }
elseif (Test-Path -LiteralPath (Join-Path $path 'build.gradle')) { $eco = 'java' }
elseif (Test-Path -LiteralPath (Join-Path $path 'pyproject.toml')) { $eco = 'python' }
elseif (Test-Path -LiteralPath (Join-Path $path 'Dockerfile')) { $eco = 'docker' }
else {
    $cs = @(Get-ChildItem -LiteralPath $path -Filter '*.csproj' -File -ErrorAction SilentlyContinue)
    if ($cs.Count -gt 0) { $eco = 'dotnet' }
}
$requireConfig = [bool]$MH_INPUT.requireConfig
$requireFiles = @($MH_INPUT.requireFiles)
if ($null -eq $requireFiles) { $requireFiles = @() }
$taskId = [string]$MH_INPUT.taskId
$purpose = [string]$MH_INPUT.purpose
if ([string]::IsNullOrWhiteSpace($purpose)) { $purpose = 'task dependency' }
[void]$steps.Add([ordered]@{ step = 'repo'; status = 'ok'; detail = "path exists: $path" })

$tool = $null
if ($eco -ne 'generic') {
    $cmds = @()
    if ($eco -eq 'rust') { $cmds = @('cargo', 'rustc') }
    elseif ($eco -eq 'node') { $cmds = @('node', 'npm') }
    elseif ($eco -eq 'go') { $cmds = @('go') }
    elseif ($eco -eq 'dotnet') { $cmds = @('dotnet') }
    elseif ($eco -eq 'java') { $cmds = @('java') }
    elseif ($eco -eq 'python') { $cmds = @('python') }
    elseif ($eco -eq 'docker') { $cmds = @('docker') }
    $missing = New-Object System.Collections.ArrayList
    $vers = New-Object System.Collections.ArrayList
    foreach ($c in $cmds) {
        $cmd = Get-Command $c -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $cmd) { [void]$missing.Add($c); continue }
        $ver = $c
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $cmd.Source
            $psi.Arguments = '--version'
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.CreateNoWindow = $true
            $p = [System.Diagnostics.Process]::Start($psi)
            if ($p.WaitForExit(8000)) {
                $line = (($p.StandardOutput.ReadToEnd()) -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -First 1
                if ($line) { $ver = $line.Trim() }
            } else { try { $p.Kill() } catch { } }
            $p.Dispose()
        } catch { }
        [void]$vers.Add($ver)
    }
    $tOk = ($missing.Count -eq 0)
    $tool = [ordered]@{ ok = $tOk; commands = $cmds; missing = @($missing.ToArray()); versions = @($vers.ToArray()); toolchain = (@($vers.ToArray()) -join '; ') }
    $tStatus = 'ok'
    if (-not $tOk) {
        $tStatus = 'missing'
        [void]$blocked.Add([ordered]@{ kind = 'toolchain_missing'; host = $hostLabel; path = $path; ecosystem = $eco; missingCommands = @($missing.ToArray()); purpose = ('toolchain required for ' + $eco) })
    }
    [void]$steps.Add([ordered]@{ step = 'toolchain'; status = $tStatus; ecosystem = $eco; detail = $tool.toolchain; missing = @($missing.ToArray()) })
} else {
    [void]$steps.Add([ordered]@{ step = 'toolchain'; status = 'skipped'; ecosystem = 'generic'; detail = 'no known ecosystem marker in path' })
}

function Get-Hit2([string]$text) {
    if ([string]::IsNullOrEmpty($text)) { return $null }
    if ($text -match '(?m)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----') { return 'private_key_block' }
    if ($text -match '\bAKIA[0-9A-Z]{16}\b') { return 'aws_access_key' }
    if ($text -match '\bgh[pousr]_[A-Za-z0-9]{20,}\b') { return 'github_token' }
    if ($text -match '\bsk-[A-Za-z0-9_-]{20,}\b') { return 'api_token' }
    $rx = [regex]::new('(?im)^\s*([A-Za-z0-9_.-]*(?:password|passwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|credential)[A-Za-z0-9_.-]*)\s*[:=]\s*["'']?([^\s"''#,;]+)')
    foreach ($m in $rx.Matches($text)) {
        $v = $m.Groups[2].Value.Trim()
        if ($v.Length -ge 12 -and $v -notmatch '(?i)^(\$\{|<|%|env|none|null|example|placeholder|changeme|your[_-]|test|dummy|postgres|mysql|root|localhost)') { return ('sensitive_assignment:' + $m.Groups[1].Value) }
    }
    return $null
}
$cfgPath = Join-Path $path 'config.toml'
$testConfig = [ordered]@{ path = $cfgPath; status = 'not_required'; sourceTemplate = $null; sha256 = $null }
if (Test-Path -LiteralPath $cfgPath -PathType Leaf) {
    $bytes = [System.IO.File]::ReadAllBytes($cfgPath)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $hash = ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant(); $sha.Dispose()
    $testConfig.status = 'present'; $testConfig.sha256 = $hash
    [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'present'; path = $cfgPath; detail = 'config.toml already exists; left untouched' })
} elseif ($requireConfig) {
    $cands = @('config.example.toml', 'config.toml.example', 'config.sample.toml', 'config.template.toml', 'config/config.example.toml', 'config.example.json', 'config.example.yaml', 'config.example.yml')
    $templateRel = $null
    foreach ($c in $cands) { $full = Join-Path $path $c; if (Test-Path -LiteralPath $full -PathType Leaf) { $templateRel = $c; break } }
    if ($null -eq $templateRel) {
        $testConfig.status = 'missing'
        [void]$blocked.Add([ordered]@{ kind = 'test_config_missing'; host = $hostLabel; path = $cfgPath; missingFiles = @('config.toml'); templateSearched = @('config.example.toml', 'config.toml.example', 'config.sample.toml', 'config.template.toml'); purpose = $purpose; taskId = $taskId })
        [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'missing'; path = $cfgPath; detail = 'config.toml missing and no safe template/example found' })
    } else {
        $tplPath = Join-Path $path $templateRel
        $tplBytes = [System.IO.File]::ReadAllBytes($tplPath)
        $tplText = [System.Text.Encoding]::UTF8.GetString($tplBytes)
        $hit = Get-Hit2 $tplText
        if ($null -ne $hit) {
            $testConfig.status = 'unsafe_template'; $testConfig.sourceTemplate = $templateRel
            [void]$blocked.Add([ordered]@{ kind = 'test_config_unsafe_template'; host = $hostLabel; path = $cfgPath; template = $templateRel; reason = $hit; purpose = $purpose; taskId = $taskId })
            [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'unsafe_template'; path = $cfgPath; detail = "template $templateRel looks sensitive ($hit); not copied" })
        } else {
            [System.IO.File]::WriteAllBytes($cfgPath, $tplBytes)
            $sha = [System.Security.Cryptography.SHA256]::Create()
            $hash = ([BitConverter]::ToString($sha.ComputeHash($tplBytes)) -replace '-', '').ToLowerInvariant(); $sha.Dispose()
            $testConfig.status = 'created'; $testConfig.sourceTemplate = $templateRel; $testConfig.sha256 = $hash
            [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'created'; path = $cfgPath; sourceTemplate = $templateRel; sha256 = $hash; detail = 'test-only config created from template; not committed' })
        }
    }
} else {
    [void]$steps.Add([ordered]@{ step = 'test_config'; status = 'not_required'; path = $cfgPath; detail = 'no config requirement for this task' })
}
$missingReq = New-Object System.Collections.ArrayList
foreach ($rel in $requireFiles) {
    $r = [string]$rel
    if ([string]::IsNullOrWhiteSpace($r)) { continue }
    $full = $r
    if (-not [System.IO.Path]::IsPathRooted($full)) { $full = Join-Path $path $r }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { [void]$missingReq.Add($r) }
}
if ($missingReq.Count -gt 0) {
    [void]$blocked.Add([ordered]@{ kind = 'sensitive_file_missing'; host = $hostLabel; path = $path; missingFiles = @($missingReq.ToArray()); purpose = $purpose; taskId = $taskId })
    [void]$steps.Add([ordered]@{ step = 'required_files'; status = 'missing'; missing = @($missingReq.ToArray()); detail = 'required dependency file(s) missing; do not copy secrets automatically' })
} else {
    [void]$steps.Add([ordered]@{ step = 'required_files'; status = 'ok'; detail = 'no required dependency file is missing' })
}
$blockedArr = @($blocked.ToArray())
Send-MhOut ([ordered]@{
    ok = ($blockedArr.Count -eq 0); host = $hostLabel; path = $path; ecosystem = $eco
    toolchain = if ($null -ne $tool) { $tool.toolchain } else { '' }
    steps = @($steps.ToArray()); blocked = $blockedArr; testConfig = $testConfig
})
'@
    return $body
}

function Invoke-MhPreflight {
    param($HostInfo, [string]$Path, [bool]$RequireConfig = $false, [string[]]$RequireFiles = @(), [string]$TaskId = '', [string]$Purpose = '')
    if ([string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
        return (Invoke-MhPreflightLocal -InputObj @{ path = $Path; host = [string]$HostInfo['name']; requireConfig = $RequireConfig; requireFiles = @($RequireFiles); taskId = $TaskId; purpose = $Purpose })
    }
    $payload = ConvertTo-MhPayloadEnvelope -Body (New-MhPreflightRemoteBody) -InputObject @{ path = $Path; host = [string]$HostInfo['name']; requireConfig = $RequireConfig; requireFiles = @($RequireFiles); taskId = $TaskId; purpose = $Purpose }
    $res = Invoke-MhHostPayload -HostInfo $HostInfo -WorktreePath $Path -PayloadScript $payload -TimeoutSec 90 -Title 'mh-preflight'
    if ($null -ne $res -and (Get-MhProp $res 'fatal' $false)) {
        Fail-Mh 2 ('remote preflight failed: ' + [string](Get-MhProp (Get-MhProp $res 'error') 'message' 'unknown'))
    }
    return $res
}

# ---------------------------------------------------------------------------
# Command: route / guard / status / preflight
# ---------------------------------------------------------------------------

function Invoke-MhRouteCommand {
    param($Opts, $Cfg)
    $request = ''
    if ($Opts.ContainsKey('request')) { $request = [string]$Opts['request'] }
    elseif ($Opts.ContainsKey('request-file')) { $request = Read-MhTextFile ([string]$Opts['request-file']) }
    else { Fail-Mh 2 'route requires --request <text> or --request-file <path>' }
    $repo = $null
    if ($Opts.ContainsKey('repo')) { $repo = [string]$Opts['repo'] }
    $res = Get-MhRouteDecision -Request $request -RepoPath $repo -Cfg $Cfg
    $out = [ordered]@{ ok = $true }
    foreach ($k in $res.Keys) { $out[$k] = $res[$k] }
    return @{ ExitCode = 0; Output = $out }
}

function Invoke-MhGuardCommand {
    param($Opts, $Cfg)
    $action = ''
    if ($Opts.ContainsKey('action')) { $action = [string]$Opts['action'] }
    elseif ($Opts.ContainsKey('action-name')) { $action = [string]$Opts['action-name'] }
    if ([string]::IsNullOrWhiteSpace($action)) { Fail-Mh 2 'guard requires --action' }
    $branch = if ($Opts.ContainsKey('branch')) { [string]$Opts['branch'] } else { '' }
    $confirmed = ($Opts.ContainsKey('confirm') -or $Opts.ContainsKey('confirmed'))
    $auto = $Opts.ContainsKey('auto-created')
    $merged = $Opts.ContainsKey('merged')
    $d = Get-MhGuardDecision -Action $action -Branch $branch -Confirmed $confirmed -AutoCreated $auto -Merged $merged -Cfg $Cfg
    $out = [ordered]@{ ok = $true }
    foreach ($k in $d.Keys) { $out[$k] = $d[$k] }
    return @{ ExitCode = [int]$d.exitCode; Output = $out }
}

function Invoke-MhStatusCommand {
    param($Opts, $Cfg)
    $hosts = @()
    if ($Opts.ContainsKey('probe-file')) {
        $hosts = Get-MhHostsFromProbeFile -ProbeFile ([string]$Opts['probe-file'])
    } else {
        $hosts = Get-MhHostInventoryLive -IncludeResources
    }
    $outHosts = New-Object System.Collections.ArrayList
    foreach ($h in $hosts) {
        $avail = Get-MhProp $h 'availableMiB' $null
        $plat = [string](Get-MhProp $h 'platform' '')
        $projCount = @(Get-MhArray (Get-MhProp $h 'projects' @())).Count
        [void]$outHosts.Add([ordered]@{
            name = $h['name']; kind = $h['kind']; id = $h['id']; envName = $h['envName']; platform = $plat
            availableMiB = $avail; totalMiB = $h['totalMiB']; usedPercent = $h['usedPercent']; cpuPercent = $h['cpuPercent']
            processCount = $h['processCount']; diskFreeMiB = $h['diskFreeMiB']; source = $h['source']; warning = $h['warning']
            projectCount = $projCount
            projects = @($h['projects'])
            dispatchEligible = ($plat -eq 'win32' -and $null -ne $avail -and $projCount -gt 0)
        })
    }
    $calCount = 0
    $calPath = Join-Path (Get-MhHomeDir) 'calibration.json'
    if (Test-Path -LiteralPath $calPath) {
        try { $cal = Read-MhJsonFile $calPath; $calCount = @(Get-MhArray (Get-MhProp $cal 'entries' @())).Count } catch { }
    }
    $out = [ordered]@{
        ok = $true
        generatedAt = (Get-Date).ToString('o')
        home = Get-MhHomeDir
        calibrationEntries = $calCount
        hosts = @($outHosts.ToArray())
    }
    return @{ ExitCode = 0; Output = $out }
}

function Invoke-MhPreflightCommand {
    param($Opts, $Cfg)
    if ($Opts.ContainsKey('probe-file') -and -not $Opts.ContainsKey('host')) { Fail-Mh 2 'preflight requires --host (or use dispatch/status)' }
    $hostName = if ($Opts.ContainsKey('host')) { [string]$Opts['host'] } else { 'local' }
    $hosts = @()
    if ($Opts.ContainsKey('probe-file')) { $hosts = Get-MhHostsFromProbeFile -ProbeFile ([string]$Opts['probe-file']) }
    else { $hosts = Get-MhHostInventoryLive -NoResources }
    $h = $null
    foreach ($x in $hosts) {
        if ([string]::Equals([string]$x['name'], $hostName, [System.StringComparison]::OrdinalIgnoreCase) -or [string]::Equals([string]$x['id'], $hostName, [System.StringComparison]::OrdinalIgnoreCase)) { $h = $x; break }
    }
    if ($null -eq $h) { Fail-Mh 2 "host not found: $hostName" }
    $path = if ($Opts.ContainsKey('worktree')) { [string]$Opts['worktree'] } elseif ($Opts.ContainsKey('path')) { [string]$Opts['path'] } else { $null }
    if (-not $path -and $Opts.ContainsKey('project')) {
        $p = Find-MhProjectOnHost -HostInfo $h -Selector ([string]$Opts['project'])
        if ($null -ne $p) { $path = [string]$p['path'] }
    }
    if (-not $path) { Fail-Mh 2 'preflight requires --path, --worktree or --project' }
    $requireConfig = $Opts.ContainsKey('require-config') -or $Opts.ContainsKey('bootstrap-test-config')
    $reqFiles = @()
    if ($Opts.ContainsKey('require-file')) { $reqFiles = @(Get-MhArray $Opts['require-file']) }
    $taskId = if ($Opts.ContainsKey('task-id')) { [string]$Opts['task-id'] } else { '' }
    $purpose = if ($Opts.ContainsKey('purpose')) { [string]$Opts['purpose'] } else { 'preflight check' }
    $res = Invoke-MhPreflight -HostInfo $h -Path $path -RequireConfig $requireConfig -RequireFiles $reqFiles -TaskId $taskId -Purpose $purpose
    $code = 0
    if (-not (Get-MhProp $res 'ok' $false)) { $code = 3 }
    return @{ ExitCode = $code; Output = $res }
}

# ---------------------------------------------------------------------------
# Calibration store (outside the repository)
# ---------------------------------------------------------------------------

function Get-MhCalibrationPath {
    return (Join-Path (Get-MhHomeDir) 'calibration.json')
}

function Read-MhCalibration {
    $path = Get-MhCalibrationPath
    if (-not (Test-Path -LiteralPath $path)) {
        return [ordered]@{ version = 1; entries = @() }
    }
    $obj = Read-MhJsonFile $path
    $entries = @()
    if ($null -ne $obj) {
        foreach ($e in @(Get-MhArray (Get-MhProp $obj 'entries' @()))) {
            if ($null -ne $e) { $entries += $e }
        }
    }
    return [ordered]@{ version = 1; entries = $entries }
}

function Find-MhCalibrationEntry {
    param([string]$RepoKey, [string]$CommandKey)
    if ([string]::IsNullOrWhiteSpace($RepoKey) -or [string]::IsNullOrWhiteSpace($CommandKey)) { return $null }
    $cal = Read-MhCalibration
    $cmdKey = Get-MhCoreCommand $CommandKey
    $found = $null
    foreach ($e in @(Get-MhArray (Get-MhProp $cal 'entries' @()))) {
        if ([string]::Equals([string](Get-MhProp $e 'repoKey' ''), $RepoKey, [System.StringComparison]::OrdinalIgnoreCase) -and
            [string]::Equals((Get-MhCoreCommand ([string](Get-MhProp $e 'commandKey' ''))), $cmdKey, [System.StringComparison]::OrdinalIgnoreCase)) {
            $found = $e
        }
    }
    return $found
}

function Save-MhCalibrationEntry {
    param($Entry)
    $cal = Read-MhCalibration
    $kept = New-Object System.Collections.ArrayList
    foreach ($e in @(Get-MhArray (Get-MhProp $cal 'entries' @()))) {
        if ([string]::Equals([string](Get-MhProp $e 'repoKey' ''), [string]$Entry['repoKey'], [System.StringComparison]::OrdinalIgnoreCase) -and
            [string]::Equals((Get-MhCoreCommand ([string](Get-MhProp $e 'commandKey' ''))), (Get-MhCoreCommand ([string]$Entry['commandKey'])), [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        [void]$kept.Add($e)
    }
    [void]$kept.Add($Entry)
    $new = [ordered]@{ version = 1; entries = @($kept.ToArray()) }
    Write-MhJsonFile -Path (Get-MhCalibrationPath) -Object $new
    return $Entry
}

function Get-MhCalibrationSummary {
    $cal = Read-MhCalibration
    $out = New-Object System.Collections.ArrayList
    foreach ($e in @(Get-MhArray (Get-MhProp $cal 'entries' @()))) {
        [void]$out.Add([ordered]@{
            repoKey = [string](Get-MhProp $e 'repoKey' '')
            commandKey = [string](Get-MhProp $e 'commandKey' '')
            estimatePeakMiB = Get-MhProp $e 'estimatePeakMiB' $null
            peakProcMiB = Get-MhProp $e 'peakProcMiB' $null
            hostFreeDropMiB = Get-MhProp $e 'hostFreeDropMiB' $null
            elapsedSec = Get-MhProp $e 'elapsedSec' $null
            targetMiB = Get-MhProp $e 'targetMiB' $null
            toolchain = [string](Get-MhProp $e 'toolchain' '')
            measuredAt = [string](Get-MhProp $e 'measuredAt' '')
        })
    }
    return ,@($out.ToArray())
}

# ---------------------------------------------------------------------------
# Job payload executed inside the remote Orca terminal (PowerShell, no runtime deps)
# ---------------------------------------------------------------------------

function New-MhJobBody {
    $body = @'
$worktree = [string]$MH_INPUT.worktree
$command = [string]$MH_INPUT.command
$timeoutSec = [int]$MH_INPUT.timeoutSec
if ($timeoutSec -le 0) { $timeoutSec = 1800 }
$taskId = [string]$MH_INPUT.taskId
if ([string]::IsNullOrWhiteSpace($worktree) -or -not (Test-Path -LiteralPath $worktree -PathType Container)) { throw "worktree not found: $worktree" }
if ([string]::IsNullOrWhiteSpace($command)) { throw 'command is empty' }
Set-Location -LiteralPath $worktree
$base = $env:LOCALAPPDATA
if ([string]::IsNullOrWhiteSpace($base)) { $base = [System.IO.Path]::GetTempPath() }
$jobsDir = Join-Path $base 'yang-skill\multi-host\jobs'
if (-not (Test-Path -LiteralPath $jobsDir)) { New-Item -ItemType Directory -Force -Path $jobsDir | Out-Null }
$safeId = [regex]::Replace($taskId, '[^A-Za-z0-9._-]', '-')
if ([string]::IsNullOrWhiteSpace($safeId)) { $safeId = 'job' }
$logPath = Join-Path $jobsDir ($safeId + '.log')
$cmdFile = Join-Path $jobsDir ($safeId + '.cmd')
$resultPath = Join-Path $jobsDir ($safeId + '.result.json')
$cmdText = "@echo off`r`nchcp 65001 >nul`r`n" + $command + "`r`n"
[System.IO.File]::WriteAllText($cmdFile, $cmdText, (New-Object System.Text.UTF8Encoding($false)))
$env:CARGO_TERM_COLOR = 'never'

function Get-FreeBytesJob {
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        if ($null -ne $os.FreePhysicalMemory) { return [double]$os.FreePhysicalMemory * 1024.0 }
    } catch { }
    return $null
}

function Get-ProcBytesJob {
    $names = @('cargo','rustc','rustdoc','link','cl','lld-link','node','npm','npx','tsc','esbuild','webpack','vite','java','javac','mvn','gradle','MSBuild','dotnet','go','python','python3','pytest','test')
    $sum = [double]0
    try {
        $ps = Get-Process -Name $names -ErrorAction SilentlyContinue
        foreach ($p in $ps) {
            try { $sum += [double]$p.WorkingSet64 } catch { }
        }
    } catch { }
    return $sum
}

$preFree = Get-FreeBytesJob
$peakProcBytes = [double]0
$minFreeBytes = $preFree
$samples = 0
$startedAt = [DateTime]::UtcNow
$startedStr = $startedAt.ToString('o')
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $env:ComSpec
$psi.Arguments = '/d /s /c "' + '"' + $cmdFile + '" > "' + $logPath + '" 2>&1' + '"'
$psi.WorkingDirectory = $worktree
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$p = [System.Diagnostics.Process]::Start($psi)
$timedOut = $false
try {
    while (-not $p.WaitForExit(700)) {
        $samples++
        $procBytes = Get-ProcBytesJob
        if ($procBytes -gt $peakProcBytes) { $peakProcBytes = $procBytes }
        $free = Get-FreeBytesJob
        if ($null -ne $free) {
            if ($null -eq $minFreeBytes -or $free -lt $minFreeBytes) { $minFreeBytes = $free }
        }
        if ($sw.Elapsed.TotalSeconds -ge $timeoutSec) {
            $timedOut = $true
            try { & taskkill.exe /PID $p.Id /T /F *> $null } catch { }
            try { if (-not $p.HasExited) { $p.Kill() } } catch { }
            break
        }
    }
    if (-not $p.WaitForExit(5000)) {
        try { $p.Kill() } catch { }
        try { [void]$p.WaitForExit(2000) } catch { }
    }
} finally {
    try { $sw.Stop() } catch { }
}
# One final sample so even very short commands have a meaningful observation.
$sbProc = Get-ProcBytesJob
if ($sbProc -gt $peakProcBytes) { $peakProcBytes = $sbProc }
$postFree = Get-FreeBytesJob
if ($null -ne $postFree) {
    if ($null -eq $minFreeBytes -or $postFree -lt $minFreeBytes) { $minFreeBytes = $postFree }
}
$exitCode = 124
if (-not $timedOut) {
    try { $exitCode = [int]$p.ExitCode } catch { $exitCode = 1 }
}
try { $p.Dispose() } catch { }
$logTail = ''
if (Test-Path -LiteralPath $logPath) {
    try {
        $lines = @(Get-Content -LiteralPath $logPath -Tail 25 -Encoding UTF8 -ErrorAction SilentlyContinue)
        $logTail = ($lines -join "`n")
        if ($logTail.Length -gt 2800) { $logTail = $logTail.Substring($logTail.Length - 2800) }
    } catch { }
}
$targetDir = [string]$MH_INPUT.targetDir
if ([string]::IsNullOrWhiteSpace($targetDir)) { $targetDir = Join-Path $worktree 'target' }
$targetMiB = $null
if (Test-Path -LiteralPath $targetDir) {
    try {
        $sum = (Get-ChildItem -LiteralPath $targetDir -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($null -eq $sum) { $sum = 0 }
        $targetMiB = [math]::Round([double]$sum / 1MB, 1)
    } catch { }
}
function To-MiBJob($bytes) {
    if ($null -eq $bytes) { return $null }
    return [math]::Round([double]$bytes / 1MB, 1)
}
$result = [ordered]@{
    ok = $true
    taskId = $taskId
    command = $command
    exitCode = $exitCode
    timedOut = $timedOut
    elapsedSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    startedAt = $startedStr
    finishedAt = ([DateTime]::UtcNow.ToString('o'))
    peakProcBytes = [long]$peakProcBytes
    peakProcMiB = To-MiBJob $peakProcBytes
    preFreeMiB = To-MiBJob $preFree
    minFreeMiB = To-MiBJob $minFreeBytes
    postFreeMiB = To-MiBJob $postFree
    samples = $samples
    targetDir = $targetDir
    targetMiB = $targetMiB
    logPath = $logPath
    commandFile = $cmdFile
    resultPath = $resultPath
    worktree = $worktree
    logTail = $logTail
}
$resultJson = $result | ConvertTo-Json -Depth 8
[System.IO.File]::WriteAllText($resultPath, $resultJson, (New-Object System.Text.UTF8Encoding($false)))
Send-MhOut $result
'@
    return $body
}

# ---------------------------------------------------------------------------
# Git helpers for dispatch / handoff
# ---------------------------------------------------------------------------

function ConvertTo-MhSlug {
    param([string]$Text, [int]$MaxLen = 40)
    $s = ([string]$Text).Trim().ToLowerInvariant()
    $s = [regex]::Replace($s, '[^a-z0-9._-]+', '-')
    $s = $s.Trim('-', '.', '_')
    if ($s.Length -eq 0) { $s = 'task' }
    if ($s.Length -gt $MaxLen) { $s = $s.Substring(0, $MaxLen).TrimEnd('-') }
    if ($s.Length -eq 0) { $s = 'task' }
    return $s
}

function Get-MhGitSnapshot {
    param([string]$RepoPath)
    if ([string]::IsNullOrWhiteSpace($RepoPath)) { Fail-Mh 2 'repository path is required' }
    if (-not (Test-Path -LiteralPath $RepoPath -PathType Container)) { Fail-Mh 2 "repository path does not exist: $RepoPath" }
    $resolved = (Resolve-Path -LiteralPath $RepoPath).ProviderPath
    $top = Invoke-MhGit -RepoPath $resolved -Arguments @('rev-parse', '--show-toplevel') -TimeoutMs 15000
    if ($top.ExitCode -ne 0) { Fail-Mh 2 "not a git repository: $RepoPath" @{ stderr = $top.StdErr } }
    $repoRoot = ([string]$top.StdOut).Trim()
    $cur = Invoke-MhGit -RepoPath $repoRoot -Arguments @('rev-parse', '--abbrev-ref', 'HEAD') -TimeoutMs 15000
    if ($cur.ExitCode -ne 0) { Fail-Mh 2 "cannot read current branch in $repoRoot" }
    $currentBranch = ([string]$cur.StdOut).Trim()
    $head = Invoke-MhGit -RepoPath $repoRoot -Arguments @('rev-parse', 'HEAD') -TimeoutMs 15000
    $headSha = if ($head.ExitCode -eq 0) { ([string]$head.StdOut).Trim() } else { $null }
    $st = Invoke-MhGit -RepoPath $repoRoot -Arguments @('status', '--porcelain') -TimeoutMs 30000
    $statusText = if ($st.ExitCode -eq 0) { ([string]$st.StdOut).TrimEnd("`r", "`n") } else { '' }
    $dirty = ($statusText.Length -gt 0)
    $lineCount = 0
    if ($dirty) { $lineCount = @($statusText -split "`r?`n").Count }
    return [ordered]@{
        repoPath = $repoRoot
        currentBranch = $currentBranch
        head = $headSha
        dirty = $dirty
        dirtyFileCount = $lineCount
        statusText = $statusText
    }
}

function Resolve-MhRemoteSourceBranch {
    param([string]$RepoPath, [string]$Branch, [bool]$Confirmed, $Cfg)
    $snap = Get-MhGitSnapshot -RepoPath $RepoPath
    if ($snap.dirty) {
        Fail-Mh 2 ('dirty_worktree: uncommitted changes prevent a reproducible remote build; commit or use handoff (path: ' + $snap.repoPath + ')') @{ dirtyFileCount = $snap.dirtyFileCount }
    }
    if ([string]::IsNullOrWhiteSpace($Branch)) { $Branch = [string]$snap.currentBranch }
    if ([string]::IsNullOrWhiteSpace($Branch) -or $Branch -eq 'HEAD') { Fail-Mh 2 'detached HEAD requires --branch <name>' }
    $Branch = Get-MhNormalizedBranch $Branch
    $localRef = 'refs/heads/' + $Branch
    $local = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('rev-parse', '--verify', '--quiet', $localRef) -TimeoutMs 15000
    $localExists = ($local.ExitCode -eq 0)
    $localSha = if ($localExists) { ([string]$local.StdOut).Trim() } else { $null }
    $ls = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('ls-remote', '--heads', 'origin', $localRef) -TimeoutMs 60000
    if ($ls.ExitCode -ne 0) { Fail-Mh 2 "git ls-remote origin failed: $($ls.StdErr)" }
    $remoteSha = $null
    $lsLine = (([string]$ls.StdOut) -split "`r?`n" | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -First 1)
    if ($lsLine) {
        $parts = ($lsLine -split '\s+')
        if ($parts.Count -ge 1) { $remoteSha = $parts[0] }
    }
    if (-not $localExists -and [string]::IsNullOrWhiteSpace($remoteSha)) {
        Fail-Mh 2 "branch '$Branch' exists neither locally nor on origin" @{ branch = $Branch }
    }
    $isProtected = Test-MhProtectedBranch -Branch $Branch -Cfg $Cfg
    $pushed = $false
    if ($localExists) {
        $upToDate = ($localSha -eq $remoteSha)
        $localBehind = $false
        if (-not $upToDate -and -not [string]::IsNullOrWhiteSpace($remoteSha)) {
            $anc = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('merge-base', '--is-ancestor', $localSha, $remoteSha) -TimeoutMs 15000
            if ($anc.ExitCode -eq 0) { $localBehind = $true }
        }
        if (-not $upToDate -and -not $localBehind) {
            if ($isProtected -and -not $Confirmed) {
                $ahead = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('rev-list', '--count', ($localRef + ' --not --remotes=origin')) -TimeoutMs 15000
                $aheadCount = if ($ahead.ExitCode -eq 0) { ([string]$ahead.StdOut).Trim() } else { '?' }
                Fail-Mh 10 ("confirmation_required: local '$Branch' differs from origin/$Branch and is protected; pushing requires explicit --confirm in the current turn") @{ branch = $Branch; aheadCount = $aheadCount; localSha = $localSha; remoteSha = $remoteSha }
            }
            $psh = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('push', 'origin', ($localRef + ':' + $localRef)) -TimeoutMs 120000
            if ($psh.ExitCode -ne 0) {
                Fail-Mh 2 ("git push failed for '$Branch': " + ([string]$psh.StdErr).Trim()) @{ branch = $Branch; localSha = $localSha; remoteSha = $remoteSha }
            }
            $pushed = $true
            $remoteSha = $localSha
        }
    }
    return [ordered]@{
        repoPath = $snap.repoPath
        branch = $Branch
        protectedBranch = $isProtected
        localExists = $localExists
        localSha = $localSha
        remoteSha = $remoteSha
        pushed = $pushed
        commit = $remoteSha
    }
}

function New-MhGitFetchBody {
    $body = @'
$path = [string]$MH_INPUT.path
if (-not (Test-Path -LiteralPath $path -PathType Container)) { throw "project path not found: $path" }
Set-Location -LiteralPath $path
$out = (& git fetch origin 2>&1 | Out-String)
$code = $LASTEXITCODE
Send-MhOut ([ordered]@{ ok = ($code -eq 0); exitCode = $code; output = $out.Substring(0, [Math]::Min(1200, $out.Length)) })
'@
    return $body
}

function Invoke-MhRemoteGitFetch {
    param($HostInfo, $Project)
    $projectPath = [string](Get-MhProp $Project 'path' '')
    if ([string]::IsNullOrWhiteSpace($projectPath)) { Fail-Mh 2 'target project has no path' }
    if ([string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
        $r = Invoke-MhGit -RepoPath $projectPath -Arguments @('fetch', 'origin') -TimeoutMs 120000
        return [ordered]@{ ok = ($r.ExitCode -eq 0); exitCode = $r.ExitCode; output = ([string]$r.StdErr).Trim() }
    }
    $payload = ConvertTo-MhPayloadEnvelope -Body (New-MhGitFetchBody) -InputObject @{ path = $projectPath }
    $res = Invoke-MhHostPayload -HostInfo $HostInfo -WorktreePath $projectPath -PayloadScript $payload -TimeoutSec 130 -Title 'mh-fetch'
    if ($null -eq $res) { return [ordered]@{ ok = $false; exitCode = 1; output = 'no fetch response' } }
    if (Get-MhProp $res 'fatal' $false) { return [ordered]@{ ok = $false; exitCode = 1; output = [string](Get-MhProp (Get-MhProp $res 'error') 'message' 'fatal error') } }
    return $res
}

function New-MhRemoteWorktree {
    param($HostInfo, $Project, [string]$Branch, [string]$Name, $Cfg)
    if ($null -eq $Project) { Fail-Mh 2 'target project was not found' }
    # Gitea can briefly reject a fetch issued immediately after the same branch
    # was pushed (observed exit 1, then success within seconds); retry with backoff.
    $fetch = $null
    $fetchAttempts = 4
    for ($fetchAttempt = 1; $fetchAttempt -le $fetchAttempts; $fetchAttempt++) {
        $fetch = Invoke-MhRemoteGitFetch -HostInfo $HostInfo -Project $Project
        if (Get-MhProp $fetch 'ok' $false) { break }
        if ($fetchAttempt -lt $fetchAttempts) { Start-Sleep -Seconds $fetchAttempt }
    }
    if (-not (Get-MhProp $fetch 'ok' $false)) {
        Fail-Mh 2 ("remote git fetch failed after " + $fetchAttempts + " attempts: " + [string](Get-MhProp $fetch 'output' '')) @{ host = $HostInfo['name'] }
    }
    $hostArg = if (-not [string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) { 'runtime:' + [string]$HostInfo['id'] } else { 'local' }
    $args = @('worktree', 'create', '--project', [string]$Project.projectId, '--host', $hostArg, '--name', $Name, '--base-branch', ('origin/' + $Branch), '--no-parent', '--setup', 'skip', '--json')
    $r = Invoke-MhOrcaJson -Arguments $args -TimeoutMs 180000
    if (-not $r.Ok) {
        Fail-Mh 2 ('orca worktree create failed: ' + [string](Get-MhProp (Get-MhProp $r.Raw 'error') 'message' '')) @{ host = $HostInfo['name']; project = [string]$Project.projectId; baseBranch = ('origin/' + $Branch) }
    }
    $result = Get-MhProp $r.Raw 'result' $null
    $wt = Get-MhProp $result 'worktree' $null
    $wtPath = [string](Get-MhProp $wt 'path' (Get-MhProp $result 'path' ''))
    if ([string]::IsNullOrWhiteSpace($wtPath)) {
        Fail-Mh 2 'orca worktree create returned no worktree path' @{ raw = $r.Raw }
    }
    $wtBranch = [string](Get-MhProp $wt 'branch' (Get-MhProp $result 'branch' ''))
    $wtHead = [string](Get-MhProp $wt 'head' '')
    $baseRef = [string](Get-MhProp $wt 'baseRef' (Get-MhProp $result 'baseRef' ''))
    return [ordered]@{
        path = $wtPath
        branch = $wtBranch
        head = $wtHead
        baseRef = $baseRef
        name = $Name
        host = [string]$HostInfo['name']
        projectId = [string]$Project.projectId
        raw = $wt
    }
}

function New-MhDeleteBranchBody {
    $body = @'
$path = [string]$MH_INPUT.path
$branch = [string]$MH_INPUT.branch
if (-not (Test-Path -LiteralPath $path -PathType Container)) { throw "project path not found: $path" }
Set-Location -LiteralPath $path
$out = (& git branch -D $branch 2>&1 | Out-String)
$code = $LASTEXITCODE
Send-MhOut ([ordered]@{ ok = ($code -eq 0); exitCode = $code; output = $out.Substring(0, [Math]::Min(1000, $out.Length)) })
'@
    return $body
}

function Remove-MhRemoteWorktree {
    param($HostInfo, $Project, [string]$WorktreePath, [string]$WorktreeBranch, $Cfg)
    $res = [ordered]@{ attempted = $true; removed = $false; branch = $WorktreeBranch; branchDeleted = $false; branchRemovedByHelper = $false; errors = @() }
    $args = @('worktree', 'rm')
    if (-not [string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) { $args += @('--environment', [string]$HostInfo['envName']) }
    $args += @('--worktree', ('path:' + $WorktreePath), '--force', '--json')
    try {
        $r = Invoke-MhOrcaJson -Arguments $args -TimeoutMs 120000
        if ($r.Ok) {
            $result = Get-MhProp $r.Raw 'result' $r.Raw
            $res.removed = [bool](Get-MhProp $result 'removed' $false)
            $res.branchDeleted = [bool](Get-MhProp $result 'branchDeleted' $false)
            $bdo = Get-MhProp $result 'branchDeleteOutcome' $null
            if ($null -ne $bdo) { $res['branchDeleteOutcome'] = [string]$bdo }
        } else {
            $res.errors += ('orca worktree rm failed: ' + [string](Get-MhProp (Get-MhProp $r.Raw 'error') 'message' ''))
        }
    } catch {
        $res.errors += ('orca worktree rm failed: ' + $_.Exception.Message)
    }
    $branchNorm = Get-MhNormalizedBranch $WorktreeBranch
    if (-not $res.branchDeleted -and -not [string]::IsNullOrWhiteSpace($branchNorm) -and $null -ne $Project) {
        $guard = Get-MhGuardDecision -Action 'delete' -Branch $branchNorm -Confirmed $false -AutoCreated $true -Merged $false -Cfg $Cfg
        if ($guard.allowed) {
            try {
                $projectPath = [string](Get-MhProp $Project 'path' '')
                if ([string]::IsNullOrWhiteSpace($projectPath)) { throw 'project path missing' }
                if ([string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
                    $gr = Invoke-MhGit -RepoPath $projectPath -Arguments @('branch', '-D', $branchNorm) -TimeoutMs 30000
                    $res.branchRemovedByHelper = ($gr.ExitCode -eq 0)
                    if (-not $res.branchRemovedByHelper) { $res.errors += ('git branch -D failed: ' + ([string]$gr.StdErr).Trim()) }
                } else {
                    $payload = ConvertTo-MhPayloadEnvelope -Body (New-MhDeleteBranchBody) -InputObject @{ path = $projectPath; branch = $branchNorm }
                    $br = Invoke-MhHostPayload -HostInfo $HostInfo -WorktreePath $projectPath -PayloadScript $payload -TimeoutSec 60 -Title 'mh-branch-del'
                    if ($null -ne $br -and (Get-MhProp $br 'ok' $false)) {
                        $res.branchRemovedByHelper = $true
                        $res.branchDeleted = $true
                    } else {
                        $res.errors += ('remote git branch -D failed: ' + [string](Get-MhProp $br 'output' 'no response'))
                    }
                }
            } catch {
                $res.errors += ('branch removal failed: ' + $_.Exception.Message)
            }
        } else {
            $res.errors += ('branch delete skipped by guard: ' + [string]$guard.reasonCode)
        }
    }
    return $res
}

# ---------------------------------------------------------------------------
# Slot bookkeeping (advisory, stored outside the repository)
# ---------------------------------------------------------------------------

function Get-MhShortHash {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$Text)
        $hash = $sha.ComputeHash($bytes)
        return ([BitConverter]::ToString($hash) -replace '-', '').Substring(0, 12).ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-MhSlotDir {
    return (Ensure-MhDir (Join-Path (Get-MhHomeDir) 'slots'))
}

function Get-MhActiveSlotCount {
    param([string]$HostName)
    $dir = Get-MhSlotDir
    $count = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        try {
            $slot = Read-MhJsonFile $f.FullName
            $exp = [datetime]::MinValue
            if ($null -ne $slot -and [datetime]::TryParse([string](Get-MhProp $slot 'expiresAt' ''), [ref]$exp)) {
                if ($exp -lt (Get-Date)) {
                    try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue } catch { }
                    continue
                }
            }
            if ([string]::Equals([string](Get-MhProp $slot 'host' ''), $HostName, [System.StringComparison]::OrdinalIgnoreCase)) { $count++ }
        } catch { }
    }
    return $count
}

function Acquire-MhSlot {
    param([string]$HostName, [string]$TaskId, [int]$TimeoutSec)
    $dir = Get-MhSlotDir
    $id = (ConvertTo-MhSlug $TaskId 24) + '-' + (Get-MhShortHash $HostName) + '-' + $PID
    $path = Join-Path $dir ($id + '.json')
    $now = Get-Date
    Write-MhJsonFile -Path $path -Object ([ordered]@{
        host = $HostName
        taskId = $TaskId
        pid = $PID
        acquiredAt = $now.ToString('o')
        expiresAt = $now.AddSeconds($TimeoutSec + 300).ToString('o')
    })
    return $path
}

function Release-MhSlot {
    param([string]$SlotPath)
    if (-not [string]::IsNullOrWhiteSpace($SlotPath)) {
        try { Remove-Item -LiteralPath $SlotPath -Force -ErrorAction SilentlyContinue } catch { }
    }
}

# ---------------------------------------------------------------------------
# Session identity / delegation marker (prevent cross-host dispatch ping-pong)
# ---------------------------------------------------------------------------

function Get-MhOriginIdentity {
    param([string]$LineageId = '', [string]$TaskSlug = '')
    $machine = ''
    try { $machine = [System.Net.Dns]::GetHostName() } catch { }
    if ([string]::IsNullOrWhiteSpace($machine)) { $machine = [string]$env:COMPUTERNAME }
    if ([string]::IsNullOrWhiteSpace($machine)) { $machine = 'unknown-host' }
    $sid = ''
    foreach ($n in @('YANG_MH_SESSION_ID', 'CLAUDE_CODE_SESSION_ID', 'CLAUDE_SESSION_ID')) {
        $v = [System.Environment]::GetEnvironmentVariable($n)
        if (-not [string]::IsNullOrWhiteSpace($v)) { $sid = $v.Trim(); break }
    }
    $lineage = $LineageId
    if ([string]::IsNullOrWhiteSpace($lineage)) { $lineage = [guid]::NewGuid().ToString('N') }
    return [ordered]@{
        originHost = $machine
        originHostId = ('machine:' + $machine.ToLowerInvariant())
        originSessionId = $sid
        lineageId = $lineage
        taskSlug = $TaskSlug
        capturedAt = (Get-Date).ToString('o')
    }
}

function Get-MhDelegatedContext {
    param([string]$RepoPath)
    if ([string]::IsNullOrWhiteSpace($RepoPath)) { return $null }
    if (-not (Test-Path -LiteralPath $RepoPath -PathType Container)) { return $null }
    try {
        $gd = Invoke-MhGit -RepoPath $RepoPath -Arguments @('rev-parse', '--absolute-git-dir') -TimeoutMs 15000
        if ($gd.ExitCode -ne 0) { return $null }
        $gitDir = ([string]$gd.StdOut).Trim()
        if ([string]::IsNullOrWhiteSpace($gitDir)) { return $null }
        $markerPath = Join-Path $gitDir 'mh-delegation.json'
        if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { return $null }
        $obj = Read-MhJsonFile $markerPath
        if ($null -eq $obj) { return $null }
        if (-not (ConvertTo-MhBool (Get-MhProp $obj 'delegated' $false) $false)) { return $null }
        return $obj
    } catch { return $null }
}

function Get-MhDelegatedContextForPaths {
    param([string]$RepoPath = '')
    $ctx = $null
    if (-not [string]::IsNullOrWhiteSpace($RepoPath)) { $ctx = Get-MhDelegatedContext -RepoPath $RepoPath }
    if ($null -ne $ctx) { return $ctx }
    $cwd = ''
    try { $cwd = (Get-Location).ProviderPath } catch { $cwd = '' }
    if (-not [string]::IsNullOrWhiteSpace($cwd) -and (-not $RepoPath -or $cwd -ne $RepoPath)) {
        $ctx = Get-MhDelegatedContext -RepoPath $cwd
    }
    return $ctx
}

function New-MhDelegationMarkerObject {
    param($Origin, [string]$TaskSlug = '', [string]$TaskBranch = '')
    return [ordered]@{
        version = 1
        delegated = $true
        originHost = [string](Get-MhProp $Origin 'originHost' '')
        originHostId = [string](Get-MhProp $Origin 'originHostId' '')
        originSessionId = [string](Get-MhProp $Origin 'originSessionId' '')
        lineageId = [string](Get-MhProp $Origin 'lineageId' '')
        taskSlug = $TaskSlug
        taskBranch = $TaskBranch
        markedAt = (Get-Date).ToString('o')
    }
}

function New-MhDelegationMarkerBody {
    $body = @'
$repo = [string]$MH_INPUT.repo
$markerJson = [string]$MH_INPUT.markerJson
if ([string]::IsNullOrWhiteSpace($repo) -or -not (Test-Path -LiteralPath $repo -PathType Container)) { Send-MhOut @{ ok = $false; reason = 'repo_missing' }; return }
$gd = (& git -C $repo rev-parse --absolute-git-dir 2>$null | Select-Object -First 1)
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace([string]$gd)) { Send-MhOut @{ ok = $false; reason = 'git_dir_unavailable' }; return }
$path = Join-Path ([string]$gd).Trim() 'mh-delegation.json'
[System.IO.File]::WriteAllText($path, $markerJson, (New-Object System.Text.UTF8Encoding($false)))
Send-MhOut @{ ok = $true; path = $path }
'@
    return $body
}

function Save-MhRemoteDelegationMarker {
    param($HostInfo, [string]$WorktreePath, $Origin, [string]$TaskSlug = '', [string]$TaskBranch = '')
    $marker = New-MhDelegationMarkerObject -Origin $Origin -TaskSlug $TaskSlug -TaskBranch $TaskBranch
    $json = $marker | ConvertTo-Json -Depth 6 -Compress
    $payload = ConvertTo-MhPayloadEnvelope -Body (New-MhDelegationMarkerBody) -InputObject @{ repo = $WorktreePath; markerJson = $json }
    $res = Invoke-MhHostPayload -HostInfo $HostInfo -WorktreePath $WorktreePath -PayloadScript $payload -TimeoutSec 60 -Title 'mh-delegation'
    if ($null -eq $res -or -not (Get-MhProp $res 'ok' $false)) {
        $reason = [string](Get-MhProp $res 'reason' 'unknown')
        Fail-Mh 2 ('delegated marker write failed: ' + $reason) @{ worktree = $WorktreePath; host = [string]$HostInfo['name'] }
    }
    return [ordered]@{ ok = $true; path = [string](Get-MhProp $res 'path' ''); marker = $marker }
}

function Save-MhLocalDelegationMarker {
    param([string]$RepoPath, $Origin, [string]$TaskSlug = '', [string]$TaskBranch = '')
    $gd = Invoke-MhGit -RepoPath $RepoPath -Arguments @('rev-parse', '--absolute-git-dir') -TimeoutMs 15000
    if ($gd.ExitCode -ne 0) { Fail-Mh 2 ('cannot resolve git dir for delegation marker: ' + [string]$gd.StdErr) }
    $gitDir = ([string]$gd.StdOut).Trim()
    $path = Join-Path $gitDir 'mh-delegation.json'
    $marker = New-MhDelegationMarkerObject -Origin $Origin -TaskSlug $TaskSlug -TaskBranch $TaskBranch
    Write-MhJsonFile -Path $path -Object $marker
    return [ordered]@{ ok = $true; path = $path; marker = $marker }
}

function Add-MhSelectionReason {
    param($Selection, [string]$HostName, [string]$Reason, [string]$Detail = '')
    if ($null -eq $Selection) { return }
    $list = New-Object System.Collections.ArrayList
    foreach ($r in @($Selection.reasons)) { [void]$list.Add($r) }
    $item = [ordered]@{ host = $HostName; reason = $Reason }
    if (-not [string]::IsNullOrWhiteSpace($Detail)) { $item['detail'] = $Detail }
    [void]$list.Add($item)
    $Selection.reasons = @($list.ToArray())
}

# ---------------------------------------------------------------------------
# Dispatch (capability 1): classification output -> resource-aware host -> job
# ---------------------------------------------------------------------------

function Invoke-MhLocalDispatchJob {
    param([string]$Worktree, [string]$Command, [int]$TimeoutSec, [string]$TaskId)
    if ([string]::IsNullOrWhiteSpace($Worktree) -or -not (Test-Path -LiteralPath $Worktree -PathType Container)) { Fail-Mh 2 "local repo not found: $Worktree" }
    if ([string]::IsNullOrWhiteSpace($Command)) { Fail-Mh 2 'local command is empty' }
    if ($TimeoutSec -le 0) { $TimeoutSec = 1800 }
    $jobsDir = Ensure-MhDir (Join-Path (Get-MhHomeDir) 'jobs')
    $safeId = [regex]::Replace($TaskId, '[^A-Za-z0-9._-]', '-')
    if ([string]::IsNullOrWhiteSpace($safeId)) { $safeId = 'job' }
    $stamp = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $base = $safeId + '-' + $stamp
    $logPath = Join-Path $jobsDir ($base + '.log')
    $cmdFile = Join-Path $jobsDir ($base + '.cmd')
    $resultPath = Join-Path $jobsDir ($base + '.result.json')
    $cmdText = "@echo off`r`nchcp 65001 >nul`r`n" + $Command + "`r`n"
    [System.IO.File]::WriteAllText($cmdFile, $cmdText, (New-Object System.Text.UTF8Encoding($false)))
    $oldColor = $env:CARGO_TERM_COLOR
    $env:CARGO_TERM_COLOR = 'never'
    function Get-FreeBytesLocalJob {
        try {
            $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
            if ($null -ne $os.FreePhysicalMemory) { return [double]$os.FreePhysicalMemory * 1024.0 }
        } catch { }
        return $null
    }
    function Get-ProcBytesLocalJob {
        $names = @('cargo','rustc','rustdoc','link','cl','lld-link','node','npm','npx','tsc','esbuild','webpack','vite','java','javac','mvn','gradle','MSBuild','dotnet','go','python','python3','pytest','test')
        $sum = [double]0
        try {
            foreach ($p in @(Get-Process -Name $names -ErrorAction SilentlyContinue)) {
                try { $sum += [double]$p.WorkingSet64 } catch { }
            }
        } catch { }
        return $sum
    }
    function ConvertTo-MiBLocalJob($bytes) {
        if ($null -eq $bytes) { return $null }
        return [math]::Round([double]$bytes / 1048576.0, 1)
    }
    try {
        $preFree = Get-FreeBytesLocalJob
        $peakProcBytes = [double]0
        $minFreeBytes = $preFree
        $samples = 0
        $startedAt = [DateTime]::UtcNow
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $env:ComSpec
        $psi.Arguments = '/d /s /c "' + '"' + $cmdFile + '" > "' + $logPath + '" 2>&1' + '"'
        $psi.WorkingDirectory = $Worktree
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $p = [System.Diagnostics.Process]::Start($psi)
        $timedOut = $false
        try {
            while (-not $p.WaitForExit(500)) {
                $samples++
                $procBytes = Get-ProcBytesLocalJob
                if ($procBytes -gt $peakProcBytes) { $peakProcBytes = $procBytes }
                $free = Get-FreeBytesLocalJob
                if ($null -ne $free) {
                    if ($null -eq $minFreeBytes -or $free -lt $minFreeBytes) { $minFreeBytes = $free }
                }
                if ($sw.Elapsed.TotalSeconds -ge $TimeoutSec) {
                    $timedOut = $true
                    try { & taskkill.exe /PID $p.Id /T /F *> $null } catch { }
                    try { if (-not $p.HasExited) { $p.Kill() } } catch { }
                    break
                }
            }
            if (-not $p.WaitForExit(5000)) {
                try { $p.Kill() } catch { }
                try { [void]$p.WaitForExit(2000) } catch { }
            }
        } finally {
            try { $sw.Stop() } catch { }
        }
        $sbProc = Get-ProcBytesLocalJob
        if ($sbProc -gt $peakProcBytes) { $peakProcBytes = $sbProc }
        $postFree = Get-FreeBytesLocalJob
        if ($null -ne $postFree) {
            if ($null -eq $minFreeBytes -or $postFree -lt $minFreeBytes) { $minFreeBytes = $postFree }
        }
        $exitCode = 124
        if (-not $timedOut) {
            try { $exitCode = [int]$p.ExitCode } catch { $exitCode = 1 }
        }
        try { $p.Dispose() } catch { }
        $logTail = ''
        if (Test-Path -LiteralPath $logPath) {
            try {
                $lines = @(Get-Content -LiteralPath $logPath -Tail 25 -Encoding UTF8 -ErrorAction SilentlyContinue)
                $logTail = ($lines -join "`n")
                if ($logTail.Length -gt 2800) { $logTail = $logTail.Substring($logTail.Length - 2800) }
            } catch { }
        }
        $targetDir = Join-Path $Worktree 'target'
        $targetMiB = $null
        if (Test-Path -LiteralPath $targetDir -PathType Container) {
            try {
                $sum = (Get-ChildItem -LiteralPath $targetDir -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
                if ($null -eq $sum) { $sum = 0 }
                $targetMiB = [math]::Round([double]$sum / 1048576.0, 1)
            } catch { }
        }
        $result = [ordered]@{
            ok = $true
            taskId = $TaskId
            command = $Command
            exitCode = $exitCode
            timedOut = $timedOut
            elapsedSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
            startedAt = $startedAt.ToString('o')
            finishedAt = ([DateTime]::UtcNow.ToString('o'))
            peakProcBytes = [long]$peakProcBytes
            peakProcMiB = ConvertTo-MiBLocalJob $peakProcBytes
            preFreeMiB = ConvertTo-MiBLocalJob $preFree
            minFreeMiB = ConvertTo-MiBLocalJob $minFreeBytes
            postFreeMiB = ConvertTo-MiBLocalJob $postFree
            samples = $samples
            targetDir = $targetDir
            targetMiB = $targetMiB
            logPath = $logPath
            commandFile = $cmdFile
            resultPath = $resultPath
            worktree = $Worktree
            logTail = $logTail
        }
        Write-MhJsonFile -Path $resultPath -Object $result
        return $result
    } finally {
        if ($null -eq $oldColor) { Remove-Item Env:CARGO_TERM_COLOR -ErrorAction SilentlyContinue } else { $env:CARGO_TERM_COLOR = $oldColor }
    }
}

function Add-MhCargoJobs {
    param([string]$Command, [int]$Jobs)
    $cmd = Get-MhNormalizedCommand $Command
    if ($Jobs -le 0) { return $cmd }
    if ($cmd -notmatch '(?i)^cargo\s+(check|test|build|clippy|run|bench)\b') { return $cmd }
    if ($cmd -match '(?i)(\s-j\s*\d+|\s--jobs(?:\s*=\s*|\s+)\d+)') { return $cmd }
    return ($cmd + ' -j ' + $Jobs)
}

function ConvertTo-MhTaskArray {
    param([string]$TasksFile)
    $data = Read-MhJsonFile $TasksFile
    $raw = @()
    if ($data -is [System.Array]) { $raw = @($data) }
    elseif ($null -ne (Get-MhProp $data 'tasks' $null)) { $raw = @(Get-MhArray (Get-MhProp $data 'tasks' @())) }
    else { $raw = @($data) }
    return ,@($raw)
}

function Get-MhDispatchTaskDefinitions {
    param($Opts, $Cfg)
    $items = @()
    if ($Opts.ContainsKey('tasks-file')) {
        $items = ConvertTo-MhTaskArray -TasksFile ([string]$Opts['tasks-file'])
    } elseif ($Opts.ContainsKey('command')) {
        $items = @(@{ command = [string]$Opts['command'] })
    } else {
        Fail-Mh 2 'dispatch requires --command <text> or --tasks-file <json>'
    }
    if ($items.Count -eq 0) { Fail-Mh 2 'dispatch task list is empty' }
    $defs = New-Object System.Collections.ArrayList
    $seen = @{}
    $idx = 0
    foreach ($item in $items) {
        $idx++
        $taskId = if ($null -ne (Get-MhProp $item 'taskId' $null)) { [string](Get-MhProp $item 'taskId') } elseif ($null -ne (Get-MhProp $item 'id' $null)) { [string](Get-MhProp $item 'id') } else { '' }
        if ([string]::IsNullOrWhiteSpace($taskId)) {
            if ($Opts.ContainsKey('task-id') -and $items.Count -eq 1) { $taskId = [string]$Opts['task-id'] }
            else {
                $taskId = ('task-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + $idx + '-' + [guid]::NewGuid().ToString('N').Substring(0, 4))
            }
        }
        if ($seen.ContainsKey($taskId.ToLowerInvariant())) { Fail-Mh 2 "duplicate task id: $taskId" }
        $seen[$taskId.ToLowerInvariant()] = $true
        $cmd = [string](Get-MhProp $item 'command' '')
        if (-not [string]::IsNullOrWhiteSpace($cmd)) { $cmd = Get-MhNormalizedCommand $cmd }
        if ([string]::IsNullOrWhiteSpace($cmd)) { Fail-Mh 2 "task $taskId has no command" }
        if ($cmd -match "[`r`n`0]") { Fail-Mh 2 "task $taskId command contains an unsupported control character" }
        $jobsRaw = Get-MhProp $item 'jobs' ($Opts['jobs'])
        $jobs = 0
        if ($null -ne $jobsRaw -and -not [string]::IsNullOrWhiteSpace([string]$jobsRaw)) {
            try { $jobs = [int]$jobsRaw } catch { Fail-Mh 2 "task $taskId has invalid jobs value: $jobsRaw" }
        }
        if ($jobs -le 0) { $jobs = [int]$Cfg.default_jobs }
        $cmd = Add-MhCargoJobs -Command $cmd -Jobs $jobs
        $repo = if ($null -ne (Get-MhProp $item 'repo' $null)) { [string](Get-MhProp $item 'repo') } else { [string]$Opts['repo'] }
        $project = if ($null -ne (Get-MhProp $item 'project' $null)) { [string](Get-MhProp $item 'project') } else { [string]$Opts['project'] }
        $branch = if ($null -ne (Get-MhProp $item 'branch' $null)) { [string](Get-MhProp $item 'branch') } else { [string]$Opts['branch'] }
        $timeoutRaw = Get-MhProp $item 'timeoutSec' ($Opts['timeout-sec'])
        $timeoutSec = [int]$Cfg.default_timeout_sec
        if ($null -ne $timeoutRaw -and -not [string]::IsNullOrWhiteSpace([string]$timeoutRaw)) {
            try { $timeoutSec = [int]$timeoutRaw } catch { Fail-Mh 2 "task $taskId has invalid timeoutSec" }
        }
        $reqCfgRaw = Get-MhProp $item 'requireConfig' $null
        $requireConfig = if ($null -ne $reqCfgRaw) { ConvertTo-MhBool $reqCfgRaw $false } else { [bool]$Opts.ContainsKey('require-config') }
        $reqFiles = @()
        if ($null -ne (Get-MhProp $item 'requireFiles' $null)) { $reqFiles = @(Get-MhArray (Get-MhProp $item 'requireFiles' @())) }
        if ($Opts.ContainsKey('require-file')) { $reqFiles = @($reqFiles) + @(Get-MhArray $Opts['require-file']) }
        $purpose = if ($null -ne (Get-MhProp $item 'purpose' $null)) { [string](Get-MhProp $item 'purpose') } else { [string]$Opts['purpose'] }
        if ([string]::IsNullOrWhiteSpace($purpose)) { $purpose = ('dispatch task ' + $taskId) }
        $explicitEst = $null
        if ($null -ne (Get-MhProp $item 'estimateMiB' $null)) {
            try { $explicitEst = [double](Get-MhProp $item 'estimateMiB') } catch { Fail-Mh 2 "task $taskId has invalid estimateMiB" }
        }
        [void]$defs.Add([ordered]@{
            id = $taskId
            command = $cmd
            jobs = $jobs
            repo = $repo
            project = $project
            branch = $branch
            timeoutSec = $timeoutSec
            requireConfig = $requireConfig
            requireFiles = @($reqFiles)
            purpose = $purpose
            explicitEstimateMiB = $explicitEst
            profile = (Get-MhCommandProfile -Command $cmd -Cfg $Cfg)
        })
    }
    return ,@($defs.ToArray())
}

function Resolve-MhDispatchTaskMetadata {
    param($TaskDef, $Opts, $Hosts, $Cfg)
    $repoPath = [string]$TaskDef.repo
    if ([string]::IsNullOrWhiteSpace($repoPath) -and $Opts.ContainsKey('repo')) { $repoPath = [string]$Opts['repo'] }
    if ([string]::IsNullOrWhiteSpace($repoPath)) { $repoPath = (Get-Location).ProviderPath }
    if (-not (Test-Path -LiteralPath $repoPath -PathType Container)) { Fail-Mh 2 "task $($TaskDef.id): repo path does not exist: $repoPath" }
    $snap = $null
    try { $snap = Get-MhGitSnapshot -RepoPath $repoPath } catch { $snap = $null }
    $branch = [string]$TaskDef.branch
    if ([string]::IsNullOrWhiteSpace($branch) -and $null -ne $snap) { $branch = [string]$snap.currentBranch }
    if ([string]::IsNullOrWhiteSpace($branch) -or $branch -eq 'HEAD') {
        Fail-Mh 2 "task $($TaskDef.id): branch is unknown; pass --branch <name>"
    }
    $branch = Get-MhNormalizedBranch $branch
    $selector = [string]$TaskDef.project
    if ([string]::IsNullOrWhiteSpace($selector) -and $null -ne $snap) {
        try { $selector = [string](Find-MhLocalProjectId -LocalRepo $snap.repoPath) } catch { $selector = $null }
    }
    if ([string]::IsNullOrWhiteSpace($selector)) {
        $selector = Split-Path -Leaf ([string]$snap.repoPath)
    }
    $matchedProjectId = $selector
    foreach ($h in @($Hosts)) {
        $p = Find-MhProjectOnHost -HostInfo $h -Selector $selector
        if ($null -ne $p -and -not [string]::IsNullOrWhiteSpace([string]$p.projectId)) { $matchedProjectId = [string]$p.projectId; break }
    }
    $profile = $TaskDef.profile
    $estimateMiB = [double]$profile.estimateMiB
    $estimateTargetMiB = [double]$profile.estimateTargetMiB
    $source = 'rule'
    $cal = Find-MhCalibrationEntry -RepoKey $matchedProjectId -CommandKey $TaskDef.command
    if ($null -ne $cal) {
        $e = Get-MhProp $cal 'estimatePeakMiB' $null
        if ($null -ne $e) { $estimateMiB = [double]$e; $source = 'calibration' }
        $t = Get-MhProp $cal 'targetMiB' $null
        if ($null -ne $t) { $estimateTargetMiB = [double]$t; if ($source -eq 'rule') { $source = 'calibration'; } }
    }
    if ($null -ne $TaskDef.explicitEstimateMiB) { $estimateMiB = [double]$TaskDef.explicitEstimateMiB; $source = 'explicit' }
    return [ordered]@{
        taskId = $TaskDef.id
        command = $TaskDef.command
        profile = $profile
        repoPath = if ($null -ne $snap) { [string]$snap.repoPath } else { $repoPath }
        branch = $branch
        selector = $selector
        repoKey = $matchedProjectId
        dirtyWorktree = if ($null -ne $snap) { [bool]$snap.dirty } else { $null }
        dirtyFileCount = if ($null -ne $snap) { [int]$snap.dirtyFileCount } else { $null }
        estimateMiB = [math]::Ceiling($estimateMiB)
        estimateTargetMiB = [math]::Ceiling([double]$estimateTargetMiB)
        estimateSource = $source
        requireConfig = $TaskDef.requireConfig
        requireFiles = @($TaskDef.requireFiles)
        timeoutSec = $TaskDef.timeoutSec
        protectCfg = $Cfg
    }
}

function Select-MhDispatchHost {
    param($Meta, $Hosts, $Cfg, [switch]$LocalOnly, [switch]$RemoteOnly, [switch]$SkipSlots, [switch]$NoPreferLocal, [string[]]$PreferredHostNames = @())
    $needMem = [double]$Meta.estimateMiB + [double]$Cfg.reserve_mib
    $needDisk = [double]$Meta.estimateTargetMiB + [double]$Cfg.disk_reserve_mib
    $reasons = New-Object System.Collections.ArrayList
    $eligible = New-Object System.Collections.ArrayList
    if ($LocalOnly -and $RemoteOnly) {
        [void]$reasons.Add([ordered]@{ host = '*'; reason = 'conflicting_scope' })
        return [ordered]@{ selected = $null; reasons = @($reasons.ToArray()); needMemMiB = $needMem; needDiskMiB = $needDisk }
    }
    $prefSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($pn in @($PreferredHostNames)) {
        if ($null -ne $pn -and -not [string]::IsNullOrWhiteSpace([string]$pn)) { [void]$prefSet.Add(([string]$pn).Trim()) }
    }
    foreach ($h in @($Hosts)) {
        $hname = [string](Get-MhProp $h 'name' '')
        foreach ($w in @(Get-MhArray (Get-MhProp $h 'inventoryWarnings' @()))) {
            if (-not [string]::IsNullOrWhiteSpace([string]$w)) { [void]$reasons.Add([ordered]@{ host = $hname; reason = [string]$w }) }
        }
        $kind = [string](Get-MhProp $h 'kind' '')
        if ($LocalOnly -and $kind -ne 'local') { continue }
        if ($RemoteOnly -and $kind -eq 'local') { continue }
        $proj = Find-MhProjectOnHost -HostInfo $h -Selector $Meta.selector
        if ($null -eq $proj -and $kind -eq 'local') {
            $repoPath = [string](Get-MhProp $Meta 'repoPath' '')
            if (-not [string]::IsNullOrWhiteSpace($repoPath) -and (Test-Path -LiteralPath $repoPath -PathType Container)) {
                $leaf = Split-Path -Leaf $repoPath
                $projId = [string](Get-MhProp $Meta 'repoKey' '')
                if ([string]::IsNullOrWhiteSpace($projId)) { $projId = $leaf }
                $proj = [ordered]@{ projectId = $projId; repoId = ''; displayName = $leaf; path = $repoPath }
            }
        }
        if ($null -eq $proj) { [void]$reasons.Add([ordered]@{ host = $hname; reason = 'project_missing' }); continue }
        $plat = [string](Get-MhProp $h 'platform' '')
        if ($plat -ne 'win32') { [void]$reasons.Add([ordered]@{ host = $hname; reason = 'platform_unsupported'; platform = $plat }); continue }
        $avail = Get-MhProp $h 'availableMiB' $null
        if ($null -eq $avail) { [void]$reasons.Add([ordered]@{ host = $hname; reason = 'resource_unavailable' }); continue }
        if ([double]$avail -lt $needMem) {
            [void]$reasons.Add([ordered]@{ host = $hname; reason = 'insufficient_memory'; availableMiB = [double]$avail; requiredMiB = $needMem })
            continue
        }
        $disk = Get-MhProp $h 'diskFreeMiB' $null
        if ($null -eq $disk) { [void]$reasons.Add([ordered]@{ host = $hname; reason = 'disk_unknown' }); continue }
        if ([double]$disk -lt $needDisk) {
            [void]$reasons.Add([ordered]@{ host = $hname; reason = 'insufficient_disk'; diskFreeMiB = [double]$disk; requiredMiB = $needDisk })
            continue
        }
        if (-not $SkipSlots) {
            $slots = Get-MhActiveSlotCount -HostName $hname
            if ($slots -ge [int]$Cfg.max_heavy_per_host) {
                [void]$reasons.Add([ordered]@{ host = $hname; reason = 'slots_busy'; activeSlots = $slots; maxHeavyPerHost = [int]$Cfg.max_heavy_per_host })
                continue
            }
        }
        $cpu = Get-MhProp $h 'cpuPercent' $null
        $cpuNum = if ($null -ne $cpu) { [double]$cpu } else { 100.0 }
        $score = [double]$avail - ($cpuNum * 0.5)
        [void]$eligible.Add([ordered]@{
            host = $h
            hostKind = $kind
            hostName = $hname
            project = $proj
            projectId = [string]$proj.projectId
            availableMiB = [double]$avail
            diskFreeMiB = [double]$disk
            cpuPercent = $cpu
            needMemMiB = $needMem
            needDiskMiB = $needDisk
            score = [math]::Round($score, 1)
            reasons = @()
        })
    }
    if ($LocalOnly -and $eligible.Count -eq 0 -and -not ($reasons | Where-Object { $_.host -eq 'local' })) {
        [void]$reasons.Add([ordered]@{ host = 'local'; reason = 'local_missing' })
    }
    $selected = $null
    $preferLocal = (-not $RemoteOnly) -and (-not $NoPreferLocal) -and (ConvertTo-MhBool (Get-MhProp $Cfg 'prefer_local' $true) $true)
    if ($eligible.Count -gt 0) {
        if ($preferLocal) {
            foreach ($cand in $eligible) {
                if ($cand.hostKind -eq 'local') { $selected = $cand; break }
            }
        }
        if ($null -eq $selected -and $prefSet.Count -gt 0) {
            $bestPref = $null
            $bestPrefScore = [double]::MinValue
            foreach ($cand in $eligible) {
                if ($prefSet.Contains($cand.hostName) -and $cand.score -gt $bestPrefScore) {
                    $bestPrefScore = $cand.score
                    $bestPref = $cand
                }
            }
            $selected = $bestPref
        }
        if ($null -eq $selected) {
            $bestScore = [double]::MinValue
            foreach ($cand in $eligible) {
                if ($cand.score -gt $bestScore) {
                    $bestScore = $cand.score
                    $selected = $cand
                }
            }
        }
    }
    return [ordered]@{ selected = $selected; reasons = @($reasons.ToArray()); needMemMiB = $needMem; needDiskMiB = $needDisk }
}

function Get-MhDispatchHosts {
    param($Opts)
    if ($Opts.ContainsKey('probe-file')) { return (Get-MhHostsFromProbeFile -ProbeFile ([string]$Opts['probe-file'])) }
    $repoHint = ''
    if ($Opts.ContainsKey('repo')) { $repoHint = [string]$Opts['repo'] }
    if ([string]::IsNullOrWhiteSpace($repoHint) -and $Opts.ContainsKey('path')) { $repoHint = [string]$Opts['path'] }
    if ([string]::IsNullOrWhiteSpace($repoHint)) { $repoHint = (Get-Location).ProviderPath }
    try {
        $hosts = Get-MhHostInventoryLive -IncludeResources
        $hasLocal = $false
        foreach ($h in $hosts) { if ([string](Get-MhProp $h 'kind' '') -eq 'local') { $hasLocal = $true; break } }
        if (-not $hasLocal) {
            $localEntry = Get-MhLocalHostEntry -RepoPath $repoHint
            $hosts = @($localEntry) + @($hosts)
        }
        return @($hosts)
    } catch {
        $localEntry = Get-MhLocalHostEntry -RepoPath $repoHint
        $localEntry['inventoryWarnings'] = @('orca_unavailable')
        return @($localEntry)
    }
}

function ConvertTo-MhDispatchPlanEntry {
    param($Meta, $Selection, $TaskDef)
    $s = $Selection.selected
    return [ordered]@{
        taskId = $Meta.taskId
        command = $Meta.command
        project = $Meta.selector
        projectId = if ($null -ne $s) { $s.projectId } else { $null }
        repo = $Meta.repoPath
        branch = $Meta.branch
        dirtyWorktree = $Meta.dirtyWorktree
        dirtyFileCount = $Meta.dirtyFileCount
        estimateMiB = $Meta.estimateMiB
        estimateSource = $Meta.estimateSource
        targetEstimateMiB = $Meta.estimateTargetMiB
        requiredAvailableMiB = $Selection.needMemMiB
        requiredDiskMiB = $Selection.needDiskMiB
        eligible = ($null -ne $s)
        host = if ($null -ne $s) { $s.hostName } else { $null }
        hostId = if ($null -ne $s) { [string](Get-MhProp $s.host 'id' '') } else { $null }
        mode = if ($null -ne $s) { if ($s.hostKind -eq 'local') { 'local' } else { 'remote' } } else { $null }
        availableMiB = if ($null -ne $s) { $s.availableMiB } else { $null }
        diskFreeMiB = if ($null -ne $s) { $s.diskFreeMiB } else { $null }
        cpuPercent = if ($null -ne $s) { $s.cpuPercent } else { $null }
        score = if ($null -ne $s) { $s.score } else { $null }
        worktreeName = ('offload-' + (ConvertTo-MhSlug $Meta.taskId 30))
        reasons = @($Selection.reasons)
        status = if ($null -ne $s) { 'planned' } else { 'no_eligible_host' }
    }
}

function Invoke-MhLocalDispatchExecution {
    param($TaskDef, $Meta, $Selection, $Opts, $Cfg)
    $hostInfo = $Selection.selected.host
    $origin = Get-MhOriginIdentity -TaskSlug ([string]$Meta.taskId)
    $result = [ordered]@{
        taskId = $Meta.taskId
        status = 'failed'
        exitCode = $null
        host = 'local'
        hostId = 'local'
        mode = 'local'
        projectId = [string]$Selection.selected.projectId
        branch = $Meta.branch
        worktreeName = $null
        worktreePath = $Meta.repoPath
        remoteBranch = $null
        preflight = $null
        job = $null
        cleanup = [ordered]@{ attempted = $false; reason = 'local_mode' }
        calibration = $null
        origin = [ordered]@{ originHost = $origin.originHost; originHostId = $origin.originHostId; originSessionId = $origin.originSessionId; lineageId = $origin.lineageId }
        error = $null
        stateFile = $null
    }
    $record = [ordered]@{
        version = 1
        taskId = [string]$Meta.taskId
        command = [string]$Meta.command
        mode = 'local'
        projectId = [string]$Selection.selected.projectId
        projectPath = [string]$Meta.repoPath
        branch = [string]$Meta.branch
        host = 'local'
        hostId = 'local'
        envName = ''
        worktreeName = ''
        worktreePath = [string]$Meta.repoPath
        worktreeBranch = [string]$Meta.branch
        status = 'created'
        keepRequested = $false
        createdAt = (Get-Date).ToString('o')
        updatedAt = (Get-Date).ToString('o')
        cleanup = $null
        originHost = [string]$origin.originHost
        originHostId = [string]$origin.originHostId
        originSessionId = [string]$origin.originSessionId
        lineageId = [string]$origin.lineageId
    }
    $recordPath = Save-MhDispatchRecord -Path $null -Record $record
    $result.stateFile = $recordPath
    $pre = Invoke-MhPreflight -HostInfo $hostInfo -Path ([string]$Meta.repoPath) -RequireConfig ([bool]$Meta.requireConfig) -RequireFiles @($Meta.requireFiles) -TaskId $Meta.taskId -Purpose ([string]$TaskDef.purpose)
    $result.preflight = $pre
    if ($null -eq $pre -or -not (Get-MhProp $pre 'ok' $false)) {
        $result.status = 'blocked'
        $result['blocked'] = @(Get-MhArray (Get-MhProp $pre 'blocked' @()))
        $result['blockedReason'] = 'preflight_blocked'
        $record.status = 'blocked'
        $record['blockedReason'] = 'preflight_blocked'
        $record.updatedAt = (Get-Date).ToString('o')
        [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
        return $result
    }
    $timeoutSec = [int]$Meta.timeoutSec
    if ($timeoutSec -le 0) { $timeoutSec = [int]$Cfg.default_timeout_sec }
    $record.status = 'running'
    $record.updatedAt = (Get-Date).ToString('o')
    [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
    $job = $null
    try {
        $job = Invoke-MhLocalDispatchJob -Worktree ([string]$Meta.repoPath) -Command ([string]$Meta.command) -TimeoutSec $timeoutSec -TaskId ([string]$Meta.taskId)
    } catch {
        $ex = Get-MhErrorFromException $_.Exception
        $result.status = 'failed'
        $result.error = [ordered]@{ code = $(if ([int]$ex.Code -gt 0) { [int]$ex.Code } else { 2 }); message = [string]$ex.Message }
        $record.status = 'failed'
        $record.updatedAt = (Get-Date).ToString('o')
        [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
        return $result
    }
    if ($null -eq $job) {
        $result.status = 'failed'
        $result.error = [ordered]@{ code = 2; message = 'local job returned no result' }
        $record.status = 'failed'
        $record.updatedAt = (Get-Date).ToString('o')
        [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
        return $result
    }
    $result.job = $job
    $exitCode = [int](Get-MhProp $job 'exitCode' 1)
    $result.exitCode = $exitCode
    $timedOut = ConvertTo-MhBool (Get-MhProp $job 'timedOut' $false) $false
    $result['timedOut'] = $timedOut
    if ($exitCode -eq 0 -and -not $timedOut) {
        $result.status = 'done'
        $peakProcMiB = Get-MhProp $job 'peakProcMiB' $null
        $preFree = Get-MhProp $job 'preFreeMiB' $null
        $minFree = Get-MhProp $job 'minFreeMiB' $null
        $freeDrop = $null
        if ($null -ne $preFree -and $null -ne $minFree) { $freeDrop = [math]::Round([math]::Max(0.0, [double]$preFree - [double]$minFree), 1) }
        $basis = 0.0
        if ($null -ne $peakProcMiB -and [double]$peakProcMiB -gt $basis) { $basis = [double]$peakProcMiB }
        if ($null -ne $freeDrop -and [double]$freeDrop -gt $basis) { $basis = [double]$freeDrop }
        $estimate = [math]::Ceiling($basis / 64.0) * 64.0
        if ($estimate -lt 512) { $estimate = 512 }
        $calEntry = [ordered]@{
            repoKey = $Meta.repoKey
            commandKey = (Get-MhCoreCommand $Meta.command)
            toolchain = [string](Get-MhProp $pre 'toolchain' '')
            ecosystem = [string](Get-MhProp $pre 'ecosystem' '')
            peakProcMiB = $peakProcMiB
            hostFreeDropMiB = $freeDrop
            estimatePeakMiB = [int]$estimate
            elapsedSec = Get-MhProp $job 'elapsedSec' $null
            targetMiB = Get-MhProp $job 'targetMiB' $null
            host = 'local'
            measuredAt = (Get-Date).ToString('o')
        }
        $result.calibration = Save-MhCalibrationEntry -Entry $calEntry
        $record.status = 'done'
        $record.cleanup = $result.cleanup
        $record.updatedAt = (Get-Date).ToString('o')
        [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
    } else {
        $result.status = 'failed'
        $result.error = [ordered]@{ code = 2; message = ('local command failed (exit ' + $exitCode + ')') }
        $record.status = 'failed'
        $record.cleanup = $result.cleanup
        $record.updatedAt = (Get-Date).ToString('o')
        [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
    }
    return $result
}

function Invoke-MhDispatchTaskExecution {
    param($TaskDef, $Meta, $Selection, $Opts, $Cfg)
    $hostInfo = $Selection.selected.host
    if (([string]$Selection.selected.hostKind -eq 'local') -or [string]::IsNullOrWhiteSpace([string]$hostInfo['envName'])) {
        return (Invoke-MhLocalDispatchExecution -TaskDef $TaskDef -Meta $Meta -Selection $Selection -Opts $Opts -Cfg $Cfg)
    }
    $project = $Selection.selected.project
    $origin = Get-MhOriginIdentity -TaskSlug ([string]$Meta.taskId)
    $originOut = [ordered]@{ originHost = [string]$origin.originHost; originHostId = [string]$origin.originHostId; originSessionId = [string]$origin.originSessionId; lineageId = [string]$origin.lineageId }
    $result = [ordered]@{
        taskId = $Meta.taskId
        status = 'failed'
        exitCode = $null
        host = $Selection.selected.hostName
        hostId = [string]$Selection.selected.host.id
        mode = 'remote'
        projectId = $Selection.selected.projectId
        branch = $Meta.branch
        worktreeName = ('offload-' + (ConvertTo-MhSlug $Meta.taskId 30))
        worktreePath = $null
        remoteBranch = $null
        preflight = $null
        job = $null
        cleanup = $null
        calibration = $null
        origin = $originOut
        error = $null
        stateFile = $null
    }
    $branchInfo = Resolve-MhRemoteSourceBranch -RepoPath $Meta.repoPath -Branch $Meta.branch -Confirmed:($Opts.ContainsKey('confirm')) -Cfg $Cfg
    $result.branch = $branchInfo.branch
    $wtName = [string]$result.worktreeName
    $wt = New-MhRemoteWorktree -HostInfo $hostInfo -Project $project -Branch ([string]$branchInfo.branch) -Name $wtName -Cfg $Cfg
    $result.worktreePath = $wt.path
    $result.remoteBranch = $wt.branch
    $delegationMarker = $null
    try {
        $dm = Save-MhRemoteDelegationMarker -HostInfo $hostInfo -WorktreePath ([string]$wt.path) -Origin $origin -TaskSlug ([string]$Meta.taskId) -TaskBranch ([string]$wt.branch)
        $delegationMarker = [string](Get-MhProp $dm 'path' '')
        $result['delegationMarker'] = $delegationMarker
    } catch { $result['delegationMarkerError'] = $_.Exception.Message }
    $record = [ordered]@{
        version = 1
        taskId = [string]$Meta.taskId
        command = [string]$Meta.command
        mode = 'remote'
        projectId = [string]$project.projectId
        projectPath = [string](Get-MhProp $project 'path' '')
        branch = [string]$branchInfo.branch
        host = [string]$hostInfo['name']
        hostId = [string]$hostInfo['id']
        envName = [string]$hostInfo['envName']
        worktreeName = $wtName
        worktreePath = [string]$wt.path
        worktreeBranch = [string]$wt.branch
        status = 'created'
        keepRequested = $false
        createdAt = (Get-Date).ToString('o')
        updatedAt = (Get-Date).ToString('o')
        cleanup = $null
        originHost = [string]$origin.originHost
        originHostId = [string]$origin.originHostId
        originSessionId = [string]$origin.originSessionId
        lineageId = [string]$origin.lineageId
        delegationMarker = $delegationMarker
    }
    $recordPath = Save-MhDispatchRecord -Path $null -Record $record
    $result.stateFile = $recordPath
    $pre = Invoke-MhPreflight -HostInfo $hostInfo -Path ([string]$wt.path) -RequireConfig ([bool]$Meta.requireConfig) -RequireFiles @($Meta.requireFiles) -TaskId $Meta.taskId -Purpose ([string]$TaskDef.purpose)
    $result.preflight = $pre
    if ($null -eq $pre -or -not (Get-MhProp $pre 'ok' $false)) {
        $result.status = 'blocked'
        $result['blocked'] = @(Get-MhArray (Get-MhProp $pre 'blocked' @()))
        $result['blockedReason'] = 'preflight_blocked'
        $record.status = 'blocked'
        $record['blockedReason'] = 'preflight_blocked'
        $record.updatedAt = (Get-Date).ToString('o')
        [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
        return $result
    }
    $timeoutSec = [int]$Meta.timeoutSec
    if ($timeoutSec -le 0) { $timeoutSec = [int]$Cfg.default_timeout_sec }
    $payload = ConvertTo-MhPayloadEnvelope -Body (New-MhJobBody) -InputObject @{
        worktree = [string]$wt.path
        command = [string]$Meta.command
        timeoutSec = $timeoutSec
        taskId = [string]$Meta.taskId
        targetDir = ''
    }
    $job = Invoke-MhHostPayload -HostInfo $hostInfo -WorktreePath ([string]$wt.path) -PayloadScript $payload -TimeoutSec ($timeoutSec + 180) -Title ('mh-job-' + (ConvertTo-MhSlug $Meta.taskId 24))
    if ($null -eq $job) { Fail-Mh 2 "no result from remote job $($Meta.taskId)" }
    if (Get-MhProp $job 'fatal' $false) {
        $msg = [string](Get-MhProp (Get-MhProp $job 'error') 'message' 'remote job payload failed')
        Fail-Mh 2 ('remote job payload failed: ' + $msg)
    }
    $result.job = $job
    $exitCode = [int](Get-MhProp $job 'exitCode' 1)
    $result.exitCode = $exitCode
    $timedOut = ConvertTo-MhBool (Get-MhProp $job 'timedOut' $false) $false
    $result['timedOut'] = $timedOut
    if ($exitCode -eq 0 -and -not $timedOut) {
        $result.status = 'done'
        $peakProcMiB = Get-MhProp $job 'peakProcMiB' $null
        $preFree = Get-MhProp $job 'preFreeMiB' $null
        $minFree = Get-MhProp $job 'minFreeMiB' $null
        $freeDrop = $null
        if ($null -ne $preFree -and $null -ne $minFree) { $freeDrop = [math]::Round([math]::Max(0.0, [double]$preFree - [double]$minFree), 1) }
        $basis = 0.0
        if ($null -ne $peakProcMiB -and [double]$peakProcMiB -gt $basis) { $basis = [double]$peakProcMiB }
        if ($null -ne $freeDrop -and [double]$freeDrop -gt $basis) { $basis = [double]$freeDrop }
        $estimate = [math]::Ceiling($basis / 64.0) * 64.0
        if ($estimate -lt 512) { $estimate = 512 }
        $calEntry = [ordered]@{
            repoKey = $Meta.repoKey
            commandKey = (Get-MhCoreCommand $Meta.command)
            toolchain = [string](Get-MhProp $pre 'toolchain' '')
            ecosystem = [string](Get-MhProp $pre 'ecosystem' '')
            peakProcMiB = $peakProcMiB
            hostFreeDropMiB = $freeDrop
            estimatePeakMiB = [int]$estimate
            elapsedSec = Get-MhProp $job 'elapsedSec' $null
            targetMiB = Get-MhProp $job 'targetMiB' $null
            host = $Selection.selected.hostName
            measuredAt = (Get-Date).ToString('o')
        }
        $result.calibration = Save-MhCalibrationEntry -Entry $calEntry
        $keep = $Opts.ContainsKey('keep-worktree') -or $Opts.ContainsKey('keep')
        if (-not $keep) {
            $result.cleanup = Remove-MhRemoteWorktree -HostInfo $hostInfo -Project $project -WorktreePath ([string]$wt.path) -WorktreeBranch ([string]$wt.branch) -Cfg $Cfg
        } else {
            $result.cleanup = [ordered]@{ attempted = $false; reason = 'keep-worktree' }
        }
        $record.status = 'done'
        $record.keepRequested = [bool]$keep
        $record.cleanup = $result.cleanup
        $record.updatedAt = (Get-Date).ToString('o')
        [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
    } else {
        $result.status = 'failed'
        $result['error'] = [ordered]@{ code = 2; message = ('remote command failed (exit ' + $exitCode + ')') }
        $result['cleanup'] = [ordered]@{ attempted = $false; reason = 'failed_worktree_retained'; worktreePath = $wt.path }
        $record.status = 'failed'
        $record.cleanup = $result.cleanup
        $record.updatedAt = (Get-Date).ToString('o')
        [void](Save-MhDispatchRecord -Path $recordPath -Record $record)
    }
    return $result
}

function Invoke-MhDispatchCommand {
    param($Opts, $Cfg, $HostsOverride = $null)
    $execute = $Opts.ContainsKey('execute')
    if ($Opts.ContainsKey('plan')) { $execute = $false }
    $localFlag = $Opts.ContainsKey('local')
    $remoteFlag = $Opts.ContainsKey('remote')
    if ($localFlag -and $remoteFlag) { Fail-Mh 2 '--local and --remote are mutually exclusive' }
    $defs = Get-MhDispatchTaskDefinitions -Opts $Opts -Cfg $Cfg
    $hosts = $HostsOverride
    if ($null -eq $hosts) { $hosts = Get-MhDispatchHosts -Opts $Opts }
    $metas = New-Object System.Collections.ArrayList
    foreach ($d in $defs) { [void]$metas.Add((Resolve-MhDispatchTaskMetadata -TaskDef $d -Opts $Opts -Hosts $hosts -Cfg $Cfg)) }
    $metaLocalOnly = @()
    $metaRemoteOnly = @()
    $metaDelegated = @()
    foreach ($m in $metas) {
        $dctx = Get-MhDelegatedContextForPaths -RepoPath ([string]$m.repoPath)
        $isDelegated = ($null -ne $dctx)
        if ($isDelegated -and $remoteFlag) {
            Fail-Mh 2 'delegated_loop_blocked: delegated worktree or session cannot dispatch to remote hosts' @{ repo = [string]$m.repoPath; originHost = [string](Get-MhProp $dctx 'originHost' ''); lineageId = [string](Get-MhProp $dctx 'lineageId' '') }
        }
        $metaLocalOnly += ($localFlag -or $isDelegated)
        $metaRemoteOnly += $remoteFlag
        $metaDelegated += $isDelegated
    }
    $waitSec = 0
    if ($Opts.ContainsKey('wait-sec')) {
        try { $waitSec = [int]$Opts['wait-sec'] } catch { Fail-Mh 2 'invalid --wait-sec value' }
    } elseif ($execute) { $waitSec = 300 }
    $pollMs = 10000
    if ($Opts.ContainsKey('poll-ms')) {
        try { $pollMs = [Math]::Max(500, [int]$Opts['poll-ms']) } catch { Fail-Mh 2 'invalid --poll-ms value' }
    } elseif ($Opts.ContainsKey('probe-file')) { $pollMs = 500 }
    if (-not $execute) {
        $plan = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $metas.Count; $i++) {
            $sel = Select-MhDispatchHost -Meta $metas[$i] -Hosts $hosts -Cfg $Cfg -LocalOnly:$metaLocalOnly[$i] -RemoteOnly:$metaRemoteOnly[$i]
            if ($metaDelegated[$i] -and $null -eq $sel.selected) {
                Add-MhSelectionReason -Selection $sel -HostName 'local' -Reason 'delegated_local_only'
            }
            [void]$plan.Add((ConvertTo-MhDispatchPlanEntry -Meta $metas[$i] -Selection $sel -TaskDef $defs[$i]))
        }
        $entries = @($plan.ToArray())
        return @{ ExitCode = 0; Output = [ordered]@{ ok = $true; command = 'dispatch'; dryRun = $true; config = @{ reserveMiB = [int]$Cfg.reserve_mib; maxHeavyPerHost = [int]$Cfg.max_heavy_per_host; defaultJobs = [int]$Cfg.default_jobs; diskReserveMiB = [int]$Cfg.disk_reserve_mib }; tasks = $entries } }
    }
    $results = New-Object System.Collections.ArrayList
    $firstFailCode = 0
    for ($i = 0; $i -lt $metas.Count; $i++) {
        $meta = $metas[$i]
        $def = $defs[$i]
        $sel = $null
        $waited = 0
        $swWait = [System.Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            $sel = Select-MhDispatchHost -Meta $meta -Hosts $hosts -Cfg $Cfg -LocalOnly:$metaLocalOnly[$i] -RemoteOnly:$metaRemoteOnly[$i]
            if ($null -ne $sel.selected) { break }
            if ($swWait.Elapsed.TotalSeconds -ge $waitSec) { break }
            Start-Sleep -Milliseconds $pollMs
            try { $hosts = Get-MhDispatchHosts -Opts $Opts } catch { }
        }
        $waited = [math]::Round($swWait.Elapsed.TotalSeconds, 1)
        if ($null -eq $sel.selected) {
            if ($metaDelegated[$i]) { Add-MhSelectionReason -Selection $sel -HostName 'local' -Reason 'delegated_local_only' }
            $planEntry = ConvertTo-MhDispatchPlanEntry -Meta $meta -Selection $sel -TaskDef $def
            $blocked = [ordered]@{
                taskId = $meta.taskId; status = 'no_eligible_host'; exitCode = 5; waitedSec = $waited
                reasons = @($planEntry.reasons); estimateMiB = $meta.estimateMiB; estimateSource = $meta.estimateSource
            }
            [void]$results.Add($blocked)
            if ($firstFailCode -eq 0) { $firstFailCode = 5 }
            continue
        }
        $slotPath = $null
        try {
            $slotPath = Acquire-MhSlot -HostName $sel.selected.hostName -TaskId $meta.taskId -TimeoutSec ([int]$meta.timeoutSec)
            $r = Invoke-MhDispatchTaskExecution -TaskDef $def -Meta $meta -Selection $sel -Opts $Opts -Cfg $Cfg
            [void]$results.Add($r)
            if ($r.status -eq 'blocked') { if ($firstFailCode -eq 0) { $firstFailCode = 3 } }
            elseif ($r.status -ne 'done') { if ($firstFailCode -eq 0) { $firstFailCode = 2 } }
        } catch {
            $ex = Get-MhErrorFromException $_.Exception
            $errCode = [int]$ex.Code
            if ($errCode -eq 0) { $errCode = 2 }
            $entry = [ordered]@{ taskId = $meta.taskId; status = 'error'; exitCode = $errCode; host = $sel.selected.hostName; error = [ordered]@{ code = $errCode; message = [string]$ex.Message; detail = $ex.Detail }; reasons = @(); estimateMiB = $meta.estimateMiB; estimateSource = $meta.estimateSource }
            [void]$results.Add($entry)
            if ($firstFailCode -eq 0) { $firstFailCode = $errCode }
        } finally {
            Release-MhSlot -SlotPath $slotPath
        }
        if ($i -lt ($metas.Count - 1)) {
            try { $hosts = Get-MhDispatchHosts -Opts $Opts } catch { }
        }
    }
    $arr = @($results.ToArray())
    $ok = ($firstFailCode -eq 0)
    return @{ ExitCode = $firstFailCode; Output = [ordered]@{ ok = $ok; command = 'dispatch'; dryRun = $false; results = $arr; exitCode = $firstFailCode } }
}

# ---------------------------------------------------------------------------
# Handoff (capability 2): WIP branch -> push -> remote worktree -> standalone Claude -> brief -> ack
# ---------------------------------------------------------------------------

function Get-MhDirtyEntries {
    param([string]$RepoRoot)
    $r = Invoke-MhGit -RepoPath $RepoRoot -Arguments @('-c', 'core.quotepath=false', 'status', '--porcelain', '-z', '--untracked-files=all') -TimeoutMs 30000
    if ($r.ExitCode -ne 0) { Fail-Mh 2 "git status failed: $($r.StdErr)" }
    $raw = [string]$r.StdOut
    if ([string]::IsNullOrEmpty($raw)) { return ,@() }
    $tokens = $raw -split "`0"
    $entries = New-Object System.Collections.ArrayList
    $i = 0
    while ($i -lt $tokens.Count) {
        $t = [string]$tokens[$i]
        if ($t.Length -lt 4) { $i++; continue }
        $xy = $t.Substring(0, 2)
        $path = $t.Substring(3)
        $kind = $xy.Substring(0, 1)
        $work = $xy.Substring(1, 1)
        if ($kind -eq 'R' -or $kind -eq 'C' -or $work -eq 'R' -or $work -eq 'C') {
            $i++ # skip original path token in -z output
        }
        $i++
        [void]$entries.Add([ordered]@{ status = $xy; path = $path })
    }
    return ,@($entries.ToArray())
}

function Test-MhBlockedFilename {
    param([string]$RelativePath)
    if ([string]::IsNullOrWhiteSpace($RelativePath)) { return $null }
    $norm = $RelativePath -replace '\\', '/'
    $base = ($norm -split '/')[-1].ToLowerInvariant()
    if ($base -eq '.env' -or ($base -like '.env.*' -and $base -notmatch '\.(example|sample|template)$')) { return 'secret_filename_env' }
    if ($base -match '\.(pem|key|p12|pfx|jks|keystore|ppk)$') { return 'secret_filename_key' }
    if ($base -in @('id_rsa', 'id_dsa', 'id_ecdsa', 'id_ed25519', 'credentials.json', '.netrc', '.npmrc', '.pypirc')) { return 'secret_filename_credential' }
    if ($norm -match '(?i)(^|/)\.ssh/') { return 'secret_filename_ssh' }
    if ($norm -match '(?i)(^|/)\.aws/credentials$') { return 'secret_filename_aws' }
    return $null
}

function Get-MhHandoffDirtyScan {
    param([string]$RepoRoot)
    $entries = Get-MhDirtyEntries -RepoRoot $RepoRoot
    $filesOut = New-Object System.Collections.ArrayList
    $blocked = New-Object System.Collections.ArrayList
    foreach ($e in @($entries)) {
        $rel = [string]$e.path
        $status = [string]$e.status
        $full = Join-Path $RepoRoot $rel
        $reason = Test-MhBlockedFilename $rel
        $detail = $null
        $size = $null
        if ($null -eq $reason) {
            if (Test-Path -LiteralPath $full -PathType Leaf) {
                try {
                    $fi = Get-Item -LiteralPath $full -Force
                    $size = [long]$fi.Length
                    if ($size -gt 5MB) { $reason = 'large_file'; $detail = "size=$size" }
                } catch { }
                if ($null -eq $reason) {
                    try {
                        $bytes = [System.IO.File]::ReadAllBytes($full)
                        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
                        $hit = Get-MhSensitiveHit $text
                        if ($null -ne $hit) { $reason = 'sensitive_content'; $detail = $hit }
                    } catch { }
                }
            }
        }
        if ($null -ne $reason) {
            [void]$blocked.Add([ordered]@{ path = $rel; status = $status; reason = $reason; detail = $detail })
        }
        [void]$filesOut.Add([ordered]@{ path = $rel; status = $status; size = $size; blocked = ($null -ne $reason) })
    }
    return [ordered]@{
        dirty = ($entries.Count -gt 0)
        fileCount = $filesOut.Count
        files = @($filesOut.ToArray())
        blocked = @($blocked.ToArray())
    }
}

function New-MhWipCommit {
    param([string]$RepoRoot, [string]$ParentSha, [string]$Slug)
    $tmp = [System.IO.Path]::GetTempPath()
    $stamp = [guid]::NewGuid().ToString('N').Substring(0, 10)
    $idx = Join-Path $tmp ('mh-index-' + $stamp)
    $msgFile = Join-Path $tmp ('mh-msg-' + $stamp + '.txt')
    try {
        $envIdx = @{ GIT_INDEX_FILE = $idx }
        $rt = Invoke-MhGit -RepoPath $RepoRoot -Arguments @('read-tree', $ParentSha) -EnvOverrides $envIdx -TimeoutMs 30000
        if ($rt.ExitCode -ne 0) { Fail-Mh 2 ('git read-tree failed: ' + $rt.StdErr) }
        $add = Invoke-MhGit -RepoPath $RepoRoot -Arguments @('add', '-A') -EnvOverrides $envIdx -TimeoutMs 60000
        if ($add.ExitCode -ne 0) { Fail-Mh 2 ('git add (temp index) failed: ' + $add.StdErr) }
        $wt = Invoke-MhGit -RepoPath $RepoRoot -Arguments @('write-tree') -EnvOverrides $envIdx -TimeoutMs 30000
        if ($wt.ExitCode -ne 0) { Fail-Mh 2 ('git write-tree failed: ' + $wt.StdErr) }
        $tree = ([string]$wt.StdOut).Trim()
        Write-MhTextFile -Path $msgFile -Text ("chore(handoff): WIP snapshot " + $Slug)
        $ct = Invoke-MhGit -RepoPath $RepoRoot -Arguments @('commit-tree', $tree, '-p', $ParentSha, '-F', $msgFile) -TimeoutMs 30000
        if ($ct.ExitCode -ne 0) { Fail-Mh 2 ('git commit-tree failed: ' + $ct.StdErr) }
        $newSha = ([string]$ct.StdOut).Trim()
        if ([string]::IsNullOrWhiteSpace($newSha)) { Fail-Mh 2 'commit-tree returned no commit' }
        return $newSha
    } finally {
        try { if (Test-Path -LiteralPath $idx) { Remove-Item -LiteralPath $idx -Force } } catch { }
        try { if (Test-Path -LiteralPath $msgFile) { Remove-Item -LiteralPath $msgFile -Force } } catch { }
    }
}

function New-MhHandoffBranch {
    param([string]$RepoPath, [string]$Slug, [string]$Branch, $Cfg)
    $snap = Get-MhGitSnapshot -RepoPath $RepoPath
    if ([string]::IsNullOrWhiteSpace($snap.head)) { Fail-Mh 2 'repository has no HEAD commit' }
    $branchName = [string]$Branch
    if ([string]::IsNullOrWhiteSpace($branchName)) {
        $branchName = 'handoff/' + (ConvertTo-MhSlug $Slug 30) + '-' + (Get-Date).ToString('yyyyMMdd-HHmmss')
    }
    $branchName = Get-MhNormalizedBranch $branchName
    if (Test-MhProtectedBranch -Branch $branchName -Cfg $Cfg) {
        Fail-Mh 2 "handoff branch may not be protected: $branchName"
    }
    $ref = 'refs/heads/' + $branchName
    $exists = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('rev-parse', '--verify', '--quiet', $ref)
    if ($exists.ExitCode -eq 0) { Fail-Mh 2 "local branch already exists: $branchName" }
    $ls = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('ls-remote', '--heads', 'origin', $ref) -TimeoutMs 60000
    if ($ls.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace(([string]$ls.StdOut).Trim())) {
        Fail-Mh 2 "remote branch already exists: origin/$branchName"
    }
    $scan = Get-MhHandoffDirtyScan -RepoRoot $snap.repoPath
    $blockedArr = @($scan.blocked)
    if ($blockedArr.Count -gt 0) {
        Fail-Mh 3 'handoff_blocked: uncommitted files include sensitive or oversized content; resolve before handoff' @{ blocked = $blockedArr; files = @($scan.files); repo = $snap.repoPath }
    }
    $commit = $snap.head
    $wip = $false
    if ($scan.dirty) {
        $commit = New-MhWipCommit -RepoRoot $snap.repoPath -ParentSha $snap.head -Slug $Slug
        $wip = $true
    }
    $u = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('update-ref', $ref, $commit) -TimeoutMs 30000
    if ($u.ExitCode -ne 0) { Fail-Mh 2 ('git update-ref failed: ' + $u.StdErr) }
    $psh = Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('push', 'origin', ($ref + ':' + $ref)) -TimeoutMs 120000
    if ($psh.ExitCode -ne 0) {
        try { [void](Invoke-MhGit -RepoPath $snap.repoPath -Arguments @('update-ref', '-d', $ref)) } catch { }
        Fail-Mh 2 ('git push handoff branch failed: ' + ([string]$psh.StdErr).Trim()) @{ branch = $branchName; localCommit = $commit }
    }
    return [ordered]@{
        repoPath = $snap.repoPath
        branch = $branchName
        commit = $commit
        wipCommit = $wip
        dirtyFileCount = [int]$scan.fileCount
        pushed = $true
        previousBranch = [string]$snap.currentBranch
        existingHead = [string]$snap.head
    }
}

function Wait-MhRemoteAgentReady {
    param($HostInfo, [string]$Handle, [int]$TimeoutSec)
    if ($TimeoutSec -le 0) { return [ordered]@{ ready = $false; tail = @() } }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $tail = @()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        try {
            $tr = Get-MhTerminalTail -HostInfo $HostInfo -Handle $Handle
            if ($tr.ok) {
                $tail = @($tr.tail)
                $all = ($tail -join "`n")
                if ($all -match 'HANDOFF_READY') { return [ordered]@{ ready = $true; tail = $tail } }
            }
        } catch { }
        Start-Sleep -Milliseconds 1000
    }
    return [ordered]@{ ready = $false; tail = @($tail) }
}

function New-MhHandoffBrief {
    param([string]$Slug, [string]$Subject, $TargetHost, $Project, [string]$Branch, $Wt, [string]$UserBriefPath, [string]$Handle, [string]$Model = '', [string]$Effort = '', $Origin = $null, [switch]$Reuse)
    if ([string]::IsNullOrWhiteSpace($UserBriefPath) -or -not (Test-Path -LiteralPath $UserBriefPath -PathType Leaf)) {
        Fail-Mh 2 'handoff requires --brief-file <path> containing the task continuation brief'
    }
    $userText = (Read-MhTextFile $UserBriefPath).Trim()
    if ([string]::IsNullOrWhiteSpace($userText)) { Fail-Mh 2 'handoff brief file is empty' }
    $hit = Get-MhSensitiveHit $userText
    if ($null -ne $hit) { Fail-Mh 3 ("handoff_blocked: brief looks like it contains a secret ($hit); sanitize it before sending") @{ reason = $hit } }
    $envLabel = [string]$TargetHost.name
    $originHost = [string](Get-MhProp $Origin 'originHost' '')
    $originSession = [string](Get-MhProp $Origin 'originSessionId' '')
    $lineage = [string](Get-MhProp $Origin 'lineageId' '')
    $lines = New-Object System.Collections.ArrayList
    foreach ($l in @(
        ('# 跨机交接简报 · ' + $Slug),
        '',
        ('- 目标主机：' + $envLabel),
        ('- 项目：' + [string]$Project.projectId + ' (' + [string]$Project.displayName + ')'),
        ('- 仓库路径：' + [string]$Project.path),
        ('- 分支：origin/' + $Branch),
        ('- 远端工作树：' + [string]$Wt.path),
        ('- 远端实际分支：' + [string]$Wt.branch),
        ('- 远端终端 handle：' + $Handle),
        ('- 发起主机与会话：' + $originHost + ' / ' + $originSession + ' / lineage=' + $lineage),
        ('- 委派模式：' + $(if ($Reuse) { '复用登记窗口' } else { '新建独立窗口' })),
        '',
        '## 任务简报正文',
        '',
        $userText,
        '',
        '---',
        '',
        '## Orca 回执协议（必须执行）',
        ''
    )) { [void]$lines.Add($l) }
    if ($Reuse) {
        [void]$lines.Add('0. 本窗口是本技能登记的复用窗口。接管新任务前先确认当前工作树干净；执行 `git fetch origin` 并切换到新任务分支（例如 `git checkout -B <remoteBranch> origin/' + $Branch + '`）；若工作树不干净或切换失败，不要自行新建窗口，立即 reply `ACK handoff ' + $Slug + ' BLOCKED: <原因>` 并停止。')
    }
    foreach ($l in @(
        ('1. 收到本交接后、开始工作前，先运行 `orca orchestration check --terminal ' + $Handle + ' --json` 读取消息；找到 type/type=handoff 的消息 id（msg_...）。'),
        ('2. 立即运行 `orca orchestration reply --id <消息id> --body "ACK handoff ' + $Slug + ': <一句话复述目标与第一步>"`，再开始工作。'),
        '3. 不要只在终端打印确认或答复；只有通过 orchestration reply 发出，发起方才能收到回执。',
        '4. 你是本次任务的委派执行方：不得把同一任务再次 dispatch / handoff 到其它主机（尤其禁止派回来源主机或来源会话）；禁止未经用户确认反向往回派发。请直接在本工作树执行；资源不足、环境阻塞或需要用户决定时，通过 orchestration reply 报告。',
        '5. 工作过程中遇到阻塞、需要用户决定或完成任务，使用 orchestration reply 回报；不要擅自 push master 或执行部署/发布。',
        '6. Git 规则：master 只能本地提交/合并；push master 与部署必须由用户当前轮确认；禁止对 master force/reset/delete；只允许在非 master 分支自动提交/推送。',
        '7. 远端是完整开发环境：缺少测试配置可按仓库模板/示例自建；缺少真实敏感依赖文件时先停下来通过 reply 通知用户补全，不要伪造或外传密钥。',
        ''
    )) { [void]$lines.Add($l) }
    return ($lines.ToArray() -join "`n")
}

function Wait-MhHandoffAck {
    param([string]$RemoteHandle, [string]$LocalHandle, [string]$Slug, [int]$TimeoutSec, $HostInfo)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lastError = $null
    $consumedOther = 0
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $args = @('orchestration', 'check')
        if (-not [string]::IsNullOrWhiteSpace($LocalHandle)) { $args += @('--terminal', $LocalHandle) }
        $args += @('--wait', '--timeout-ms', '8000', '--json')
        $r = $null
        try {
            $r = Invoke-MhOrcaJson -Arguments $args -TimeoutMs 20000
        } catch {
            $lastError = $_.Exception.Message
            Start-Sleep -Milliseconds 500
            continue
        }
        if (-not $r.Ok) { $lastError = 'orca orchestration check returned ok=false'; continue }
        $messages = @(Get-MhArray (Get-MhProp (Get-MhProp $r.Raw 'result') 'messages' @()))
        foreach ($m in $messages) {
            $mtype = [string](Get-MhProp $m 'type' '')
            if ($mtype -eq 'heartbeat') { continue }
            $body = [string](Get-MhProp $m 'body' '')
            $from = [string](Get-MhProp $m 'from' '')
            $msgId = [string](Get-MhProp $m 'id' '')
            if ([string]::IsNullOrWhiteSpace($body)) { continue }
            $fromRemote = (-not [string]::IsNullOrWhiteSpace($RemoteHandle)) -and ($from -like ('*' + $RemoteHandle + '*'))
            $fromLocal = (-not [string]::IsNullOrWhiteSpace($LocalHandle)) -and ($from -like ('*' + $LocalHandle + '*'))
            $ackPattern = '(?im)^\s*ACK\s+handoff\s+' + [regex]::Escape($Slug) + '\b'
            $looksLikeOwnBrief = ($fromLocal -or ($body.Length -gt 800))
            $isAck = $false
            if ($fromRemote -and -not $fromLocal) { $isAck = $true }
            elseif (-not $looksLikeOwnBrief -and ($body -match $ackPattern)) { $isAck = $true }
            if ($isAck) {
                return [ordered]@{
                    ackReceived = $true
                    ack = [ordered]@{ id = $msgId; type = $mtype; from = $from; subject = [string](Get-MhProp $m 'subject' ''); body = $body }
                    ackTimedOut = $false
                    ackViaTerminalOnly = $false
                    waitedSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
                    otherMessages = $consumedOther
                }
            }
            $consumedOther++
        }
    }
    $tailText = ''
    try {
        $tr = Get-MhTerminalTail -HostInfo $HostInfo -Handle $RemoteHandle
        if ($tr.ok) {
            $all = (@($tr.tail) -join "`n")
            if ($all.Length -gt 3000) { $all = $all.Substring($all.Length - 3000) }
            $tailText = $all
        }
    } catch { }
    $viaTerminal = ($tailText -match ('(?i)ACK\s+handoff\s+' + [regex]::Escape($Slug)))
    return [ordered]@{
        ackReceived = $false
        ack = $null
        ackTimedOut = $true
        ackViaTerminalOnly = $viaTerminal
        waitedSec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        lastCheckError = $lastError
        terminalTail = $tailText
        otherMessages = $consumedOther
    }
}

function New-MhHandoffRecordPath {
    param([string]$Slug)
    $dir = Ensure-MhDir (Join-Path (Get-MhHomeDir) 'handoff\records')
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
    return (Join-Path $dir ((ConvertTo-MhSlug $Slug 30) + '-' + $stamp + '.json'))
}

function Save-MhHandoffRecord {
    param([string]$Slug, $Record)
    $path = New-MhHandoffRecordPath -Slug $Slug
    Write-MhJsonFile -Path $path -Object $Record
    return $path
}

function Save-MhHandoffRecordUpdate {
    param([string]$ExistingPath, [string]$Slug, $Record)
    if (-not [string]::IsNullOrWhiteSpace($ExistingPath)) {
        Write-MhJsonFile -Path $ExistingPath -Object $Record
        return $ExistingPath
    }
    return (Save-MhHandoffRecord -Slug $Slug -Record $Record)
}

function ConvertTo-MhComparablePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    return (($Path.Trim() -replace '\\', '/') -replace '/+$', '').ToLowerInvariant()
}

function Get-MhOrcaResultList {
    param([string[]]$Arguments, [string]$Key)
    try {
        $r = Invoke-MhOrcaJson -Arguments $Arguments -TimeoutMs 60000
        if ($null -eq $r -or -not $r.Ok) { return $null }
        $res = Get-MhProp $r.Raw 'result' $null
        $arr = Get-MhProp $res $Key $null
        if ($null -eq $arr) { return ,@() }
        return ,@(Get-MhArray $arr)
    } catch { return $null }
}

function Find-MhReusableHandoffWindow {
    param($Target, $Project, $Cfg)
    if ($null -eq $Target -or $null -eq $Project) { return $null }
    $envName = [string](Get-MhProp $Target 'envName' '')
    if ([string]::IsNullOrWhiteSpace($envName)) { return $null }
    $projectId = [string](Get-MhProp $Project 'projectId' '')
    if ([string]::IsNullOrWhiteSpace($projectId)) { return $null }
    $dir = Join-Path (Get-MhHomeDir) 'handoff\records'
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $null }
    $candidates = New-Object System.Collections.ArrayList
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $rec = $null
        try { $rec = Read-MhJsonFile $f.FullName } catch { continue }
        if ($null -eq $rec) { continue }
        if ([string](Get-MhProp $rec 'status' '') -ne 'acked') { continue }
        if (-not [string]::Equals([string](Get-MhProp $rec 'projectId' ''), $projectId, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $recEnv = [string](Get-MhProp $rec 'targetEnv' '')
        $recHost = [string](Get-MhProp $rec 'targetHost' '')
        $recId = [string](Get-MhProp $rec 'targetId' '')
        $targetMatch = ([string]::Equals($recEnv, $envName, [System.StringComparison]::OrdinalIgnoreCase)) -or
            ([string]::Equals($recHost, [string](Get-MhProp $Target 'name' ''), [System.StringComparison]::OrdinalIgnoreCase)) -or
            ([string]::Equals($recId, [string](Get-MhProp $Target 'id' ''), [System.StringComparison]::OrdinalIgnoreCase))
        if (-not $targetMatch) { continue }
        if ([string]::IsNullOrWhiteSpace([string](Get-MhProp $rec 'worktreePath' ''))) { continue }
        if ([string]::IsNullOrWhiteSpace([string](Get-MhProp $rec 'termHandle' ''))) { continue }
        $cl = Get-MhProp $rec 'cleanup' $null
        if ($null -ne $cl) {
            $clStatus = [string](Get-MhProp $cl 'status' '')
            if ($clStatus -in @('cleaned', 'already_absent')) { continue }
            if (ConvertTo-MhBool (Get-MhProp $cl 'worktreeRemoved' $false) $false) { continue }
        }
        $ts = [string](Get-MhProp $rec 'ackedAt' (Get-MhProp $rec 'updatedAt' (Get-MhProp $rec 'createdAt' '')))
        [void]$candidates.Add([ordered]@{ path = $f.FullName; record = $rec; sortKey = $ts })
    }
    if ($candidates.Count -eq 0) { return $null }
    $sorted = @($candidates.ToArray() | Sort-Object -Property @{ Expression = { $_.sortKey }; Descending = $true })
    $terms = Get-MhOrcaResultList -Arguments @('terminal', 'list', '--environment', $envName, '--json') -Key 'terminals'
    if ($null -eq $terms) { return $null }
    $agents = Get-MhOrcaResultList -Arguments @('agent', 'list', '--environment', $envName, '--json') -Key 'agents'
    if ($null -eq $agents) { return $null }
    $wts = Get-MhOrcaResultList -Arguments @('worktree', 'list', '--environment', $envName, '--json') -Key 'worktrees'
    if ($null -eq $wts) { return $null }
    foreach ($cand in $sorted) {
        $rec = $cand.record
        $handle = [string](Get-MhProp $rec 'termHandle' '')
        $wtPath = ConvertTo-MhComparablePath ([string](Get-MhProp $rec 'worktreePath' ''))
        $term = $null
        foreach ($t in $terms) {
            if ([string]::Equals([string](Get-MhProp $t 'handle' ''), $handle, [System.StringComparison]::OrdinalIgnoreCase)) { $term = $t; break }
        }
        if ($null -eq $term) { continue }
        if ([string](Get-MhProp $term 'verdict' '') -ne 'live') { continue }
        if (ConvertTo-MhBool (Get-MhProp $term 'orphaned' $false) $false) { continue }
        $writableVal = Get-MhProp $term 'writable' $null
        if ($null -ne $writableVal -and -not (ConvertTo-MhBool $writableVal $false)) { continue }
        $connected = Get-MhProp $term 'connected' $null
        if ($null -ne $connected -and -not (ConvertTo-MhBool $connected $false)) { continue }
        $wt = $null
        foreach ($w in $wts) {
            if ([string]::Equals((ConvertTo-MhComparablePath ([string](Get-MhProp $w 'path' ''))), $wtPath, [System.StringComparison]::OrdinalIgnoreCase)) { $wt = $w; break }
        }
        if ($null -eq $wt) { continue }
        if (ConvertTo-MhBool (Get-MhProp $wt 'isMainWorktree' $false) $false) { continue }
        if (ConvertTo-MhBool (Get-MhProp $wt 'isPinned' $false) $false) { continue }
        if (ConvertTo-MhBool (Get-MhProp $wt 'isArchived' $false) $false) { continue }
        if (-not [string]::Equals([string](Get-MhProp $wt 'workspaceStatus' ''), 'clean', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $otherLive = $false
        foreach ($t2 in $terms) {
            if ([string]::Equals([string](Get-MhProp $t2 'handle' ''), $handle, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            if ([string]::Equals((ConvertTo-MhComparablePath ([string](Get-MhProp $t2 'worktreePath' ''))), $wtPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                $v2 = [string](Get-MhProp $t2 'verdict' '')
                if ($v2 -ne 'exited') { $otherLive = $true; break }
            }
        }
        if ($otherLive) { continue }
        $recWtRaw = [string](Get-MhProp $rec 'worktreePath' '')
        $wtId = [string](Get-MhProp $wt 'id' '')
        $tabId = [string](Get-MhProp $term 'tabId' '')
        $leafId = [string](Get-MhProp $term 'leafId' '')
        $paneKey = if (-not [string]::IsNullOrWhiteSpace($tabId) -and -not [string]::IsNullOrWhiteSpace($leafId)) { $tabId + ':' + $leafId } else { '' }
        $matchedAgents = New-Object System.Collections.ArrayList
        foreach ($a in $agents) {
            if (Test-MhAgentMatchesResource -Agent $a -WorktreePath $recWtRaw -WorktreeId $wtId -TermHandle $handle -Terminal $term) {
                [void]$matchedAgents.Add($a)
            }
        }
        if ($matchedAgents.Count -lt 1) { continue }
        $allIdle = $true
        $ag = $matchedAgents[0]
        foreach ($ma in $matchedAgents) {
            $mState = ([string](Get-MhProp $ma 'state' '')).ToLowerInvariant()
            $mMain = ([string](Get-MhProp $ma 'mainAgentState' '')).ToLowerInvariant()
            if ($mState -ne 'done' -or (-not [string]::IsNullOrWhiteSpace($mMain) -and $mMain -ne 'done')) { $allIdle = $false; break }
        }
        if (-not $allIdle) { continue }
        $dirtyState = Get-MhCleanupWorktreeDirtyState -HostInfo $Target -WorktreePath $recWtRaw
        if ($null -eq $dirtyState -or -not (ConvertTo-MhBool (Get-MhProp $dirtyState 'ok' $false) $false) -or (ConvertTo-MhBool (Get-MhProp $dirtyState 'dirty' $true) $true)) { continue }
        $agId = [string](Get-MhProp $ag 'orcaSessionId' '')
        $otherActive = $false
        foreach ($a2 in $agents) {
            $a2Id = [string](Get-MhProp $a2 'orcaSessionId' '')
            if (-not [string]::IsNullOrWhiteSpace($agId) -and $a2Id -eq $agId) { continue }
            $sameWt = $false
            if (-not [string]::IsNullOrWhiteSpace($wtId) -and [string](Get-MhProp $a2 'worktreeId' '') -eq $wtId) { $sameWt = $true }
            if (-not $sameWt) {
                $aw = [string](Get-MhProp $a2 'workspace' (Get-MhProp $a2 'worktreePath' ''))
                if ([string]::Equals((ConvertTo-MhComparablePath $aw), $wtPath, [System.StringComparison]::OrdinalIgnoreCase)) { $sameWt = $true }
            }
            if (-not $sameWt) { continue }
            $s2 = ([string](Get-MhProp $a2 'state' '')).ToLowerInvariant()
            if ($s2 -in @('working', 'blocked', 'waiting')) { $otherActive = $true; break }
            if ([string]::IsNullOrWhiteSpace($s2) -or (@('done', 'idle') -notcontains $s2)) { $otherActive = $true; break }
        }
        if ($otherActive) { continue }
        return [ordered]@{
            recordPath = [string]$cand.path
            record = $rec
            termHandle = $handle
            tabId = $tabId
            leafId = $leafId
            paneKey = $paneKey
            agentId = $agId
            worktreePath = [string](Get-MhProp $rec 'worktreePath' '')
            worktreeName = [string](Get-MhProp $rec 'worktreeName' '')
        }
    }
    return $null
}

function Invoke-MhHandoffOne {
    param($Opts, $Cfg)
    $repoPath = if ($Opts.ContainsKey('repo')) { [string]$Opts['repo'] } else { (Get-Location).ProviderPath }
    $snap = Get-MhGitSnapshot -RepoPath $repoPath
    $delegated = Get-MhDelegatedContextForPaths -RepoPath $snap.repoPath
    if ($null -ne $delegated) {
        Fail-Mh 2 'delegated_loop_blocked: delegated worktree or session cannot create another handoff' @{ repo = [string]$snap.repoPath; originHost = [string](Get-MhProp $delegated 'originHost' ''); lineageId = [string](Get-MhProp $delegated 'lineageId' '') }
    }
    $planOnly = $Opts.ContainsKey('plan')
    $slug = if ($Opts.ContainsKey('slug')) { [string]$Opts['slug'] } else { '' }
    if ([string]::IsNullOrWhiteSpace($slug)) {
        $slug = (ConvertTo-MhSlug ([string]$snap.currentBranch)) + '-' + (Get-Date).ToString('yyyyMMdd')
    }
    $origin = Get-MhOriginIdentity -TaskSlug $slug
    $selector = ''
    if ($Opts.ContainsKey('project')) { $selector = [string]$Opts['project'] }
    if ([string]::IsNullOrWhiteSpace($selector)) {
        try { $selector = [string](Find-MhLocalProjectId -LocalRepo $snap.repoPath) } catch { $selector = '' }
    }
    if ([string]::IsNullOrWhiteSpace($selector)) { $selector = Split-Path -Leaf $snap.repoPath }
    $reusePolicy = ConvertTo-MhBool (Get-MhProp $Cfg 'reuse_idle_windows' $true) $true
    if ($Opts.ContainsKey('no-reuse-idle') -or $Opts.ContainsKey('new-window')) { $reusePolicy = $false }
    $targetName = [string]$Opts['target']
    if ([string]::IsNullOrWhiteSpace($targetName)) { Fail-Mh 2 'handoff requires --target <paired environment name or id or auto>' }
    $target = $null
    $targetProject = $null
    $reuseCandidate = $null
    if ([string]::Equals($targetName, 'auto', [System.StringComparison]::OrdinalIgnoreCase)) {
        $hosts = @()
        try { $hosts = Get-MhHostInventoryLive -IncludeResources } catch {
            Fail-Mh 2 ('handoff --target auto requires Orca host inventory: ' + $_.Exception.Message)
        }
        $needWinMiB = [double]$Cfg.reserve_mib + [double]$Cfg.window_estimate_mib
        $candidates = New-Object System.Collections.ArrayList
        foreach ($h in $hosts) {
            if ([string]::IsNullOrWhiteSpace([string](Get-MhProp $h 'envName' ''))) { continue }
            if ([string](Get-MhProp $h 'platform' '') -ne 'win32') { continue }
            $p = Find-MhProjectOnHost -HostInfo $h -Selector $selector
            if ($null -eq $p) { continue }
            $avail = Get-MhProp $h 'availableMiB' $null
            if ($null -eq $avail -or [double]$avail -lt $needWinMiB) { continue }
            $cpu = Get-MhProp $h 'cpuPercent' $null
            $cpuNum = if ($null -ne $cpu) { [double]$cpu } else { 100.0 }
            $score = [double]$avail - ($cpuNum * 0.5)
            $rc = $null
            if ($reusePolicy) { $rc = Find-MhReusableHandoffWindow -Target $h -Project $p -Cfg $Cfg }
            [void]$candidates.Add([ordered]@{ host = $h; project = $p; score = $score; reuse = $rc })
        }
        if ($candidates.Count -eq 0) {
            Fail-Mh 5 'no eligible remote host for handoff' @{ selector = $selector; requiredAvailableMiB = $needWinMiB }
        }
        $withReuse = @($candidates.ToArray() | Where-Object { $null -ne $_.reuse })
        $pool = if ($withReuse.Count -gt 0) { $withReuse } else { @($candidates.ToArray()) }
        $best = $null
        $bestScore = [double]::MinValue
        foreach ($c in $pool) {
            if ($c.score -gt $bestScore) { $bestScore = $c.score; $best = $c }
        }
        $target = $best.host
        $targetProject = $best.project
        $reuseCandidate = $best.reuse
    } else {
        $hosts = Get-MhHostInventoryLive -NoResources
        foreach ($h in @($hosts)) {
            if ([string]::IsNullOrWhiteSpace([string]$h.envName)) { continue }
            if ([string]::Equals([string]$h.name, $targetName, [System.StringComparison]::OrdinalIgnoreCase) -or [string]::Equals([string]$h.id, $targetName, [System.StringComparison]::OrdinalIgnoreCase)) { $target = $h; break }
        }
        if ($null -eq $target) { Fail-Mh 2 "handoff target is not a paired remote environment: $targetName" }
        $targetProject = Find-MhProjectOnHost -HostInfo $target -Selector $selector
        if ($null -eq $targetProject) {
            Fail-Mh 2 "target host '$($target.name)' has no project matching '$selector'" @{ target = $target.name; selector = $selector }
        }
        if ($reusePolicy) {
            $reuseCandidate = Find-MhReusableHandoffWindow -Target $target -Project $targetProject -Cfg $Cfg
        }
    }
    $branchInput = if ($Opts.ContainsKey('branch')) { [string]$Opts['branch'] } else { '' }
    $readyTimeout = [int]$Cfg.handoff_ready_timeout_sec
    if ($Opts.ContainsKey('ready-timeout-sec')) { try { $readyTimeout = [int]$Opts['ready-timeout-sec'] } catch { Fail-Mh 2 'invalid --ready-timeout-sec' } }
    $ackTimeout = [int]$Cfg.handoff_ack_timeout_sec
    if ($Opts.ContainsKey('ack-timeout-sec')) { try { $ackTimeout = [int]$Opts['ack-timeout-sec'] } catch { Fail-Mh 2 'invalid --ack-timeout-sec' } }
    $subject = if ($Opts.ContainsKey('subject')) { [string]$Opts['subject'] } else { 'Orca handoff: ' + $slug }
    $briefFile = if ($Opts.ContainsKey('brief-file')) { [string]$Opts['brief-file'] } else { '' }
    $requireConfig = [bool]$Cfg.handoff_require_config
    if ($Opts.ContainsKey('require-config')) { $requireConfig = $true }
    if ($Opts.ContainsKey('no-require-config')) { $requireConfig = $false }
    $reqFiles = if ($Opts.ContainsKey('require-file')) { @(Get-MhArray $Opts['require-file']) } else { @() }
    $model = if ($Opts.ContainsKey('model')) { [string]$Opts['model'] } else { '' }
    $effort = if ($Opts.ContainsKey('effort')) { [string]$Opts['effort'] } else { '' }
    $originOut = [ordered]@{ originHost = [string]$origin.originHost; originHostId = [string]$origin.originHostId; originSessionId = [string]$origin.originSessionId; lineageId = [string]$origin.lineageId }
    if ($planOnly) {
        $scan = Get-MhHandoffDirtyScan -RepoRoot $snap.repoPath
        $branchPlan = if ([string]::IsNullOrWhiteSpace($branchInput)) { 'handoff/' + (ConvertTo-MhSlug $slug 30) + '-<timestamp>' } else { $branchInput }
        $reuseWindowOut = $null
        if ($null -ne $reuseCandidate) {
            $rrec = Get-MhProp $reuseCandidate 'record' $null
            $reuseWindowOut = [ordered]@{
                recordPath = [string](Get-MhProp $reuseCandidate 'recordPath' '')
                termHandle = [string](Get-MhProp $reuseCandidate 'termHandle' '')
                worktreePath = [string](Get-MhProp $reuseCandidate 'worktreePath' '')
                worktreeName = [string](Get-MhProp $reuseCandidate 'worktreeName' '')
                targetEnv = if ($null -ne $rrec) { [string](Get-MhProp $rrec 'targetEnv' '') } else { '' }
                reuseCount = if ($null -ne $rrec) { [int](Get-MhProp $rrec 'reuseCount' 0) } else { 0 }
            }
        }
        return @{ ExitCode = 0; Output = [ordered]@{
            ok = $true; command = 'handoff'; dryRun = $true; slug = $slug; target = [string]$target.name; projectId = [string]$targetProject.projectId
            projectPath = [string]$targetProject.path; localBranch = [string]$snap.currentBranch; plannedBranch = $branchPlan
            dirty = [bool]$scan.dirty; dirtyFileCount = [int]$scan.fileCount; dirtyFiles = @($scan.files); blocked = @($scan.blocked)
            requiresBriefFile = (-not $Opts.ContainsKey('brief-file')); wouldLaunchAgent = ($null -eq $reuseCandidate)
            wouldCreateWorktree = ($null -eq $reuseCandidate)
            reusePolicy = $reusePolicy; wouldReuseWindow = ($null -ne $reuseCandidate); reuseWindow = $reuseWindowOut
            origin = $originOut
        } }
    }
    $briefCheck = $briefFile
    if ([string]::IsNullOrWhiteSpace($briefCheck) -or -not (Test-Path -LiteralPath $briefCheck -PathType Leaf)) {
        Fail-Mh 2 'handoff requires --brief-file <path>'
    }
    $br = New-MhHandoffBranch -RepoPath $snap.repoPath -Slug $slug -Branch $branchInput -Cfg $Cfg
    $isReuse = ($null -ne $reuseCandidate)
    $recordPath = ''
    if ($isReuse) {
        $old = $reuseCandidate.record
        $recordPath = [string]$reuseCandidate.recordPath
        $record = [ordered]@{
            version = 1
            slug = $slug
            status = 'worktree_created'
            targetHost = [string](Get-MhProp $old 'targetHost' ([string]$target.name))
            targetId = [string](Get-MhProp $old 'targetId' ([string]$target.id))
            targetEnv = [string](Get-MhProp $old 'targetEnv' ([string]$target.envName))
            projectId = [string]$targetProject.projectId
            repoPath = [string]$snap.repoPath
            branch = [string]$br.branch
            commit = [string]$br.commit
            wipCommit = [bool]$br.wipCommit
            dirtyFileCount = [int]$br.dirtyFileCount
            worktreeName = [string]$reuseCandidate.worktreeName
            worktreePath = [string]$reuseCandidate.worktreePath
            remoteBranch = [string]$br.branch
            termHandle = [string]$reuseCandidate.termHandle
            readySeen = $true
            reused = $true
            reuseCount = ([int](Get-MhProp $old 'reuseCount' 0) + 1)
            firstSlug = [string](Get-MhProp $old 'slug' $slug)
            previousBranch = [string](Get-MhProp $old 'remoteBranch' '')
            messageId = $null
            briefPath = $null
            ack = $null
            ackTimedOut = $false
            ackViaTerminalOnly = $false
            createdAt = [string](Get-MhProp $old 'createdAt' (Get-Date).ToString('o'))
            updatedAt = (Get-Date).ToString('o')
            reusedAt = (Get-Date).ToString('o')
            lastTaskSlug = $slug
            lastTaskBranch = [string]$br.branch
            originHost = [string]$origin.originHost
            originHostId = [string]$origin.originHostId
            originSessionId = [string]$origin.originSessionId
            lineageId = [string]$origin.lineageId
        }
        $wt = [ordered]@{ path = [string]$reuseCandidate.worktreePath; branch = [string]$br.branch; name = [string]$reuseCandidate.worktreeName; host = [string]$target.name; projectId = [string]$targetProject.projectId }
        $handle = [string]$reuseCandidate.termHandle
    } else {
        $wtName = 'handoff-' + (ConvertTo-MhSlug $slug 30) + '-' + (Get-Date).ToString('HHmmss')
        $wt = New-MhRemoteWorktree -HostInfo $target -Project $targetProject -Branch ([string]$br.branch) -Name $wtName -Cfg $Cfg
        $record = [ordered]@{
            version = 1
            slug = $slug
            status = 'worktree_created'
            targetHost = [string]$target.name
            targetId = [string]$target.id
            targetEnv = [string]$target.envName
            projectId = [string]$targetProject.projectId
            repoPath = [string]$snap.repoPath
            branch = [string]$br.branch
            commit = [string]$br.commit
            wipCommit = [bool]$br.wipCommit
            dirtyFileCount = [int]$br.dirtyFileCount
            worktreeName = $wtName
            worktreePath = [string]$wt.path
            remoteBranch = [string]$wt.branch
            termHandle = $null
            readySeen = $false
            reused = $false
            reuseCount = 0
            messageId = $null
            briefPath = $null
            ack = $null
            ackTimedOut = $false
            ackViaTerminalOnly = $false
            createdAt = (Get-Date).ToString('o')
            updatedAt = (Get-Date).ToString('o')
            originHost = [string]$origin.originHost
            originHostId = [string]$origin.originHostId
            originSessionId = [string]$origin.originSessionId
            lineageId = [string]$origin.lineageId
        }
        $handle = ''
    }
    try {
        $pre = Invoke-MhPreflight -HostInfo $target -Path ([string]$wt.path) -RequireConfig $requireConfig -RequireFiles $reqFiles -TaskId $slug -Purpose ('handoff ' + $slug)
        $record['preflight'] = $pre
        if ($null -eq $pre -or -not (Get-MhProp $pre 'ok' $false)) {
            $record.status = 'blocked'
            $record['blocked'] = @(Get-MhArray (Get-MhProp $pre 'blocked' @()))
            $record.updatedAt = (Get-Date).ToString('o')
            $recordPath = Save-MhHandoffRecordUpdate -ExistingPath $recordPath -Slug $slug -Record $record
            $record['stateFile'] = $recordPath
            return @{ ExitCode = 3; Output = [ordered]@{ ok = $false; command = 'handoff'; exitCode = 3; status = 'blocked'; blocked = $record.blocked; preflight = $pre; branch = $br.branch; worktreePath = [string]$wt.path; stateFile = $recordPath; record = $record } }
        }
        $markerRes = Save-MhRemoteDelegationMarker -HostInfo $target -WorktreePath ([string]$wt.path) -Origin $origin -TaskSlug $slug -TaskBranch ([string]$br.branch)
        $record['delegationMarker'] = [string]$markerRes.path
        if (-not $isReuse) {
            $delegatedPrompt = 'Reply with exactly HANDOFF_READY and nothing else. Do not call any tools yet. You are the delegated executor; do not re-dispatch or handoff this task to other hosts. Then wait for an Orca handoff message and follow its receipt instructions.'
            $launchArgs = @('agent', 'launch', '--agent', 'claude', '--environment', [string]$target.envName, '--worktree', ('path:' + [string]$wt.path), '--surface', 'terminal', '--prompt', $delegatedPrompt, '--json')
            if (-not [string]::IsNullOrWhiteSpace($model)) { $launchArgs += @('--model', $model) }
            if (-not [string]::IsNullOrWhiteSpace($effort)) { $launchArgs += @('--effort', $effort) }
            $lr = Invoke-MhOrcaJson -Arguments $launchArgs -TimeoutMs 120000
            if (-not $lr.Ok) {
                Fail-Mh 2 ('orca agent launch failed: ' + [string](Get-MhProp (Get-MhProp $lr.Raw 'error') 'message' '')) @{ target = $target.name; worktree = [string]$wt.path }
            }
            $lres = Get-MhProp $lr.Raw 'result' $null
            $outcome = Get-MhProp $lres 'outcome' $null
            $kind = [string](Get-MhProp $outcome 'kind' '')
            $handle = [string](Get-MhProp $outcome 'handle' '')
            if ([string]::IsNullOrWhiteSpace($handle)) { $handle = [string](Get-MhProp $lres 'handle' '') }
            if ([string]::IsNullOrWhiteSpace($handle)) {
                $termObj = Get-MhProp $lres 'terminal' $null
                $handle = [string](Get-MhProp $termObj 'handle' '')
            }
            if ([string]::IsNullOrWhiteSpace($handle) -or (-not [string]::IsNullOrWhiteSpace($kind) -and $kind -ne 'terminal')) {
                Fail-Mh 2 ("orca agent launch did not return a terminal handle (kind=$kind)") @{ raw = $lres }
            }
            $record.termHandle = $handle
            $record.status = 'agent_launched'
            $record.updatedAt = (Get-Date).ToString('o')
            $ready = Wait-MhRemoteAgentReady -HostInfo $target -Handle $handle -TimeoutSec $readyTimeout
            $record.readySeen = [bool]$ready.ready
        }
        $briefText = New-MhHandoffBrief -Slug $slug -Subject $subject -TargetHost $target -Project $targetProject -Branch ([string]$br.branch) -Wt $wt -UserBriefPath $briefFile -Handle $handle -Model $model -Effort $effort -Origin $origin -Reuse:$isReuse
        $briefDir = Ensure-MhDir (Join-Path (Get-MhHomeDir) 'handoff\briefs')
        $briefPath = Join-Path $briefDir ((ConvertTo-MhSlug $slug 30) + '-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.md')
        Write-MhTextFile -Path $briefPath -Text $briefText
        $record.briefPath = $briefPath
        $sendArgs = @('orchestration', 'send', '--on', [string]$target.envName, '--to', $handle, '--type', 'handoff', '--subject', $subject, '--body-file', $briefPath, '--json')
        $sr = Invoke-MhOrcaJson -Arguments $sendArgs -TimeoutMs 60000
        if (-not $sr.Ok) {
            Fail-Mh 2 ('orca orchestration send failed: ' + [string](Get-MhProp (Get-MhProp $sr.Raw 'error') 'message' '')) @{ handle = $handle }
        }
        $sendResult = Get-MhProp $sr.Raw 'result' $null
        $msgId = [string](Get-MhProp $sendResult 'messageId' '')
        if ([string]::IsNullOrWhiteSpace($msgId)) { $msgId = [string](Get-MhProp $sendResult 'id' '') }
        $record.messageId = $msgId
        $record.status = 'sent'
        $record.updatedAt = (Get-Date).ToString('o')
        if ($isReuse) {
            $record['lastReuseMessageId'] = $msgId
            $record['lastReuseBriefPath'] = $briefPath
            $record['lastReuseSentAt'] = (Get-Date).ToString('o')
        }
        $recordPath = Save-MhHandoffRecordUpdate -ExistingPath $recordPath -Slug $slug -Record $record
        $record['stateFile'] = $recordPath
        $localHandle = ''
        if ($Opts.ContainsKey('local-handle')) { $localHandle = [string]$Opts['local-handle'] }
        elseif (-not [string]::IsNullOrWhiteSpace($env:ORCA_TERMINAL_HANDLE)) { $localHandle = [string]$env:ORCA_TERMINAL_HANDLE }
        $ack = Wait-MhHandoffAck -RemoteHandle $handle -LocalHandle $localHandle -Slug $slug -TimeoutSec $ackTimeout -HostInfo $target
        $record.ack = $ack.ack
        $record.ackTimedOut = [bool]$ack.ackTimedOut
        $record.ackViaTerminalOnly = [bool]$ack.ackViaTerminalOnly
        $record['ackWaitedSec'] = $ack.waitedSec
        if ($ack.lastCheckError) { $record['lastCheckError'] = $ack.lastCheckError }
        if ($ack.ackTimedOut) {
            $record.status = 'needs_attention'
            $record['terminalTail'] = $ack.terminalTail
            $record.updatedAt = (Get-Date).ToString('o')
            $recordPath = Save-MhHandoffRecordUpdate -ExistingPath $recordPath -Slug $slug -Record $record
            $record['stateFile'] = $recordPath
            return @{ ExitCode = 6; Output = [ordered]@{ ok = $false; command = 'handoff'; exitCode = 6; status = 'needs_attention'; record = $record; ack = $ack; stateFile = $recordPath } }
        }
        $record.status = 'acked'
        $record['ackedAt'] = (Get-Date).ToString('o')
        $record.updatedAt = (Get-Date).ToString('o')
        if ($isReuse) { $record['lastReuseAckedAt'] = [string]$record['ackedAt'] }
        $recordPath = Save-MhHandoffRecordUpdate -ExistingPath $recordPath -Slug $slug -Record $record
        $record['stateFile'] = $recordPath
        return @{ ExitCode = 0; Output = [ordered]@{ ok = $true; command = 'handoff'; exitCode = 0; status = 'acked'; reused = $isReuse; record = $record; ack = $ack; stateFile = $recordPath } }
    } catch {
        $ex = Get-MhErrorFromException $_.Exception
        $record.status = 'error'
        $record['error'] = [ordered]@{ code = $ex.Code; message = $ex.Message; detail = $ex.Detail }
        $record.updatedAt = (Get-Date).ToString('o')
        try {
            $recordPath = Save-MhHandoffRecordUpdate -ExistingPath $recordPath -Slug $slug -Record $record
            $record['stateFile'] = $recordPath
        } catch { }
        throw
    }
}

function ConvertTo-MhHandoffBatchItems {
    param([string]$BatchFile)
    $data = Read-MhJsonFile $BatchFile
    $raw = @()
    if ($data -is [System.Array]) { $raw = @($data) }
    elseif ($null -ne (Get-MhProp $data 'handoffs' $null)) { $raw = @(Get-MhArray (Get-MhProp $data 'handoffs' @())) }
    elseif ($null -ne (Get-MhProp $data 'items' $null)) { $raw = @(Get-MhArray (Get-MhProp $data 'items' @())) }
    else { $raw = @($data) }
    return ,@($raw)
}

function Invoke-MhHandoffCommand {
    param($Opts, $Cfg)
    if ($Opts.ContainsKey('batch-file')) {
        $items = ConvertTo-MhHandoffBatchItems -BatchFile ([string]$Opts['batch-file'])
        if ($items.Count -eq 0) { Fail-Mh 2 'handoff batch is empty' }
        $results = New-Object System.Collections.ArrayList
        $firstFail = 0
        $baseOpts = $Opts.Clone()
        $idx = 0
        foreach ($item in $items) {
            $idx++
            $merged = $baseOpts.Clone()
            foreach ($k in @('target', 'repo', 'project', 'brief-file', 'slug', 'branch', 'subject', 'ready-timeout-sec', 'ack-timeout-sec', 'model', 'effort')) {
                if ($null -ne (Get-MhProp $item $k $null)) { $merged[$k] = [string](Get-MhProp $item $k) }
            }
            if ($null -ne (Get-MhProp $item 'briefFile' $null)) { $merged['brief-file'] = [string](Get-MhProp $item 'briefFile') }
            if ($null -ne (Get-MhProp $item 'requireConfig' $null)) {
                if (ConvertTo-MhBool (Get-MhProp $item 'requireConfig') $false) { $merged['require-config'] = $true } else { $merged['no-require-config'] = $true }
            }
            if ($null -ne (Get-MhProp $item 'requireFiles' $null)) { $merged['require-file'] = @(Get-MhArray (Get-MhProp $item 'requireFiles' @())) }
            $merged['_batch-index'] = [string]$idx
            if ([string]::IsNullOrWhiteSpace([string](Get-MhProp $item 'slug' $null)) -and -not $merged.ContainsKey('slug')) {
                $merged['slug'] = 'batch-' + $idx + '-' + (Get-Date).ToString('yyyyMMdd')
            }
            try {
                $one = Invoke-MhHandoffOne -Opts $merged -Cfg $Cfg
                $out = [ordered]@{ index = $idx; exitCode = $one.ExitCode; result = $one.Output }
                $out['ok'] = ($one.ExitCode -eq 0)
                [void]$results.Add($out)
                if ($one.ExitCode -ne 0 -and $firstFail -eq 0) { $firstFail = $one.ExitCode }
            } catch {
                $ex = Get-MhErrorFromException $_.Exception
                $code = if ($ex.Code -ne 0) { [int]$ex.Code } else { 2 }
                [void]$results.Add([ordered]@{ index = $idx; ok = $false; exitCode = $code; error = [ordered]@{ code = $code; message = [string]$ex.Message; detail = $ex.Detail } })
                if ($firstFail -eq 0) { $firstFail = $code }
            }
        }
        $arr = @($results.ToArray())
        return @{ ExitCode = $firstFail; Output = [ordered]@{ ok = ($firstFail -eq 0); command = 'handoff'; batch = $true; count = $arr.Count; results = $arr; exitCode = $firstFail } }
    }
    return (Invoke-MhHandoffOne -Opts $Opts -Cfg $Cfg)
}

# ---------------------------------------------------------------------------
# Batch orchestration (capability 3) and sessions
# ---------------------------------------------------------------------------

function Get-MhFirstPropValue {
    param($Obj, [string[]]$Keys, [int]$MaxDepth = 4)
    if ($null -eq $Obj -or $MaxDepth -lt 0) { return $null }
    foreach ($k in $Keys) {
        $v = Get-MhProp $Obj $k $null
        if ($null -ne $v -and -not ($v -is [System.Collections.IDictionary]) -and -not ($v -is [System.Array])) {
            $s = [string]$v
            if ($s.Length -gt 0) { return $s }
        }
    }
    if ($MaxDepth -gt 0) {
        $vals = @()
        if ($Obj -is [System.Collections.IDictionary]) {
            foreach ($k in $Obj.Keys) { $vals += $Obj[$k] }
        } else {
            foreach ($p in $Obj.PSObject.Properties) { $vals += $p.Value }
        }
        foreach ($child in $vals) {
            if ($null -eq $child -or $child -is [string] -or $child -is [ValueType]) { continue }
            if ($child -is [System.Collections.IDictionary] -or $child -is [System.Management.Automation.PSCustomObject]) {
                $r = Get-MhFirstPropValue -Obj $child -Keys $Keys -MaxDepth ($MaxDepth - 1)
                if ($null -ne $r) { return $r }
            }
        }
    }
    return $null
}

function Get-MhOrcaResultId {
    param($Raw, [string]$Kind)
    $result = Get-MhProp $Raw 'result' $null
    if ($null -eq $result) { return $null }
    $keys = @()
    $containers = @()
    if ($Kind -eq 'run') { $keys = @('runId', 'run_id'); $containers = @('run') }
    elseif ($Kind -eq 'task') { $keys = @('taskId', 'task_id'); $containers = @('task') }
    elseif ($Kind -eq 'worker') { $keys = @('dispatchId', 'dispatch_id', 'workerId', 'worker_id'); $containers = @('dispatch', 'worker', 'dispatchInfo') }
    foreach ($k in $keys) {
        $v = Get-MhFirstPropValue -Obj $result -Keys @($k) -MaxDepth 4
        if ($null -ne $v -and $v.Length -gt 0) { return $v }
    }
    foreach ($c in $containers) {
        $co = Get-MhProp $result $c $null
        if ($null -ne $co) {
            $idv = Get-MhProp $co 'id' ''
            if ([string]$idv) { return [string]$idv }
        }
    }
    $direct = Get-MhProp $result 'id' ''
    if ([string]$direct) { return [string]$direct }
    return $null
}

function Test-MhFilesOverlap {
    param([string[]]$A, [string[]]$B)
    if ($null -eq $A -or $null -eq $B -or $A.Count -eq 0 -or $B.Count -eq 0) { return $false }
    foreach ($x0 in $A) {
        $x = ([string]$x0).Trim().Replace('\', '/').TrimStart('./').TrimEnd('/').ToLowerInvariant()
        if ($x.Length -eq 0) { continue }
        $xWild = ($x -eq '.' -or $x -eq '*' -or $x -eq '**')
        foreach ($y0 in $B) {
            $y = ([string]$y0).Trim().Replace('\', '/').TrimStart('./').TrimEnd('/').ToLowerInvariant()
            if ($y.Length -eq 0) { continue }
            $yWild = ($y -eq '.' -or $y -eq '*' -or $y -eq '**')
            if ($xWild -or $yWild) { return $true }
            if ($x -eq $y) { return $true }
            if ($y.StartsWith($x + '/')) { return $true }
            if ($x.StartsWith($y + '/')) { return $true }
        }
    }
    return $false
}

function Get-MhDependencyReachability {
    param($DepMap)
    # returns hashtable id -> set of transitive dependencies (lowercase ids)
    $reach = @{}
    foreach ($id in $DepMap.Keys) { $reach[$id] = New-Object 'System.Collections.Generic.HashSet[string]' }
    $changed = $true
    $guard = 0
    while ($changed -and $guard -lt 50) {
        $changed = $false
        $guard++
        foreach ($id in @($DepMap.Keys)) {
            $set = $reach[$id]
            foreach ($d in @($DepMap[$id])) {
                $dl = ([string]$d).ToLowerInvariant()
                if ($set.Add($dl)) { $changed = $true }
                if ($reach.ContainsKey($dl)) {
                    foreach ($t in $reach[$dl]) {
                        if ($set.Add([string]$t)) { $changed = $true }
                    }
                }
            }
        }
    }
    return $reach
}

function Get-MhBatchTaskDefinitions {
    param([string]$TasksFile)
    if ([string]::IsNullOrWhiteSpace($TasksFile) -or -not (Test-Path -LiteralPath $TasksFile -PathType Leaf)) {
        Fail-Mh 2 'batch requires --tasks-file <json>'
    }
    $baseDir = Split-Path -Parent (Resolve-Path -LiteralPath $TasksFile).ProviderPath
    $data = Read-MhJsonFile $TasksFile
    $raw = @()
    if ($data -is [System.Array]) { $raw = @($data) }
    elseif ($null -ne (Get-MhProp $data 'tasks' $null)) { $raw = @(Get-MhArray (Get-MhProp $data 'tasks' @())) }
    else { $raw = @($data) }
    if ($raw.Count -eq 0) { Fail-Mh 2 'batch task list is empty' }
    $tasks = New-Object System.Collections.ArrayList
    $seen = @{}
    $idx = 0
    foreach ($item in $raw) {
        $idx++
        $id = [string](Get-MhProp $item 'id' ('task-' + $idx))
        if ([string]::IsNullOrWhiteSpace($id)) { $id = 'task-' + $idx }
        $idKey = $id.ToLowerInvariant()
        if ($seen.ContainsKey($idKey)) { Fail-Mh 2 "duplicate batch task id: $id" }
        $seen[$idKey] = $true
        $title = [string](Get-MhProp $item 'title' (Get-MhProp $item 'taskTitle' $id))
        if ([string]::IsNullOrWhiteSpace($title)) { $title = $id }
        $spec = [string](Get-MhProp $item 'spec' '')
        $specFile = [string](Get-MhProp $item 'specFile' '')
        if (-not [string]::IsNullOrWhiteSpace($specFile) -and [string]::IsNullOrWhiteSpace($spec)) {
            $sp = $specFile
            if (-not [System.IO.Path]::IsPathRooted($sp)) { $sp = Join-Path $baseDir $sp }
            if (Test-Path -LiteralPath $sp -PathType Leaf) { $spec = Read-MhTextFile $sp }
            else { Fail-Mh 2 "batch task $id specFile not found: $sp" }
        }
        if ([string]::IsNullOrWhiteSpace($spec)) { Fail-Mh 2 "batch task $id requires spec or specFile" }
        $deps = New-Object System.Collections.ArrayList
        foreach ($d in @(Get-MhArray (Get-MhProp $item 'deps' @()))) {
            $ds = [string]$d
            if ($ds.Length -gt 0) { [void]$deps.Add($ds) }
        }
        $files = @()
        foreach ($f in @(Get-MhArray (Get-MhProp $item 'files' @()))) { $fs = [string]$f; if ($fs.Length -gt 0) { $files += $fs } }
        $target = [string](Get-MhProp $item 'target' (Get-MhProp $item 'on' ''))
        $project = [string](Get-MhProp $item 'project' '')
        $baseBranch = [string](Get-MhProp $item 'baseBranch' '')
        [void]$tasks.Add([ordered]@{
            id = $id
            title = $title
            spec = $spec
            explicitDeps = @($deps.ToArray())
            deps = @($deps.ToArray())
            autoDeps = @()
            files = @($files)
            target = $target
            project = $project
            baseBranch = $baseBranch
            model = [string](Get-MhProp $item 'model' '')
            effort = [string](Get-MhProp $item 'effort' '')
            agent = [string](Get-MhProp $item 'agent' 'claude')
            orcaTaskId = $null
            dispatchId = $null
            launchAttempted = $false
            launchError = $null
            status = 'pending'
        })
    }
    return ,@($tasks.ToArray())
}

function Get-MhBatchPlan {
    param($Opts, $Cfg)
    $tasksFile = [string]$Opts['tasks-file']
    $tasks = Get-MhBatchTaskDefinitions -TasksFile $tasksFile
    $map = @{}
    foreach ($t in $tasks) { $map[([string]$t.id).ToLowerInvariant()] = $t }
    # Validate explicit deps.
    foreach ($t in $tasks) {
        $idKey = ([string]$t.id).ToLowerInvariant()
        $dedup = New-Object System.Collections.ArrayList
        $seenDep = @{}
        foreach ($d in @($t.deps)) {
            $dk = ([string]$d).ToLowerInvariant()
            if ($dk -eq $idKey) { Fail-Mh 2 "batch task $($t.id) depends on itself" }
            if (-not $map.ContainsKey($dk)) { Fail-Mh 2 "batch task $($t.id) depends on unknown task $d" }
            if (-not $seenDep.ContainsKey($dk)) { $seenDep[$dk] = $true; [void]$dedup.Add([string]$map[$dk].id) }
        }
        $t.deps = @($dedup.ToArray())
        $t.explicitDeps = @($dedup.ToArray())
    }
    # Explicit cycle check with Kahn.
    $indeg = @{}
    foreach ($t in $tasks) { $indeg[$t.id] = @($t.deps).Count }
    $q = New-Object System.Collections.ArrayList
    foreach ($t in $tasks) { if ($indeg[$t.id] -eq 0) { [void]$q.Add($t.id) } }
    $orderTest = New-Object System.Collections.ArrayList
    while ($q.Count -gt 0) {
        $cur = [string]$q[0]; $q.RemoveAt(0); [void]$orderTest.Add($cur)
        foreach ($t in $tasks) {
            if (@($t.deps) -contains $cur) { $indeg[$t.id]--; if ($indeg[$t.id] -eq 0) { [void]$q.Add($t.id) } }
        }
    }
    if ($orderTest.Count -ne $tasks.Count) { Fail-Mh 2 'batch explicit dependencies contain a cycle' }
    # File-overlap conflict resolution: serialize overlapping tasks unless deps already order them.
    $conflictPairs = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $tasks.Count; $i++) {
        for ($j = ($i + 1); $j -lt $tasks.Count; $j++) {
            $a = $tasks[$i]; $b = $tasks[$j]
            if (-not (Test-MhFilesOverlap -A @($a.files) -B @($b.files))) { continue }
            [void]$conflictPairs.Add([ordered]@{ a = [string]$a.id; b = [string]$b.id; filesA = @($a.files); filesB = @($b.files) })
            $depMap = @{}
            foreach ($t in $tasks) { $depMap[([string]$t.id).ToLowerInvariant()] = @($t.deps | ForEach-Object { ([string]$_).ToLowerInvariant() }) }
            $reach = Get-MhDependencyReachability -DepMap $depMap
            $ak = ([string]$a.id).ToLowerInvariant(); $bk = ([string]$b.id).ToLowerInvariant()
            $aDependsB = $reach[$ak].Contains($bk)
            $bDependsA = $reach[$bk].Contains($ak)
            if (-not $aDependsB -and -not $bDependsA) {
                $b.deps = @($b.deps) + @([string]$a.id)
                $b.autoDeps = @($b.autoDeps) + @([string]$a.id)
            }
        }
    }
    # Topological order after auto deps.
    $indeg2 = @{}
    foreach ($t in $tasks) { $indeg2[$t.id] = @($t.deps).Count }
    $q2 = New-Object System.Collections.ArrayList
    foreach ($t in $tasks) { if ($indeg2[$t.id] -eq 0) { [void]$q2.Add($t.id) } }
    $order = New-Object System.Collections.ArrayList
    while ($q2.Count -gt 0) {
        $cur = [string]$q2[0]; $q2.RemoveAt(0); [void]$order.Add($cur)
        foreach ($t in $tasks) {
            if (@($t.deps) -contains $cur) { $indeg2[$t.id]--; if ($indeg2[$t.id] -eq 0) { [void]$q2.Add($t.id) } }
        }
    }
    if ($order.Count -ne $tasks.Count) { Fail-Mh 2 'batch dependencies contain a cycle after file-conflict serialization' }
    $objective = [string]$Opts['objective']
    if ([string]::IsNullOrWhiteSpace($objective)) { $objective = 'multi-host batch' }
    return [ordered]@{
        tasks = @($tasks)
        order = @($order.ToArray())
        conflictPairs = @($conflictPairs.ToArray())
        objective = $objective
    }
}

function ConvertTo-MhBatchPlanOutput {
    param($Plan, [bool]$DryRun)
    $taskOut = New-Object System.Collections.ArrayList
    foreach ($t in @($Plan.tasks)) {
        [void]$taskOut.Add([ordered]@{
            id = [string]$t.id
            title = [string]$t.title
            dependsOn = @($t.deps)
            explicitDeps = @($t.explicitDeps)
            autoDeps = @($t.autoDeps)
            files = @($t.files)
            target = [string]$t.target
            targetHost = [string](Get-MhProp $t 'targetHost' '')
            targetEnv = [string](Get-MhProp $t 'targetEnv' '')
            selectionReason = [string](Get-MhProp $t 'selectionReason' '')
            project = [string]$t.project
            projectId = [string](Get-MhProp $t 'projectId' '')
            baseBranch = [string]$t.baseBranch
            model = [string]$t.model
            effort = [string]$t.effort
            agent = [string]$t.agent
            orcaTaskId = $t.orcaTaskId
            dispatchId = $t.dispatchId
            launchAttempted = [bool]$t.launchAttempted
            status = [string]$t.status
            specPreview = if ($t.spec.Length -gt 180) { ([string]$t.spec).Substring(0, 180) + '…' } else { [string]$t.spec }
        })
    }
    return [ordered]@{
        ok = $true
        command = 'batch'
        dryRun = $DryRun
        objective = [string]$Plan.objective
        order = @($Plan.order)
        tasks = @($taskOut.ToArray())
        conflictPairs = @($Plan.conflictPairs)
    }
}

function Get-MhBatchTaskRowsFromResult {
    param($Result)
    if ($null -eq $Result) { return ,@() }
    foreach ($key in @('tasks', 'rows', 'items')) {
        $a = Get-MhProp $Result $key $null
        if ($null -ne $a) {
            $arr = @(Get-MhArray $a)
            if ($arr.Count -gt 0) {
                $first = $arr[0]
                if ($null -ne (Get-MhProp $first 'status' $null) -or $null -ne (Get-MhProp $first 'id' $null) -or $null -ne (Get-MhProp $first 'taskId' $null)) { return ,$arr }
            } elseif ($a -is [System.Array]) { return ,@() }
        }
    }
    # Fallback: depth-first search for an array of objects that look like tasks.
    $stack = New-Object System.Collections.Stack
    $stack.Push(@{ obj = $Result; depth = 0 })
    while ($stack.Count -gt 0) {
        $item = $stack.Pop()
        $obj = $item.obj
        if ($null -eq $obj -or $item.depth -gt 4) { continue }
        if ($obj -is [System.Array]) {
            if ($obj.Count -gt 0) {
                $first = $obj[0]
                if ($null -ne $first -and ($null -ne (Get-MhProp $first 'status' $null) -or $null -ne (Get-MhProp $first 'taskId' $null))) { return ,@($obj) }
            }
            continue
        }
        if ($obj -is [System.Collections.IDictionary]) {
            foreach ($k in $obj.Keys) { $stack.Push(@{ obj = $obj[$k]; depth = ($item.depth + 1) }) }
        } elseif ($obj -is [System.Management.Automation.PSCustomObject]) {
            foreach ($p in $obj.PSObject.Properties) { $stack.Push(@{ obj = $p.Value; depth = ($item.depth + 1) }) }
        }
    }
    return ,@()
}

function Get-MhBatchTaskStatusMap {
    param([string]$RunId)
    $r = Invoke-MhOrcaJson -Arguments @('orchestration', 'task-list', '--run', $RunId, '--json') -TimeoutMs 60000
    if (-not $r.Ok) { return $null }
    $result = Get-MhProp $r.Raw 'result' $null
    $rows = Get-MhBatchTaskRowsFromResult -Result $result
    $map = @{}
    foreach ($row in @($rows)) {
        $id = [string](Get-MhProp $row 'taskId' (Get-MhProp $row 'id' ''))
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        $st = ([string](Get-MhProp $row 'status' (Get-MhProp $row 'state' ''))).ToLowerInvariant()
        $map[$id.ToLowerInvariant()] = [ordered]@{ id = $id; status = $st; title = [string](Get-MhProp $row 'title' (Get-MhProp $row 'taskTitle' '')) }
    }
    return $map
}

function Get-MhWorkerRepoSelector {
    param($Project)
    $rid = Get-MhProp $Project 'repoId' $null
    if ($null -ne $rid -and -not [string]::IsNullOrWhiteSpace([string]$rid)) { return ('id:' + [string]$rid) }
    $dn = [string](Get-MhProp $Project 'displayName' '')
    if (-not [string]::IsNullOrWhiteSpace($dn)) { return ('name:' + $dn) }
    return [string](Get-MhProp $Project 'projectId' '')
}

function Resolve-MhBatchAutoTarget {
    param($Task, $Hosts, $Cfg, [string]$BatchRepo, [string]$DefaultProject)
    $selector = [string]$Task.project
    if ([string]::IsNullOrWhiteSpace($selector)) { $selector = $DefaultProject }
    if ([string]::IsNullOrWhiteSpace($selector)) {
        try { $selector = [string](Find-MhLocalProjectId -LocalRepo $BatchRepo) } catch { $selector = '' }
    }
    if ([string]::IsNullOrWhiteSpace($selector)) { Fail-Mh 2 "batch task $($Task.id): target auto requires --project or task.project" }
    $metaAuto = [ordered]@{ taskId = [string]$Task.id; selector = $selector; repoPath = $BatchRepo; estimateMiB = [math]::Ceiling([double]$Cfg.window_estimate_mib); estimateTargetMiB = 0 }
    $candHosts = @($Hosts | Where-Object {
        if ([string](Get-MhProp $_ 'kind' '') -eq 'local') { $null -ne (Find-MhProjectOnHost -HostInfo $_ -Selector $selector) }
        else { $true }
    })
    $selAuto = Select-MhDispatchHost -Meta $metaAuto -Hosts $candHosts -Cfg $Cfg -SkipSlots
    if ($null -eq $selAuto.selected) {
        Fail-Mh 5 "batch task $($Task.id): no eligible host for target auto" @{ taskId = [string]$Task.id; selector = $selector; reasons = @($selAuto.reasons) }
    }
    $hostInfo = $selAuto.selected.host
    $proj = $selAuto.selected.project
    if ($null -eq $proj) { $proj = Find-MhProjectOnHost -HostInfo $hostInfo -Selector $selector }
    if ($null -eq $proj) { Fail-Mh 5 "batch task $($Task.id): target auto project missing on selected host" @{ taskId = [string]$Task.id; selector = $selector } }
    return [ordered]@{
        host = $hostInfo
        project = $proj
        selector = $selector
        hostKind = [string]$selAuto.selected.hostKind
        reasons = @($selAuto.reasons)
    }
}

function Invoke-MhBatchCommand {
    param($Opts, $Cfg)
    $batchRepo = if ($Opts.ContainsKey('repo')) { [string]$Opts['repo'] } else { '' }
    if ([string]::IsNullOrWhiteSpace($batchRepo)) { $batchRepo = (Get-Location).ProviderPath }
    $dctx = Get-MhDelegatedContextForPaths -RepoPath $batchRepo
    if ($null -ne $dctx) {
        Fail-Mh 2 'delegated_loop_blocked: delegated worktree or session cannot start a batch orchestration' @{ repo = $batchRepo; originHost = [string](Get-MhProp $dctx 'originHost' ''); lineageId = [string](Get-MhProp $dctx 'lineageId' '') }
    }
    if (-not $Opts.ContainsKey('tasks-file')) { Fail-Mh 2 'batch requires --tasks-file <json>' }
    $plan = Get-MhBatchPlan -Opts $Opts -Cfg $Cfg
    $execute = $Opts.ContainsKey('execute')
    if ($Opts.ContainsKey('plan')) { $execute = $false }
    if (-not $execute) {
        $planAuto = ($Opts.ContainsKey('target') -and [string]::Equals([string]$Opts['target'], 'auto', [System.StringComparison]::OrdinalIgnoreCase))
        foreach ($t0 in @($plan.tasks)) {
            if ([string]::IsNullOrWhiteSpace([string]$t0.target) -and $Opts.ContainsKey('target')) { $t0.target = [string]$Opts['target'] }
            if ([string]::IsNullOrWhiteSpace([string]$t0.project) -and $Opts.ContainsKey('project')) { $t0.project = [string]$Opts['project'] }
            if ([string]::Equals([string]$t0.target, 'auto', [System.StringComparison]::OrdinalIgnoreCase)) { $planAuto = $true }
        }
        if ($planAuto) {
            $hosts = Get-MhInventory -Opts $Opts -IncludeResources
            foreach ($t in @($plan.tasks)) {
                if (-not [string]::Equals([string]$t.target, 'auto', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                $selInfo = Resolve-MhBatchAutoTarget -Task $t -Hosts $hosts -Cfg $Cfg -BatchRepo $batchRepo -DefaultProject ([string]$Opts['project'])
                $selHost = $selInfo.host
                $t['targetHost'] = [string]$selHost.name
                $t['targetId'] = [string]$selHost.id
                $t['targetEnv'] = [string]$selHost.envName
                $t['selectionReason'] = [string]$selInfo.hostKind
                $t['projectId'] = [string]$selInfo.project.projectId
                $t['resolvedProject'] = [string]$selInfo.selector
            }
        }
        return @{ ExitCode = 0; Output = (ConvertTo-MhBatchPlanOutput -Plan $plan -DryRun $true) }
    }
    $resume = $Opts.ContainsKey('resume')
    $runId = ''
    $stateDir = Ensure-MhDir (Join-Path (Get-MhHomeDir) 'batch')
    $stateFile = $null
    $tasks = @($plan.tasks)
    $batchOrigin = Get-MhOriginIdentity
    $objective = [string]$plan.objective
    if ($resume) {
        if (-not $Opts.ContainsKey('run-id')) { Fail-Mh 2 'batch --resume requires --run-id <id>' }
        $runId = [string]$Opts['run-id']
        $stateFile = Join-Path $stateDir ((Get-MhShortHash $runId) + '.json')
        if (-not (Test-Path -LiteralPath $stateFile)) { Fail-Mh 2 "batch state not found for run: $runId" }
        $st = Read-MhJsonFile $stateFile
        $tasks = @(Get-MhArray (Get-MhProp $st 'tasks' @()))
        $objective = [string](Get-MhProp $st 'objective' $objective)
        if ($tasks.Count -eq 0) { Fail-Mh 2 'batch state has no tasks' }
    } else {
        # Validate targets/projects and create the Run and Tasks.
        $anyAuto = ($Opts.ContainsKey('target') -and [string]::Equals([string]$Opts['target'], 'auto', [System.StringComparison]::OrdinalIgnoreCase))
        foreach ($t0 in $tasks) { if ([string]::Equals([string]$t0.target, 'auto', [System.StringComparison]::OrdinalIgnoreCase)) { $anyAuto = $true } }
        if ($anyAuto) { $hosts = Get-MhInventory -Opts $Opts -IncludeResources } else { $hosts = Get-MhInventory -Opts $Opts }
        $createdTasks = New-Object System.Collections.ArrayList
        $objText = if ([string]::IsNullOrWhiteSpace([string]$Opts['objective'])) { [string]$plan.objective } else { [string]$Opts['objective'] }
        $objective = $objText
        $runArgs = @('orchestration', 'run-create', '--objective', $objective, '--json')
        $rr = Invoke-MhOrcaJson -Arguments $runArgs -TimeoutMs 60000
        if (-not $rr.Ok) { Fail-Mh 2 ('orca run-create failed: ' + [string](Get-MhProp (Get-MhProp $rr.Raw 'error') 'message' '')) }
        $runId = [string](Get-MhOrcaResultId -Raw $rr.Raw -Kind 'run')
        if ([string]::IsNullOrWhiteSpace($runId)) { Fail-Mh 2 'orca run-create returned no run id' @{ raw = $rr.Raw } }
        $stateFile = Join-Path $stateDir ((Get-MhShortHash $runId) + '.json')
        $specDir = Ensure-MhDir (Join-Path $stateDir 'specs')
        $taskById = @{}
        foreach ($t in $tasks) { $taskById[([string]$t.id).ToLowerInvariant()] = $t }
        foreach ($t in $tasks) {
            if ([string]::IsNullOrWhiteSpace([string]$t.target)) { $t.target = [string]$Opts['target'] }
            if ([string]::IsNullOrWhiteSpace([string]$t.project)) { $t.project = [string]$Opts['project'] }
            if ([string]::IsNullOrWhiteSpace([string]$t.baseBranch) -and $Opts.ContainsKey('base-branch')) { $t.baseBranch = [string]$Opts['base-branch'] }
            if ([string]::IsNullOrWhiteSpace([string]$t.model) -and $Opts.ContainsKey('model')) { $t.model = [string]$Opts['model'] }
            if ([string]::IsNullOrWhiteSpace([string]$t.effort) -and $Opts.ContainsKey('effort')) { $t.effort = [string]$Opts['effort'] }
            if ([string]::IsNullOrWhiteSpace([string]$t.target)) { Fail-Mh 2 "batch task $($t.id) has no target host (use --target or task.target)" }
            $selector = [string]$t.project
            if ([string]::IsNullOrWhiteSpace($selector)) { $selector = [string]$Opts['project'] }
            $targetHost = $null
            $proj = $null
            if ([string]::Equals([string]$t.target, 'auto', [System.StringComparison]::OrdinalIgnoreCase)) {
                $selInfo = Resolve-MhBatchAutoTarget -Task $t -Hosts $hosts -Cfg $Cfg -BatchRepo $batchRepo -DefaultProject ([string]$Opts['project'])
                $targetHost = $selInfo.host
                $proj = $selInfo.project
                $selector = [string]$selInfo.selector
                $t.target = [string]$targetHost.name
                $t['selectionReason'] = [string]$selInfo.hostKind
            } else {
                foreach ($h in @($hosts)) {
                    if ([string]::Equals([string]$h.name, [string]$t.target, [System.StringComparison]::OrdinalIgnoreCase) -or [string]::Equals([string]$h.id, [string]$t.target, [System.StringComparison]::OrdinalIgnoreCase)) { $targetHost = $h; break }
                }
                if ($null -ne $targetHost -and -not [string]::IsNullOrWhiteSpace($selector)) { $proj = Find-MhProjectOnHost -HostInfo $targetHost -Selector $selector }
            }
            if ($null -eq $targetHost) { Fail-Mh 2 "batch task $($t.id): target host not found: $($t.target)" }
            if ($null -eq $proj) { Fail-Mh 2 "batch task $($t.id): project '$selector' not found on host '$($targetHost.name)'" }
            $t['targetHost'] = [string]$targetHost.name
            $t['targetId'] = [string]$targetHost.id
            $t['targetEnv'] = $targetHost.envName
            $t['projectId'] = [string]$proj.projectId
            $t['repoSelector'] = Get-MhWorkerRepoSelector -Project $proj
            $t['baseBranch'] = if ([string]::IsNullOrWhiteSpace([string]$t.baseBranch) -and $Opts.ContainsKey('base-branch')) { [string]$Opts['base-branch'] } else { [string]$t.baseBranch }
            $t['originHost'] = [string]$batchOrigin.originHost
            $t['originHostId'] = [string]$batchOrigin.originHostId
            $t['originSessionId'] = [string]$batchOrigin.originSessionId
            $t['lineageId'] = [string]$batchOrigin.lineageId
            $specPath = Join-Path $specDir ((ConvertTo-MhSlug ([string]$t.id) 24) + '-' + (Get-MhShortHash ([string]$t.id + ':' + $runId)) + '.md')
            $delegationNote = "`n`n## 多机会话身份与委派边界`n" +
                "- 你是多机协同技能派发的独立委派 worker（任务 " + [string]$t.id + "；originHost=" + [string]$batchOrigin.originHost + "；originSessionId=" + [string]$batchOrigin.originSessionId + "；lineageId=" + [string]$batchOrigin.lineageId + "）。`n" +
                "- 不得调用 yang-multi-host-collab 的 dispatch、handoff、batch 或 coordinate 把本任务或其中任何部分再派发到其他主机（尤其不得回派始发主机）。`n" +
                "- 请直接在当前工作树完成并汇报；若被阻塞，通过 Orca worker 状态/回复报告并停止，不要转派。`n"
            Write-MhTextFile -Path $specPath -Text ([string]$t.spec + $delegationNote)
            $t['specPath'] = $specPath
        }
        foreach ($tid in @($plan.order)) {
            $t = $taskById[([string]$tid).ToLowerInvariant()]
            $depIds = @()
            foreach ($d in @($t.deps)) {
                $dt = $taskById[([string]$d).ToLowerInvariant()]
                if ([string]::IsNullOrWhiteSpace([string]$dt.orcaTaskId)) { Fail-Mh 2 "internal error: dependency $d of $($t.id) has no orca task id" }
                $depIds += [string]$dt.orcaTaskId
            }
            $targs = @('orchestration', 'task-create', '--spec-file', [string]$t.specPath, '--task-title', [string]$t.title, '--run', $runId, '--json')
            if ($depIds.Count -gt 0) { $targs += @('--deps', ((ConvertTo-Json -InputObject @($depIds) -Compress))) }
            $tr = Invoke-MhOrcaJson -Arguments $targs -TimeoutMs 60000
            if (-not $tr.Ok) { Fail-Mh 2 ('orca task-create failed for ' + [string]$t.id + ': ' + [string](Get-MhProp (Get-MhProp $tr.Raw 'error') 'message' '')) @{ taskId = [string]$t.id; raw = $tr.Raw } }
            $oid = [string](Get-MhOrcaResultId -Raw $tr.Raw -Kind 'task')
            if ([string]::IsNullOrWhiteSpace($oid)) { Fail-Mh 2 "orca task-create returned no task id for $($t.id)" @{ raw = $tr.Raw } }
            $t.orcaTaskId = $oid
            $t['taskTitle'] = [string]$t.title
            [void]$createdTasks.Add($t)
        }
        $stateObj = [ordered]@{
            runId = $runId
            objective = $objective
            createdInThisRun = $true
            createdAt = (Get-Date).ToString('o')
            order = @($plan.order)
            conflictPairs = @($plan.conflictPairs)
            tasks = @($tasks)
        }
        Write-MhJsonFile -Path $stateFile -Object $stateObj
    }
    # Launch and optionally wait.
    $maxWorkers = 4
    if ($Opts.ContainsKey('max-workers')) { try { $maxWorkers = [Math]::Max(1, [int]$Opts['max-workers']) } catch { } }
    $pollMs = 3000
    if ($Opts.ContainsKey('poll-ms')) { try { $pollMs = [Math]::Max(300, [int]$Opts['poll-ms']) } catch { } }
    $wait = ($Opts.ContainsKey('wait') -and -not $Opts.ContainsKey('no-wait'))
    $timeoutSec = 1800
    if ($Opts.ContainsKey('timeout-sec')) { try { $timeoutSec = [Math]::Max(1, [int]$Opts['timeout-sec']) } catch { } }
    if ($Opts.ContainsKey('wait') -and -not $Opts.ContainsKey('timeout-sec')) { $timeoutSec = 1800 }
    $launchedThisCall = New-Object System.Collections.ArrayList
    $terminalStates = @('completed', 'failed', 'cancelled', 'blocked')
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $timedOut = $false
    $iteration = 0
    while ($true) {
        $iteration++
        $statusMap = Get-MhBatchTaskStatusMap -RunId $runId
        if ($null -eq $statusMap) { $statusMap = @{} }
        foreach ($t in $tasks) {
            $okey = ([string]$t.orcaTaskId).ToLowerInvariant()
            if ($okey -and $statusMap.ContainsKey($okey)) {
                $st = [string]$statusMap[$okey].status
                if (-not [string]::IsNullOrWhiteSpace($st)) { $t.status = $st }
            } elseif ($t.launchAttempted -and -not [string]::IsNullOrWhiteSpace([string]$t.launchError)) { $t.status = 'launch_failed' }
            elseif ($t.launchAttempted) { $t.status = 'dispatched' }
            else { $t.status = 'pending' }
        }
        $activeCount = 0
        foreach ($t in $tasks) {
            $st = ([string]$t.status).ToLowerInvariant()
            if ($t.launchAttempted -and $terminalStates -notcontains $st) { $activeCount++ }
        }
        $launchable = New-Object System.Collections.ArrayList
        foreach ($tid in @($plan.order)) {
            $t = $null
            foreach ($x in $tasks) { if ([string]$x.id -eq [string]$tid) { $t = $x; break } }
            if ($null -eq $t) { continue }
            if ($t.launchAttempted -or -not [string]::IsNullOrWhiteSpace([string]$t.orcaTaskId) -and $terminalStates -contains ([string]$t.status).ToLowerInvariant()) { continue }
            if ($t.launchAttempted) { continue }
            $depsOk = $true
            foreach ($d in @($t.deps)) {
                $dt = $null
                foreach ($x in $tasks) { if ([string]$x.id -eq [string]$d) { $dt = $x; break } }
                if ($null -eq $dt -or ([string]$dt.status).ToLowerInvariant() -ne 'completed') { $depsOk = $false; break }
            }
            if ($depsOk) { [void]$launchable.Add($t) }
        }
        $slots = [Math]::Max(0, $maxWorkers - $activeCount)
        $toLaunch = @($launchable | Select-Object -First $slots)
        foreach ($t in $toLaunch) {
            $wName = [string](Get-MhProp $t 'worktreeName' '')
            if ([string]::IsNullOrWhiteSpace($wName)) {
                $wName = 'mh-batch-' + (ConvertTo-MhSlug ([string]$t.id) 16) + '-' + (Get-MhShortHash ([string]$runId + ':' + [string]$t.id)).Substring(0, 6)
                Set-MhObjectProperty -Object $t -Name 'worktreeName' -Value $wName
            }
            $wargs = @('orchestration', 'worker-start', '--task', [string]$t.orcaTaskId, '--run', $runId, '--worktree', 'new-top-level', '--repo', [string]$t.repoSelector, '--agent', [string]$t.agent, '--name', $wName)
            if (-not [string]::IsNullOrWhiteSpace([string]$t.targetEnv)) { $wargs += @('--on', [string]$t.targetEnv) }
            if (-not [string]::IsNullOrWhiteSpace([string]$t.baseBranch)) { $wargs += @('--base-branch', [string]$t.baseBranch) }
            if (-not [string]::IsNullOrWhiteSpace([string]$t.model)) { $wargs += @('--model', [string]$t.model) }
            if (-not [string]::IsNullOrWhiteSpace([string]$t.effort)) { $wargs += @('--effort', [string]$t.effort) }
            $t.launchAttempted = $true
            try {
                $wr = Invoke-MhOrcaJson -Arguments $wargs -TimeoutMs 120000
                if (-not $wr.Ok) {
                    $t.launchError = ('orca worker-start failed: ' + [string](Get-MhProp (Get-MhProp $wr.Raw 'error') 'message' ''))
                    $t.status = 'launch_failed'
                } else {
                    $did = [string](Get-MhOrcaResultId -Raw $wr.Raw -Kind 'worker')
                    Set-MhObjectProperty -Object $t -Name 'dispatchId' -Value $did
                    Set-MhObjectProperty -Object $t -Name 'launchedAt' -Value ((Get-Date).ToString('o'))
                    $t.status = 'dispatched'
                    [void]$launchedThisCall.Add([ordered]@{ taskId = [string]$t.id; orcaTaskId = [string]$t.orcaTaskId; dispatchId = $did; host = [string]$t.target; worktreeName = $wName })
                    # Best-effort delegation marker in the new remote worker worktree.
                    $markerHost = $null
                    if ($null -ne $hosts) {
                        foreach ($hh in @($hosts)) {
                            if ($null -eq $hh) { continue }
                            if ([string]::Equals([string](Get-MhProp $hh 'name' ''), [string]$t.target, [System.StringComparison]::OrdinalIgnoreCase) -or
                                [string]::Equals([string](Get-MhProp $hh 'id' ''), [string]$t.target, [System.StringComparison]::OrdinalIgnoreCase)) { $markerHost = $hh; break }
                        }
                    }
                    if ($null -ne $markerHost -and -not [string]::IsNullOrWhiteSpace([string](Get-MhProp $markerHost 'envName' ''))) {
                        try {
                            $mEnv = [string]$markerHost.envName
                            $wlist = Get-MhOrcaResultList -Arguments @('worktree', 'list', '--environment', $mEnv, '--json') -Key 'worktrees'
                            if ($null -ne $wlist) {
                                foreach ($w in @($wlist)) {
                                    $wn = [string](Get-MhProp $w 'displayName' (Get-MhProp $w 'name' ''))
                                    if (-not [string]::Equals($wn, $wName, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                                    $wp = [string](Get-MhProp $w 'path' '')
                                    if ([string]::IsNullOrWhiteSpace($wp)) { break }
                                    try {
                                        $mk = Save-MhRemoteDelegationMarker -HostInfo $markerHost -WorktreePath $wp -Origin $batchOrigin -TaskSlug ([string]$t.id) -TaskBranch ([string](Get-MhProp $t 'baseBranch' ''))
                                        Set-MhObjectProperty -Object $t -Name 'delegationMarker' -Value ([string](Get-MhProp $mk 'path' ''))
                                    } catch { Set-MhObjectProperty -Object $t -Name 'delegationMarkerError' -Value $_.Exception.Message }
                                    break
                                }
                            }
                        } catch { }
                    }
                }
            } catch {
                $t.launchError = $_.Exception.Message
                $t.status = 'launch_failed'
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$t.launchError)) {
                [void]$launchedThisCall.Add([ordered]@{ taskId = [string]$t.id; orcaTaskId = [string]$t.orcaTaskId; dispatchId = $null; error = [string]$t.launchError })
            }
        }
        # Save state after every pass.
        try {
            $saveObj = [ordered]@{
                runId = $runId; objective = $objective; updatedAt = (Get-Date).ToString('o'); order = @($plan.order)
                conflictPairs = @($plan.conflictPairs); tasks = @($tasks)
            }
            Write-MhJsonFile -Path $stateFile -Object $saveObj
        } catch { }
        $allTerminal = $true
        foreach ($t in $tasks) {
            $st = ([string]$t.status).ToLowerInvariant()
            if ($terminalStates -notcontains $st) { $allTerminal = $false; break }
        }
        if ($allTerminal) { break }
        if (-not $wait) { break }
        if ($sw.Elapsed.TotalSeconds -ge $timeoutSec) { $timedOut = $true; break }
        $activeNow = 0
        foreach ($t in $tasks) { $st = ([string]$t.status).ToLowerInvariant(); if ($t.launchAttempted -and $terminalStates -notcontains $st) { $activeNow++ } }
        if ($activeNow -eq 0 -and $toLaunch.Count -eq 0 -and $launchable.Count -eq 0) {
            # No active worker and nothing launchable: pending dependents are blocked by failed/cancelled deps.
            break
        }
        Start-Sleep -Milliseconds $pollMs
    }
    $counts = @{ completed = 0; failed = 0; blocked = 0; cancelled = 0; pending = 0; dispatched = 0; launch_failed = 0; other = 0 }
    foreach ($t in $tasks) {
        $st = ([string]$t.status).ToLowerInvariant()
        if ($counts.ContainsKey($st)) { $counts[$st]++ } else { $counts['other']++ }
    }
    $anyFailed = ($counts['failed'] -gt 0 -or $counts['launch_failed'] -gt 0 -or $counts['cancelled'] -gt 0)
    $anyBlocked = ($counts['blocked'] -gt 0)
    $allCompleted = ($counts['completed'] -eq $tasks.Count)
    $code = 0
    if ($timedOut) { $code = 4 }
    elseif ($wait -and (-not $allCompleted)) { if ($anyBlocked -and -not $anyFailed) { $code = 3 } else { $code = 2 } }
    $statusSummary = if ($wait) { if ($allCompleted) { 'completed' } elseif ($timedOut) { 'timed_out' } elseif ($anyBlocked -and -not $anyFailed) { 'blocked' } else { 'incomplete' } } else { 'in_progress' }
    $out = ConvertTo-MhBatchPlanOutput -Plan ([ordered]@{ tasks = $tasks; order = $plan.order; conflictPairs = $plan.conflictPairs; objective = $objective }) -DryRun $false
    $out['ok'] = ($code -eq 0)
    $out['exitCode'] = $code
    $out['runId'] = $runId
    $out['stateFile'] = $stateFile
    $out['launched'] = @($launchedThisCall.ToArray())
    $out['counts'] = $counts
    $out['wait'] = $wait
    $out['timedOut'] = $timedOut
    $out['status'] = $statusSummary
    if ($wait) { $out['waitedSec'] = [math]::Round($sw.Elapsed.TotalSeconds, 1) }
    return @{ ExitCode = $code; Output = $out }
}

function Get-MhCoordinateResourceSummary {
    param($Hosts)
    $out = New-Object System.Collections.ArrayList
    foreach ($h in @($Hosts)) {
        [void]$out.Add([ordered]@{
            name = [string](Get-MhProp $h 'name' '')
            kind = [string](Get-MhProp $h 'kind' '')
            platform = [string](Get-MhProp $h 'platform' '')
            availableMiB = Get-MhProp $h 'availableMiB' $null
            cpuPercent = Get-MhProp $h 'cpuPercent' $null
            diskFreeMiB = Get-MhProp $h 'diskFreeMiB' $null
            source = [string](Get-MhProp $h 'source' '')
            warning = Get-MhProp $h 'warning' $null
        })
    }
    return @($out.ToArray())
}

function Invoke-MhCoordinateCommand {
    param($Opts, $Cfg)
    $repoRaw = if ($Opts.ContainsKey('repo')) { [string]$Opts['repo'] } else { '' }
    if ([string]::IsNullOrWhiteSpace($repoRaw)) { Fail-Mh 2 'coordinate requires --repo <path>' }
    $repoPath = $repoRaw
    if (-not (Test-Path -LiteralPath $repoPath -PathType Container)) { Fail-Mh 2 "coordinate repo path does not exist: $repoPath" }
    $repoPath = (Resolve-Path -LiteralPath $repoPath).ProviderPath
    $execute = $Opts.ContainsKey('execute')
    $localFlag = $Opts.ContainsKey('local')
    $remoteFlag = $Opts.ContainsKey('remote')
    if ($localFlag -and $remoteFlag) { Fail-Mh 2 '--local and --remote are mutually exclusive' }
    $dctx = Get-MhDelegatedContextForPaths -RepoPath $repoPath
    $delegated = ($null -ne $dctx)
    if ($delegated -and $remoteFlag) {
        Fail-Mh 2 'delegated_loop_blocked: delegated worktree or session cannot dispatch to remote hosts' @{ repo = $repoPath; originHost = [string](Get-MhProp $dctx 'originHost' ''); lineageId = [string](Get-MhProp $dctx 'lineageId' '') }
    }
    $requestText = ''
    if ($Opts.ContainsKey('request-file')) {
        $rf = [string]$Opts['request-file']
        if ([string]::IsNullOrWhiteSpace($rf) -or -not (Test-Path -LiteralPath $rf -PathType Leaf)) { Fail-Mh 2 "coordinate request file not found: $rf" }
        $requestText = Read-MhTextFile $rf
    }
    if ($Opts.ContainsKey('request')) {
        $rv = [string]$Opts['request']
        if (-not [string]::IsNullOrWhiteSpace($rv)) {
            if ([string]::IsNullOrWhiteSpace($requestText)) { $requestText = $rv } else { $requestText = $requestText + "`n" + $rv }
        }
    }
    $commandText = if ($Opts.ContainsKey('command')) { ([string]$Opts['command']).Trim() } else { '' }
    if ([string]::IsNullOrWhiteSpace($requestText) -and [string]::IsNullOrWhiteSpace($commandText)) {
        Fail-Mh 2 'coordinate requires --request, --request-file or --command'
    }
    $kindRaw = if ($Opts.ContainsKey('kind')) { ([string]$Opts['kind']).Trim().ToLowerInvariant() } else { 'auto' }
    if ($kindRaw -eq 'pure-command') { $kindRaw = 'command' }
    if ($kindRaw -eq 'needs-reasoning') { $kindRaw = 'reasoning' }
    if (@('auto', 'command', 'reasoning', 'batch', 'confirm', 'local') -notcontains $kindRaw) { Fail-Mh 2 "unknown coordinate --kind: $kindRaw" }
    $kind = $kindRaw
    $reasonCode = ''
    $route = $null
    if ($kindRaw -eq 'auto') {
        $classifyText = if (-not [string]::IsNullOrWhiteSpace($requestText)) { $requestText } elseif (-not [string]::IsNullOrWhiteSpace($commandText)) { $commandText } else { '' }
        if (-not [string]::IsNullOrWhiteSpace($classifyText)) {
            try { $route = Get-MhRouteDecision -Request $classifyText -RepoPath $repoPath -Cfg $Cfg } catch { $route = $null }
        }
        if ($null -ne $route) {
            switch ([string]$route.kind) {
                'pure-command' { $kind = 'command' }
                'needs-reasoning' { $kind = 'reasoning' }
                'batch' { $kind = 'batch' }
                'confirm' { $kind = 'confirm' }
                default {
                    if (-not [string]::IsNullOrWhiteSpace($commandText)) { $kind = 'command' }
                    else { $kind = 'local'; $reasonCode = 'needs_classification' }
                }
            }
        } else {
            if (-not [string]::IsNullOrWhiteSpace($commandText)) { $kind = 'command' }
            else { $kind = 'local'; $reasonCode = 'needs_classification' }
        }
    }
    if ([string]::IsNullOrWhiteSpace($requestText) -and -not [string]::IsNullOrWhiteSpace($commandText) -and $kind -ne 'confirm') {
        $kind = 'command'
    }
    if ($kind -eq 'command' -and [string]::IsNullOrWhiteSpace($commandText)) {
        if ($null -eq $route) { $route = Get-MhRouteDecision -Request $requestText -RepoPath $repoPath -Cfg $Cfg }
        if ($null -ne $route -and -not [string]::IsNullOrWhiteSpace([string]$route.command)) { $commandText = [string]$route.command }
        else { $commandText = $requestText.Trim() }
    }
    if ($kind -eq 'confirm') {
        return @{ ExitCode = 10; Output = [ordered]@{
            ok = $false; command = 'coordinate'; dryRun = (-not $execute); kind = 'confirm'; action = 'confirm'; host = $null
            reasonCode = 'confirmation_required'; reasons = @(); resources = @()
            message = 'This operation needs explicit confirmation in the current turn.'
        } }
    }
    if ($kind -eq 'local') {
        $rcLocal = if (-not [string]::IsNullOrWhiteSpace($reasonCode)) { $reasonCode } else { 'local_kind' }
        return @{ ExitCode = 0; Output = [ordered]@{
            ok = $true; command = 'coordinate'; dryRun = (-not $execute); kind = 'local'; action = 'local'; host = 'local'
            reasonCode = $rcLocal; reasons = @(); resources = @()
        } }
    }
    if ($kind -eq 'batch' -and $delegated) {
        Fail-Mh 2 'delegated_loop_blocked: delegated worktree or session cannot start a batch orchestration' @{ repo = $repoPath; originHost = [string](Get-MhProp $dctx 'originHost' ''); lineageId = [string](Get-MhProp $dctx 'lineageId' '') }
    }
    $hosts = @(Get-MhDispatchHosts -Opts $Opts)
    $resources = @(Get-MhCoordinateResourceSummary -Hosts $hosts)
    if ($kind -eq 'command') {
        $dopts = @{}
        foreach ($k in @('command', 'repo', 'project', 'branch', 'jobs', 'timeout-sec', 'require-config', 'no-require-config', 'require-file', 'probe-file', 'local', 'remote', 'wait-sec', 'poll-ms', 'keep-worktree', 'confirm')) {
            if ($Opts.ContainsKey($k)) { $dopts[$k] = $Opts[$k] }
        }
        $dopts['command'] = $commandText
        $dopts['repo'] = $repoPath
        if ($execute) { $dopts['execute'] = $true }
        if ($execute -and -not $dopts.ContainsKey('wait-sec')) { $dopts['wait-sec'] = [string](Get-MhProp $Cfg 'passive_wait_sec' 0) }
        if ($delegated) { $dopts['local'] = $true; $dopts.Remove('remote') }
        $dres = Invoke-MhDispatchCommand -Opts $dopts -Cfg $Cfg -HostsOverride $hosts
        $dout = $dres.Output
        $entry = $null
        $listKey = if ($execute) { 'results' } else { 'tasks' }
        $entries = @(Get-MhArray (Get-MhProp $dout $listKey @()))
        if ($entries.Count -gt 0) { $entry = $entries[0] }
        $hostName = if ($null -ne $entry) { [string](Get-MhProp $entry 'host' '') } else { '' }
        $reasonsArr = @()
        if ($null -ne $entry) { $reasonsArr = @(Get-MhArray (Get-MhProp $entry 'reasons' @())) }
        $action = 'dispatch'
        $exitCode = 0
        $rc = ''
        if ($execute) {
            $exitCode = [int]$dres.ExitCode
            if ($exitCode -eq 0) { $action = 'dispatch' }
            elseif ($exitCode -eq 3 -or $exitCode -eq 5) { $action = 'blocked' }
            else { $action = 'failed' }
        } else {
            $eligible = ($null -ne $entry -and (ConvertTo-MhBool (Get-MhProp $entry 'eligible' $false) $false))
            if ($eligible) { $action = 'dispatch' } else { $action = 'blocked'; $exitCode = 5 }
        }
        if ($delegated -and $action -ne 'failed') {
            $rc = 'delegated_local_only'
        } elseif ($action -eq 'dispatch') {
            if ($localFlag) { $rc = 'explicit_local' }
            elseif ($remoteFlag) { $rc = 'explicit_remote' }
            elseif ($hostName -eq 'local') { $rc = 'local_preferred' }
            else { $rc = 'best_available_host' }
        } elseif ($exitCode -eq 3) { $rc = 'preflight_blocked' }
        elseif ($action -eq 'failed') { $rc = 'dispatch_failed' }
        else { $rc = 'no_eligible_host' }
        if ($action -eq 'blocked' -and $delegated) {
            $hasDelegatedReason = $false
            foreach ($rr in @($reasonsArr)) { if ([string](Get-MhProp $rr 'reason' '') -eq 'delegated_local_only') { $hasDelegatedReason = $true } }
            if (-not $hasDelegatedReason) { $reasonsArr = @($reasonsArr) + @([ordered]@{ host = 'local'; reason = 'delegated_local_only' }) }
        }
        $out = [ordered]@{
            ok = ($exitCode -eq 0); command = 'coordinate'; dryRun = (-not $execute); kind = 'command'
            action = $action; host = $(if ([string]::IsNullOrWhiteSpace($hostName)) { $null } else { $hostName })
            reasonCode = $rc; reasons = @($reasonsArr); resources = $resources
            commandText = $commandText
        }
        if ($execute) { $out['result'] = $dout } else { $out['plan'] = $dout }
        return @{ ExitCode = $exitCode; Output = $out }
    }
    if ($kind -eq 'batch') {
        if (-not $Opts.ContainsKey('tasks-file')) {
            if ($execute) { Fail-Mh 2 'coordinate --kind batch --execute requires --tasks-file <json>' }
            return @{ ExitCode = 0; Output = [ordered]@{
                ok = $true; command = 'coordinate'; dryRun = $true; kind = 'batch'; action = 'batch'; host = $null
                reasonCode = 'tasks_file_required'; reasons = @(); resources = $resources
            } }
        }
        $bopts = @{}
        foreach ($k in @('tasks-file', 'objective', 'target', 'project', 'base-branch', 'model', 'effort', 'max-workers', 'wait', 'no-wait', 'timeout-sec', 'poll-ms', 'run-id', 'resume', 'repo', 'probe-file')) {
            if ($Opts.ContainsKey($k)) { $bopts[$k] = $Opts[$k] }
        }
        if ($execute) { $bopts['execute'] = $true }
        $bres = Invoke-MhBatchCommand -Opts $bopts -Cfg $Cfg
        $bout = $bres.Output
        $exitCode = 0
        $action = 'batch'
        $rc = 'batch_plan'
        if ($execute) {
            $exitCode = [int]$bres.ExitCode
            if ($exitCode -eq 0) { $rc = 'batch_executed' } else { $action = 'failed'; $rc = 'batch_failed' }
        }
        $hostName = $null
        $bTasks = @(Get-MhArray (Get-MhProp $bout 'tasks' @()))
        $hostSet = @{}
        foreach ($bt in $bTasks) {
            $tt = [string](Get-MhProp $bt 'targetHost' (Get-MhProp $bt 'target' ''))
            if (-not [string]::IsNullOrWhiteSpace($tt)) { $hostSet[$tt] = $true }
        }
        if ($hostSet.Keys.Count -eq 1) { $hostName = @($hostSet.Keys)[0] }
        $out = [ordered]@{
            ok = ($exitCode -eq 0); command = 'coordinate'; dryRun = (-not $execute); kind = 'batch'
            action = $action; host = $hostName; reasonCode = $rc; reasons = @(); resources = $resources
        }
        if ($execute) { $out['result'] = $bout } else { $out['plan'] = $bout }
        return @{ ExitCode = $exitCode; Output = $out }
    }
    # kind = reasoning (needs-reasoning)
    if ($delegated) {
        $out = [ordered]@{
            ok = $true; command = 'coordinate'; dryRun = (-not $execute); kind = 'reasoning'; action = 'local'; host = 'local'
            reasonCode = 'delegated_local_only'; reasons = @(); resources = $resources
        }
        if ($execute) { $out['result'] = [ordered]@{ mode = 'local'; host = 'local'; executed = $false; note = 'run reasoning in the current local session' } }
        return @{ ExitCode = 0; Output = $out }
    }
    $selector = if ($Opts.ContainsKey('project')) { [string]$Opts['project'] } else { '' }
    if ([string]::IsNullOrWhiteSpace($selector)) {
        try { $selector = [string](Find-MhLocalProjectId -LocalRepo $repoPath) } catch { $selector = '' }
    }
    if ([string]::IsNullOrWhiteSpace($selector)) { $selector = Split-Path -Leaf $repoPath }
    $metaWin = [ordered]@{ taskId = 'coordinate'; selector = $selector; repoPath = $repoPath; estimateMiB = [math]::Ceiling([double]$Cfg.window_estimate_mib); estimateTargetMiB = 0; requireFiles = @() }
    $preferLocalCfg = ConvertTo-MhBool (Get-MhProp $Cfg 'prefer_local' $true) $true
    $localChecked = $false
    $localSel = $null
    $localEligible = $false
    if (-not $remoteFlag) {
        $localChecked = $true
        $localSel = Select-MhDispatchHost -Meta $metaWin -Hosts $hosts -Cfg $Cfg -LocalOnly -SkipSlots -NoPreferLocal
        $localEligible = ($null -ne $localSel.selected)
    }
    if ($localFlag) {
        if ($localEligible) {
            $out = [ordered]@{
                ok = $true; command = 'coordinate'; dryRun = (-not $execute); kind = 'reasoning'; action = 'local'; host = 'local'
                reasonCode = 'explicit_local'; reasons = @(Get-MhArray (Get-MhProp $localSel 'reasons' @())); resources = $resources
            }
            if ($execute) { $out['result'] = [ordered]@{ mode = 'local'; host = 'local'; executed = $false; note = 'run reasoning in the current local session' } }
            return @{ ExitCode = 0; Output = $out }
        }
        $localReasons = if ($null -ne $localSel) { @(Get-MhArray (Get-MhProp $localSel 'reasons' @())) } else { @() }
        return @{ ExitCode = 5; Output = [ordered]@{
            ok = $false; command = 'coordinate'; dryRun = (-not $execute); kind = 'reasoning'; action = 'blocked'; host = $null
            reasonCode = 'local_unavailable'; reasons = @($localReasons); resources = $resources
        } }
    }
    if ($localEligible -and $preferLocalCfg) {
        $out = [ordered]@{
            ok = $true; command = 'coordinate'; dryRun = (-not $execute); kind = 'reasoning'; action = 'local'; host = 'local'
            reasonCode = 'local_preferred'; reasons = @(Get-MhArray (Get-MhProp $localSel 'reasons' @())); resources = $resources
        }
        if ($execute) { $out['result'] = [ordered]@{ mode = 'local'; host = 'local'; executed = $false; note = 'run reasoning in the current local session' } }
        return @{ ExitCode = 0; Output = $out }
    }
    $reasons = New-Object System.Collections.ArrayList
    if ($localChecked -and $null -ne $localSel -and -not $localEligible) {
        foreach ($r in @(Get-MhArray (Get-MhProp $localSel 'reasons' @()))) { [void]$reasons.Add($r) }
    }
    $needWin = [double]$Cfg.reserve_mib + [double]$Cfg.window_estimate_mib
    $needDisk = [double]$Cfg.disk_reserve_mib
    $reusePolicy = ConvertTo-MhBool (Get-MhProp $Cfg 'reuse_idle_windows' $true) $true
    if ($Opts.ContainsKey('no-reuse-idle') -or $Opts.ContainsKey('new-window')) { $reusePolicy = $false }
    $cands = New-Object System.Collections.ArrayList
    foreach ($h in $hosts) {
        $hName = [string](Get-MhProp $h 'name' '')
        $hKind = [string](Get-MhProp $h 'kind' '')
        if ($hKind -eq 'local') { continue }
        $plat = [string](Get-MhProp $h 'platform' '')
        if ($plat -ne 'win32') { [void]$reasons.Add([ordered]@{ host = $hName; reason = 'platform_unsupported'; platform = $plat }); continue }
        $p = Find-MhProjectOnHost -HostInfo $h -Selector $selector
        if ($null -eq $p) { [void]$reasons.Add([ordered]@{ host = $hName; reason = 'project_missing' }); continue }
        $avail = Get-MhProp $h 'availableMiB' $null
        if ($null -eq $avail) { [void]$reasons.Add([ordered]@{ host = $hName; reason = 'resource_unavailable' }); continue }
        if ([double]$avail -lt $needWin) { [void]$reasons.Add([ordered]@{ host = $hName; reason = 'insufficient_memory'; availableMiB = [double]$avail; requiredMiB = $needWin }); continue }
        $disk = Get-MhProp $h 'diskFreeMiB' $null
        if ($null -eq $disk) { [void]$reasons.Add([ordered]@{ host = $hName; reason = 'disk_unknown' }); continue }
        if ([double]$disk -lt $needDisk) { [void]$reasons.Add([ordered]@{ host = $hName; reason = 'insufficient_disk'; diskFreeMiB = [double]$disk; requiredMiB = $needDisk }); continue }
        $cpu = Get-MhProp $h 'cpuPercent' $null
        $cpuNum = if ($null -ne $cpu) { [double]$cpu } else { 100.0 }
        $score = [double]$avail - ($cpuNum * 0.5)
        $reuse = $null
        if ($reusePolicy) { try { $reuse = Find-MhReusableHandoffWindow -Target $h -Project $p -Cfg $Cfg } catch { $reuse = $null } }
        [void]$cands.Add([ordered]@{ host = $h; project = $p; score = $score; reuse = $reuse })
    }
    $withReuse = @($cands.ToArray() | Where-Object { $null -ne $_.reuse })
    $best = $null
    $bestScore = [double]::MinValue
    $pool = @($cands.ToArray())
    if ($withReuse.Count -gt 0) { $pool = $withReuse }
    foreach ($cand in $pool) { if ($cand.score -gt $bestScore) { $bestScore = $cand.score; $best = $cand } }
    $localCanWin = ($localEligible -and -not $remoteFlag)
    if ($null -eq $best -or ($localCanWin -and $withReuse.Count -eq 0 -and [double]$localSel.selected.score -ge $bestScore)) {
        if ($localCanWin) {
            $out = [ordered]@{
                ok = $true; command = 'coordinate'; dryRun = (-not $execute); kind = 'reasoning'; action = 'local'; host = 'local'
                reasonCode = 'local_preferred'; reasons = @($reasons.ToArray()); resources = $resources
            }
            if ($execute) { $out['result'] = [ordered]@{ mode = 'local'; host = 'local'; executed = $false; note = 'run reasoning in the current local session' } }
            return @{ ExitCode = 0; Output = $out }
        }
        return @{ ExitCode = 5; Output = [ordered]@{
            ok = $false; command = 'coordinate'; dryRun = (-not $execute); kind = 'reasoning'; action = 'blocked'; host = $null
            reasonCode = 'no_eligible_remote_host'; reasons = @($reasons.ToArray()); resources = $resources
        } }
    }
    $chosenHost = $best.host
    $chosenName = [string](Get-MhProp $chosenHost 'name' '')
    $rc = if ($null -ne $best.reuse) { 'reusable_window_preferred' } else { 'best_available_host' }
    $reuseWindowOut = $null
    if ($null -ne $best.reuse) {
        $rw = $best.reuse
        $rrec = Get-MhProp $rw 'record' $null
        $reuseWindowOut = [ordered]@{
            recordPath = [string](Get-MhProp $rw 'recordPath' '')
            termHandle = [string](Get-MhProp $rw 'termHandle' '')
            worktreePath = [string](Get-MhProp $rw 'worktreePath' '')
            worktreeName = [string](Get-MhProp $rw 'worktreeName' '')
            targetEnv = if ($null -ne $rrec) { [string](Get-MhProp $rrec 'targetEnv' '') } else { '' }
            reuseCount = if ($null -ne $rrec) { [int](Get-MhProp $rrec 'reuseCount' 0) } else { 0 }
        }
    }
    if ($execute -and -not $Opts.ContainsKey('brief-file')) {
        Fail-Mh 2 'coordinate --execute for remote handoff requires --brief-file <path>'
    }
    $out = [ordered]@{
        ok = $true; command = 'coordinate'; dryRun = (-not $execute); kind = 'reasoning'; action = 'handoff'; host = $chosenName
        reasonCode = $rc; reasons = @($reasons.ToArray()); resources = $resources
        wouldReuseWindow = ($null -ne $best.reuse); reuseWindow = $reuseWindowOut; requiresBriefFile = (-not $Opts.ContainsKey('brief-file'))
    }
    if (-not $execute) { return @{ ExitCode = 0; Output = $out } }
    $hopts = @{}
    foreach ($k in @('repo', 'project', 'slug', 'branch', 'subject', 'ready-timeout-sec', 'ack-timeout-sec', 'model', 'effort', 'brief-file', 'local-handle', 'require-config', 'no-require-config', 'require-file', 'no-reuse-idle', 'new-window')) {
        if ($Opts.ContainsKey($k)) { $hopts[$k] = $Opts[$k] }
    }
    $hopts['repo'] = $repoPath
    $hopts['target'] = $chosenName
    if (-not $hopts.ContainsKey('project')) { $hopts['project'] = $selector }
    $hres = Invoke-MhHandoffOne -Opts $hopts -Cfg $Cfg
    $hExit = [int]$hres.ExitCode
    $out['result'] = $hres.Output
    $out['ok'] = ($hExit -eq 0)
    if ($hExit -eq 0) { $out['action'] = 'handoff' }
    elseif ($hExit -eq 3) { $out['action'] = 'blocked'; $out['reasonCode'] = 'preflight_blocked' }
    elseif ($hExit -eq 6) { $out['action'] = 'needs_attention'; $out['reasonCode'] = 'handoff_ack_timeout' }
    else { $out['action'] = 'failed'; $out['reasonCode'] = 'handoff_failed' }
    return @{ ExitCode = $hExit; Output = $out }
}

function Invoke-MhSessionsCommand {
    param($Opts, $Cfg)
    $r = Invoke-MhOrcaJson -Arguments @('agent', 'list', '--json') -TimeoutMs 60000
    if (-not $r.Ok) { Fail-Mh 2 ('orca agent list failed: ' + [string](Get-MhProp (Get-MhProp $r.Raw 'error') 'message' '')) }
    $result = Get-MhProp $r.Raw 'result' $null
    $agents = @(Get-MhArray (Get-MhProp $result 'agents' @()))
    $list = New-Object System.Collections.ArrayList
    foreach ($a in $agents) {
        $sid = [string](Get-MhProp $a 'orcaSessionId' '')
        $last = [string](Get-MhProp $a 'lastAssistantMessage' '')
        if ($last.Length -gt 400) { $last = $last.Substring(0, 400) + '…' }
        [void]$list.Add([ordered]@{
            orcaSessionId = $sid
            kind = [string](Get-MhProp $a 'kind' '')
            agent = [string](Get-MhProp $a 'agent' '')
            state = [string](Get-MhProp $a 'state' '')
            title = [string](Get-MhProp $a 'title' '')
            worktreeId = [string](Get-MhProp $a 'worktreeId' '')
            workspace = [string](Get-MhProp $a 'workspace' '')
            repo = [string](Get-MhProp $a 'repo' '')
            hostId = [string](Get-MhProp $a 'hostId' '')
            lastAssistantMessagePreview = $last
        })
    }
    $out = [ordered]@{ ok = $true; command = 'sessions'; count = $list.Count; sessions = @($list.ToArray()) }
    if ($Opts.ContainsKey('session-read')) {
        $sid = [string]$Opts['session-read']
        $limit = 20
        if ($Opts.ContainsKey('limit')) { try { $limit = [int]$Opts['limit'] } catch { } }
        $rr = Invoke-MhOrcaJson -Arguments @('agent', 'read', $sid, '--limit', [string]$limit, '--json') -TimeoutMs 60000
        if (-not $rr.Ok) { Fail-Mh 2 ('orca agent read failed: ' + [string](Get-MhProp (Get-MhProp $rr.Raw 'error') 'message' '')) }
        $out['transcript'] = Get-MhProp $rr.Raw 'result' $null
    }
    return @{ ExitCode = 0; Output = $out }
}

function Invoke-MhCalibrationCommand {
    param($Opts, $Cfg)
    return @{ ExitCode = 0; Output = [ordered]@{ ok = $true; command = 'calibration'; path = (Get-MhCalibrationPath); entries = (Get-MhCalibrationSummary) } }
}

# ---------------------------------------------------------------------------
# Cleanup: only resources recorded by this skill can be considered
# ---------------------------------------------------------------------------

function Set-MhObjectProperty {
    param($Object, [string]$Name, $Value)
    if ($null -eq $Object) { return }
    if ($Object -is [System.Collections.IDictionary]) { $Object[$Name] = $Value }
    else { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force }
}

function New-MhDispatchRecordPath {
    param([string]$TaskId)
    $dir = Ensure-MhDir (Join-Path (Get-MhHomeDir) 'dispatch\records')
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
    return (Join-Path $dir ((ConvertTo-MhSlug $TaskId 30) + '-' + $stamp + '.json'))
}

function Save-MhDispatchRecord {
    param([string]$Path, $Record)
    if ([string]::IsNullOrWhiteSpace($Path)) {
        $Path = New-MhDispatchRecordPath -TaskId ([string](Get-MhProp $Record 'taskId' 'task'))
    }
    Write-MhJsonFile -Path $Path -Object $Record
    return $Path
}

function ConvertTo-MhTimestamp {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetimeoffset]) { return $Value.ToUniversalTime() }
    if ($Value -is [datetime]) { return ([datetimeoffset]$Value).ToUniversalTime() }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) {
        try {
            $ms = [double]$Value
            if ($ms -gt 100000000000) { return [datetimeoffset]::FromUnixTimeMilliseconds([long]$ms).ToUniversalTime() }
        } catch { }
        return $null
    }
    $s = ([string]$Value).Trim()
    if ($s.Length -eq 0) { return $null }
    $num = 0.0
    if ([double]::TryParse($s, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$num)) {
        if ($num -gt 100000000000) {
            try { return [datetimeoffset]::FromUnixTimeMilliseconds([long]$num).ToUniversalTime() } catch { }
        }
    }
    $dto = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse($s, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$dto)) {
        return $dto.ToUniversalTime()
    }
    return $null
}

function Get-MhLatestTimestamp {
    param($Values)
    $best = $null
    foreach ($v in @($Values)) {
        $ts = ConvertTo-MhTimestamp $v
        if ($null -ne $ts -and ($null -eq $best -or $ts -gt $best)) { $best = $ts }
    }
    if ($null -eq $best) { return $null }
    return $best
}

function ConvertTo-MhNormalizedPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $p = $Path.Trim() -replace '\\', '/'
    while ($p.Length -gt 1 -and $p.EndsWith('/')) { $p = $p.Substring(0, $p.Length - 1) }
    return $p
}

function Test-MhCleanupAlreadyRecorded {
    param($Cleanup)
    if ($null -eq $Cleanup) { return $false }
    $st = [string](Get-MhProp $Cleanup 'status' '')
    if ($st -eq 'cleaned' -or $st -eq 'already_absent') { return $true }
    if ((Get-MhProp $Cleanup 'removed' $false) -eq $true) { return $true }
    return $false
}

function Get-MhCleanupOrcaList {
    param($HostInfo, [string[]]$ArgsPrefix, [string]$ResultKey)
    $args = @($ArgsPrefix)
    $envName = [string]$HostInfo['envName']
    if (-not [string]::IsNullOrWhiteSpace($envName)) { $args += @('--environment', $envName) }
    $args += '--json'
    try {
        $r = Invoke-MhOrcaJson -Arguments $args -TimeoutMs 60000
        if (-not $r.Ok) {
            return [ordered]@{ ok = $false; items = @(); error = [string](Get-MhProp (Get-MhProp $r.Raw 'error') 'message' 'orca returned ok=false') }
        }
        $result = Get-MhProp $r.Raw 'result' $null
        $raw = Get-MhProp $result $ResultKey $null
        if ($null -eq $raw -and $null -ne $result) {
            foreach ($k in @('items', 'rows')) {
                $cand = Get-MhProp $result $k $null
                if ($null -ne $cand) { $raw = $cand; break }
            }
            if ($null -eq $raw -and $result -is [System.Array]) { $raw = $result }
        }
        return [ordered]@{ ok = $true; items = @(Get-MhArray $raw); error = $null }
    } catch {
        return [ordered]@{ ok = $false; items = @(); error = $_.Exception.Message }
    }
}

function Get-MhCleanupHostData {
    param($HostInfo, [hashtable]$Cache)
    $envName = [string]$HostInfo['envName']
    $key = if ([string]::IsNullOrWhiteSpace($envName)) { 'local' } else { 'env:' + $envName }
    $cacheKey = 'host:' + $key
    if ($Cache.ContainsKey($cacheKey)) { return $Cache[$cacheKey] }
    $w = Get-MhCleanupOrcaList -HostInfo $HostInfo -ArgsPrefix @('worktree', 'list') -ResultKey 'worktrees'
    $t = Get-MhCleanupOrcaList -HostInfo $HostInfo -ArgsPrefix @('terminal', 'list') -ResultKey 'terminals'
    $a = Get-MhCleanupOrcaList -HostInfo $HostInfo -ArgsPrefix @('agent', 'list') -ResultKey 'agents'
    $data = [ordered]@{
        host = [string]$HostInfo['name']
        envName = $envName
        worktreeOk = [bool]$w.ok; worktrees = @($w.items); worktreeError = $w.error
        terminalOk = [bool]$t.ok; terminals = @($t.items); terminalError = $t.error
        agentOk = [bool]$a.ok; agents = @($a.items); agentError = $a.error
    }
    $Cache[$cacheKey] = $data
    return $data
}

function Get-MhCleanupTerminalList {
    param($HostInfo)
    return (Get-MhCleanupOrcaList -HostInfo $HostInfo -ArgsPrefix @('terminal', 'list') -ResultKey 'terminals')
}

function Get-MhCleanupWorkerState {
    param([string]$DispatchId, [hashtable]$Cache)
    if ([string]::IsNullOrWhiteSpace($DispatchId)) { return '' }
    if (-not $Cache.ContainsKey('worker-map')) {
        $map = @{}
        try {
            $r = Invoke-MhOrcaJson -Arguments @('orchestration', 'worker-list', '--include-remote', '--limit', '100', '--json') -TimeoutMs 60000
            if ($r.Ok) {
                $result = Get-MhProp $r.Raw 'result' $null
                $rawRows = Get-MhProp $result 'workers' $null
                if ($null -eq $rawRows) { $rawRows = Get-MhProp $result 'rows' @() }
                foreach ($row in @(Get-MhArray $rawRows)) {
                    $did = [string](Get-MhProp $row 'dispatchId' '')
                    if ([string]::IsNullOrWhiteSpace($did)) { continue }
                    $map[$did.ToLowerInvariant()] = [string](Get-MhProp $row 'state' (Get-MhProp $row 'status' ''))
                }
            }
        } catch { }
        $Cache['worker-map'] = $map
    }
    $map = $Cache['worker-map']
    $k = $DispatchId.ToLowerInvariant()
    if ($map.ContainsKey($k) -and -not [string]::IsNullOrWhiteSpace([string]$map[$k])) { return [string]$map[$k] }
    try {
        $r = Invoke-MhOrcaJson -Arguments @('orchestration', 'worker-show', '--dispatch', $DispatchId, '--json') -TimeoutMs 60000
        if ($r.Ok) {
            $result = Get-MhProp $r.Raw 'result' $null
            $st = [string](Get-MhProp $result 'state' (Get-MhProp $result 'status' ''))
            if (-not [string]::IsNullOrWhiteSpace($st)) { return $st }
        }
    } catch { }
    return ''
}

function Invoke-MhCleanupWorkerRelease {
    param([string]$DispatchId)
    $out = [ordered]@{ ok = $false; outcome = 'unknown'; error = $null }
    try {
        $r = Invoke-MhOrcaJson -Arguments @('orchestration', 'worker-release', '--dispatch', $DispatchId, '--json') -TimeoutMs 60000
        if ($r.Ok) {
            $out.ok = $true
            $text = ($r.Raw | ConvertTo-Json -Depth 10 -Compress)
            foreach ($tok in @('already_released', 'release_pending', 'release_unknown', 'retained', 'released')) {
                if ($text -match ('"' + $tok + '"')) { $out.outcome = $tok; break }
            }
        } else {
            $out.error = [string](Get-MhProp (Get-MhProp $r.Raw 'error') 'message' 'orca orchestration worker-release returned ok=false')
        }
    } catch { $out.error = $_.Exception.Message }
    return $out
}

function Test-MhCleanupTerminalLive {
    param($Terminal)
    $v = ([string](Get-MhProp $Terminal 'verdict' '')).Trim().ToLowerInvariant()
    if ($v -eq 'exited') { return $false }
    if ($v -eq 'live') { return $true }
    if ($v -eq '') {
        if (ConvertTo-MhBool (Get-MhProp $Terminal 'connected' $false) $false) { return $true }
        if (ConvertTo-MhBool (Get-MhProp $Terminal 'writable' $false) $false) { return $true }
    }
    return $true
}

function Test-MhAgentMatchesResource {
    param($Agent, [string]$WorktreePath, [string]$WorktreeId, [string]$TermHandle, $Terminal)
    $pathNorm = ConvertTo-MhNormalizedPath $WorktreePath
    if (-not [string]::IsNullOrWhiteSpace($pathNorm)) {
        $ws = ConvertTo-MhNormalizedPath ([string](Get-MhProp $Agent 'workspace' ''))
        if ($ws -and $ws -eq $pathNorm) { return $true }
    }
    $wid = [string](Get-MhProp $Agent 'worktreeId' '')
    if (-not [string]::IsNullOrWhiteSpace($WorktreeId) -and $wid -eq $WorktreeId) { return $true }
    if (-not [string]::IsNullOrWhiteSpace($wid)) {
        $idx = $wid.IndexOf('::')
        if ($idx -ge 0 -and $pathNorm) {
            $widPath = ConvertTo-MhNormalizedPath ($wid.Substring($idx + 2))
            if ($widPath -eq $pathNorm) { return $true }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($TermHandle)) {
        $ath = [string](Get-MhProp $Agent 'terminalHandle' '')
        if ($ath -and [string]::Equals($ath, $TermHandle, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    if ($null -ne $Terminal) {
        $paneKey = [string](Get-MhProp $Agent 'paneKey' '')
        $tabId = [string](Get-MhProp $Terminal 'tabId' '')
        $leafId = [string](Get-MhProp $Terminal 'leafId' '')
        if ($paneKey -and $tabId -and $leafId -and $paneKey -eq ($tabId + ':' + $leafId)) { return $true }
    }
    return $false
}

function New-MhGitStatusBody {
    $body = @'
$path = [string]$MH_INPUT.path
if (-not (Test-Path -LiteralPath $path -PathType Container)) { throw "worktree path not found: $path" }
Set-Location -LiteralPath $path
$out = (& git status --porcelain=v1 --untracked-files=all 2>&1 | Out-String)
$code = $LASTEXITCODE
$s = [string]$out
if ($s.Length -gt 4000) { $s = $s.Substring(0, 4000) }
Send-MhOut ([ordered]@{ ok = ($code -eq 0); exitCode = $code; dirty = ($code -eq 0 -and -not [string]::IsNullOrWhiteSpace($s)); statusText = $s })
'@
    return $body
}

function Get-MhCleanupWorktreeDirtyState {
    param($HostInfo, [string]$WorktreePath)
    if ([string]::IsNullOrWhiteSpace([string]$HostInfo['envName'])) {
        $r = Invoke-MhGit -RepoPath $WorktreePath -Arguments @('status', '--porcelain=v1', '--untracked-files=all') -TimeoutMs 30000
        if ($r.ExitCode -ne 0) { return [ordered]@{ ok = $false; dirty = $null; statusText = ''; error = ([string]$r.StdErr).Trim() } }
        $txt = ([string]$r.StdOut).Trim()
        return [ordered]@{ ok = $true; dirty = ($txt.Length -gt 0); statusText = $txt; error = $null }
    }
    try {
        $payload = ConvertTo-MhPayloadEnvelope -Body (New-MhGitStatusBody) -InputObject @{ path = $WorktreePath }
        $res = Invoke-MhHostPayload -HostInfo $HostInfo -WorktreePath $WorktreePath -PayloadScript $payload -TimeoutSec 60 -Title 'mh-cleanup-status'
        if ($null -eq $res) { return [ordered]@{ ok = $false; dirty = $null; statusText = ''; error = 'no status response' } }
        if (Get-MhProp $res 'fatal' $false) {
            return [ordered]@{ ok = $false; dirty = $null; statusText = ''; error = [string](Get-MhProp (Get-MhProp $res 'error') 'message' 'status payload failed') }
        }
        $ok = [bool](Get-MhProp $res 'ok' $false)
        $txt = [string](Get-MhProp $res 'statusText' '')
        $dirty = ConvertTo-MhBool (Get-MhProp $res 'dirty' $false) $false
        if (-not $ok) { return [ordered]@{ ok = $false; dirty = $null; statusText = $txt; error = $txt } }
        return [ordered]@{ ok = $true; dirty = $dirty; statusText = $txt; error = $null }
    } catch {
        return [ordered]@{ ok = $false; dirty = $null; statusText = ''; error = $_.Exception.Message }
    }
}

function Close-MhCleanupTrackedTerminal {
    param($HostInfo, [string]$Handle, [bool]$UseTab)
    $args = @('terminal', 'close')
    $envName = [string]$HostInfo['envName']
    if (-not [string]::IsNullOrWhiteSpace($envName)) { $args += @('--environment', $envName) }
    $args += @('--terminal', $Handle)
    if ($UseTab) { $args += '--tab' }
    $args += '--json'
    try {
        $r = Invoke-MhOrcaJson -Arguments $args -TimeoutMs 60000
        if ($r.Ok) { return [ordered]@{ ok = $true; error = $null } }
        return [ordered]@{ ok = $false; error = [string](Get-MhProp (Get-MhProp $r.Raw 'error') 'message' 'orca terminal close returned ok=false') }
    } catch { return [ordered]@{ ok = $false; error = $_.Exception.Message } }
}

function Remove-MhCleanupWorktree {
    param($HostInfo, [string]$WorktreePath)
    $out = [ordered]@{ attempted = $false; ok = $false; removed = $false; branchDeleted = $false; error = $null }
    if ([string]::IsNullOrWhiteSpace($WorktreePath)) { $out.error = 'worktree path missing'; return $out }
    $args = @('worktree', 'rm')
    $envName = [string]$HostInfo['envName']
    if (-not [string]::IsNullOrWhiteSpace($envName)) { $args += @('--environment', $envName) }
    $args += @('--worktree', ('path:' + $WorktreePath), '--json')
    $out.attempted = $true
    try {
        $r = Invoke-MhOrcaJson -Arguments $args -TimeoutMs 120000
        if ($r.Ok) {
            $result = Get-MhProp $r.Raw 'result' $r.Raw
            $out.ok = $true
            $out.removed = [bool](Get-MhProp $result 'removed' $false)
            $out.branchDeleted = [bool](Get-MhProp $result 'branchDeleted' (Get-MhProp $result 'branchRemoved' $false))
        } else {
            $out.error = [string](Get-MhProp (Get-MhProp $r.Raw 'error') 'message' 'orca worktree rm returned ok=false')
        }
    } catch { $out.error = $_.Exception.Message }
    return $out
}

function Invoke-MhCleanupResource {
    param(
        [string]$Source,
        [string]$ResourceId,
        [string]$OwnerId,
        [string]$OwnerStatus,
        [string[]]$OwnerSkipReasons = @(),
        $HostInfo,
        [string]$WorktreePath = '',
        [string]$WorktreeName = '',
        [string]$Branch = '',
        [string]$TermHandle = '',
        [string[]]$ActivityValues = @(),
        [bool]$WorkerMode = $false,
        [string]$DispatchId = '',
        [bool]$Execute,
        [int]$OlderThanMin,
        [datetimeoffset]$Now,
        [hashtable]$Cache,
        [bool]$Auto = $false
    )
    $hostName = [string]$HostInfo['name']
    $envName = [string]$HostInfo['envName']
    $entry = [ordered]@{
        resourceId = $ResourceId
        source = $Source
        ownerId = $OwnerId
        ownerStatus = $OwnerStatus
        host = $hostName
        hostId = [string]$HostInfo['id']
        envName = $envName
        worktreeName = $WorktreeName
        worktreePath = $WorktreePath
        branch = $Branch
        termHandle = $TermHandle
        status = 'kept'
        reason = $null
        reasons = @()
        terminal = $null
        worker = $null
        lastActivityAt = $null
        idleMinutes = $null
        checkedAt = $Now.ToString('o')
    }
    $reasons = New-Object System.Collections.ArrayList
    foreach ($r in @($OwnerSkipReasons)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$r)) { [void]$reasons.Add([string]$r) }
    }
    if ([string]::IsNullOrWhiteSpace($hostName)) { [void]$reasons.Add('host_unknown') }
    if ($WorkerMode -and [string]::IsNullOrWhiteSpace($DispatchId)) { [void]$reasons.Add('dispatch_id_missing') }
    if ([string]::IsNullOrWhiteSpace($WorktreePath) -and [string]::IsNullOrWhiteSpace($WorktreeName)) { [void]$reasons.Add('worktree_untracked') }
    if ($WorkerMode -and -not [string]::IsNullOrWhiteSpace($DispatchId)) {
        $entry.worker = [ordered]@{ dispatchId = $DispatchId; state = $null; releaseAttempted = $false; releaseOk = $null; releaseOutcome = $null }
    }
    if ($reasons.Count -gt 0) {
        $entry.reasons = @($reasons.ToArray())
        $entry.reason = $reasons[0]
        return @{ Entry = $entry; RecordUpdate = $null }
    }
    try {
        $hostData = Get-MhCleanupHostData -HostInfo $HostInfo -Cache $Cache
        if (-not $hostData.worktreeOk) { [void]$reasons.Add('worktree_list_unavailable') }
        if (-not $hostData.terminalOk) { [void]$reasons.Add('terminal_list_unavailable') }
        if (-not $hostData.agentOk) { [void]$reasons.Add('agent_list_unavailable') }

        $wtEntry = $null
        $worktreeAmbiguous = $false
        $effectivePath = ConvertTo-MhNormalizedPath $WorktreePath
        if ($hostData.worktreeOk) {
            if (-not [string]::IsNullOrWhiteSpace($WorktreePath)) {
                foreach ($w in @($hostData.worktrees)) {
                    if ((ConvertTo-MhNormalizedPath ([string](Get-MhProp $w 'path' ''))) -eq $effectivePath) { $wtEntry = $w; break }
                }
            } elseif (-not [string]::IsNullOrWhiteSpace($WorktreeName)) {
                $matches = New-Object System.Collections.ArrayList
                foreach ($w in @($hostData.worktrees)) {
                    $dn = [string](Get-MhProp $w 'displayName' '')
                    $p = [string](Get-MhProp $w 'path' '')
                    $leaf = ''
                    try { $leaf = [System.IO.Path]::GetFileName($p.TrimEnd('/', '\')) } catch { }
                    if ([string]::Equals($dn, $WorktreeName, [System.StringComparison]::OrdinalIgnoreCase) -or [string]::Equals($leaf, $WorktreeName, [System.StringComparison]::OrdinalIgnoreCase)) {
                        [void]$matches.Add($w)
                    }
                }
                if ($matches.Count -eq 1) { $wtEntry = $matches[0] } elseif ($matches.Count -gt 1) { $worktreeAmbiguous = $true }
            }
        }
        if ($worktreeAmbiguous) { [void]$reasons.Add('worktree_ambiguous') }
        $wtId = ''
        if ($null -ne $wtEntry) {
            $actualPath = [string](Get-MhProp $wtEntry 'path' $WorktreePath)
            if (-not [string]::IsNullOrWhiteSpace($actualPath)) {
                $entry.worktreePath = $actualPath
                $effectivePath = ConvertTo-MhNormalizedPath $actualPath
            }
            $wtBranch = [string](Get-MhProp $wtEntry 'branch' '')
            if (-not [string]::IsNullOrWhiteSpace($wtBranch)) { $entry.branch = $wtBranch }
            $wtId = [string](Get-MhProp $wtEntry 'id' '')
            if (ConvertTo-MhBool (Get-MhProp $wtEntry 'isMainWorktree' $false) $false) { [void]$reasons.Add('worktree_main') }
            if (ConvertTo-MhBool (Get-MhProp $wtEntry 'isPinned' $false) $false) { [void]$reasons.Add('worktree_pinned') }
        }

        $termEntry = $null
        if ($hostData.terminalOk -and -not [string]::IsNullOrWhiteSpace($TermHandle)) {
            foreach ($t in @($hostData.terminals)) {
                if ([string]::Equals([string](Get-MhProp $t 'handle' ''), $TermHandle, [System.StringComparison]::OrdinalIgnoreCase)) { $termEntry = $t; break }
            }
        }
        if ($null -ne $termEntry) {
            $v = ([string](Get-MhProp $termEntry 'verdict' '')).Trim().ToLowerInvariant()
            $tabId = [string](Get-MhProp $termEntry 'tabId' '')
            $siblings = 0
            if (-not [string]::IsNullOrWhiteSpace($tabId)) {
                foreach ($t in @($hostData.terminals)) {
                    $h = [string](Get-MhProp $t 'handle' '')
                    if ([string]::Equals($h, $TermHandle, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                    if ([string]::Equals([string](Get-MhProp $t 'tabId' ''), $tabId, [System.StringComparison]::OrdinalIgnoreCase)) { $siblings++ }
                }
            }
            $entry.terminal = [ordered]@{
                handle = $TermHandle; present = $true; verdict = $v; tabId = $tabId
                leafId = [string](Get-MhProp $termEntry 'leafId' '')
                closeMode = $(if ($siblings -eq 0) { 'tab' } else { 'terminal' }); closed = $false
            }
            if ($v -ne '' -and $v -ne 'live' -and $v -ne 'exited') { [void]$reasons.Add('terminal_' + $v) }
        } elseif (-not [string]::IsNullOrWhiteSpace($TermHandle)) {
            if ($hostData.terminalOk) { $entry.terminal = [ordered]@{ handle = $TermHandle; present = $false; closed = $false } }
            else { $entry.terminal = [ordered]@{ handle = $TermHandle; present = $null; closed = $false } }
        }

        $associatedAgents = @()
        if ($hostData.agentOk) {
            foreach ($a in @($hostData.agents)) {
                if (Test-MhAgentMatchesResource -Agent $a -WorktreePath $effectivePath -WorktreeId $wtId -TermHandle $TermHandle -Terminal $termEntry) {
                    $associatedAgents += $a
                }
            }
            foreach ($a in $associatedAgents) {
                $st = ([string](Get-MhProp $a 'state' '')).Trim().ToLowerInvariant()
                $ms = ([string](Get-MhProp $a 'mainAgentState' '')).Trim().ToLowerInvariant()
                $bad = $false
                if ([string]::IsNullOrWhiteSpace($st) -and [string]::IsNullOrWhiteSpace($ms)) { $bad = $true }
                elseif ($st -ne '' -and $st -ne 'done') { $bad = $true }
                elseif ($ms -ne '' -and $ms -ne 'done') { $bad = $true }
                if ($bad) {
                    $stateLabel = if ($st) { $st } elseif ($ms) { $ms } else { 'unknown' }
                    [void]$reasons.Add('agent_' + $stateLabel)
                }
            }
        }

        if ($WorkerMode) {
            $wstate = Get-MhCleanupWorkerState -DispatchId $DispatchId -Cache $Cache
            $entry.worker.state = $wstate
            if ([string]::IsNullOrWhiteSpace($wstate)) { [void]$reasons.Add('worker_state_unavailable') }
            elseif (@('succeeded', 'failed') -notcontains $wstate.ToLowerInvariant()) { [void]$reasons.Add('worker_not_settled') }
        }

        if ($hostData.terminalOk -and -not [string]::IsNullOrWhiteSpace($effectivePath)) {
            $otherLive = New-Object System.Collections.ArrayList
            foreach ($t in @($hostData.terminals)) {
                if ((ConvertTo-MhNormalizedPath ([string](Get-MhProp $t 'worktreePath' ''))) -ne $effectivePath) { continue }
                $h = [string](Get-MhProp $t 'handle' '')
                if (-not [string]::IsNullOrWhiteSpace($TermHandle) -and [string]::Equals($h, $TermHandle, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                if (Test-MhCleanupTerminalLive $t) { [void]$otherLive.Add($h) }
            }
            if (-not $WorkerMode -and $otherLive.Count -gt 0) { [void]$reasons.Add('other_live_terminal') }
        }

        $actValues = New-Object System.Collections.ArrayList
        foreach ($v in @($ActivityValues)) { [void]$actValues.Add($v) }
        if ($null -ne $wtEntry) { [void]$actValues.Add((Get-MhProp $wtEntry 'lastActivityAt' $null)) }
        if ($null -ne $termEntry) { [void]$actValues.Add((Get-MhProp $termEntry 'lastOutputAt' $null)) }
        foreach ($a in $associatedAgents) { [void]$actValues.Add((Get-MhProp $a 'updatedAt' $null)) }
        $latest = Get-MhLatestTimestamp -Values @($actValues.ToArray())
        if ($null -eq $latest) {
            [void]$reasons.Add('activity_time_unknown')
        } else {
            $entry.lastActivityAt = $latest.ToString('o')
            $idleMin = ($Now - $latest).TotalMinutes
            $entry.idleMinutes = [math]::Round($idleMin, 2)
            if ($idleMin -lt $OlderThanMin) { [void]$reasons.Add('active_recently') }
        }

        $uniq = New-Object System.Collections.ArrayList
        foreach ($r in @($reasons.ToArray())) { if (-not $uniq.Contains($r)) { [void]$uniq.Add($r) } }
        $reasons = $uniq

        if ($reasons.Count -eq 0 -and $null -ne $wtEntry) {
            $actualPath = [string](Get-MhProp $wtEntry 'path' $WorktreePath)
            $ds = Get-MhCleanupWorktreeDirtyState -HostInfo $HostInfo -WorktreePath $actualPath
            if (-not $ds.ok) {
                [void]$reasons.Add('worktree_status_unavailable')
                $entry['statusError'] = $ds.error
            } elseif ($ds.dirty) {
                [void]$reasons.Add('worktree_dirty')
                $entry['dirty'] = $true
            }
        }

        if ($reasons.Count -gt 0) {
            $arr = @($reasons.ToArray())
            $entry.status = 'kept'
            $entry.reasons = $arr
            $entry.reason = $arr[0]
            return @{ Entry = $entry; RecordUpdate = $null }
        }

        if ($null -eq $wtEntry -and $null -eq $termEntry) {
            $entry.status = 'already_absent'
            $update = [ordered]@{
                status = 'already_absent'; checkedAt = $Now.ToString('o'); olderThanMin = $OlderThanMin; auto = $Auto
                worktreeRemoved = $false; terminalClosed = $false; branchPreserved = $true
            }
            return @{ Entry = $entry; RecordUpdate = $(if ($Execute) { $update } else { $null }) }
        }

        if (-not $Execute) {
            $entry.status = 'would_clean'
            return @{ Entry = $entry; RecordUpdate = $null }
        }

        $update = [ordered]@{
            checkedAt = $Now.ToString('o'); olderThanMin = $OlderThanMin; auto = $Auto
            branchPreserved = $true; terminalClosed = $false; worktreeRemoved = $false
        }

        if ($WorkerMode) {
            $rel = Invoke-MhCleanupWorkerRelease -DispatchId $DispatchId
            $entry.worker.releaseAttempted = $true
            $entry.worker.releaseOk = [bool]$rel.ok
            $entry.worker.releaseOutcome = [string]$rel.outcome
            $update['workerRelease'] = $rel
            if (-not $rel.ok) {
                $entry.status = 'failed'; $entry.reason = 'worker_release_failed'; $entry.reasons = @('worker_release_failed'); $entry['error'] = $rel.error
                return @{ Entry = $entry; RecordUpdate = $null }
            }
            $fresh = Get-MhCleanupTerminalList -HostInfo $HostInfo
            if (-not $fresh.ok) {
                $entry.status = 'kept'; $entry.reason = 'terminal_list_unavailable'; $entry.reasons = @('terminal_list_unavailable')
                return @{ Entry = $entry; RecordUpdate = $null }
            }
            $liveAfter = New-Object System.Collections.ArrayList
            foreach ($t in @($fresh.items)) {
                if ((ConvertTo-MhNormalizedPath ([string](Get-MhProp $t 'worktreePath' ''))) -ne $effectivePath) { continue }
                if (Test-MhCleanupTerminalLive $t) { [void]$liveAfter.Add([string](Get-MhProp $t 'handle' '')) }
            }
            if ($liveAfter.Count -gt 0) {
                $entry.status = 'kept'; $entry.reason = 'live_terminal_after_release'; $entry.reasons = @('live_terminal_after_release')
                $entry['liveTerminals'] = @($liveAfter.ToArray())
                return @{ Entry = $entry; RecordUpdate = $null }
            }
        }

        if ($null -ne $termEntry) {
            $mode = [string]$entry.terminal['closeMode']
            $close = Close-MhCleanupTrackedTerminal -HostInfo $HostInfo -Handle $TermHandle -UseTab:($mode -eq 'tab')
            if (-not $close.ok) {
                $entry.status = 'failed'; $entry.reason = 'terminal_close_failed'; $entry.reasons = @('terminal_close_failed'); $entry['error'] = $close.error
                return @{ Entry = $entry; RecordUpdate = $null }
            }
            $entry.terminal['closed'] = $true
            $update.terminalClosed = $true
            $update['terminalHandle'] = $TermHandle
            $update['closeMode'] = $mode
        }

        if ($null -ne $wtEntry) {
            $actualPath = [string](Get-MhProp $wtEntry 'path' $WorktreePath)
            $rm = Remove-MhCleanupWorktree -HostInfo $HostInfo -WorktreePath $actualPath
            if (-not $rm.ok -or -not $rm.removed) {
                $entry.status = 'failed'; $entry.reason = 'worktree_remove_failed'; $entry.reasons = @('worktree_remove_failed')
                $entry['error'] = if ($rm.error) { $rm.error } else { 'orca worktree rm did not confirm removal' }
                $entry['cleanupAttempt'] = $rm
                return @{ Entry = $entry; RecordUpdate = $null }
            }
            $update.worktreeRemoved = $true
            $update['worktreePath'] = $actualPath
        } else {
            $update['worktreeMissing'] = $true
        }

        $update.status = 'cleaned'
        $update['cleanedAt'] = $Now.ToString('o')
        $entry.status = 'cleaned'
        return @{ Entry = $entry; RecordUpdate = $update }
    } catch {
        $entry.status = 'failed'
        $entry.reason = 'cleanup_error'
        $entry.reasons = @('cleanup_error')
        $entry['error'] = $_.Exception.Message
        return @{ Entry = $entry; RecordUpdate = $null }
    }
}

function Invoke-MhCleanupCommand {
    param($Opts, $Cfg, [switch]$Auto)
    $execute = $Auto.IsPresent -or $Opts.ContainsKey('execute')
    if ($Opts.ContainsKey('plan')) { $execute = $false }
    $olderThanMin = 30
    try { $olderThanMin = [int]$Cfg.cleanup_idle_min } catch { $olderThanMin = 30 }
    if ($Opts.ContainsKey('older-than-min')) {
        try { $olderThanMin = [int]$Opts['older-than-min'] } catch { Fail-Mh 2 'invalid --older-than-min value' }
    }
    if ($olderThanMin -lt 0) { Fail-Mh 2 '--older-than-min must be >= 0' }
    $now = [datetimeoffset]::Now
    $cache = @{}
    $results = New-Object System.Collections.ArrayList
    $homeDir = Get-MhHomeDir

    # 1) dispatch records written by this skill after creating a remote worktree
    $dir = Join-Path $homeDir 'dispatch\records'
    if (Test-Path -LiteralPath $dir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $rid = 'dispatch:' + [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
            $rec = $null
            try { $rec = Read-MhJsonFile $f.FullName } catch {
                [void]$results.Add([ordered]@{ resourceId = $rid; source = 'dispatch'; status = 'kept'; reason = 'record_invalid'; reasons = @('record_invalid'); error = $_.Exception.Message })
                continue
            }
            if ($null -eq $rec) { continue }
            if ([string](Get-MhProp $rec 'mode' '') -eq 'local') { continue }
            if (Test-MhCleanupAlreadyRecorded (Get-MhProp $rec 'cleanup' $null)) { continue }
            $st = [string](Get-MhProp $rec 'status' '')
            $skip = New-Object System.Collections.ArrayList
            if (ConvertTo-MhBool (Get-MhProp $rec 'keepRequested' $false) $false) { [void]$skip.Add('user_keep_requested') }
            if ($st -eq 'blocked') { [void]$skip.Add('owner_blocked') }
            elseif (@('created', 'running', 'done', 'failed') -notcontains $st) {
                [void]$skip.Add('owner_status_' + $(if ([string]::IsNullOrWhiteSpace($st)) { 'unknown' } else { $st }))
            }
            $hostInfo = @{ name = [string](Get-MhProp $rec 'host' ''); id = [string](Get-MhProp $rec 'hostId' ''); envName = [string](Get-MhProp $rec 'envName' '') }
            $res = Invoke-MhCleanupResource -Source 'dispatch' -ResourceId $rid -OwnerId ([string](Get-MhProp $rec 'taskId' '')) -OwnerStatus $st -OwnerSkipReasons @($skip.ToArray()) -HostInfo $hostInfo -WorktreePath ([string](Get-MhProp $rec 'worktreePath' '')) -WorktreeName ([string](Get-MhProp $rec 'worktreeName' '')) -Branch ([string](Get-MhProp $rec 'worktreeBranch' '')) -TermHandle '' -ActivityValues @([string](Get-MhProp $rec 'updatedAt' ''), [string](Get-MhProp $rec 'createdAt' '')) -Execute $execute -OlderThanMin $olderThanMin -Now $now -Cache $cache -Auto:$Auto
            [void]$results.Add($res.Entry)
            if ($execute -and $null -ne $res.RecordUpdate) {
                try {
                    Set-MhObjectProperty -Object $rec -Name 'cleanup' -Value $res.RecordUpdate
                    Write-MhJsonFile -Path $f.FullName -Object $rec
                } catch { $res.Entry['recordWriteError'] = $_.Exception.Message }
            }
        }
    }

    # 2) handoff records
    $dir = Join-Path $homeDir 'handoff\records'
    if (Test-Path -LiteralPath $dir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $rid = 'handoff:' + [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
            $rec = $null
            try { $rec = Read-MhJsonFile $f.FullName } catch {
                [void]$results.Add([ordered]@{ resourceId = $rid; source = 'handoff'; status = 'kept'; reason = 'record_invalid'; reasons = @('record_invalid'); error = $_.Exception.Message })
                continue
            }
            if ($null -eq $rec) { continue }
            if (Test-MhCleanupAlreadyRecorded (Get-MhProp $rec 'cleanup' $null)) { continue }
            $st = [string](Get-MhProp $rec 'status' '')
            $skip = New-Object System.Collections.ArrayList
            if ($st -ne 'acked') {
                [void]$skip.Add('owner_status_' + $(if ([string]::IsNullOrWhiteSpace($st)) { 'unknown' } else { $st }))
            }
            $targetHost = [string](Get-MhProp $rec 'targetHost' '')
            $targetEnv = [string](Get-MhProp $rec 'targetEnv' '')
            if ([string]::IsNullOrWhiteSpace($targetEnv)) { $targetEnv = $targetHost }
            $hostInfo = @{ name = $targetHost; id = [string](Get-MhProp $rec 'targetId' ''); envName = $targetEnv }
            $branch = [string](Get-MhProp $rec 'remoteBranch' '')
            if ([string]::IsNullOrWhiteSpace($branch)) { $branch = [string](Get-MhProp $rec 'branch' '') }
            $res = Invoke-MhCleanupResource -Source 'handoff' -ResourceId $rid -OwnerId ([string](Get-MhProp $rec 'slug' '')) -OwnerStatus $st -OwnerSkipReasons @($skip.ToArray()) -HostInfo $hostInfo -WorktreePath ([string](Get-MhProp $rec 'worktreePath' '')) -WorktreeName ([string](Get-MhProp $rec 'worktreeName' '')) -Branch $branch -TermHandle ([string](Get-MhProp $rec 'termHandle' '')) -ActivityValues @([string](Get-MhProp $rec 'ackedAt' ''), [string](Get-MhProp $rec 'createdAt' ''), [string](Get-MhProp $rec 'updatedAt' '')) -Execute $execute -OlderThanMin $olderThanMin -Now $now -Cache $cache -Auto:$Auto
            [void]$results.Add($res.Entry)
            if ($execute -and $null -ne $res.RecordUpdate) {
                try {
                    Set-MhObjectProperty -Object $rec -Name 'cleanup' -Value $res.RecordUpdate
                    Write-MhJsonFile -Path $f.FullName -Object $rec
                } catch { $res.Entry['recordWriteError'] = $_.Exception.Message }
            }
        }
    }

    # 3) batch runs: only workers with a dispatch id and a recorded worktree name
    $dir = Join-Path $homeDir 'batch'
    if (Test-Path -LiteralPath $dir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $state = $null
            try { $state = Read-MhJsonFile $f.FullName } catch {
                [void]$results.Add([ordered]@{ resourceId = ('batch:' + $f.BaseName); source = 'batch'; status = 'kept'; reason = 'record_invalid'; reasons = @('record_invalid'); error = $_.Exception.Message })
                continue
            }
            if ($null -eq $state) { continue }
            $tasks = @(Get-MhArray (Get-MhProp $state 'tasks' @()))
            $stateChanged = $false
            $runId = [string](Get-MhProp $state 'runId' '')
            foreach ($t in $tasks) {
                $dispatchId = [string](Get-MhProp $t 'dispatchId' '')
                if ([string]::IsNullOrWhiteSpace($dispatchId)) { continue }
                if (Test-MhCleanupAlreadyRecorded (Get-MhProp $t 'cleanup' $null)) { continue }
                $taskId = [string](Get-MhProp $t 'id' '')
                $rid = 'batch:' + $f.BaseName + ':' + $taskId
                $st = [string](Get-MhProp $t 'status' '')
                $skip = New-Object System.Collections.ArrayList
                if ($st -eq 'blocked') { [void]$skip.Add('owner_blocked') }
                $hostInfo = @{ name = [string](Get-MhProp $t 'targetHost' ''); id = [string](Get-MhProp $t 'targetId' ''); envName = [string](Get-MhProp $t 'targetEnv' '') }
                $res = Invoke-MhCleanupResource -Source 'batch' -ResourceId $rid -OwnerId ($runId + ':' + $taskId) -OwnerStatus $st -OwnerSkipReasons @($skip.ToArray()) -HostInfo $hostInfo -WorktreePath '' -WorktreeName ([string](Get-MhProp $t 'worktreeName' '')) -Branch '' -TermHandle '' -ActivityValues @([string](Get-MhProp $t 'launchedAt' ''), [string](Get-MhProp $state 'updatedAt' ''), [string](Get-MhProp $state 'createdAt' '')) -WorkerMode $true -DispatchId $dispatchId -Execute $execute -OlderThanMin $olderThanMin -Now $now -Cache $cache -Auto:$Auto
                [void]$results.Add($res.Entry)
                if ($execute -and $null -ne $res.RecordUpdate) {
                    try {
                        Set-MhObjectProperty -Object $t -Name 'cleanup' -Value $res.RecordUpdate
                        $stateChanged = $true
                    } catch { $res.Entry['recordWriteError'] = $_.Exception.Message }
                }
            }
            if ($execute -and $stateChanged) {
                try { Write-MhJsonFile -Path $f.FullName -Object $state } catch { }
            }
        }
    }

    $entries = @($results.ToArray())
    $counts = [ordered]@{ cleaned = 0; wouldClean = 0; alreadyAbsent = 0; kept = 0; failed = 0 }
    foreach ($e in $entries) {
        switch ([string]$e.status) {
            'cleaned' { $counts.cleaned++ }
            'would_clean' { $counts.wouldClean++ }
            'already_absent' { $counts.alreadyAbsent++ }
            'kept' { $counts.kept++ }
            'failed' { $counts.failed++ }
            default { $counts.kept++ }
        }
    }
    $ok = ($counts.failed -eq 0)
    $code = if ($execute -and $counts.failed -gt 0) { 2 } else { 0 }
    return @{ ExitCode = $code; Output = [ordered]@{
        ok = $ok; command = 'cleanup'; dryRun = (-not $execute); execute = $execute; auto = [bool]$Auto
        olderThanMin = $olderThanMin; idleBefore = $now.AddMinutes(-$olderThanMin).ToString('o')
        tracked = $entries.Count; counts = $counts; results = $entries
    } }
}

# ---------------------------------------------------------------------------
# CLI parsing and entry
# ---------------------------------------------------------------------------

function Get-MhFlagNames {
    return @('help', 'h', 'version', 'confirm', 'confirmed', 'auto-created', 'merged', 'execute', 'plan', 'require-config', 'no-require-config', 'bootstrap-test-config', 'keep-worktree', 'keep', 'wait', 'no-wait', 'resume', 'include-resources', 'no-resources', 'no-auto-cleanup', 'local', 'remote', 'no-reuse-idle', 'new-window')
}

function Read-MhCliArguments {
    param([string[]]$Argv)
    $flags = Get-MhFlagNames
    $repeat = @('require-file')
    $opts = @{}
    $positional = New-Object System.Collections.ArrayList
    $i = 0
    while ($i -lt $Argv.Count) {
        $tok = [string]$Argv[$i]
        if ($tok -eq '--') { $i++; while ($i -lt $Argv.Count) { [void]$positional.Add([string]$Argv[$i]); $i++ }; break }
        if ($tok -eq '-h') { $opts['help'] = $true; $i++; continue }
        if ($tok -eq '-v') { $opts['version'] = $true; $i++; continue }
        if ($tok -match '^--([A-Za-z0-9-]+)(?:=(.*))?$') {
            $name = $Matches[1].ToLowerInvariant()
            $inline = $null
            if ($Matches.Count -gt 2) { $inline = $Matches[2] }
            if ($flags -contains $name) {
                $opts[$name] = $true
                $i++
                continue
            }
            if ($null -ne $inline) {
                $val = $inline
            } else {
                if ($i + 1 -ge $Argv.Count) { Fail-Mh 2 "option --$name requires a value" }
                $val = [string]$Argv[$i + 1]
                $i++
            }
            if ($repeat -contains $name) {
                if (-not $opts.ContainsKey($name)) { $opts[$name] = @() }
                $opts[$name] = @($opts[$name]) + @($val)
            } else {
                $opts[$name] = $val
            }
            $i++
            continue
        }
        if ($tok.StartsWith('-') -and $tok.Length -gt 1) { Fail-Mh 2 "unknown option: $tok" }
        [void]$positional.Add($tok)
        $i++
    }
    return @{ opts = $opts; positional = @($positional.ToArray()) }
}

function Get-MhHelpText {
    $lines = @(
        'yang-multi-host-collab 原生脚本入口（Windows PowerShell 5.1 / cmd）',
        '',
        '用法：multi_host.ps1 <command> [options]',
        '',
        '命令：',
        '  status [--probe-file <json>]                     只读列出主机、项目与 Argus/回退资源状态',
        '  route --request <文本> | --request-file <一条> [--repo <路径>]',
        '                                                   任务分类: confirm / batch / handoff / dispatch / ask',
        '  coordinate (--request <文本> | --request-file <文件> | --command <命令>) [--repo <路径>]',
        '             [--kind auto|command|reasoning|batch|confirm|local] [--local | --remote]',
        '             [--tasks-file <json>] [--brief-file <文件>] [--project <名称>] [--slug <短名>]',
        '             [--no-reuse-idle | --new-window] [--execute] [--wait-sec <秒>]',
        '                                                   被动协同入口：分类→本机优先/资源选机→dispatch 或 handoff 或 batch',
        '  preflight --host <本地名|环境名> [--project <名称>|--path <路径>|--worktree <路径>]',
        '            [--require-config] [--require-file <文件>] [--task-id <id>] [--purpose <文本>]',
        '                                                   环境就绪/测试配置自建/敏感文件缺口检测',
        '  guard --action <commit|merge|push|pull|create|worktree|delete|force|reset|deploy>',
        '        --branch <分支> [--confirm] [--auto-created] [--merged]',
        '                                                   Git 自动化风险闸门决策（只读判断）',
        '  dispatch (--command <命令> | --tasks-file <json>) [--repo <路径>] [--project <名称>]',
        '           [--branch <分支>] [--jobs <N>] [--timeout-sec <秒>] [--require-config]',
        '           [--require-file <文件>] [--probe-file <json>] [--local | --remote] [--execute] [--wait-sec <秒>]',
        '           [--poll-ms <毫秒>] [--keep-worktree] [--confirm]',
        '                                                   资源感知选择主机；优先本机，否则远端 Orca 终端执行',
        '  handoff --target <配对远端环境|auto> --brief-file <文件> [--repo <路径>] [--project <名称>]',
        '          [--slug <短名>] [--branch <分支>] [--subject <主题>] [--ready-timeout-sec <秒>]',
        '          [--ack-timeout-sec <秒>] [--require-config] [--require-file <文件>] [--model <模型>]',
        '          [--effort <档位>] [--local-handle <handle>] [--no-reuse-idle] [--plan] [--batch-file <json>]',
        '                                                   WIP 交接分支 → 复用空闲窗口或新建 → 独立 Claude → 回执协议',
        '  batch --tasks-file <json> [--execute] [--target <主机|auto>] [--project <名称>]',
        '        [--base-branch <引用>] [--objective <目标>] [--model <模型>] [--effort <档位>]',
        '        [--wait | --no-wait] [--timeout-sec <秒>] [--poll-ms <毫秒>] [--max-workers <N>]',
        '        [--run-id <运行> --resume]',
        '                                                   拆分/文件冲突串行化/依赖 DAG → Orca Run/Task/Worker',
        '  sessions [--session-read <orcaSessionId>] [--limit <N>]',
        '                                                   列出本机 Orca 会话；按需读取对话用于批量 handoff',
        '  calibration                                      查看仓外校准库条目',
        '  cleanup [--older-than-min <分钟>] [--execute]     预览/执行清理本技能创建且已不再使用的 worktree 与会话',
        '                                                   默认只预览；只清本技能登记资源，保留分支，要求空闲达到阈值',
        '委派工作树带会话身份标记（mh-delegation.json），禁止再次向其他主机 dispatch/handoff，避免跨机循环派发。',
        '',
        '退出码：0 成功；2 参数/运行/任务失败；3 环境阻塞待补全；4 批量等待超时；5 资源排队超时；',
        '        6 handoff 回执超时待处理；10 需要当前轮明确确认；12 受保护分支规则拒绝。',
        '',
        '状态与校准保存在仓外目录（%LOCALAPPDATA%\\yang-skill\\multi-host，可用 YANG_MULTI_HOST_HOME 覆盖）；',
        '不写入任何密钥/生产凭据；--confirm 仅表示当前轮已获授权（push master / 部署）。',
        'dispatch/handoff/batch 非预览完成后会按 cleanup_auto 自动清理已登记且安全的旧资源；',
        '--no-auto-cleanup 可跳过本次自动清理；自动清理失败不会改变主命令退出码。'
    )
    return ($lines -join "`n")
}

function Test-MhOutputDryRun {
    param($Output)
    if ($null -eq $Output) { return $true }
    if ($Output -is [System.Collections.IDictionary]) {
        if ($Output.Contains('dryRun')) { return [bool]$Output['dryRun'] }
        if ($Output.Contains('results')) {
            $items = @(Get-MhArray $Output['results'])
            if ($items.Count -eq 0) { return $true }
            foreach ($it in $items) {
                $inner = Get-MhProp $it 'result' $it
                if (-not (Test-MhOutputDryRun -Output $inner)) { return $false }
            }
            return $true
        }
    }
    return $false
}

function Invoke-MhCli {
    param([string[]]$Argv)
    $parsed = Read-MhCliArguments -Argv $Argv
    $opts = $parsed.opts
    $pos = $parsed.positional
    if ($opts.ContainsKey('version')) { Write-Output ('yang-multi-host-collab ' + $script:MhVersion); return 0 }
    if ($pos.Count -eq 0 -or $opts.ContainsKey('help') -or $opts.ContainsKey('h')) {
        if ($pos.Count -eq 0 -or ($pos[0].ToLowerInvariant() -in @('help', '--help'))) {
            Write-Output (Get-MhHelpText)
            return 0
        }
    }
    $cmd = ([string]$pos[0]).ToLowerInvariant()
    if ($opts.ContainsKey('help') -or $opts.ContainsKey('h')) {
        Write-Output (Get-MhHelpText)
        return 0
    }
    $cfg = Get-MhConfig
    $result = $null
    switch ($cmd) {
        'route' { $result = Invoke-MhRouteCommand -Opts $opts -Cfg $cfg }
        'coordinate' { $result = Invoke-MhCoordinateCommand -Opts $opts -Cfg $cfg }
        'guard' { $result = Invoke-MhGuardCommand -Opts $opts -Cfg $cfg }
        'status' { $result = Invoke-MhStatusCommand -Opts $opts -Cfg $cfg }
        'preflight' { $result = Invoke-MhPreflightCommand -Opts $opts -Cfg $cfg }
        'dispatch' { $result = Invoke-MhDispatchCommand -Opts $opts -Cfg $cfg }
        'handoff' { $result = Invoke-MhHandoffCommand -Opts $opts -Cfg $cfg }
        'batch' { $result = Invoke-MhBatchCommand -Opts $opts -Cfg $cfg }
        'sessions' { $result = Invoke-MhSessionsCommand -Opts $opts -Cfg $cfg }
        'calibration' { $result = Invoke-MhCalibrationCommand -Opts $opts -Cfg $cfg }
        'cleanup' { $result = Invoke-MhCleanupCommand -Opts $opts -Cfg $cfg }
        default { Fail-Mh 2 "unknown command: $cmd (use --help)" }
    }
    if ($null -eq $result) { Fail-Mh 2 'internal: command returned no result' }
    $code = [int]$result.ExitCode
    $out = $result.Output
    if ($out -is [System.Collections.IDictionary]) {
        if (-not $out.Contains('command')) { $out['command'] = $cmd }
        if (-not $out.Contains('ok')) { $out['ok'] = ($code -eq 0) } else { $out['ok'] = ($code -eq 0) -and [bool](Get-MhProp $out 'ok' $true) }
        if (-not $out.Contains('exitCode')) { $out['exitCode'] = $code } else { $out['exitCode'] = $code }
    }
    $autoCleanCmd = (@('dispatch', 'handoff', 'batch') -contains $cmd)
    if ($cmd -eq 'coordinate' -and $out -is [System.Collections.IDictionary]) {
        $coordAction = [string](Get-MhProp $out 'action' '')
        $autoCleanCmd = (@('dispatch', 'handoff', 'batch') -contains $coordAction)
    }
    if ($out -is [System.Collections.IDictionary] -and -not $opts.ContainsKey('no-auto-cleanup') -and $autoCleanCmd) {
        $cleanupAuto = ConvertTo-MhBool (Get-MhProp $cfg 'cleanup_auto' $true) $true
        if ($cleanupAuto -and -not (Test-MhOutputDryRun -Output $out)) {
            try {
                $ac = Invoke-MhCleanupCommand -Opts @{} -Cfg $cfg -Auto
                $out['autoCleanup'] = $ac.Output
            } catch {
                $out['autoCleanup'] = [ordered]@{ ok = $false; error = $_.Exception.Message }
            }
        }
    }
    Write-Output ($out | ConvertTo-Json -Depth 14)
    return $code
}

# Run when invoked as a script (not when dot-sourced for debugging).
if ($MyInvocation.InvocationName -ne '.') {
    $mhExit = 0
    try {
        $mhParts = @(Invoke-MhCli -Argv @($args))
        if ($mhParts.Count -gt 1) {
            for ($mhI = 0; $mhI -lt $mhParts.Count - 1; $mhI++) { Write-Output $mhParts[$mhI] }
            $mhExit = [int]$mhParts[$mhParts.Count - 1]
        }
    } catch {
        $mhErrObj = Get-MhErrorFromException $_.Exception
        $mhCode = [int]$mhErrObj.Code
        if ($mhCode -eq 0) { $mhCode = 2 }
        $msg = [string]$mhErrObj.Message
        $reason = $null
        if ($msg -match '^([a-z_]+):') { $reason = $Matches[1] }
        $errOut = [ordered]@{
            ok = $false
            command = if ($args.Count -gt 0) { [string]$args[0] } else { $null }
            exitCode = $mhCode
            error = [ordered]@{ code = $mhCode; reasonCode = $reason; message = $msg; detail = $mhErrObj.Detail }
        }
        Write-Output ($errOut | ConvertTo-Json -Depth 14)
        $mhExit = $mhCode
    }
    exit $mhExit
}
