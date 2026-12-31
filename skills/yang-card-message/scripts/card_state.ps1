# Windows PowerShell 5.1+ private delivery ledger for yang-card-message.
# No Python/Perl/Node runtime dependency. Local bookkeeping only: never calls Feishu.

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\yang_common.ps1')
Initialize-YangIo

function Write-CsError {
    param([string]$Message)
    [Console]::Error.WriteLine('card_state: ' + $Message)
}

function Test-CsKind {
    param([string]$Value)
    return (@('confirm', 'reply', 'progress', 'ack') -contains $Value)
}

function Test-CsTargetType {
    param([string]$Value)
    return (@('user', 'group') -contains $Value)
}

function Test-CsHex64 {
    param([string]$Value)
    return ($Value -cmatch '^[0-9a-f]{64}$')
}

function Test-CsKey {
    param([string]$Value)
    return ($Value -cmatch '^[A-Za-z0-9._:-]{1,50}$')
}

function ConvertTo-CsField {
    param([AllowNull()][string]$Value)
    if ($null -eq $Value) { return '' }
    return ($Value -replace "[\t\r\n]", ' ')
}

function Get-CsStateFile {
    $homeDir = $env:YANG_CARD_MESSAGE_HOME
    if ([string]::IsNullOrEmpty($homeDir)) {
        $base = $env:LOCALAPPDATA
        if ([string]::IsNullOrEmpty($base)) { $base = Join-Path $env:USERPROFILE 'AppData\Local' }
        $homeDir = Join-Path $base 'yang-skill\card-message'
    }
    return (Join-Path $homeDir 'state.tsv')
}

function Read-CsRows {
    param([string]$StateFile)
    if (-not [System.IO.File]::Exists($StateFile)) { return @() }
    return [System.IO.File]::ReadAllLines($StateFile, [System.Text.Encoding]::UTF8)
}

function Get-CsField {
    param([string[]]$Fields, [int]$Index)
    if ($Index -lt $Fields.Count) { return [string]$Fields[$Index] }
    return ''
}

