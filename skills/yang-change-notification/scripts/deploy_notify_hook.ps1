# Claude Code PostToolUse hook: remind after a deploy command succeeds.
# Windows PowerShell 5.1+ port of deploy_notify_hook.py (no Python runtime dependency).
# Always exits 0 and stays silent unless a reminder is due.

$ErrorActionPreference = 'Stop'

function Get-JsonField {
    param($Object, [string]$Name)

    if ($null -eq $Object) { return $null }
    foreach ($prop in @(Get-YangObjectProperties $Object)) {
        if ([string]::Equals([string]$prop.Name, $Name, [System.StringComparison]::Ordinal)) {
            return $prop.Value
        }
    }
    return $null
}

function Test-JsonObject {
    param($Value)

    return ($null -ne $Value -and $Value -is [System.Management.Automation.PSCustomObject])
}

function Test-YangPyWhitespaceChar {
    param([char]$Ch)

    $code = [int]$Ch
    if ($code -ge 9 -and $code -le 13) { return $true }
    if ($code -ge 28 -and $code -le 32) { return $true }
    if ($code -eq 0x85 -or $code -eq 0xA0 -or $code -eq 0x1680) { return $true }
    if ($code -ge 0x2000 -and $code -le 0x200A) { return $true }
    if ($code -eq 0x2028 -or $code -eq 0x2029 -or $code -eq 0x202F -or
        $code -eq 0x205F -or $code -eq 0x3000) { return $true }
    return $false
}

function Trim-YangPyWhitespace {
    param([string]$Text)

    if ($null -eq $Text -or $Text.Length -eq 0) { return '' }
    $start = 0
    $end = $Text.Length - 1
    while ($start -le $end -and (Test-YangPyWhitespaceChar $Text[$start])) { $start++ }
    while ($end -ge $start -and (Test-YangPyWhitespaceChar $Text[$end])) { $end-- }
    if ($start -gt $end) { return '' }
    return $Text.Substring($start, $end - $start + 1)
}

function Test-YangPyBlank {
    param([string]$Text)

    if ($null -eq $Text) { return $true }
    return ((Trim-YangPyWhitespace $Text).Length -eq 0)
}

function Get-FirstCommand {
    param([string]$Segment)

    $n = $Segment.Length
    $i = 0
    while ($i -lt $n) {
        while ($i -lt $n -and (Test-YangPyWhitespaceChar $Segment[$i])) { $i++ }
        if ($i -ge $n) { return '' }
        $start = $i
        while ($i -lt $n -and -not (Test-YangPyWhitespaceChar $Segment[$i])) { $i++ }
        $token = $Segment.Substring($start, $i - $start)
        if ($token -ceq '&' -or $token -ceq '.') { continue }
        $token = $token.Trim([char[]]@([char]34, [char]39))
        return $token.ToLowerInvariant()
    }
    return ''
}

