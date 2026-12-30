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

function Test-MhHookBypassValue {
    param([char[]]$Chars, [int]$Index)
    $m = $Chars.Length
    $j = $Index
    while ($j -lt $m -and ($Chars[$j] -eq [char]32 -or $Chars[$j] -eq [char]9)) { $j++ }
    if ($j -ge $m) { return $false }
    $q = [char]0
    if ($Chars[$j] -eq [char]34 -or $Chars[$j] -eq [char]39) { $q = $Chars[$j]; $j++ }
    $sb = New-Object System.Text.StringBuilder
    while ($j -lt $m) {
        $ch = $Chars[$j]
        if ($q -ne [char]0) {
            if ($ch -eq $q) { break }
        } elseif ($ch -eq [char]32 -or $ch -eq [char]9 -or $ch -eq [char]59 -or $ch -eq [char]124 -or $ch -eq [char]38 -or $ch -eq [char]10 -or $ch -eq [char]13) {
            break
        }
        [void]$sb.Append($ch)
        $j++
    }
    return ($sb.ToString().Trim() -eq '1')
}

function Get-MhHookCommandScan {
    param([string]$Command, [string]$ToolName = 'Bash')
    $res = @{ Masked = $Command; Bypass = $false }
    if ([string]::IsNullOrEmpty($Command)) { return $res }
    $isPs = ([string]$ToolName -ceq 'PowerShell')
    $chars = $Command.ToCharArray()
    $masked = $Command.ToCharArray()
    $n = $chars.Length
    $M = [char]95
    $cDQ = [char]34
    $cSQ = [char]39
    $cBT = [char]96
    $cBS = [char]92
    $cDollar = [char]36
    $cLP = [char]40
    $cRP = [char]41
    $cLT = [char]60
    $cGT = [char]62
    $cNL = [char]10
    $cCR = [char]13
    $cEq = [char]61
    $cAt = [char]64
    $cSemi = [char]59
    $cHash = [char]35
    $cTab = [char]9
    $cSpace = [char]32
    $cDash = [char]45
    $cPipe = [char]124
    $cAmp = [char]38
    $stack = New-Object System.Collections.ArrayList
    [void]$stack.Add(@{ Kind = 'code'; EndQuote = [char]0; Escape = [char]0 })
    $tokens = New-Object System.Collections.ArrayList
    $tok = New-Object System.Text.StringBuilder
    $sshMask = $false
    $pendingEnvName = $false
    $bypass = $false
    $heredocs = New-Object System.Collections.ArrayList
    $shells = @('sh', 'bash', 'zsh', 'dash', 'pwsh', 'powershell', 'cmd')
    $wrappers = @('command', 'exec', 'env', 'time', 'nohup', 'sudo', 'call')

    $i = 0
    while ($i -lt $n) {
        $c = $chars[$i]
        $frame = $stack[$stack.Count - 1]
        $kind = [string]$frame.Kind

        if ($kind -eq 'sq' -or $kind -eq 'pssq') {
            if ($c -eq $cNL -or $c -eq $cCR) { $i++; continue }
            $masked[$i] = $M
            if ($c -eq $cSQ) {
                if ($kind -eq 'pssq' -and ($i + 1) -lt $n -and $chars[$i + 1] -eq $cSQ) { $masked[$i + 1] = $M; $i += 2; continue }
                $stack.RemoveAt($stack.Count - 1); $i++; continue
            }
            $i++; continue
        }

        if ($kind -eq 'dq' -or $kind -eq 'psdq') {
            if ($c -eq $cNL -or $c -eq $cCR) { $i++; continue }
            $esc = if ($kind -eq 'dq') { $cBS } else { $cBT }
            if ($c -eq $esc -and ($i + 1) -lt $n) {
                $masked[$i] = $M
                if ($chars[$i + 1] -ne $cNL -and $chars[$i + 1] -ne $cCR) { $masked[$i + 1] = $M }
                $i += 2; continue
            }
            if ($kind -eq 'dq' -and $c -eq $cBT) { [void]$stack.Add(@{ Kind = 'bt'; EndQuote = [char]0; Escape = [char]0 }); $i++; continue }
            if ($c -eq $cDollar -and ($i + 1) -lt $n -and $chars[$i + 1] -eq $cLP) { [void]$stack.Add(@{ Kind = 'sub'; EndQuote = [char]0; Escape = [char]0 }); $i += 2; continue }
            if ($c -eq $cDQ) { $masked[$i] = $M; $stack.RemoveAt($stack.Count - 1); $i++; continue }
            $masked[$i] = $M; $i++; continue
        }

        if ($kind -eq 'code' -and $frame.EndQuote -ne [char]0) {
            if ($c -eq $frame.EndQuote) { $masked[$i] = $cSemi; $stack.RemoveAt($stack.Count - 1); $i++; continue }
            if ($frame.Escape -ne [char]0 -and $c -eq $frame.Escape -and ($i + 1) -lt $n) { $i += 2; continue }
        }
        if ($kind -eq 'bt') {
            if ($c -eq $cBT) { $stack.RemoveAt($stack.Count - 1); $i++; continue }
            if ($c -eq $cBS -and ($i + 1) -lt $n) { $i += 2; continue }
        }
        if ($kind -eq 'sub' -and $c -eq $cRP) { $stack.RemoveAt($stack.Count - 1); $i++; continue }

        if ($isPs -and $c -eq $cAt -and ($i + 1) -lt $n -and ($chars[$i + 1] -eq $cSQ -or $chars[$i + 1] -eq $cDQ)) {
            $q = $chars[$i + 1]
            $j = $i + 2
            $okLine = $true
            while ($j -lt $n -and $chars[$j] -ne $cNL) {
                if ($chars[$j] -ne $cSpace -and $chars[$j] -ne $cTab -and $chars[$j] -ne $cCR) { $okLine = $false; break }
                $j++
            }
            if ($okLine -and $j -lt $n) {
                $k = $j + 1
                $endPos = -1
                while ($k -le $n) {
                    $ls = $k; $le = $k
                    while ($le -lt $n -and $chars[$le] -ne $cNL) { $le++ }
                    $trim = $le - $ls
                    if ($trim -gt 0 -and $chars[$ls + $trim - 1] -eq $cCR) { $trim-- }
                    if ($trim -eq 2 -and $chars[$ls] -eq $q -and $chars[$ls + 1] -eq $cAt) { $endPos = $le; break }
                    if ($le -ge $n) { break }
                    $k = $le + 1
                }
                if ($endPos -ge 0) {
                    for ($p = $i; $p -lt $endPos; $p++) { if ($chars[$p] -ne $cNL -and $chars[$p] -ne $cCR) { $masked[$p] = $M } }
                    $i = if ($endPos -lt $n) { $endPos + 1 } else { $n }
                    continue
                }
            }
        }

        if (-not $isPs -and $c -eq $cLT -and ($i + 1) -lt $n -and $chars[$i + 1] -eq $cLT -and -not (($i + 2) -lt $n -and $chars[$i + 2] -eq $cLT)) {
            $j = $i + 2
            $strip = $false
            if ($j -lt $n -and $chars[$j] -eq $cDash) { $strip = $true; $j++ }
            while ($j -lt $n -and ($chars[$j] -eq $cSpace -or $chars[$j] -eq $cTab)) { $j++ }
            $delim = ''
            if ($j -lt $n -and ($chars[$j] -eq $cSQ -or $chars[$j] -eq $cDQ)) {
                $q = $chars[$j]; $j++
                $ds = $j
                while ($j -lt $n -and $chars[$j] -ne $q) { $j++ }
                $delim = $Command.Substring($ds, $j - $ds)
                if ($j -lt $n) { $j++ }
            } else {
                $ds = $j
                while ($j -lt $n -and $chars[$j] -ne $cSpace -and $chars[$j] -ne $cTab -and $chars[$j] -ne $cNL -and $chars[$j] -ne $cCR -and $chars[$j] -ne $cSemi -and $chars[$j] -ne $cPipe -and $chars[$j] -ne $cAmp -and $chars[$j] -ne $cLT -and $chars[$j] -ne $cGT -and $chars[$j] -ne $cLP -and $chars[$j] -ne $cRP) { $j++ }
                $delim = $Command.Substring($ds, $j - $ds)
            }
            if ($delim.Length -gt 0) {
                [void]$heredocs.Add(@{ Delim = $delim; Strip = $strip })
                $i = $j
                continue
            }
        }

        if ($c -eq $cSQ -or $c -eq $cDQ) {
            if ($tok.Length -gt 0) {
                $t = $tok.ToString()
                [void]$tok.Clear()
                [void]$tokens.Add($t)
                if ($t -match '(?i)^\$env:YANG_MH_BYPASS$') { $pendingEnvName = $true }
                if ($tokens.Count -eq 1) {
                    $prog = [System.IO.Path]::GetFileName($t.Replace('\', '/')).ToLowerInvariant() -replace '\.(exe|cmd|bat)$', ''
                    if (@('ssh', 'scp', 'sftp') -contains $prog) { $sshMask = $true }
                }
            }
            $payload = $false
            if (-not $sshMask -and $tokens.Count -ge 2) {
                $last = ([string]$tokens[$tokens.Count - 1]).ToLowerInvariant()
                if ($last -match '^(-[a-z]*c|-command|/[ck])$') {
                    for ($pi = 0; $pi -lt ($tokens.Count - 1); $pi++) {
                        $tt = ([string]$tokens[$pi]).Trim()
                        if ($tt -match '^[A-Za-z_][A-Za-z0-9_]*=') { continue }
                        $prog = [System.IO.Path]::GetFileName($tt.Replace('\', '/')).ToLowerInvariant() -replace '\.(exe|cmd|bat)$', ''
                        if ($wrappers -contains $prog) { continue }
                        if ($shells -contains $prog) { $payload = $true }
                        break
                    }
                }
            }
            if ($payload) {
                $esc = if ($isPs) { $cBT } else { $cBS }
                [void]$stack.Add(@{ Kind = 'code'; EndQuote = $c; Escape = $esc })
                $masked[$i] = $cSemi
            } else {
                $kindQ = if ($isPs) { if ($c -eq $cSQ) { 'pssq' } else { 'psdq' } } else { if ($c -eq $cSQ) { 'sq' } else { 'dq' } }
                [void]$stack.Add(@{ Kind = $kindQ; EndQuote = [char]0; Escape = [char]0 })
                $masked[$i] = $M
            }
            $tokens.Clear()
            $pendingEnvName = $false
            $i++
            continue
        }

        if ($c -eq $cHash) {
            $isBoundary = ($i -eq 0)
            if (-not $isBoundary) {
                $pv = $chars[$i - 1]
                $isBoundary = ($pv -eq $cSpace -or $pv -eq $cTab -or $pv -eq $cNL -or $pv -eq $cCR -or $pv -eq $cSemi -or $pv -eq $cPipe -or $pv -eq $cAmp -or $pv -eq $cLP)
            }
            if ($isBoundary) {
                $j = $i
                while ($j -lt $n -and $chars[$j] -ne $cNL) { if ($chars[$j] -ne $cCR) { $masked[$j] = $M }; $j++ }
                $i = $j
                continue
            }
        }

        if ($c -eq $cSemi -or $c -eq $cPipe -or $c -eq $cAmp -or $c -eq $cNL) {
            $tokens.Clear()
            $pendingEnvName = $false
            $sshMask = $false
            $i++
            if ($c -eq $cNL -and $heredocs.Count -gt 0) {
                foreach ($hd in $heredocs) {
                    while ($i -lt $n) {
                        $ls = $i; $le = $i
                        while ($le -lt $n -and $chars[$le] -ne $cNL) { $le++ }
                        $txt = $Command.Substring($ls, $le - $ls)
                        if ($txt.EndsWith("`r")) { $txt = $txt.Substring(0, $txt.Length - 1) }
                        $cmp = if ($hd.Strip) { $txt.TrimStart([char]9) } else { $txt }
                        for ($p = $ls; $p -lt $le; $p++) { $masked[$p] = $M }
                        $done = ($cmp -ceq [string]$hd.Delim)
                        if ($le -lt $n) { $i = $le + 1 } else { $i = $n }
                        if ($done) { break }
                    }
                }
                $heredocs.Clear()
            }
            continue
        }

        if ($sshMask) { $masked[$i] = $M; $i++; continue }

        if ($c -eq $cSpace -or $c -eq $cTab -or $c -eq $cCR) {
            if ($tok.Length -gt 0) {
                $t = $tok.ToString()
                [void]$tok.Clear()
                [void]$tokens.Add($t)
                if ($t -match '(?i)^\$env:YANG_MH_BYPASS$') { $pendingEnvName = $true }
                if ($tokens.Count -eq 1) {
                    $prog = [System.IO.Path]::GetFileName($t.Replace('\', '/')).ToLowerInvariant() -replace '\.(exe|cmd|bat)$', ''
                    if (@('ssh', 'scp', 'sftp') -contains $prog) { $sshMask = $true }
                }
            }
            $i++
            continue
        }

        if ($c -eq $cEq) {
            $name = $tok.ToString().Trim()
            $hit = $false
            if ($name.Length -gt 0) {
                if ($name -match '(?i)^(?:\$env:)?YANG_MH_BYPASS$') { $hit = $true }
            } elseif ($pendingEnvName) {
                $hit = $true
            }
            if ($hit) {
                $pendingEnvName = $false
                if (Test-MhHookBypassValue -Chars $chars -Index ($i + 1)) { $bypass = $true }
            }
            [void]$tok.Append($c)
            $i++
            continue
        }

        if ($c -eq $cLT -or $c -eq $cGT) {
            [void]$tok.Clear()
            $tokens.Clear()
            $i++
            continue
        }

        [void]$tok.Append($c)
        $i++
    }

    return @{ Masked = (-join $masked); Bypass = $bypass }
}

function Test-HeavyCommandText {
    param([string]$Command, [string]$ToolName = 'Bash')
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    $cmd = $Command.Trim()
    if ($cmd -match '(?i)multi_host') { return $false }
    if ($cmd -match '(?i)(?:^|\s)--(?:version|help)(?:\s|$)') { return $false }
    $scan = Get-MhHookCommandScan -Command $cmd -ToolName $ToolName
    if ($scan.Bypass) { return $false }
    return ($scan.Masked -match (Get-HeavyCommandPattern))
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
        if (-not (Test-HeavyCommandText -Command $command -ToolName $toolName)) { exit 0 }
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
