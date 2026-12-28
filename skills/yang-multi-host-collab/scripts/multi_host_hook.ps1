# Claude Code passive multi-host hook entry: SessionStart / UserPromptSubmit / PreToolUse.
# Windows-only passive coordination policy; never calls Orca or Argus and always exits 0.
$ErrorActionPreference = 'Stop'

function Get-HookField {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Test-PassiveDisabled {
    $raw = [string]$env:YANG_MULTI_HOST_PASSIVE
    if ([string]::IsNullOrWhiteSpace($raw)) { return $false }
    $v = $raw.Trim().ToLowerInvariant()
    return ($v -eq 'off' -or $v -eq '0' -or $v -eq 'false')
}

function Get-HookPolicyText {
    param([string]$ScriptPath, [string]$SkillPath)
    $template = @'
你是已启用 yang-multi-host-collab 被动多机协同策略的 Claude Code 会话。每轮先判断资源占用，并按以下规则执行：
1. 问答、只读查看、小范围轻量编辑等不占资源的操作留在本机由当前会话处理；编译、测试、安装、重型构建脚本、批量任务或需要独立窗口的持续推理任务，先做资源协调。
2. 资源池 = 本机 + 所有已配对 Windows 主机，本机也是候选。本机通过全部门槛且有空闲槽位时优先本机；本机不符合再按资源选远端；没有主机合格时报告原因，不偷偷降低门槛，也不静默改在本机硬跑。
3. 纯命令走 `coordinate` 或 `dispatch` 自动执行（本机/远端由资源决定）；需要独立窗口的推理任务先用 `coordinate` / `handoff` 复用本技能登记的空闲窗口，没有合适窗口才新建；批量任务用 `batch`（任务 target=auto）。
4. 所有既有 Git 护栏与确认闸门保持不变：push master、部署/发布、敏感文件缺失、受保护分支 force/reset/delete 必须停下等用户当前轮明确确认；不得自动加 --confirm；清理只清本技能登记资源并保留分支；不自动复制本地秘密。
5. 用户明确说“交给另一台机器/远端窗口/我要关机”时直接走 `handoff` 或 `coordinate --remote`，不受本机优先限制。
6. 每个会话都有身份标识（见下方“当前会话标识”）。若你处在由本技能交接/派发而来的委派任务中（工作树带委派标记，或交接简报标明你是执行方），不得把同一任务再次 dispatch / handoff 到其它主机（尤其禁止派回来源主机）；直接在本会话执行，或向来源会话报告阻塞；脚本护栏也会拒绝委派上下文中的远端再派发。
当前平台脚本入口：{SCRIPT}
技能说明：{SKILL}
重型本地命令会被 PreToolUse 拦截，请改用上面的脚本入口执行 coordinate --repo "<cwd>" --command "<command>" --execute；临时排障可用 YANG_MH_BYPASS=1 前缀或设置 YANG_MULTI_HOST_PASSIVE=off。
'@
    return $template.Replace('{SCRIPT}', $ScriptPath).Replace('{SKILL}', $SkillPath)
}

function Get-HookReminderText {
    return '多机协同已启用：每轮先判断资源占用，重任务先协调（本机优先；纯命令用 dispatch/coordinate，推理窗口优先复用登记窗口）；master 推送、部署与敏感文件确认闸门不变。'
}

function Get-HeavyCommandPattern {
    return '(?i)(?:^|[;&|]|\r?\n)\s*(?:[A-Za-z_][A-Za-z0-9_]*\s*=\s*[^\s;&|]+\s+)*(?:call\s+)?(?:cargo(?:\.exe)?\s+(?:\+\S+\s+)?(?:test|build|check|clippy|run|bench|install|doc)\b|(?:npm|pnpm|yarn|bun)(?:\.cmd|\.exe)?\s+(?:run|run-script|test|start|ci|install|i|add|build|exec|dlx)\b|(?:npx|bunx)(?:\.cmd)?\s+(?:\S+\s+)*(?:tsc|vite|webpack|esbuild|jest|vitest|playwright|next|nuxt)\b|go(?:\.exe)?\s+(?:test|build|vet|install|run)\b|dotnet(?:\.exe)?\s+(?:build|test|restore|publish|run)\b|(?:mvn|mvnw|mvn\.cmd|gradle|gradlew|gradle\.cmd)(?:\.bat)?(?:\s|$)|pytest(?:\.exe)?(?:\s|$)|python3?(?:\.exe)?\s+-m\s+pytest\b|docker(?:\.exe)?\s+(?:build|buildx|compose\s+(?:build|up))\b|tsc(?:\.cmd)?(?:\s|$)|vite(?:\.cmd)?(?:\s|$)|webpack(?:\.cmd)?(?:\s|$)|esbuild(?:\.cmd)?(?:\s|$))'
}

function Test-HeavyCommandText {
    param([string]$Command)
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    $cmd = $Command.Trim()
    if ($cmd -match '(?i)multi_host') { return $false }
    if ($cmd -match '(?i)(?:^|[;&|]\s*|\r?\n\s*)YANG_MH_BYPASS\s*=\s*[''"]?1\b') { return $false }
    if ($cmd -match '(?i)\$env:YANG_MH_BYPASS\s*=\s*[''"]?1\b') { return $false }
    if ($cmd -match '(?i)(?:^|[;&|]\s*|\r?\n\s*)set\s+YANG_MH_BYPASS\s*=\s*1\b') { return $false }
    if ($cmd -match '(?i)(?:^|\s)--(?:version|help)(?:\s|$)') { return $false }
    return ($cmd -match (Get-HeavyCommandPattern))
}

function Write-HookJson {
    param($Object)
    $json = $Object | ConvertTo-Json -Depth 8 -Compress
    [Console]::Out.WriteLine($json)
}

try {
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    try { [Console]::InputEncoding = $utf8 } catch { }
    try { [Console]::OutputEncoding = $utf8 } catch { }
    $global:OutputEncoding = $utf8

    if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) { exit 0 }
    if (Test-PassiveDisabled) { exit 0 }

    $raw = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
    $trimmed = $raw.TrimStart()
    if ($trimmed.StartsWith('[')) { exit 0 }
    $data = $raw | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $data) { exit 0 }
    $eventName = Get-HookField $data 'hook_event_name'
    if (-not ($eventName -is [string])) { exit 0 }

    $scriptPath = Join-Path $PSScriptRoot 'multi_host.ps1'
    $skillPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'SKILL.md'

    if ($eventName -ceq 'SessionStart') {
        $sessionId = Get-HookField $data 'session_id'
        $sessionIdText = if ($sessionId -is [string] -and -not [string]::IsNullOrWhiteSpace($sessionId)) { $sessionId.Trim() } else { '' }
        if ($sessionIdText.Length -gt 0) {
            try {
                if (-not [string]::IsNullOrWhiteSpace([string]$env:CLAUDE_ENV_FILE)) {
                    $safeId = $sessionIdText -replace "'", "'\''"
                    [System.IO.File]::AppendAllText([string]$env:CLAUDE_ENV_FILE, ("export YANG_MH_SESSION_ID='" + $safeId + "'`n"), (New-Object System.Text.UTF8Encoding($false)))
                }
            } catch { }
        }
        $context = Get-HookPolicyText -ScriptPath $scriptPath -SkillPath $skillPath
        $machine = [string]$env:COMPUTERNAME
        if ([string]::IsNullOrWhiteSpace($sessionIdText)) { $sessionIdText = '(unknown)' }
        $context = $context + "`n当前会话标识：" + $sessionIdText + "；主机标识：" + $machine + "。"
        Write-HookJson ([ordered]@{
            hookSpecificOutput = [ordered]@{
                hookEventName = 'SessionStart'
                additionalContext = $context
            }
        })
    } elseif ($eventName -ceq 'UserPromptSubmit') {
        Write-HookJson ([ordered]@{
            hookSpecificOutput = [ordered]@{
                hookEventName = 'UserPromptSubmit'
                additionalContext = (Get-HookReminderText)
            }
        })
    } elseif ($eventName -ceq 'PreToolUse') {
        $toolName = Get-HookField $data 'tool_name'
        if (-not ($toolName -is [string]) -or ($toolName -cne 'Bash' -and $toolName -cne 'PowerShell')) { exit 0 }
        $toolInput = Get-HookField $data 'tool_input'
        if ($null -eq $toolInput) { exit 0 }
        $command = Get-HookField $toolInput 'command'
        if (-not ($command -is [string])) { exit 0 }
        if (-not (Test-HeavyCommandText -Command $command)) { exit 0 }
        $cwdValue = Get-HookField $data 'cwd'
        if (-not ($cwdValue -is [string]) -or [string]::IsNullOrWhiteSpace($cwdValue)) { $cwdValue = '<cwd>' }
        $cmdText = $command.Trim()
        $reason = '检测到未协调的重型本地命令。请改用 yang-multi-host-collab 的资源协调入口执行：powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $scriptPath + '" coordinate --repo "' + $cwdValue + '" --command "' + $cmdText + '" --execute。若协调器暂不可用，可临时用 YANG_MH_BYPASS=1 前缀或设置 YANG_MULTI_HOST_PASSIVE=off 排障；不要绕过被动策略。'
        Write-HookJson ([ordered]@{
            hookSpecificOutput = [ordered]@{
                hookEventName = 'PreToolUse'
                permissionDecision = 'deny'
                permissionDecisionReason = $reason
            }
        })
    }
} catch {
}
exit 0