function Find-DeployCommand {
    param([string]$Command)

    $segments = [regex]::Split($Command, $script:SplitPattern)
    foreach ($rawSegment in $segments) {
        $segment = Trim-YangPyWhitespace $rawSegment
        if ($segment.Length -eq 0) { continue }
        $first = Get-FirstCommand $segment
        if ($script:ReadOnlyCommands.Contains($first)) { continue }
        if ([regex]::IsMatch($segment, $script:DryRunPattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
            continue
        }
        $match = [regex]::Match($segment, $script:DeployPattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($match.Success) {
            return $match.Groups[1].Value
        }
    }
    return ''
}

function Test-FailureMarker {
    param([string]$Text)

    $lines = [regex]::Split($Text, '\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]')
    foreach ($line in $lines) {
        if ([regex]::IsMatch($line, $script:GoodLinePattern)) { continue }
        foreach ($pattern in $script:FailurePatterns) {
            if ([regex]::IsMatch($line, $pattern)) { return $true }
        }
    }
    return $false
}

function Test-ExitCodeFailed {
    param($ExitCode)

    if ($null -eq $ExitCode) { return $false }
    if ($ExitCode -is [bool]) { return [bool]$ExitCode }
    if ($ExitCode -is [int] -or $ExitCode -is [long] -or $ExitCode -is [int16] -or
        $ExitCode -is [byte] -or $ExitCode -is [sbyte] -or $ExitCode -is [uint16] -or
        $ExitCode -is [uint32] -or $ExitCode -is [uint64]) {
        return ($ExitCode -ne 0)
    }
    if ($ExitCode -is [decimal]) {
        $text = $ExitCode.ToString([System.Globalization.CultureInfo]::InvariantCulture)
        if ($text -notmatch '[\.eE]') { return ($ExitCode -ne 0) }
    }
    return $false
}

function Test-ResponseFailed {
    param($Response)

    $text = $null
    if (Test-JsonObject $Response) {
        $interrupted = Get-JsonField $Response 'interrupted'
        if ($interrupted -is [bool] -and $interrupted) { return $true }
        if (Test-ExitCodeFailed (Get-JsonField $Response 'exit_code')) { return $true }
        $errorValue = Get-JsonField $Response 'error'
        if ($errorValue -is [string] -and -not (Test-YangPyBlank $errorValue)) { return $true }
        $chunks = @()
        foreach ($key in @('stdout', 'stderr', 'output', 'content')) {
            $value = Get-JsonField $Response $key
            if ($value -is [string]) { $chunks += $value }
        }
        $text = [string]::Join("`n", [string[]]$chunks)
    } elseif ($Response -is [string]) {
        $text = $Response
    } else {
        return $false
    }
    if (Test-YangPyBlank $text) { return $false }
    return (Test-FailureMarker $text)
}

function Get-YangUserHome {
    if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
        $userProfile = Get-YangEnv 'USERPROFILE'
        if ($userProfile) { return $userProfile }
        $homeDrive = Get-YangEnv 'HOMEDRIVE'
        $homePath = Get-YangEnv 'HOMEPATH'
        if ($homeDrive -and $homePath) { return ($homeDrive + $homePath) }
    }
    $homeEnv = Get-YangEnv 'HOME'
    if ($homeEnv) { return $homeEnv }
    return [System.Environment]::GetFolderPath('UserProfile')
}

function Expand-YangTilde {
    param([string]$Path)

    if ([string]::IsNullOrEmpty($Path)) { return $Path }
    if ($Path -eq '~') { return (Get-YangUserHome) }
    if ($Path.StartsWith('~/') -or $Path.StartsWith('~\')) {
        $rest = $Path.Substring(2)
        $homeDir = Get-YangUserHome
        if ($rest.Length -eq 0) { return $homeDir }
        return [System.IO.Path]::Combine($homeDir, $rest)
    }
    return $Path
}

function Resolve-MarkerDirectory {
    $override = Get-YangEnv 'YANG_CHANGE_NOTIFICATION_HOOK_STATE'
    if ($override) { return (Expand-YangTilde $override) }
    $pluginData = Get-YangEnv 'CLAUDE_PLUGIN_DATA'
    if ($pluginData) { return [System.IO.Path]::Combine($pluginData, 'change-notification-hooks') }
    $stateHome = Get-YangEnv 'YANG_CHANGE_NOTIFICATION_HOME'
    if ($stateHome) { return [System.IO.Path]::Combine((Expand-YangTilde $stateHome), 'hook-reminders') }
    $isWindows = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    if ($isWindows) {
        $localAppData = Get-YangEnv 'LOCALAPPDATA'
        if ($localAppData) { $root = $localAppData }
        else { $root = [System.IO.Path]::Combine((Get-YangUserHome), 'AppData', 'Local') }
        return [System.IO.Path]::Combine($root, 'yang-skill', 'change-notification', 'hook-reminders')
    }
    $xdg = Get-YangEnv 'XDG_STATE_HOME'
    if ($xdg) { $root = Expand-YangTilde $xdg }
    else { $root = [System.IO.Path]::Combine((Get-YangUserHome), '.local', 'state') }
    return [System.IO.Path]::Combine($root, 'yang-skill', 'change-notification', 'hook-reminders')
}

function Test-MarkOnce {
    param([string]$SessionId, [string]$PromptId, [string]$ToolUseId)

    if ($PromptId) {
        $prefix = if ($SessionId) { $SessionId } else { 'nosession' }
        $identity = $prefix + '|' + $PromptId
    } elseif ($SessionId) {
        $identity = $SessionId + '|no-prompt'
    } elseif ($ToolUseId) {
        $identity = 'nosession|' + $ToolUseId
    } else {
        return $true
    }
    try {
        $digest = (Get-YangSha256Hex -Text $identity).Substring(0, 16)
        $directory = Resolve-MarkerDirectory
        [void][System.IO.Directory]::CreateDirectory($directory)
        $epoch = [DateTime]::new(1970, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
        $nowDouble = ([DateTime]::UtcNow - $epoch).TotalSeconds
        try {
            foreach ($file in [System.IO.Directory]::GetFiles($directory)) {
                try {
                    $mtime = ([System.IO.File]::GetLastWriteTimeUtc($file) - $epoch).TotalSeconds
                    if ($nowDouble - $mtime -gt 604800) {
                        [System.IO.File]::Delete($file)
                    }
                } catch { }
            }
        } catch { }
        $marker = [System.IO.Path]::Combine($directory, $digest + '.reminded')
        if ([System.IO.File]::Exists($marker) -or [System.IO.Directory]::Exists($marker)) {
            return $false
        }
        $stamp = [string][long][Math]::Floor($nowDouble)
        Write-YangTextFile -Path $marker -Content $stamp
    } catch {
        return $true
    }
    return $true
}

function ConvertTo-AsciiJsonText {
    param([string]$Text)

    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int]$ch
        if ($code -gt 126) {
            [void]$sb.Append(('\u{0:x4}' -f $code))
        } else {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString()
}

function Convert-HookJsonArraysToObjects {
    param([string]$Text)

    # ConvertFrom-Json in Windows PowerShell 5.1 collapses single-element arrays
    # to scalars; wrap every JSON array in an object so array/scalar types stay distinct.
    $sb = New-Object System.Text.StringBuilder
    $inString = $false
    $escaped = $false
    foreach ($ch in $Text.ToCharArray()) {
        if ($inString) {
            [void]$sb.Append($ch)
            if ($escaped) { $escaped = $false }
            elseif ($ch -eq [char]92) { $escaped = $true }
            elseif ($ch -eq [char]34) { $inString = $false }
        } else {
            if ($ch -eq [char]34) {
                $inString = $true
                [void]$sb.Append($ch)
            } elseif ($ch -eq [char]91) {
                [void]$sb.Append('{"__yang_array__":[')
            } elseif ($ch -eq [char]93) {
                [void]$sb.Append(']}')
            } else {
                [void]$sb.Append($ch)
            }
        }
    }
    return $sb.ToString()
}

function Invoke-ProcessHookInput {
    param($Data)

    if (-not (Test-JsonObject $Data)) { return $null }
    $eventName = Get-JsonField $Data 'hook_event_name'
    if ($null -ne $eventName) {
        if (-not ($eventName -is [string]) -or ($eventName -cne 'PostToolUse')) { return $null }
    }
    $toolName = Get-JsonField $Data 'tool_name'
    if (-not ($toolName -is [string])) { return $null }
    if ($toolName -cne 'Bash' -and $toolName -cne 'PowerShell') { return $null }
    $toolInput = Get-JsonField $Data 'tool_input'
    if (-not (Test-JsonObject $toolInput)) { return $null }
    $runInBackground = Get-JsonField $toolInput 'run_in_background'
    if ($runInBackground -is [bool] -and $runInBackground) { return $null }
    $command = Get-JsonField $toolInput 'command'
    if (-not ($command -is [string])) { return $null }
    if (Test-YangPyBlank $command) { return $null }
    $scriptName = Find-DeployCommand $command
    if ([string]::IsNullOrEmpty($scriptName)) { return $null }
    if (Test-ResponseFailed (Get-JsonField $Data 'tool_response')) { return $null }

    $sessionValue = Get-JsonField $Data 'session_id'
    $sessionId = if ($sessionValue -is [string]) { $sessionValue } else { '' }
    $promptValue = Get-JsonField $Data 'prompt_id'
    $promptId = if ($promptValue -is [string]) { $promptValue } else { '' }
    $toolUseValue = Get-JsonField $Data 'tool_use_id'
    $toolUseId = if ($toolUseValue -is [string]) { $toolUseValue } else { '' }
    if (-not (Test-MarkOnce -SessionId $sessionId -PromptId $promptId -ToolUseId $toolUseId)) {
        return $null
    }

    $cwdValue = Get-JsonField $Data 'cwd'
    if ($cwdValue -is [string] -and $cwdValue.Length -gt 0) { $cwd = $cwdValue } else { $cwd = '未知' }
    $context = $script:ReminderTemplate.Replace('{script}', $scriptName).Replace('{cwd}', $cwd)
    return $context
}

function Initialize-HookConstants {
    $script:ReminderTemplate = '检测到部署脚本 {script} 执行成功（目录：{cwd}）。请使用 yang-change-notification 技能整理本次部署已完成的需求和已处理的问题：先生成 draft 预览，再用 AskUserQuestion 询问用户是否发送部署完成通知卡片以及发给谁（私聊或群聊；最近使用过的对象可优先列出）。用户未在本轮明确授权前，不要调用发送命令，也不要写需求表。'
    $script:SplitPattern = '&&|\|\||;|\r?\n'
    $script:DryRunPattern = '(?:^|\s)-whatif\b|(?:^|\s)--dry-run\b'
    $script:DeployPattern = '(?:^|[\s/\\"''&.(])(deploy[A-Za-z0-9._-]*\.(?:ps1|sh))(?=$|[\s\\"'';&|)])'
    $script:GoodLinePattern = '(?i)\b(?:0|no)\s+(?:errors?|failures?|failed)\b|无异常|无失败|没有失败'
    $script:FailurePatterns = @(
        '(?im)^\s*\[?(?:error|fatal|exception|panic|traceback)\]?\b',
        '(?i)\b(?:deploy(?:ment)?|build|release|rollback)\s+(?:failed|failure)\b',
        '(?i)\bfailed\s+to\b',
        '(?i)\brollback(?:ed|ing)?\b',
        '部署失败|发布失败|执行失败|启动失败|构建失败|上线失败|回滚'
    )
    $script:ReadOnlyCommands = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($name in @(
        'cat', 'type', 'get-content', 'gc', 'grep', 'egrep', 'fgrep', 'rg',
        'select-string', 'sls', 'head', 'tail', 'less', 'more', 'sed', 'awk',
        'echo', 'write-output', 'write-host', 'printf', 'print', 'ls', 'dir',
        'get-childitem', 'gci', 'test-path', 'where', 'where.exe', 'which',
        'get-command', 'gcm', 'git', 'copy', 'cp', 'copy-item', 'move', 'mv',
        'move-item', 'diff', 'compare-object', 'findstr', 'file', 'stat',
        'get-item', 'gi', 'resolve-path', 'rvpa', 'get-filehash', 'sha256sum',
        'md5sum'
    )) {
        [void]$script:ReadOnlyCommands.Add($name)
    }
}

try {
    . (Join-Path $PSScriptRoot 'lib\yang_common.ps1')
    Initialize-YangIo
    Initialize-HookConstants
    $raw = Read-YangStdin
    if ($null -eq $raw) { $raw = '' }
    $trimmedStart = $raw.TrimStart()
    if ($trimmedStart.Length -gt 0 -and -not $trimmedStart.StartsWith('[')) {
        $data = (Convert-HookJsonArraysToObjects $raw) | ConvertFrom-Json -ErrorAction Stop
        if ($null -ne $data) {
            $context = Invoke-ProcessHookInput $data
            if ($null -ne $context) {
                $output = [ordered]@{
                    hookSpecificOutput = [ordered]@{
                        hookEventName = 'PostToolUse'
                        additionalContext = $context
                    }
                }
                $json = ConvertTo-AsciiJsonText (ConvertTo-YangJson -Value $output)
                Write-YangStdout $json
            }
        }
    }
} catch {
}
exit 0