function Invoke-CsCli {
    param([string[]]$ArgList)
    if ($ArgList.Count -eq 0) {
        Write-YangStdout 'usage: card_state {key|check-duplicate|record|targets} [options]'
        return 0
    }
    $cmd = [string]$ArgList[0]
    if ($cmd -ceq '-h' -or $cmd -ceq '--help') {
        Write-YangStdout 'usage: card_state {key|check-duplicate|record|targets} [options]'
        return 0
    }
    if (@('key', 'check-duplicate', 'record', 'targets') -notcontains $cmd) {
        Write-CsError ('未知命令: ' + $cmd)
        return 2
    }

    $opts = @{}
    $i = 1
    while ($i -lt $ArgList.Count) {
        $a = [string]$ArgList[$i]
        if ($a.StartsWith('--') -and $a.Contains('=')) {
            $eq = $a.IndexOf('=')
            $name = $a.Substring(2, $eq - 2)
            $val = $a.Substring($eq + 1)
            $opts[$name] = $val
            $i += 1
            continue
        }
        if ($a.StartsWith('--')) {
            if (($i + 1) -ge $ArgList.Count) { Write-CsError ($a + ' 缺少参数值'); return 2 }
            $opts[$a.Substring(2)] = [string]$ArgList[$i + 1]
            $i += 2
            continue
        }
        if ($a -ceq '-h' -or $a -ceq '--help') {
            Write-YangStdout 'usage: card_state {key|check-duplicate|record|targets} [options]'
            return 0
        }
        Write-CsError ('未知参数: ' + $a)
        return 2
    }
    $allowed = @('key', 'kind', 'content-hash', 'target-type', 'target-id', 'target-label', 'status', 'message-id', 'chat-id', 'limit')
    foreach ($k in @($opts.Keys)) {
        if ($allowed -notcontains $k) { Write-CsError ('未知参数: --' + $k); return 2 }
    }
    function Get-Opt([string]$Name) {
        if ($opts.ContainsKey($Name)) { return [string]$opts[$Name] }
        return ''
    }
    $stateFile = Get-CsStateFile

    if ($cmd -ceq 'key') {
        $kind = Get-Opt 'kind'
        $hash = Get-Opt 'content-hash'
        $tt = Get-Opt 'target-type'
        $tid = Get-Opt 'target-id'
        if (-not (Test-CsKind $kind)) { Write-CsError 'kind 必须是 confirm、reply、progress 或 ack'; return 2 }
        if (-not (Test-CsHex64 $hash)) { Write-CsError 'content-hash 必须是 64 位小写十六进制'; return 2 }
        if (-not (Test-CsTargetType $tt)) { Write-CsError 'target-type 必须是 user 或 group'; return 2 }
        if ($tid.Length -eq 0) { Write-CsError 'target-id 不能为空'; return 2 }
        $material = "card-message`n" + $kind + "`n" + $hash + "`n" + $tt + "`n" + $tid
        $digest = Get-YangSha256Hex $material
        $key = 'cm-' + $digest.Substring(0, 20)
        Write-YangStdout ('{"ok": true, "key": "' + $key + '"}')
        return 0
    }

    if ($cmd -ceq 'check-duplicate') {
        $key = Get-Opt 'key'
        if (-not (Test-CsKey $key)) { Write-CsError '缺少或非法的 --key'; return 2 }
        $found = $false
        $row = New-Object 'string[]' 0
        foreach ($line in @(Read-CsRows -StateFile $stateFile)) {
            if ([string]::IsNullOrEmpty($line)) { continue }
            $f = @($line.Split([char]9))
            if ($f.Count -ge 2 -and [string]$f[1] -ceq $key) {
                $found = $true
                $row = $f
            }
        }
        $out = [ordered]@{}
        $out['ok'] = $true
        $out['exists'] = $found
        if ($found) {
            $out['key'] = Get-CsField $row 1
            $out['kind'] = Get-CsField $row 2
            $out['status'] = Get-CsField $row 3
            $out['target_type'] = Get-CsField $row 4
            $out['target_id'] = Get-CsField $row 5
            $out['target_label'] = Get-CsField $row 6
            $out['content_hash'] = Get-CsField $row 7
            $out['message_id'] = Get-CsField $row 8
            $out['chat_id'] = Get-CsField $row 9
            $out['updated_at'] = Get-CsField $row 0
        }
        Write-YangStdout ([string](ConvertTo-YangJson -Value $out -Mode 'spaced' -Level 0))
        return 0
    }

    if ($cmd -ceq 'record') {
        $key = Get-Opt 'key'
        $kind = Get-Opt 'kind'
        $status = Get-Opt 'status'
        $tt = Get-Opt 'target-type'
        $tid = Get-Opt 'target-id'
        $hash = Get-Opt 'content-hash'
        $mid = Get-Opt 'message-id'
        if (-not (Test-CsKey $key)) { Write-CsError '缺少或非法的 --key'; return 2 }
        if (-not (Test-CsKind $kind)) { Write-CsError 'kind 必须是 confirm、reply、progress 或 ack'; return 2 }
        if (@('pending', 'sent', 'failed', 'unknown') -notcontains $status) { Write-CsError 'status 必须是 pending、sent、failed 或 unknown'; return 2 }
        if (-not (Test-CsTargetType $tt)) { Write-CsError 'target-type 必须是 user 或 group'; return 2 }
        if ($tid.Length -eq 0) { Write-CsError 'target-id 不能为空'; return 2 }
        if (-not (Test-CsHex64 $hash)) { Write-CsError 'content-hash 必须是 64 位小写十六进制'; return 2 }
        if ($status -ceq 'sent' -and $mid.Length -eq 0) { Write-CsError 'status=sent 时必须提供 --message-id'; return 2 }
        $updated = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
        $line = (ConvertTo-CsField $updated) + "`t" + $key + "`t" + $kind + "`t" + $status + "`t" + $tt + "`t" +
            (ConvertTo-CsField $tid) + "`t" + (ConvertTo-CsField (Get-Opt 'target-label')) + "`t" + $hash + "`t" +
            (ConvertTo-CsField $mid) + "`t" + (ConvertTo-CsField (Get-Opt 'chat-id'))
        try {
            $dir = [System.IO.Path]::GetDirectoryName($stateFile)
            if ($dir -and -not [System.IO.Directory]::Exists($dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
            [System.IO.File]::AppendAllText($stateFile, $line + "`n", (New-Object System.Text.UTF8Encoding($false)))
        } catch {
            Write-CsError ('无法写入状态文件: ' + $_.Exception.Message)
            return 2
        }
        Write-YangStdout ('{"ok": true, "key": "' + $key + '", "status": "' + $status + '"}')
        return 0
    }

    if ($cmd -ceq 'targets') {
        $limitText = Get-Opt 'limit'
        if ($limitText.Length -eq 0) { $limitText = '8' }
        if ($limitText -notmatch '^[0-9]+$') { Write-CsError 'limit 必须是 1-50 的整数'; return 2 }
        $limit = [int]$limitText
        if ($limit -lt 1 -or $limit -gt 50) { Write-CsError 'limit 必须是 1-50 的整数'; return 2 }
        $lines = @(Read-CsRows -StateFile $stateFile)
        $seen = @{}
        $targets = New-Object System.Collections.ArrayList
        for ($idx = $lines.Count - 1; $idx -ge 0; $idx--) {
            $line = [string]$lines[$idx]
            if ([string]::IsNullOrEmpty($line)) { continue }
            $f = @($line.Split([char]9))
            if ($f.Count -lt 6) { continue }
            $tt = [string]$f[4]
            $tid = [string]$f[5]
            $k = $tt + "`t" + $tid
            if ($seen.ContainsKey($k)) { continue }
            $seen[$k] = $true
            $entry = [ordered]@{
                target_type = $tt
                target_id = $tid
                target_label = Get-CsField $f 6
                last_status = [string]$f[3]
                last_at = [string]$f[0]
            }
            [void]$targets.Add($entry)
            if ($targets.Count -ge $limit) { break }
        }
        $out = [ordered]@{ ok = $true; targets = $targets }
        Write-YangStdout ([string](ConvertTo-YangJson -Value $out -Mode 'spaced' -Level 0))
        return 0
    }
    return 2
}

$code = Invoke-CsCli -ArgList ([string[]]$args)
exit $code
