# Shared helpers for Windows PowerShell 5.1+ scripts (no external dependencies).
# Dot-source from a script: . (Join-Path $PSScriptRoot 'lib\yang_common.ps1')

$script:YangUtf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Initialize-YangIo {
    try { [Console]::InputEncoding = $script:YangUtf8NoBom } catch { }
    try { [Console]::OutputEncoding = $script:YangUtf8NoBom } catch { }
    $global:OutputEncoding = $script:YangUtf8NoBom
}

function Read-YangTextFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ($text.Length -gt 0 -and [int]$text[0] -eq 0xFEFF) {
        $text = $text.Substring(1)
    }
    return $text
}

function Read-YangStdin {
    Initialize-YangIo
    return [Console]::In.ReadToEnd()
}

function Read-YangJson {
    param([Parameter(Mandatory = $true)][string]$Text)
    return ($Text | ConvertFrom-Json -ErrorAction Stop)
}

function Write-YangStdout {
    param([AllowNull()][string]$Text = '')
    [Console]::Out.WriteLine($Text)
}

function Write-YangStderr {
    param([AllowNull()][string]$Text = '')
    [Console]::Error.WriteLine($Text)
}

function ConvertTo-YangJsonString {
    param([AllowNull()][string]$Value = '')
    if ($null -eq $Value) { $Value = '' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $Value.ToCharArray()) {
        $code = [int]$ch
        if ($ch -eq '"') { [void]$sb.Append('\"') }
        elseif ($ch -eq '\') { [void]$sb.Append('\\') }
        elseif ($code -eq 8) { [void]$sb.Append('\b') }
        elseif ($code -eq 9) { [void]$sb.Append('\t') }
        elseif ($code -eq 10) { [void]$sb.Append('\n') }
        elseif ($code -eq 12) { [void]$sb.Append('\f') }
        elseif ($code -eq 13) { [void]$sb.Append('\r') }
        elseif ($code -lt 32) { [void]$sb.Append(('\u{0:x4}' -f $code)) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Get-YangObjectProperties {
    param([AllowNull()]$Value)
    $list = New-Object System.Collections.ArrayList
    if ($null -eq $Value) { return @() }
    if ($Value -is [System.Collections.IDictionary]) {
        foreach ($key in $Value.Keys) {
            [void]$list.Add([pscustomobject]@{ Name = [string]$key; Value = $Value[$key] })
        }
        return $list.ToArray()
    }
    foreach ($prop in $Value.PSObject.Properties) {
        [void]$list.Add([pscustomobject]@{ Name = $prop.Name; Value = $prop.Value })
    }
    return $list.ToArray()
}

function Test-YangNumber {
    param([AllowNull()]$Value)
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [single] -or $Value -is [decimal] -or $Value -is [int16] -or $Value -is [byte])
}

function ConvertTo-YangNumberText {
    param([AllowNull()]$Value)
    if ($Value -is [double] -or $Value -is [single]) {
        $s = [double]$Value
        if ([double]::IsNaN($s) -or [double]::IsInfinity($s)) { return 'null' }
        $text = $s.ToString('R', [System.Globalization.CultureInfo]::InvariantCulture)
        if ($text -notmatch '[\.eE]') { $text += '.0' }
        return $text
    }
    return [System.Convert]::ToString($Value, [System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-YangJson {
    param(
        [AllowNull()]$Value,
        [string]$Mode = 'spaced',
        [int]$Level = 0
    )
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [string]) { return (ConvertTo-YangJsonString $Value) }
    if (Test-YangNumber $Value) { return (ConvertTo-YangNumberText $Value) }

    $indentUnit = '  '
    if ($Value -is [System.Collections.IDictionary] -or $Value -is [System.Management.Automation.PSCustomObject]) {
        $props = @(Get-YangObjectProperties $Value)
        if ($props.Count -eq 0) { return '{}' }
        if ($Mode -eq 'pretty') {
            $ind = $indentUnit * ($Level + 1)
            $ind0 = $indentUnit * $Level
            $sb = New-Object System.Text.StringBuilder
            [void]$sb.Append("{`n")
            for ($i = 0; $i -lt $props.Count; $i++) {
                $p = $props[$i]
                [void]$sb.Append($ind)
                [void]$sb.Append((ConvertTo-YangJsonString $p.Name))
                [void]$sb.Append(': ')
                [void]$sb.Append((ConvertTo-YangJson $p.Value 'pretty' ($Level + 1)))
                if ($i -lt $props.Count - 1) { [void]$sb.Append(',') }
                [void]$sb.Append("`n")
            }
            [void]$sb.Append($ind0)
            [void]$sb.Append('}')
            return $sb.ToString()
        }
        $sep = if ($Mode -eq 'compact') { ',' } else { ', ' }
        $colon = if ($Mode -eq 'compact') { ':' } else { ': ' }
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append('{')
        for ($i = 0; $i -lt $props.Count; $i++) {
            if ($i -gt 0) { [void]$sb.Append($sep) }
            $p = $props[$i]
            [void]$sb.Append((ConvertTo-YangJsonString $p.Name))
            [void]$sb.Append($colon)
            [void]$sb.Append((ConvertTo-YangJson $p.Value $Mode $Level))
        }
        [void]$sb.Append('}')
        return $sb.ToString()
    }

    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @()
        foreach ($item in $Value) { $items += ,$item }
        if ($items.Count -eq 0) { return '[]' }
        if ($Mode -eq 'pretty') {
            $ind = $indentUnit * ($Level + 1)
            $ind0 = $indentUnit * $Level
            $sb = New-Object System.Text.StringBuilder
            [void]$sb.Append("[`n")
            for ($i = 0; $i -lt $items.Count; $i++) {
                [void]$sb.Append($ind)
                [void]$sb.Append((ConvertTo-YangJson $items[$i] 'pretty' ($Level + 1)))
                if ($i -lt $items.Count - 1) { [void]$sb.Append(',') }
                [void]$sb.Append("`n")
            }
            [void]$sb.Append($ind0)
            [void]$sb.Append(']')
            return $sb.ToString()
        }
        $sep = if ($Mode -eq 'compact') { ',' } else { ', ' }
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append('[')
        for ($i = 0; $i -lt $items.Count; $i++) {
            if ($i -gt 0) { [void]$sb.Append($sep) }
            [void]$sb.Append((ConvertTo-YangJson $items[$i] $Mode $Level))
        }
        [void]$sb.Append(']')
        return $sb.ToString()
    }

    return (ConvertTo-YangJsonString ([string]$Value))
}

function Get-YangSha256Hex {
    param([AllowNull()][string]$Text = '')
    if ($null -eq $Text) { $Text = '' }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $script:YangUtf8NoBom.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Write-YangTextFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [AllowNull()][string]$Content = ''
    )
    $full = [System.IO.Path]::GetFullPath($Path)
    $dir = [System.IO.Path]::GetDirectoryName($full)
    if ($dir -and -not [System.IO.Directory]::Exists($dir)) {
        [void][System.IO.Directory]::CreateDirectory($dir)
    }
    [System.IO.File]::WriteAllText($full, $Content, $script:YangUtf8NoBom)
}

function Write-YangTextFileAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [AllowNull()][string]$Content = ''
    )
    $full = [System.IO.Path]::GetFullPath($Path)
    $dir = [System.IO.Path]::GetDirectoryName($full)
    if ($dir -and -not [System.IO.Directory]::Exists($dir)) {
        [void][System.IO.Directory]::CreateDirectory($dir)
    }
    $tmp = [System.IO.Path]::Combine($dir, '.tmp-' + [System.Guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($tmp, $Content, $script:YangUtf8NoBom)
        if ([System.IO.File]::Exists($full)) { [System.IO.File]::Replace($tmp, $full, $null) }
        else { [System.IO.File]::Move($tmp, $full) }
    } catch {
        if ([System.IO.File]::Exists($tmp)) { try { [System.IO.File]::Delete($tmp) } catch { } }
        throw
    }
}

function Get-YangSha256File {
    param([Parameter(Mandatory = $true)][string]$Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $hash = $sha.ComputeHash($stream)
            return ([System.BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
        } finally { $stream.Dispose() }
    } finally { $sha.Dispose() }
}

function Get-YangEnv {
    param([string]$Name, [string]$Default = '')
    $v = [Environment]::GetEnvironmentVariable($Name)
    if ($null -eq $v -or $v -eq '') { return $Default }
    return $v
}
