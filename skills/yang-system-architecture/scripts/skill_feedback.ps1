# Windows PowerShell 5.1+ port of skill_feedback.py (no Python runtime dependency).
# Local data lives under ~/.yang-skill/feedback or YANG_SKILL_FEEDBACK_HOME.

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\yang_common.ps1')
Initialize-YangIo

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)

$script:DefaultRepo = 'ImYangJiaJun/yang-skill'
$script:DefaultMaxIssuesPerDay = 10
$script:GenericBasenames = @('src', 'app', 'repo', 'project', 'workspace', 'skills', 'tests')
$script:Categories = @('false_positive', 'false_negative', 'script_error', 'doc_conflict', 'legacy_mapping', 'template_gap', 'user_correction', 'other')
$script:Modes = @('audit', 'design', 'implement', 'verify', 'skip', 'other')
$script:Statuses = @('pending', 'submitted', 'duplicate')
$script:TargetProfileKeys = @('backend', 'db', 'frontend', 'package_manager', 'legacy')
$script:ReportJsonKeys = @('actual', 'category', 'evidence', 'expected', 'mode', 'summary', 'target_profile')
$script:Guidance = '自动提交未启用(auto_submit=false)；请运行 setup --enable-auto 授权，或稍后运行 flush 重试。'

$script:PathStop = '\r\n"''`<>|*,;()\[\]{}，。；：！？'

$script:RepoRegex = [regex]::new('\A[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*\z')
$script:TargetTokenRegex = [regex]::new('\A[A-Za-z0-9][A-Za-z0-9_.+-]{0,31}\z')
$script:EvidenceRegex = [regex]::new('\A(?<path>[^:]+?)(?::(?<start>\d+)(?:-(?<end>\d+))?)?\z')
$script:IssueUrlRegex = [regex]::new('https?://[^\s<>]+/issues/(\d+)')
$script:IssueSearchRegex = [regex]::new('/issues/(\d+)')

$script:UrlCredRegex = [regex]::new('(?i)\b([a-z][a-z0-9+.-]*://)([^\s/@]+)@')
$script:FeedbackMarkerRegex = [regex]::new('(?is)<!--\s*yang-skill-feedback-id\s*:.*?-->')
$script:FileUrlRegex = [regex]::new('(?i)\bfile://[^\s"''<>]+')
$script:TildePathRegex = [regex]::new('~[A-Za-z0-9._-]*(?:[\\/][^' + $script:PathStop + ']+)+')
$script:UncRegex = [regex]::new('\\\\[A-Za-z0-9_.$-]+\\[^' + $script:PathStop + ']+')
$script:WinDriveRegex = [regex]::new('(?i)(?<![A-Za-z0-9])[A-Za-z]:[\\/][^' + $script:PathStop + ']+')
$script:UnixAbsRegex = [regex]::new('/(?:home|Users|root|tmp|var|opt|mnt|private|workspace|data|srv|Volumes)/[^' + $script:PathStop + ']+')
$script:UnixGenericPathRegex = [regex]::new('(?<![A-Za-z0-9_.:/-])/(?!/)[^' + $script:PathStop + ']+')
$script:GhTokenRegex = [regex]::new('(?<![A-Za-z0-9_])(?:gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+)(?![A-Za-z0-9_])')
$script:AwsKeyRegex = [regex]::new('(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{8,}(?![A-Za-z0-9])')
$script:SkKeyRegex = [regex]::new('(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{6,}(?![A-Za-z0-9_-])')
$script:JwtRegex = [regex]::new('(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+(?![A-Za-z0-9_-])')
$script:BearerRegex = [regex]::new('(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+')
$script:AssignRegex = [regex]::new('(?i)([\"'']?(?:password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key)(?![A-Za-z0-9])[\"'']?\s*[:=]\s*)(\"[^\"]*\"|''[^'']*''|[^\s,;&]+)')
$script:EmailRegex = [regex]::new('(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}(?![A-Za-z0-9.-])')
$script:JsonNumberRegex = [regex]::new('\G-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?')

function New-Obj {
    $obj = New-Object System.Collections.Specialized.OrderedDictionary ([System.StringComparer]::Ordinal)
    return ,$obj
}

function New-List {
    $list = New-Object System.Collections.ArrayList
    return ,$list
}

function Throw-Feedback {
    param([string]$Message)
    $ex = [System.Exception]::new($Message)
    $ex.Data['YangSkillFeedbackKind'] = 'feedback'
    throw $ex
}

function Throw-Submission {
    param([string]$Message)
    $ex = [System.Exception]::new($Message)
    $ex.Data['YangSkillFeedbackKind'] = 'submission'
    throw $ex
}

function Test-ExceptionKind {
    param($Exception, [string]$Kind)
    if ($null -eq $Exception) { return $false }
    try {
        $value = $Exception.Data['YangSkillFeedbackKind']
        return ($value -ceq $Kind)
    } catch {
        return $false
    }
}

function Test-InList {
    param([AllowNull()]$Value, [string[]]$Items)
    if (-not ($Value -is [string])) { return $false }
    foreach ($item in $Items) {
        if ([string]::Equals($Value, $item, [System.StringComparison]::Ordinal)) { return $true }
    }
    return $false
}

function Test-PyWhitespace {
    param([int]$Code)
    if ($Code -ge 0x09 -and $Code -le 0x0D) { return $true }
    if ($Code -ge 0x1C -and $Code -le 0x20) { return $true }
    if ($Code -eq 0x85 -or $Code -eq 0xA0 -or $Code -eq 0x1680) { return $true }
    if ($Code -ge 0x2000 -and $Code -le 0x200A) { return $true }
    if ($Code -eq 0x2028 -or $Code -eq 0x2029 -or $Code -eq 0x202F -or $Code -eq 0x205F -or $Code -eq 0x3000) { return $true }
    return $false
}

function Trim-PyStartEnd {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    $start = 0
    $end = $Text.Length
    while ($start -lt $end -and (Test-PyWhitespace ([int]$Text[$start]))) { $start++ }
    while ($end -gt $start -and (Test-PyWhitespace ([int]$Text[$end - 1]))) { $end-- }
    if ($start -eq 0 -and $end -eq $Text.Length) { return $Text }
    return $Text.Substring($start, $end - $start)
}

function Trim-PyEnd {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    $end = $Text.Length
    while ($end -gt 0 -and (Test-PyWhitespace ([int]$Text[$end - 1]))) { $end-- }
    if ($end -eq $Text.Length) { return $Text }
    if ($end -eq 0) { return '' }
    return $Text.Substring(0, $end)
}

function Get-PyLength {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return 0 }
    $count = 0
    $i = 0
    while ($i -lt $Text.Length) {
        $code = [int]$Text[$i]
        if ($code -ge 0xD800 -and $code -le 0xDBFF -and ($i + 1) -lt $Text.Length) {
            $next = [int]$Text[$i + 1]
            if ($next -ge 0xDC00 -and $next -le 0xDFFF) { $i++ }
        }
        $count++
        $i++
    }
    return $count
}

function Get-PyPrefix {
    param([AllowNull()][string]$Text, [int]$Count)
    if ($null -eq $Text -or $Count -le 0) { return '' }
    $seen = 0
    $i = 0
    while ($i -lt $Text.Length -and $seen -lt $Count) {
        $code = [int]$Text[$i]
        $step = 1
        if ($code -ge 0xD800 -and $code -le 0xDBFF -and ($i + 1) -lt $Text.Length) {
            $next = [int]$Text[$i + 1]
            if ($next -ge 0xDC00 -and $next -le 0xDFFF) { $step = 2 }
        }
        $i += $step
        $seen++
    }
    return $Text.Substring(0, $i)
}

function Get-CollapsedWhitespace {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text -or $Text.Length -eq 0) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $word = 0
    $pendingSpace = $false
    foreach ($ch in $Text.ToCharArray()) {
        if (Test-PyWhitespace ([int]$ch)) {
            if ($word -gt 0) { $pendingSpace = $true }
            continue
        }
        if ($pendingSpace) {
            [void]$sb.Append(' ')
            $pendingSpace = $false
        }
        [void]$sb.Append($ch)
        $word++
    }
    return $sb.ToString()
}

function Get-ClippedText {
    param([AllowNull()][string]$Text, [int]$Limit)
    if ($null -eq $Text) { $Text = '' }
    if ((Get-PyLength $Text) -le $Limit) { return $Text }
    $prefixLen = [Math]::Max(1, $Limit - 1)
    $prefix = Get-PyPrefix $Text $prefixLen
    return ((Trim-PyEnd $prefix) + '…')
}

function ConvertTo-PyStr {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return 'None' }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [bool]) { if ($Value) { return 'True' } else { return 'False' } }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte]) {
        return [System.Convert]::ToString($Value, [System.Globalization.CultureInfo]::InvariantCulture)
    }
    if ($Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) {
        return ([double]$Value).ToString('R', [System.Globalization.CultureInfo]::InvariantCulture)
    }
    return [string]$Value
}

function Test-PyTruthy {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return [bool]$Value }
    if ($Value -is [string]) { return ($Value.Length -gt 0) }
    if (Test-YangNumber $Value) { return ($Value -ne 0) }
    if ($Value -is [System.Collections.IDictionary]) { return ($Value.Count -gt 0) }
    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
        foreach ($item in $Value) { return $true }
        return $false
    }
    return $true
}

function Test-PyInt {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return $false }
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [System.Numerics.BigInteger])
}

function Test-Obj {
    param($Value)
    return ($Value -is [System.Collections.IDictionary])
}

function Test-ListValue {
    param($Value)
    return ($Value -is [System.Collections.ArrayList])
}

function Get-MapValue {
    param($Object, [string]$Key)
    if ($null -eq $Object -or -not ($Object -is [System.Collections.IDictionary])) { return $null }
    if (-not $Object.Contains($Key)) { return $null }
    $value = $Object[$Key]
    if ($null -ne $value -and ($value -is [System.Collections.IDictionary] -or $value -is [System.Collections.ArrayList])) {
        return ,$value
    }
    return $value
}

function Get-MapValueOrDefault {
    param($Object, [string]$Key, [AllowNull()]$Default)
    if ($null -eq $Object -or -not ($Object -is [System.Collections.IDictionary])) { return $Default }
    if (-not $Object.Contains($Key)) { return $Default }
    $value = $Object[$Key]
    if ($null -ne $value -and ($value -is [System.Collections.IDictionary] -or $value -is [System.Collections.ArrayList])) {
        return ,$value
    }
    return $value
}

function Set-MapValue {
    param($Object, [string]$Key, [AllowNull()]$Value)
    $Object[$Key] = $Value
}

function Set-MapDefault {
    param($Object, [string]$Key, [AllowNull()]$Value)
    if (-not $Object.Contains($Key)) { $Object[$Key] = $Value }
}

function Get-FeedbackExeDir {
    return $PSScriptRoot
}

function Get-FeedbackRepoRoot {
    try {
        $parent = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
        if ($parent) { return [System.IO.Path]::GetFullPath($parent) }
    } catch { }
    return $PSScriptRoot
}

function Get-UserHomeDir {
    $userProfile = Get-YangEnv 'USERPROFILE'
    if ($userProfile) { return $userProfile }
    $homeDrive = Get-YangEnv 'HOMEDRIVE'
    $homePath = Get-YangEnv 'HOMEPATH'
    if ($homeDrive -and $homePath) { return ($homeDrive + $homePath) }
    $homeEnv = Get-YangEnv 'HOME'
    if ($homeEnv) { return $homeEnv }
    return [System.Environment]::GetFolderPath('UserProfile')
}

function Expand-TildePath {
    param([string]$Path)
    if ($Path -ceq '~') { return (Get-UserHomeDir) }
    if ($Path.StartsWith('~/') -or $Path.StartsWith('~\')) {
        $rest = $Path.Substring(2)
        $homeDir = Get-UserHomeDir
        if ($rest.Length -eq 0) { return $homeDir }
        if ($homeDir.EndsWith('\') -or $homeDir.EndsWith('/')) { return ($homeDir + $rest) }
        return ($homeDir + '\' + $rest)
    }
    return $Path
}

function ConvertTo-PyPathString {
    param([AllowNull()][string]$InputPath)
    if ($null -eq $InputPath) { return '' }
    $p = $InputPath.Replace('/', '\')
    if ($p.Length -eq 0) { return '?' }
    $prefix = ''
    $drive = ''
    $rest = $p
    if ($p.StartsWith('\\')) {
        $count = 0
        while ($count -lt $p.Length -and $p[$count] -eq '\') { $count++ }
        if ($count -ge 4) { $count = 2 }
        $prefix = $p.Substring(0, 2)
        $rest = $p.Substring(2)
    } elseif ($p.Length -ge 2 -and [char]::IsLetter($p[0]) -and $p[1] -eq ':') {
        $drive = $p.Substring(0, 2)
        $rest = $p.Substring(2)
    }
    $rooted = $false
    if (-not $prefix -and $rest.StartsWith('\')) {
        $rooted = $true
        while ($rest.StartsWith('\')) { $rest = $rest.Substring(1) }
    }
    $segments = New-List
    foreach ($part in $rest.Split([char]'\')) {
        if ($part.Length -eq 0 -or $part -ceq '.') { continue }
        [void]$segments.Add($part)
    }
    $joined = ($segments -join '\')
    if ($prefix.Length -gt 0) {
        if ($joined.Length -eq 0) { return ($prefix) }
        return ($prefix + $joined)
    }
    if ($drive.Length -gt 0) {
        if ($rooted) {
            if ($joined.Length -eq 0) { return ($drive + '\') }
            return ($drive + '\' + $joined)
        }
        if ($joined.Length -eq 0) { return $drive }
        return ($drive + $joined)
    }
    if ($rooted) {
        if ($joined.Length -eq 0) { return '\' }
        return ('\' + $joined)
    }
    if ($joined.Length -eq 0) { return '.' }
    return $joined
}

function Get-FeedbackDirRaw {
    $override = [Environment]::GetEnvironmentVariable('YANG_SKILL_FEEDBACK_HOME')
    if ($null -ne $override -and $override.Length -gt 0) {
        return (ConvertTo-PyPathString (Expand-TildePath $override))
    }
    $homeDir = Get-UserHomeDir
    return (ConvertTo-PyPathString ($homeDir + '\.yang-skill\feedback'))
}

function Get-FeedbackPath {
    param([string]$Name)
    $dir = Get-FeedbackDirRaw
    if ($dir.EndsWith('\')) { return ($dir + $Name) }
    return ($dir + '\' + $Name)
}

function Get-FeedbackConfigPath { return (Get-FeedbackPath 'config.json') }
function Get-FeedbackRecordsPath { return (Get-FeedbackPath 'records.json') }
function Get-FeedbackLockPath { return (Get-FeedbackPath 'records.lock') }

function ConvertFrom-StrictJson {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $state = @{ Text = $Text; Length = $Text.Length; Pos = 0 }
    Skip-JsonWhitespace $state
    if ($state.Pos -ge $state.Length) { throw [System.FormatException]::new('Expecting value') }
    $value = Parse-JsonValue $state
    Skip-JsonWhitespace $state
    if ($state.Pos -ne $state.Length) { throw [System.FormatException]::new('Extra data') }
    $wrapper = [pscustomobject]@{ Value = $null; IsArray = $false }
    $wrapper.Value = $value
    $wrapper.IsArray = ($value -is [System.Collections.ArrayList])
    return $wrapper
}

function Skip-JsonWhitespace {
    param($State)
    $text = $State.Text
    $len = $State.Length
    $pos = $State.Pos
    while ($pos -lt $len) {
        $c = [int]$text[$pos]
        if ($c -eq 0x20 -or $c -eq 0x09 -or $c -eq 0x0A -or $c -eq 0x0D) { $pos++ } else { break }
    }
    $State.Pos = $pos
}

function Parse-JsonValue {
    param($State)
    Skip-JsonWhitespace $State
    if ($State.Pos -ge $State.Length) { throw [System.FormatException]::new('Expecting value') }
    $text = $State.Text
    $ch = $text[$State.Pos]
    if ($ch -eq '{') {
        $objValue = Parse-JsonObject $State
        return ,$objValue
    }
    if ($ch -eq '[') {
        $arrValue = Parse-JsonArray $State
        return ,$arrValue
    }
    if ($ch -eq '"') { return (Parse-JsonString $State) }
    if ($text.Substring($State.Pos).StartsWith('true')) { $State.Pos += 4; return $true }
    if ($text.Substring($State.Pos).StartsWith('false')) { $State.Pos += 5; return $false }
    if ($text.Substring($State.Pos).StartsWith('null')) { $State.Pos += 4; return $null }
    if ($text.Substring($State.Pos).StartsWith('NaN')) { $State.Pos += 3; return [double]::NaN }
    if ($text.Substring($State.Pos).StartsWith('Infinity')) { $State.Pos += 8; return [double]::PositiveInfinity }
    if ($text.Substring($State.Pos).StartsWith('-Infinity')) { $State.Pos += 9; return [double]::NegativeInfinity }
    $match = $script:JsonNumberRegex.Match($text, $State.Pos)
    if ($match.Success -and $match.Index -eq $State.Pos -and $match.Length -gt 0) {
        $raw = $match.Value
        $State.Pos += $match.Length
        if ($raw.IndexOf('.') -lt 0 -and $raw.IndexOf('e') -lt 0 -and $raw.IndexOf('E') -lt 0) {
            $parsedInt = 0L
            if ([long]::TryParse($raw, [System.Globalization.NumberStyles]::AllowLeadingSign, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedInt)) {
                return $parsedInt
            }
            $dbl = 0.0
            if ([double]::TryParse($raw, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$dbl)) {
                return $dbl
            }
            return [double]::PositiveInfinity
        }
        $dbl = 0.0
        if ([double]::TryParse($raw, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$dbl)) {
            return $dbl
        }
        if ($raw.StartsWith('-')) { return [double]::NegativeInfinity }
        return [double]::PositiveInfinity
    }
    throw [System.FormatException]::new('Expecting value')
}

function Parse-JsonString {
    param($State)
    $text = $State.Text
    $len = $State.Length
    $pos = $State.Pos
    if ($pos -ge $len -or $text[$pos] -ne '"') { throw [System.FormatException]::new('Expecting string') }
    $pos++
    $sb = New-Object System.Text.StringBuilder
    while ($pos -lt $len) {
        $ch = $text[$pos]
        if ($ch -eq '"') {
            $pos++
            $State.Pos = $pos
            return $sb.ToString()
        }
        $code = [int]$ch
        if ($code -lt 0x20) { throw [System.FormatException]::new('Invalid control character') }
        if ($ch -eq '\') {
            $pos++
            if ($pos -ge $len) { throw [System.FormatException]::new('Unterminated escape') }
            $esc = $text[$pos]
            switch -CaseSensitive ($esc) {
                '"' { [void]$sb.Append('"'); $pos++ }
                '\' { [void]$sb.Append('\'); $pos++ }
                '/' { [void]$sb.Append('/'); $pos++ }
                'b' { [void]$sb.Append([char]8); $pos++ }
                'f' { [void]$sb.Append([char]12); $pos++ }
                'n' { [void]$sb.Append([char]10); $pos++ }
                'r' { [void]$sb.Append([char]13); $pos++ }
                't' { [void]$sb.Append([char]9); $pos++ }
                'u' {
                    if ($pos + 4 -ge $len) { throw [System.FormatException]::new('Invalid unicode escape') }
                    $hex = $text.Substring($pos + 1, 4)
                    if (-not [regex]::IsMatch($hex, '\A[0-9A-Fa-f]{4}\z')) { throw [System.FormatException]::new('Invalid unicode escape') }
                    $unit = [Convert]::ToInt32($hex, 16)
                    [void]$sb.Append([char]$unit)
                    $pos += 5
                }
                default { throw [System.FormatException]::new('Invalid escape') }
            }
            continue
        }
        [void]$sb.Append($ch)
        $pos++
    }
    throw [System.FormatException]::new('Unterminated string')
}

function Parse-JsonArray {
    param($State)
    $text = $State.Text
    $pos = $State.Pos
    if ($pos -ge $State.Length -or $text[$pos] -ne '[') { throw [System.FormatException]::new('Expecting array') }
    $pos++
    $State.Pos = $pos
    $arr = New-List
    Skip-JsonWhitespace $State
    if ($State.Pos -lt $State.Length -and $text[$State.Pos] -eq ']') {
        $State.Pos++
        return ,$arr
    }
    while ($true) {
        $value = Parse-JsonValue $State
        [void]$arr.Add($value)
        Skip-JsonWhitespace $State
        if ($State.Pos -ge $State.Length) { throw [System.FormatException]::new('Expecting comma') }
        $sep = $text[$State.Pos]
        if ($sep -eq ',') {
            $State.Pos++
            Skip-JsonWhitespace $State
            if ($State.Pos -lt $State.Length -and $text[$State.Pos] -eq ']') { throw [System.FormatException]::new('Trailing comma') }
            continue
        }
        if ($sep -eq ']') {
            $State.Pos++
            return ,$arr
        }
        throw [System.FormatException]::new('Expecting comma')
    }
}

function Parse-JsonObject {
    param($State)
    $text = $State.Text
    $pos = $State.Pos
    if ($pos -ge $State.Length -or $text[$pos] -ne '{') { throw [System.FormatException]::new('Expecting object') }
    $pos++
    $State.Pos = $pos
    $obj = New-Obj
    Skip-JsonWhitespace $State
    if ($State.Pos -lt $State.Length -and $text[$State.Pos] -eq '}') {
        $State.Pos++
        return ,$obj
    }
    while ($true) {
        Skip-JsonWhitespace $State
        if ($State.Pos -ge $State.Length -or $text[$State.Pos] -ne '"') { throw [System.FormatException]::new('Expecting property name') }
        $key = Parse-JsonString $State
        Skip-JsonWhitespace $State
        if ($State.Pos -ge $State.Length -or $text[$State.Pos] -ne ':') { throw [System.FormatException]::new('Expecting colon') }
        $State.Pos++
        $value = Parse-JsonValue $State
        $obj[$key] = $value
        Skip-JsonWhitespace $State
        if ($State.Pos -ge $State.Length) { throw [System.FormatException]::new('Expecting comma') }
        $sep = $text[$State.Pos]
        if ($sep -eq ',') {
            $State.Pos++
            Skip-JsonWhitespace $State
            if ($State.Pos -lt $State.Length -and $text[$State.Pos] -eq '}') { throw [System.FormatException]::new('Trailing comma') }
            continue
        }
        if ($sep -eq '}') {
            $State.Pos++
            return ,$obj
        }
        throw [System.FormatException]::new('Expecting comma')
    }
}

function ConvertTo-SortedJsonValue {
    param([AllowNull()]$Value)
    if ($Value -is [System.Collections.IDictionary]) {
        $keys = New-Object System.Collections.Generic.List[string]
        foreach ($k in $Value.Keys) { $keys.Add([string]$k) }
        $keys.Sort([System.StringComparer]::Ordinal)
        $ordered = New-Obj
        foreach ($k in $keys) {
            $ordered[$k] = ConvertTo-SortedJsonValue $Value[$k]
        }
        return ,$ordered
    }
    if ($Value -is [System.Collections.ArrayList] -or ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string]) -and -not ($Value -is [System.Collections.IDictionary]))) {
        $list = New-List
        foreach ($item in $Value) { [void]$list.Add((ConvertTo-SortedJsonValue $item)) }
        return ,$list
    }
    return $Value
}

function Read-FeedbackUtf8 {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    return $script:Utf8Strict.GetString($bytes)
}

function Write-FeedbackTextAtomic {
    param([string]$Path, [AllowNull()][string]$Content = '')
    $full = [System.IO.Path]::GetFullPath($Path)
    $dir = [System.IO.Path]::GetDirectoryName($full)
    if ($dir -and -not [System.IO.Directory]::Exists($dir)) {
        [void][System.IO.Directory]::CreateDirectory($dir)
    }
    $tmp = [System.IO.Path]::Combine($dir, '.tmp-' + [System.Guid]::NewGuid().ToString('N'))
    try {
        $bytes = $script:Utf8NoBom.GetBytes($Content)
        $stream = [System.IO.File]::Open($tmp, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        } finally {
            $stream.Dispose()
        }
        if ([System.IO.File]::Exists($full)) {
            $backup = [System.IO.Path]::Combine($dir, '.bak-' + [System.Guid]::NewGuid().ToString('N'))
            [System.IO.File]::Replace($tmp, $full, $backup)
            try { if ([System.IO.File]::Exists($backup)) { [System.IO.File]::Delete($backup) } } catch { }
        } else {
            [System.IO.File]::Move($tmp, $full)
        }
    } catch {
        if ([System.IO.File]::Exists($tmp)) { try { [System.IO.File]::Delete($tmp) } catch { } }
        throw
    }
}

function Write-AtomicJsonFile {
    param([string]$Path, $Data)
    $payload = (ConvertTo-YangJson $Data 'pretty') + "`n"
    Write-FeedbackTextAtomic $Path $payload
}

function Parse-PyUtc {
    param([AllowNull()]$Value)
    if (-not ($Value -is [string]) -or $Value.Length -eq 0) { return $null }
    $text = $Value.Replace('Z', '+00:00')
    $pattern = '\A(?<y>\d{4})-(?<mo>\d{2})-(?<d>\d{2})(?:[Tt ](?<h>\d{2}):(?<mi>\d{2})(?::(?<s>\d{2})(?:[.,](?<frac>\d+))?)?(?<tz>[+-]\d{2}:?\d{2}|[+-]\d{2})?)?\z'
    $match = [regex]::Match($text, $pattern)
    if (-not $match.Success) {
        $pattern2 = '\A(?<y>\d{4})(?<mo>\d{2})(?<d>\d{2})(?:[Tt](?<h>\d{2})(?<mi>\d{2})(?:(?<s>\d{2})(?:[.,](?<frac>\d+))?)?(?<tz>[+-]\d{2}:?\d{2}|[+-]\d{2})?)?\z'
        $match = [regex]::Match($text, $pattern2)
    }
    if (-not $match.Success) { return $null }
    try {
        $year = [int]$match.Groups['y'].Value
        $month = [int]$match.Groups['mo'].Value
        $day = [int]$match.Groups['d'].Value
        $hour = 0; $minute = 0; $second = 0
        if ($match.Groups['h'].Success) { $hour = [int]$match.Groups['h'].Value }
        if ($match.Groups['mi'].Success) { $minute = [int]$match.Groups['mi'].Value }
        if ($match.Groups['s'].Success) { $second = [int]$match.Groups['s'].Value }
        if ($hour -gt 23 -or $minute -gt 59 -or $second -gt 59) { return $null }
        $dt = [DateTime]::new($year, $month, $day, $hour, $minute, $second, [DateTimeKind]::Unspecified)
        if ($match.Groups['frac'].Success) {
            $frac = $match.Groups['frac'].Value
            if ($frac.Length -gt 7) { $frac = $frac.Substring(0, 7) }
            $ticks = [long]($frac.PadRight(7, '0'))
            $dt = $dt.AddTicks($ticks)
        }
        $offsetMinutes = 0
        if ($match.Groups['tz'].Success) {
            $tz = $match.Groups['tz'].Value
            $sign = 1
            if ($tz.StartsWith('-')) { $sign = -1 }
            $body = $tz.Substring(1)
            $oh = 0; $om = 0
            if ($body.Contains(':')) {
                $parts = $body.Split(':')
                $oh = [int]$parts[0]; $om = [int]$parts[1]
            } elseif ($body.Length -eq 4) {
                $oh = [int]$body.Substring(0, 2); $om = [int]$body.Substring(2, 2)
            } else {
                $oh = [int]$body
            }
            if ($oh -gt 23 -or $om -gt 59) { return $null }
            $offsetMinutes = $sign * ($oh * 60 + $om)
        }
        return $dt.AddMinutes(-$offsetMinutes)
    } catch {
        return $null
    }
}

function Get-UtcNowDt {
    return [DateTime]::UtcNow
}

function Format-UtcTimestamp {
    param([DateTime]$Dt)
    $u = $Dt.ToUniversalTime()
    $us = [int](($u.Ticks % 10000000L) / 10L)
    $base = $u.ToString('yyyy-MM-ddTHH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
    if ($us -gt 0) {
        return ($base + '.' + $us.ToString('D6', [System.Globalization.CultureInfo]::InvariantCulture) + '+00:00')
    }
    return ($base + '+00:00')
}

function Get-UtcNow {
    return (Format-UtcTimestamp (Get-UtcNowDt))
}

function Get-SkillVersion {
    try {
        $pluginPath = Join-Path (Get-FeedbackRepoRoot) '.claude-plugin\plugin.json'
        $raw = Read-FeedbackUtf8 $pluginPath
        $parsed = ConvertFrom-StrictJson $raw
        if (Test-Obj $parsed.Value) {
            $version = Get-MapValueOrDefault $parsed.Value 'version' $null
            if ($version -is [string]) {
                $trimmed = Trim-PyStartEnd $version
                if ($trimmed.Length -gt 0) { return $trimmed }
            }
        }
    } catch { }
    return 'unknown'
}

function Get-FeedbackCwdPath {
    param($Cwd)
    if ($null -ne $Cwd) {
        $text = [string]$Cwd
        if ($text.Length -eq 0) { $text = '.' }
        $p = $text.Replace('/', '\')
        $isAbs = $false
        if ($p.StartsWith('\\')) { $isAbs = $true }
        elseif ($p.Length -ge 2 -and [char]::IsLetter($p[0]) -and $p[1] -eq ':') { $isAbs = $true }
        elseif ($p.StartsWith('\')) { $isAbs = $true; $p = ([System.IO.Directory]::GetCurrentDirectory().Substring(0, 2) + $p) }
        if (-not $isAbs) {
            $base = [System.IO.Directory]::GetCurrentDirectory()
            $p = $base + '\' + $p
        }
        return (ConvertTo-PyPathString $p)
    }
    return (ConvertTo-PyPathString ([System.IO.Directory]::GetCurrentDirectory()))
}

function Get-RedactedCwdText {
    param([string]$Text, $Cwd = $null)
    $cwdAbs = Get-FeedbackCwdPath $Cwd
    $absStr = $cwdAbs.TrimEnd([char]'\', [char]'/')
    if ($absStr.Length -eq 0) { $absStr = $cwdAbs }
    if ($absStr.Length -gt 0 -and $absStr -cne '.') {
        $variants = @($absStr)
        $forward = $absStr.Replace('\', '/')
        if ($forward -cne $absStr) { $variants += $forward }
        foreach ($variant in $variants) {
            $escaped = [regex]::Escape($variant)
            $Text = [regex]::Replace($Text, $escaped, '[REDACTED]', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        }
    }
    $repoRoot = Get-FeedbackRepoRoot
    $sameAsRepo = $false
    try {
        $a = ConvertTo-PyPathString $cwdAbs
        $b = ConvertTo-PyPathString $repoRoot
        $sameAsRepo = [string]::Equals($a, $b, [System.StringComparison]::OrdinalIgnoreCase)
    } catch { $sameAsRepo = $false }
    $trimmed = $absStr.TrimEnd([char]'\', [char]'/')
    $basename = ''
    if ($trimmed.Length -gt 0) {
        $parts = $trimmed -split '[\\/]'
        if ($parts.Count -gt 0) { $basename = $parts[$parts.Count - 1] }
    }
    if (-not $sameAsRepo -and $basename.Length -gt 0) {
        $lowerBase = $basename.ToLowerInvariant()
        $generic = $false
        foreach ($g in $script:GenericBasenames) {
            if ($lowerBase -ceq $g) { $generic = $true; break }
        }
        if (-not $generic) {
            $escaped = [regex]::Escape($basename)
            $Text = [regex]::Replace($Text, $escaped, '[REDACTED]', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        }
    }
    return $Text
}

function Get-SanitizedText {
    param([AllowNull()]$Text, $Cwd = $null)
    if (-not ($Text -is [string])) { $Text = ConvertTo-PyStr $Text }
    $result = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $result = $script:FeedbackMarkerRegex.Replace($result, '[REDACTED]')
    $result = $script:UrlCredRegex.Replace($result, '${1}[REDACTED]@')
    $result = Get-RedactedCwdText $result $Cwd
    $result = $script:FileUrlRegex.Replace($result, '[REDACTED]')
    $patterns = @(
        $script:TildePathRegex, $script:UncRegex, $script:WinDriveRegex,
        $script:UnixAbsRegex, $script:UnixGenericPathRegex, $script:GhTokenRegex,
        $script:AwsKeyRegex, $script:SkKeyRegex, $script:JwtRegex
    )
    foreach ($pat in $patterns) {
        $result = $pat.Replace($result, '[REDACTED]')
    }
    $result = $script:BearerRegex.Replace($result, 'Bearer [REDACTED]')
    $result = $script:AssignRegex.Replace($result, '${1}[REDACTED]')
    $result = $script:EmailRegex.Replace($result, '[REDACTED]')
    return $result
}

function Get-SanitizedError {
    param([AllowNull()]$Message)
    if (-not ($Message -is [string])) { $Message = ConvertTo-PyStr $Message }
    return (Get-ClippedText (Get-CollapsedWhitespace (Get-SanitizedText $Message)) 500)
}

function Get-DefaultConfig {
    $config = New-Obj
    $config['repo'] = $script:DefaultRepo
    $config['auto_submit'] = $false
    $config['consent_at'] = $null
    $config['max_issues_per_day'] = $script:DefaultMaxIssuesPerDay
    return ,$config
}

function Test-ValidRepo {
    param([AllowNull()]$Repo)
    if (-not ($Repo -is [string])) { return $false }
    if ((Get-PyLength $Repo) -gt 140) { return $false }
    return $script:RepoRegex.IsMatch($Repo)
}

function Get-FeedbackConfig {
    $config = Get-DefaultConfig
    try {
        $raw = Read-FeedbackUtf8 (Get-FeedbackConfigPath)
        $parsed = ConvertFrom-StrictJson $raw
        $data = $parsed.Value
    } catch {
        return ,$config
    }
    if (-not (Test-Obj $data)) { return ,$config }
    $repo = Get-MapValueOrDefault $data 'repo' $script:DefaultRepo
    if (-not ($repo -is [string]) -or $repo -cne $script:DefaultRepo -or -not (Test-ValidRepo $repo)) {
        return ,$config
    }
    $config['repo'] = $script:DefaultRepo
    $consentAt = Get-MapValueOrDefault $data 'consent_at' $null
    $consentValid = $false
    if ($consentAt -is [string]) {
        $normalizedConsent = Trim-PyStartEnd $consentAt
        if ($normalizedConsent.Length -gt 0) {
            if ($null -ne (Parse-PyUtc $normalizedConsent)) {
                $config['consent_at'] = $normalizedConsent
                $consentValid = $true
            }
        }
    }
    $autoVal = Get-MapValueOrDefault $data 'auto_submit' $null
    $config['auto_submit'] = (($autoVal -is [bool]) -and $autoVal -and $consentValid)
    $maxDaily = Get-MapValueOrDefault $data 'max_issues_per_day' $null
    if ((Test-PyInt $maxDaily) -and ([long]$maxDaily -ge 0)) {
        $config['max_issues_per_day'] = $maxDaily
    }
    return ,$config
}

function Get-FeedbackRecords {
    $path = Get-FeedbackRecordsPath
    if (-not [System.IO.File]::Exists($path) -and -not [System.IO.Directory]::Exists($path)) {
        return (New-Obj)
    }
    try {
        $raw = Read-FeedbackUtf8 $path
        $parsed = ConvertFrom-StrictJson $raw
        $data = $parsed.Value
    } catch {
        Throw-Feedback 'records.json 无法读取或解析；为避免覆盖数据已停止。'
    }
    if (-not (Test-Obj $data)) {
        Throw-Feedback 'records.json 结构错误；为避免覆盖数据已停止。'
    }
    return ,$data
}

function Save-FeedbackRecords {
    param($Records)
    Write-AtomicJsonFile (Get-FeedbackRecordsPath) $Records
}

function Enter-FeedbackRecordsLock {
    param([double]$WaitSeconds = 60.0, [double]$StaleSeconds = 300.0)
    $lockPath = Get-FeedbackLockPath
    $parent = [System.IO.Path]::GetDirectoryName($lockPath)
    if ($parent -and -not [System.IO.Directory]::Exists($parent)) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            $stream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try {
                $bytes = [System.Text.Encoding]::ASCII.GetBytes(([string]$PID) + "`n")
                $stream.Write($bytes, 0, $bytes.Length)
                $stream.Flush()
            } finally {
                $stream.Dispose()
            }
            return [pscustomobject]@{ Path = $lockPath }
        } catch {
            $ex = $_.Exception
            $isExists = [System.IO.File]::Exists($lockPath) -or [System.IO.Directory]::Exists($lockPath)
            if (-not $isExists) {
                Throw-Feedback ('无法创建反馈锁: ' + $ex.Message)
            }
            try {
                if ([System.IO.File]::Exists($lockPath)) {
                    $mtime = [System.IO.File]::GetLastWriteTimeUtc($lockPath)
                    if (((Get-UtcNowDt) - $mtime).TotalSeconds -gt $StaleSeconds) {
                        [System.IO.File]::Delete($lockPath)
                        continue
                    }
                }
            } catch { }
            if ($stopwatch.Elapsed.TotalSeconds -ge $WaitSeconds) {
                Throw-Feedback 'records.json 正被其他进程写入，请稍后重试'
            }
            [System.Threading.Thread]::Sleep(50)
        }
    }
}

function Update-FeedbackRecordsLock {
    param($Lock)
    try {
        if ($Lock -and [System.IO.File]::Exists($Lock.Path)) {
            [System.IO.File]::SetLastWriteTimeUtc($Lock.Path, (Get-UtcNowDt))
        }
    } catch { }
}

function Exit-FeedbackRecordsLock {
    param($Lock)
    try {
        if ($Lock -and [System.IO.File]::Exists($Lock.Path)) {
            [System.IO.File]::Delete($Lock.Path)
        }
    } catch { }
}

function Get-NormalizedDigits {
    param([string]$Digits)
    $trimmed = $Digits.TrimStart('0')
    if ($trimmed.Length -eq 0) { return '0' }
    return $trimmed
}

function Compare-NumericStrings {
    param([string]$Left, [string]$Right)
    if ($Left.Length -ne $Right.Length) {
        if ($Left.Length -lt $Right.Length) { return -1 } else { return 1 }
    }
    $cmp = [string]::CompareOrdinal($Left, $Right)
    if ($cmp -lt 0) { return -1 }
    if ($cmp -gt 0) { return 1 }
    return 0
}

function Get-NormalizedEvidence {
    param([AllowNull()]$Raw)
    if (-not ($Raw -is [string]) -or $Raw.Length -eq 0) {
        Throw-Feedback '证据路径不能为空'
    }
    foreach ($ch in $Raw.ToCharArray()) {
        if (Test-PyWhitespace ([int]$ch)) {
            Throw-Feedback '证据路径不能包含空白字符'
        }
    }
    $normalized = $Raw.Replace('\', '/')
    if ($normalized.StartsWith('/') -or $normalized.StartsWith('~')) {
        Throw-Feedback '证据路径必须是 Skill/仓库相对路径'
    }
    if ([regex]::IsMatch($normalized, '\A[A-Za-z]:')) {
        Throw-Feedback '证据路径必须是 Skill/仓库相对路径'
    }
    $match = $script:EvidenceRegex.Match($normalized)
    if (-not $match.Success) {
        Throw-Feedback '证据路径格式无效（仅支持 :line 或 :line-line）'
    }
    $segments = New-List
    $pathPart = $match.Groups['path'].Value
    foreach ($segment in $pathPart.Split('/')) {
        if ($segment.Length -eq 0 -or $segment -ceq '..') {
            Throw-Feedback '证据路径不允许空段或 .. 遍历'
        }
        if ($segment -ceq '.') { continue }
        foreach ($ch in $segment.ToCharArray()) {
            $code = [int]$ch
            if ($code -lt 32 -or '<>:"|?*'.IndexOf($ch) -ge 0) {
                Throw-Feedback '证据路径包含非法字符'
            }
        }
        [void]$segments.Add($segment)
    }
    if ($segments.Count -eq 0) {
        Throw-Feedback '证据路径不能为空'
    }
    $suffix = ''
    if ($match.Groups['start'].Success -and $match.Groups['start'].Value.Length -gt 0) {
        $startNorm = Get-NormalizedDigits $match.Groups['start'].Value
        if ($startNorm -ceq '0') {
            Throw-Feedback '证据行号无效'
        }
        if ($match.Groups['end'].Success -and $match.Groups['end'].Value.Length -gt 0) {
            $endNorm = Get-NormalizedDigits $match.Groups['end'].Value
            if ((Compare-NumericStrings $endNorm $startNorm) -lt 0) {
                Throw-Feedback '证据行号无效'
            }
            $suffix = ':' + $startNorm + '-' + $endNorm
        } else {
            $suffix = ':' + $startNorm
        }
    }
    return (($segments -join '/') + $suffix)
}

function Get-PreparedEvidence {
    param($Items)
    $normalized = New-List
    $seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::Ordinal)
    if ($null -ne $Items) {
        foreach ($item in $Items) {
            $value = Get-ClippedText (Get-SanitizedText (Get-NormalizedEvidence $item)) 300
            if ($value.Length -gt 0 -and $seen.Add($value)) {
                [void]$normalized.Add($value)
            }
            if ($normalized.Count -ge 15) { break }
        }
    }
    return ,$normalized
}

function ConvertTo-TargetProfile {
    param([AllowNull()]$Raw)
    if ($null -eq $Raw) { return (New-Obj) }
    if (-not (Test-Obj $Raw)) {
        Throw-Feedback 'target_profile 必须是 JSON 对象'
    }
    if ($Raw.Count -eq 0) { return (New-Obj) }
    $allowedChecked = New-Obj
    foreach ($key in $Raw.Keys) {
        if (-not (Test-InList ([string]$key) $script:TargetProfileKeys)) {
            Throw-Feedback ('target_profile 包含未知字段；允许: ' + ($script:TargetProfileKeys -join ', '))
        }
    }
    $profile = New-Obj
    foreach ($key in $script:TargetProfileKeys) {
        if (-not $Raw.Contains($key)) { continue }
        $value = $Raw[$key]
        if ($key -ceq 'legacy') {
            if (-not ($value -is [bool])) {
                Throw-Feedback 'target_profile.legacy 必须是布尔值'
            }
        } else {
            if (-not ($value -is [string]) -or -not $script:TargetTokenRegex.IsMatch($value)) {
                Throw-Feedback ('target_profile.' + $key + ' 必须是安全短 token')
            }
        }
        $profile[$key] = $value
    }
    return ,$profile
}

function Get-ParsedProfileFlags {
    param($Items)
    $raw = New-Obj
    if ($null -ne $Items) {
        foreach ($item in $Items) {
            $text = [string]$item
            if ($text.TrimStart().StartsWith('{')) {
                try {
                    $parsedWrapper = ConvertFrom-StrictJson $text
                    $parsed = $parsedWrapper.Value
                } catch {
                    Throw-Feedback '--target-profile JSON 无法解析'
                }
                if (-not (Test-Obj $parsed)) {
                    Throw-Feedback '--target-profile JSON 必须是对象'
                }
                foreach ($key in $parsed.Keys) {
                    if ($raw.Contains([string]$key)) { Throw-Feedback '--target-profile 键重复' }
                }
                foreach ($key in $parsed.Keys) {
                    $raw[[string]$key] = $parsed[$key]
                }
                continue
            }
            $pieces = New-List
            foreach ($piece in $text.Split(',')) {
                [void]$pieces.Add((Trim-PyStartEnd $piece))
            }
            $emptyPiece = $false
            foreach ($piece in $pieces) {
                if ($piece.Length -eq 0) { $emptyPiece = $true; break }
            }
            if ($pieces.Count -eq 0 -or $emptyPiece) {
                Throw-Feedback '--target-profile 需要 KEY=VALUE 格式'
            }
            foreach ($piece in $pieces) {
                $eq = $piece.IndexOf('=')
                if ($eq -lt 0) { Throw-Feedback '--target-profile 需要 KEY=VALUE 格式' }
                $key = Trim-PyStartEnd $piece.Substring(0, $eq)
                $value = Trim-PyStartEnd $piece.Substring($eq + 1)
                if (-not (Test-InList $key $script:TargetProfileKeys)) {
                    Throw-Feedback ('target_profile 包含未知字段；允许: ' + ($script:TargetProfileKeys -join ', '))
                }
                if ($raw.Contains($key)) { Throw-Feedback '--target-profile 键重复' }
                if ($key -ceq 'legacy') {
                    $lowered = $value.ToLowerInvariant()
                    if ($lowered -cne 'true' -and $lowered -cne 'false') {
                        Throw-Feedback 'target_profile.legacy 必须是 true/false'
                    }
                    $raw[$key] = ($lowered -ceq 'true')
                } else {
                    $raw[$key] = $value
                }
            }
        }
    }
    return (ConvertTo-TargetProfile $raw)
}

function Get-NormalizedReportFields {
    param(
        [AllowNull()]$Category,
        [AllowNull()]$Summary,
        [AllowNull()]$Expected,
        [AllowNull()]$Actual,
        [AllowNull()]$Evidence,
        [AllowNull()]$Mode,
        [AllowNull()]$TargetProfile
    )
    if (-not ($Category -is [string]) -or -not (Test-InList $Category $script:Categories)) {
        Throw-Feedback ('category 无效；可选: ' + ($script:Categories -join ', '))
    }
    if (-not ($Summary -is [string]) -or (Trim-PyStartEnd $Summary).Length -eq 0) {
        Throw-Feedback 'summary 不能为空'
    }
    if (-not ($Mode -is [string]) -or -not (Test-InList $Mode $script:Modes)) {
        Throw-Feedback ('mode 无效；可选: ' + ($script:Modes -join ', '))
    }
    if (-not ($Expected -is [string])) { Throw-Feedback 'expected 必须是字符串' }
    if (-not ($Actual -is [string])) { Throw-Feedback 'actual 必须是字符串' }
    if (-not ($Evidence -is [System.Collections.ArrayList])) { Throw-Feedback 'evidence 必须是字符串数组' }
    foreach ($item in $Evidence) {
        if (-not ($item -is [string])) { Throw-Feedback 'evidence 必须是字符串数组' }
    }
    $profile = ConvertTo-TargetProfile $TargetProfile
    $fields = New-Obj
    $fields['category'] = $Category
    $fields['summary'] = Get-ClippedText (Get-CollapsedWhitespace (Get-SanitizedText $Summary)) 200
    $fields['expected'] = Get-ClippedText (Trim-PyStartEnd (Get-SanitizedText $Expected)) 1500
    $fields['actual'] = Get-ClippedText (Trim-PyStartEnd (Get-SanitizedText $Actual)) 1500
    $fields['evidence'] = Get-PreparedEvidence $Evidence
    $fields['mode'] = $Mode
    $fields['target_profile'] = $profile
    return ,$fields
}

function Get-Fingerprint {
    param($Fields)
    $evidenceRaw = $Fields['evidence']
    $sortedEvidence = New-Object System.Collections.Generic.List[string]
    if ($null -ne $evidenceRaw) {
        foreach ($item in $evidenceRaw) { $sortedEvidence.Add([string]$item) }
    }
    $sortedEvidence.Sort([System.StringComparer]::Ordinal)
    $evidenceList = New-List
    foreach ($item in $sortedEvidence) { [void]$evidenceList.Add($item) }
    $payload = New-Obj
    $payload['actual'] = $Fields['actual']
    $payload['category'] = $Fields['category']
    $payload['evidence'] = $evidenceList
    $payload['expected'] = $Fields['expected']
    $payload['mode'] = $Fields['mode']
    $payload['summary'] = $Fields['summary']
    $payload['target_profile'] = ConvertTo-SortedJsonValue $Fields['target_profile']
    $json = ConvertTo-YangJson $payload 'compact'
    return (Get-YangSha256Hex $json)
}

function New-FeedbackRecord {
    param($Fields, [AllowNull()][string]$Now = $null)
    if ($null -eq $Now -or $Now.Length -eq 0) { $Now = Get-UtcNow }
    $record = New-Obj
    $record['fingerprint'] = Get-Fingerprint $Fields
    foreach ($key in @('category', 'summary', 'expected', 'actual', 'evidence', 'mode', 'target_profile')) {
        $record[$key] = $Fields[$key]
    }
    $record['skill_version'] = Get-SkillVersion
    $record['occurrences'] = [long]1
    $record['first_seen_at'] = $Now
    $record['last_seen_at'] = $Now
    $record['status'] = 'pending'
    $record['issue_url'] = $null
    $record['issue_number'] = $null
    $record['last_error'] = $null
    $record['last_attempt_at'] = $null
    $record['submitted_at'] = $null
    return ,$record
}

function Merge-FeedbackRecord {
    param($Existing, $Fields, [string]$Fingerprint, [string]$Now)
    $old = $null
    if (Test-Obj $Existing) { $old = $Existing } else { $old = New-Obj }
    $record = New-Obj
    foreach ($key in $old.Keys) { $record[$key] = $old[$key] }
    foreach ($key in @('category', 'summary', 'expected', 'actual', 'evidence', 'mode', 'target_profile')) {
        $record[$key] = $Fields[$key]
    }
    $record['fingerprint'] = $Fingerprint
    $record['skill_version'] = Get-SkillVersion
    $oldOccurrences = Get-MapValueOrDefault $old 'occurrences' $null
    if ((Test-PyInt $oldOccurrences) -and ([long]$oldOccurrences -gt 0)) {
        $record['occurrences'] = [long]([long]$oldOccurrences + 1)
    } else {
        $record['occurrences'] = [long]1
    }
    $firstSeen = Get-MapValueOrDefault $old 'first_seen_at' $null
    if ($firstSeen -is [string]) {
        $record['first_seen_at'] = $firstSeen
    } else {
        $record['first_seen_at'] = $Now
    }
    $record['last_seen_at'] = $Now
    $oldStatus = Get-MapValueOrDefault $old 'status' $null
    if (Test-InList $oldStatus $script:Statuses) {
        $record['status'] = $oldStatus
    } else {
        $record['status'] = 'pending'
    }
    foreach ($key in @('issue_url', 'issue_number', 'last_error', 'last_attempt_at', 'submitted_at')) {
        if (-not $record.Contains($key)) { $record[$key] = $null }
    }
    return ,$record
}

function Get-RecordTitle {
    param($Record)
    $fingerprintVal = Get-MapValueOrDefault $Record 'fingerprint' ''
    $fingerprint = ConvertTo-PyStr $fingerprintVal
    $summaryRaw = Get-MapValueOrDefault $Record 'summary' ''
    $summary = Get-ClippedText (Get-CollapsedWhitespace (Get-SanitizedText (ConvertTo-PyStr $summaryRaw))) 200
    if ($summary.Length -eq 0) { $summary = '未提供摘要' }
    return ('[skill-feedback] ' + $summary + ' (' + (Get-PyPrefix $fingerprint 8) + ')')
}

function Get-IssueBody {
    param($Record)
    $fingerprint = ConvertTo-PyStr (Get-MapValueOrDefault $Record 'fingerprint' '')
    $category = Get-ClippedText (Get-SanitizedText (ConvertTo-PyStr (Get-MapValueOrDefault $Record 'category' 'other'))) 60
    $version = Get-ClippedText (Get-SanitizedText (ConvertTo-PyStr (Get-MapValueOrDefault $Record 'skill_version' 'unknown'))) 60
    $mode = Get-ClippedText (Get-SanitizedText (ConvertTo-PyStr (Get-MapValueOrDefault $Record 'mode' 'other'))) 30
    $lastSeen = Get-MapValueOrDefault $Record 'last_seen_at' $null
    $firstSeen = Get-MapValueOrDefault $Record 'first_seen_at' $null
    if (Test-PyTruthy $lastSeen) { $tsVal = $lastSeen }
    elseif (Test-PyTruthy $firstSeen) { $tsVal = $firstSeen }
    else { $tsVal = '' }
    $timestamp = Get-ClippedText (Get-SanitizedText (ConvertTo-PyStr $tsVal)) 80
    $occVal = Get-MapValueOrDefault $Record 'occurrences' $null
    if (-not (Test-PyInt $occVal) -or ([long]$occVal -lt 1)) { $occVal = [long]1 }
    else { $occVal = [long]$occVal }
    $profileRaw = Get-MapValueOrDefault $Record 'target_profile' $null
    if (-not (Test-Obj $profileRaw)) { $profileRaw = New-Obj }
    $profileJson = ConvertTo-YangJson (ConvertTo-SortedJsonValue $profileRaw) 'spaced'
    $profileText = Get-ClippedText (Get-SanitizedText $profileJson) 300
    $summary = Get-ClippedText (Get-CollapsedWhitespace (Get-SanitizedText (ConvertTo-PyStr (Get-MapValueOrDefault $Record 'summary' '')))) 200
    if ($summary.Length -eq 0) { $summary = '（未提供）' }
    $expected = Get-ClippedText (Trim-PyStartEnd (Get-SanitizedText (ConvertTo-PyStr (Get-MapValueOrDefault $Record 'expected' '')))) 1500
    $actual = Get-ClippedText (Trim-PyStartEnd (Get-SanitizedText (ConvertTo-PyStr (Get-MapValueOrDefault $Record 'actual' '')))) 1500
    $evidence = New-List
    $rawEvidence = Get-MapValueOrDefault $Record 'evidence' $null
    if (Test-ListValue $rawEvidence) {
        $limit = [Math]::Min(15, $rawEvidence.Count)
        for ($i = 0; $i -lt $limit; $i++) {
            $item = $rawEvidence[$i]
            if ($item -is [string]) {
                $val = Get-ClippedText (Get-SanitizedText $item) 300
                if ($val.Length -gt 0) { [void]$evidence.Add($val) }
            }
        }
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<!-- yang-skill-feedback-id: ' + $fingerprint + ' -->' + "`n")
    [void]$sb.Append("`n")
    [void]$sb.Append('## Skill 自反馈' + "`n")
    [void]$sb.Append("`n")
    [void]$sb.Append('- 类别: `' + $category + '`' + "`n")
    [void]$sb.Append('- Skill 版本: `' + $version + '`' + "`n")
    [void]$sb.Append('- 运行模式: `' + $mode + '`' + "`n")
    [void]$sb.Append('- 时间(UTC): `' + $timestamp + '`' + "`n")
    [void]$sb.Append('- 目标画像: `' + $profileText + '`' + "`n")
    [void]$sb.Append('- 出现次数: `' + ([string]$occVal) + '`' + "`n")
    [void]$sb.Append("`n")
    [void]$sb.Append('### 症状/摘要' + "`n")
    [void]$sb.Append($summary + "`n")
    [void]$sb.Append("`n")
    [void]$sb.Append('### 期望' + "`n")
    [void]$sb.Append($(if ($expected.Length -gt 0) { $expected } else { '（未提供）' }) + "`n")
    [void]$sb.Append("`n")
    [void]$sb.Append('### 实际' + "`n")
    [void]$sb.Append($(if ($actual.Length -gt 0) { $actual } else { '（未提供）' }) + "`n")
    [void]$sb.Append("`n")
    [void]$sb.Append('### 脱敏证据' + "`n")
    if ($evidence.Count -gt 0) {
        foreach ($item in $evidence) {
            [void]$sb.Append('- ' + $item + "`n")
        }
    } else {
        [void]$sb.Append('（无）' + "`n")
    }
    [void]$sb.Append("`n")
    [void]$sb.Append('---' + "`n")
    [void]$sb.Append('> 本 issue 由 yang-skill 自反馈机制生成，字段已自动脱敏；仅用于反馈 Skill 自身问题。' + "`n")
    return $sb.ToString()
}

function ConvertTo-WindowsArg {
    param([AllowNull()][string]$Arg)
    if ($null -eq $Arg) { $Arg = '' }
    $needQuote = ($Arg.Length -eq 0) -or $Arg.Contains(' ') -or $Arg.Contains("`t")
    $sb = New-Object System.Text.StringBuilder
    if ($needQuote) { [void]$sb.Append('"') }
    $backslashes = 0
    foreach ($ch in $Arg.ToCharArray()) {
        if ($ch -eq '\') {
            $backslashes++
            continue
        }
        if ($ch -eq '"') {
            if ($backslashes -gt 0) {
                [void]$sb.Append('\' * ($backslashes * 2))
                $backslashes = 0
            }
            [void]$sb.Append('\"')
            continue
        }
        if ($backslashes -gt 0) {
            [void]$sb.Append('\' * $backslashes)
            $backslashes = 0
        }
        [void]$sb.Append($ch)
    }
    if ($backslashes -gt 0) {
        if ($needQuote) { [void]$sb.Append('\' * ($backslashes * 2)) }
        else { [void]$sb.Append('\' * $backslashes) }
    }
    if ($needQuote) { [void]$sb.Append('"') }
    return $sb.ToString()
}

function ConvertTo-CommandLine {
    param($Arguments)
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($arg in $Arguments) { $parts.Add((ConvertTo-WindowsArg ([string]$arg))) }
    return ($parts -join ' ')
}

function Find-GhPath {
    try {
        $cmd = Get-Command gh -CommandType Application,ExternalScript -ErrorAction Stop | Select-Object -First 1
        if ($null -ne $cmd -and $cmd.Source) { return [string]$cmd.Source }
    } catch { }
    return $null
}

function Test-GhAvailable {
    $p = Find-GhPath
    return ($null -ne $p -and $p.Length -gt 0)
}

function Invoke-GhRun {
    param([string[]]$Arguments, [AllowNull()][string]$StdinText = $null, [int]$Timeout = 20)
    $ghPath = Find-GhPath
    if ($null -eq $ghPath -or $ghPath.Length -eq 0) {
        throw [System.IO.FileNotFoundException]::new('gh not found')
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    if ([System.IO.Path]::GetExtension($ghPath).ToLowerInvariant() -eq '.ps1') {
        $shellExe = [System.IO.Path]::Combine($PSHOME, 'powershell.exe')
        if (-not [System.IO.File]::Exists($shellExe)) {
            $shellExe = [System.IO.Path]::Combine($PSHOME, 'pwsh.exe')
        }
        $psi.FileName = $shellExe
        $targetB64 = [Convert]::ToBase64String($script:Utf8NoBom.GetBytes($ghPath))
        $argB64 = New-Object System.Collections.Generic.List[string]
        foreach ($a in $Arguments) {
            $argB64.Add([Convert]::ToBase64String($script:Utf8NoBom.GetBytes([string]$a)))
        }
        $psi.EnvironmentVariables['YANG_SKILL_FEEDBACK_GH_TARGET'] = $targetB64
        $psi.EnvironmentVariables['YANG_SKILL_FEEDBACK_GH_ARGS'] = ($argB64 -join ',')
        $cmd = '$u=[Text.Encoding]::UTF8;$p=$u.GetString([Convert]::FromBase64String($env:YANG_SKILL_FEEDBACK_GH_TARGET));$a=@();if($env:YANG_SKILL_FEEDBACK_GH_ARGS){$a=@($env:YANG_SKILL_FEEDBACK_GH_ARGS.Split('','')|ForEach-Object{$u.GetString([Convert]::FromBase64String($_))})};& $p @a'
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -Command "' + $cmd + '"'
    } else {
        $psi.FileName = $ghPath
        $psi.Arguments = ConvertTo-CommandLine $Arguments
    }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $script:Utf8NoBom
    $psi.StandardErrorEncoding = $script:Utf8NoBom
    if ($null -ne $StdinText) {
        $psi.RedirectStandardInput = $true
    }
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if ($null -ne $StdinText) {
            try {
                # Python text-mode subprocess uses newline=None on Windows (LF -> CRLF).
                $stdinTranslated = $StdinText.Replace("`n", "`r`n")
                $bytes = $script:Utf8NoBom.GetBytes($stdinTranslated)
                $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
                $proc.StandardInput.BaseStream.Flush()
            } catch { }
            try { $proc.StandardInput.Close() } catch { }
        }
        if (-not $proc.WaitForExit($Timeout * 1000)) {
            try { $proc.Kill() } catch { }
            try { [void]$proc.WaitForExit(2000) } catch { }
            throw [System.TimeoutException]::new(('command timed out after ' + $Timeout + ' seconds'))
        }
        $stdout = $outTask.GetAwaiter().GetResult()
        $stderr = $errTask.GetAwaiter().GetResult()
        $proc.WaitForExit()
        $rc = $proc.ExitCode
        if ($null -eq $stdout) { $stdout = '' }
        if ($null -eq $stderr) { $stderr = '' }
        $stdout = $stdout.Replace("`r`n", "`n").Replace("`r", "`n")
        $stderr = $stderr.Replace("`r`n", "`n").Replace("`r", "`n")
        return [pscustomobject]@{ ReturnCode = [int]$rc; Stdout = $stdout; Stderr = $stderr }
    } finally {
        try { $proc.Dispose() } catch { }
    }
}

function Get-GhErrorText {
    param([string]$Prefix, $Result)
    $detailRaw = ''
    if ($null -ne $Result.Stderr -and $Result.Stderr.Length -gt 0) { $detailRaw = $Result.Stderr.Trim() }
    elseif ($null -ne $Result.Stdout) { $detailRaw = $Result.Stdout.Trim() }
    $detail = Get-SanitizedError $detailRaw
    if ($detail.Length -gt 0) { return ($Prefix + ': ' + $detail) }
    return $Prefix
}

function Get-GhIssueList {
    param([string]$Repo, [AllowNull()][string]$Search = $null)
    $argsList = New-List
    foreach ($a in @('issue', 'list', '--repo', $Repo, '--state', 'all')) { [void]$argsList.Add($a) }
    if ($Search) {
        foreach ($a in @('--search', $Search, '--limit', '50')) { [void]$argsList.Add($a) }
    } else {
        foreach ($a in @('--limit', '1000')) { [void]$argsList.Add($a) }
    }
    foreach ($a in @('--json', 'number,url,body')) { [void]$argsList.Add($a) }
    try {
        $result = Invoke-GhRun -Arguments ([string[]]$argsList.ToArray()) -Timeout 20
    } catch {
        $msg = Get-SanitizedError ('gh issue list 执行失败: ' + $_.Exception.Message)
        Throw-Submission $msg
    }
    if ($result.ReturnCode -ne 0) {
        Throw-Submission (Get-GhErrorText 'gh issue list 失败' $result)
    }
    $stdout = $result.Stdout
    if ($null -eq $stdout -or $stdout.Length -eq 0) { $stdout = '[]' }
    try {
        $parsed = ConvertFrom-StrictJson $stdout
        $data = $parsed.Value
    } catch {
        Throw-Submission 'gh issue list 输出无法解析为 JSON'
    }
    if (-not (Test-ListValue $data)) {
        Throw-Submission 'gh issue list 输出格式异常'
    }
    $issues = New-List
    foreach ($item in $data) {
        if (Test-Obj $item) { [void]$issues.Add($item) }
    }
    return ,$issues
}

function Get-GhCreatedIssue {
    param([string]$Repo, [string]$Title, [string]$Body)
    $argsList = New-List
    foreach ($a in @('issue', 'create', '--repo', $Repo, '--title', $Title, '--body-file', '-')) { [void]$argsList.Add($a) }
    try {
        $result = Invoke-GhRun -Arguments ([string[]]$argsList.ToArray()) -StdinText $Body -Timeout 20
    } catch {
        $msg = Get-SanitizedError ('gh issue create 执行失败: ' + $_.Exception.Message)
        Throw-Submission $msg
    }
    if ($result.ReturnCode -ne 0) {
        Throw-Submission (Get-GhErrorText 'gh issue create 失败' $result)
    }
    $stdout = $result.Stdout
    if ($null -eq $stdout) { $stdout = '' }
    $match = $script:IssueUrlRegex.Match($stdout)
    if (-not $match.Success) {
        Throw-Submission '无法从 gh issue create 输出解析 issue URL'
    }
    $url = $match.Value
    $numText = Get-NormalizedDigits $match.Groups[1].Value
    $number = 0L
    if (-not [long]::TryParse($numText, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
        $number = [long]::MaxValue
    }
    return [pscustomobject]@{ Url = $url; Number = $number }
}

function Find-RemoteDuplicate {
    param($Issues, [string]$Fingerprint)
    $marker = '<!-- yang-skill-feedback-id: ' + $Fingerprint + ' -->'
    foreach ($item in $Issues) {
        $body = Get-MapValueOrDefault $item 'body' $null
        if ($body -is [string] -and $body.Contains($marker)) {
            return ,$item
        }
    }
    return $null
}

function Get-IssueFields {
    param($Item, [string]$Repo)
    $rawUrl = Get-MapValueOrDefault $Item 'url' $null
    if ($rawUrl -is [string]) { $url = Trim-PyStartEnd $rawUrl } else { $url = '' }
    $numberVal = Get-MapValueOrDefault $Item 'number' $null
    $number = $null
    if ($numberVal -is [string]) {
        $isDigits = $numberVal.Length -gt 0
        foreach ($ch in $numberVal.ToCharArray()) {
            if ([int]$ch -lt 48 -or [int]$ch -gt 57) { $isDigits = $false; break }
        }
        if ($isDigits) {
            $tmpNum = 0L
            if ([long]::TryParse($numberVal, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$tmpNum)) {
                $number = $tmpNum
            }
        }
    } elseif ((Test-PyInt $numberVal) -and -not ($numberVal -is [bool])) {
        $number = [long]$numberVal
    }
    if ($url.Length -eq 0 -and $null -ne $number) {
        $url = 'https://github.com/' + $Repo + '/issues/' + ([string]$number)
    }
    if ($url.Length -gt 0 -and $null -eq $number) {
        $m = $script:IssueSearchRegex.Match($url)
        if ($m.Success) {
            $tmpNum = 0L
            if ([long]::TryParse($m.Groups[1].Value, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$tmpNum)) {
                $number = $tmpNum
            }
        }
    }
    if ($url.Length -eq 0) { $urlOut = $null } else { $urlOut = $url }
    return [pscustomobject]@{ Url = $urlOut; Number = $number }
}

function Get-SubmittedToday {
    param($Records)
    $today = (Get-UtcNowDt).Date
    $count = 0
    foreach ($key in $Records.Keys) {
        $record = $Records[$key]
        if (-not (Test-Obj $record)) { continue }
        $status = Get-MapValueOrDefault $record 'status' $null
        if (-not ($status -is [string]) -or $status -cne 'submitted') { continue }
        $submitted = Parse-PyUtc (Get-MapValueOrDefault $record 'submitted_at' $null)
        if ($null -ne $submitted -and $submitted.Date -eq $today) { $count++ }
    }
    return $count
}

function Invoke-AttemptSubmit {
    param($Record, $Config, $Records)
    $status = Get-MapValueOrDefault $Record 'status' $null
    if (-not ($status -is [string]) -or $status -cne 'pending') { return }
    $auto = Get-MapValueOrDefault $Config 'auto_submit' $false
    if (-not (Test-PyTruthy $auto)) {
        $Record['last_error'] = $script:Guidance
        return
    }
    if (-not (Test-GhAvailable)) {
        $Record['last_error'] = '未找到 gh CLI；已保留本地待提交'
        return
    }
    $repoVal = Get-MapValueOrDefault $Config 'repo' $null
    if (Test-PyTruthy $repoVal) { $repo = ConvertTo-PyStr $repoVal } else { $repo = $script:DefaultRepo }
    $Record['last_attempt_at'] = Get-UtcNow
    $fingerprint = ConvertTo-PyStr (Get-MapValueOrDefault $Record 'fingerprint' '')
    $search = $null
    if ($fingerprint.Length -gt 0) {
        $search = '"' + (Get-PyPrefix $fingerprint 8) + '" in:title'
    }
    try {
        $issues = Get-GhIssueList -Repo $repo -Search $search
    } catch {
        if (Test-ExceptionKind $_.Exception 'submission') {
            $Record['last_error'] = Get-SanitizedText $_.Exception.Message
            return
        }
        throw
    }
    $duplicate = Find-RemoteDuplicate -Issues $issues -Fingerprint $fingerprint
    if ($null -ne $duplicate) {
        $fields = Get-IssueFields $duplicate $repo
        $Record['status'] = 'duplicate'
        $Record['issue_url'] = $fields.Url
        $Record['issue_number'] = $fields.Number
        $Record['last_error'] = $null
        return
    }
    $limitVal = Get-MapValueOrDefault $Config 'max_issues_per_day' $script:DefaultMaxIssuesPerDay
    if (-not (Test-PyInt $limitVal)) { $limitVal = $script:DefaultMaxIssuesPerDay }
    $limit = [long]$limitVal
    if ((Get-SubmittedToday $Records) -ge $limit) {
        $Record['last_error'] = ('已达到每日提交上限（' + ([string]$limit) + ' 条）；已保留本地待提交')
        return
    }
    try {
        $created = Get-GhCreatedIssue -Repo $repo -Title (Get-RecordTitle $Record) -Body (Get-IssueBody $Record)
    } catch {
        if (Test-ExceptionKind $_.Exception 'submission') {
            $Record['last_error'] = Get-SanitizedText $_.Exception.Message
            return
        }
        throw
    }
    $Record['status'] = 'submitted'
    $Record['issue_url'] = $created.Url
    $Record['issue_number'] = $created.Number
    $Record['submitted_at'] = Get-UtcNow
    $Record['last_error'] = $null
}

function Write-PyStdoutNoNewline {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $translated = $Text.Replace("`n", "`r`n")
    [Console]::Out.Write($translated)
}

function Invoke-ReportCommand {
    param($Parsed)
    $options = $Parsed.Options
    $provided = $Parsed.Provided
    $dryRun = [bool]$options['dry_run']
    $useJson = [bool]$options['json']
    $fields = $null
    if ($useJson) {
        $conflict = $false
        foreach ($key in @('category', 'summary', 'expected', 'actual', 'evidence', 'mode', 'target_profile')) {
            if ($provided.Contains($key)) { $conflict = $true; break }
        }
        if ($conflict) { Throw-Feedback '--json 不能与 report 字段参数同时使用' }
        $stdinText = ''
        try { $stdinText = Read-YangStdin } catch { $stdinText = '' }
        try {
            $parsedDoc = ConvertFrom-StrictJson $stdinText
            $data = $parsedDoc.Value
        } catch {
            Throw-Feedback 'stdin 不是有效 JSON'
        }
        if (-not (Test-Obj $data)) { Throw-Feedback 'JSON 顶层必须是对象' }
        foreach ($key in $data.Keys) {
            if (-not (Test-InList ([string]$key) $script:ReportJsonKeys)) {
                Throw-Feedback ('JSON 包含未知字段；允许: ' + ($script:ReportJsonKeys -join ', '))
            }
        }
        if (-not $data.Contains('category') -or -not $data.Contains('summary')) {
            Throw-Feedback 'JSON 缺少必填字段: category, summary'
        }
        $category = Get-MapValue $data 'category'
        $summary = Get-MapValue $data 'summary'
        $expectedVal = Get-MapValue $data 'expected'
        if ($null -eq $expectedVal) { $expectedVal = '' }
        $actualVal = Get-MapValue $data 'actual'
        if ($null -eq $actualVal) { $actualVal = '' }
        $evidenceVal = Get-MapValue $data 'evidence'
        if ($null -eq $evidenceVal) { $evidenceVal = New-List }
        $modeVal = Get-MapValue $data 'mode'
        if ($null -eq $modeVal) { $modeVal = 'other' }
        $profileVal = Get-MapValue $data 'target_profile'
        if ($null -eq $profileVal) { $profileVal = New-Obj }
        $fields = Get-NormalizedReportFields $category $summary $expectedVal $actualVal $evidenceVal $modeVal $profileVal
    } else {
        if (-not $provided.Contains('category') -or -not $provided.Contains('summary')) {
            Throw-Feedback 'report 需要 --category 与 --summary（或使用 --json）'
        }
        $category = $options['category']
        $summary = $options['summary']
        $expectedVal = ''
        if ($provided.Contains('expected')) { $expectedVal = $options['expected'] }
        $actualVal = ''
        if ($provided.Contains('actual')) { $actualVal = $options['actual'] }
        $evidenceVal = New-List
        if ($provided.Contains('evidence')) { $evidenceVal = $options['evidence'] }
        $modeVal = 'other'
        if ($provided.Contains('mode')) { $modeVal = $options['mode'] }
        $profileFlags = New-List
        if ($provided.Contains('target_profile')) { $profileFlags = $options['target_profile'] }
        $profileVal = Get-ParsedProfileFlags $profileFlags
        $fields = Get-NormalizedReportFields $category $summary $expectedVal $actualVal $evidenceVal $modeVal $profileVal
    }
    $now = Get-UtcNow
    if ($dryRun) {
        $record = New-FeedbackRecord $fields $now
        Write-YangStdout (Get-RecordTitle $record)
        Write-YangStdout ''
        Write-PyStdoutNoNewline (Get-IssueBody $record)
        return 0
    }
    $lock = Enter-FeedbackRecordsLock
    try {
        $config = Get-FeedbackConfig
        $records = Get-FeedbackRecords
        $fingerprint = Get-Fingerprint $fields
        $existing = $null
        if ($records.Contains($fingerprint)) { $existing = $records[$fingerprint] }
        if ($null -eq $existing) {
            $record = New-FeedbackRecord $fields $now
        } else {
            $record = Merge-FeedbackRecord $existing $fields $fingerprint $now
        }
        $records[$fingerprint] = $record
        Invoke-AttemptSubmit $record $config $records
        Save-FeedbackRecords $records
        $outRecord = $record
    } finally {
        Exit-FeedbackRecordsLock $lock
    }
    Write-YangStdout ('反馈状态: ' + [string]$outRecord['status'])
    Write-YangStdout ('指纹: ' + $fingerprint)
    Write-YangStdout ('出现次数: ' + (ConvertTo-PyStr $outRecord['occurrences']))
    if (Test-PyTruthy (Get-MapValueOrDefault $outRecord 'issue_url' $null)) {
        Write-YangStdout ('Issue: ' + (ConvertTo-PyStr $outRecord['issue_url']))
    }
    if ($outRecord['status'] -ceq 'pending' -and (Test-PyTruthy (Get-MapValueOrDefault $outRecord 'last_error' $null))) {
        Write-YangStdout ('说明: ' + (Get-SanitizedError (ConvertTo-PyStr $outRecord['last_error'])))
    }
    return 0
}

function Invoke-SetupCommand {
    param($Parsed)
    if (-not [bool]$Parsed.Options['enable_auto']) {
        Throw-Feedback 'setup 需要显式 --enable-auto 才会启用自动提交'
    }
    $current = Get-FeedbackConfig
    $config = New-Obj
    $config['repo'] = $script:DefaultRepo
    $config['auto_submit'] = $true
    $config['consent_at'] = Get-UtcNow
    $config['max_issues_per_day'] = $current['max_issues_per_day']
    $path = Get-FeedbackConfigPath
    Write-AtomicJsonFile $path $config
    Write-YangStdout ('已启用自动提交(auto_submit=true)（仓库: ' + $config['repo'] + '）')
    Write-YangStdout ('配置文件: ' + $path)
    return 0
}

function Get-PendingRecordKeys {
    param($Records)
    $keys = New-List
    foreach ($key in $Records.Keys) {
        $value = $Records[$key]
        if ((Test-Obj $value) -and ((Get-MapValueOrDefault $value 'status' $null) -ceq 'pending')) {
            [void]$keys.Add($key)
        }
    }
    return ,$keys
}

function Invoke-FlushCommand {
    param($Parsed)
    $dryRun = [bool]$Parsed.Options['dry_run']
    if ($dryRun) {
        $records = Get-FeedbackRecords
        $pendingKeys = Get-PendingRecordKeys $records
        if ($pendingKeys.Count -eq 0) {
            Write-YangStdout '没有待提交反馈。'
            return 0
        }
        for ($i = 0; $i -lt $pendingKeys.Count; $i++) {
            if ($i -gt 0) { Write-YangStdout '' }
            $record = $records[$pendingKeys[$i]]
            Write-YangStdout (Get-RecordTitle $record)
            Write-YangStdout ''
            Write-PyStdoutNoNewline (Get-IssueBody $record)
        }
        return 0
    }
    $lock = Enter-FeedbackRecordsLock
    try {
        $records = Get-FeedbackRecords
        $pendingKeys = Get-PendingRecordKeys $records
        if ($pendingKeys.Count -eq 0) {
            Write-YangStdout '没有待提交反馈。'
            return 0
        }
        $config = Get-FeedbackConfig
        if (-not (Test-PyTruthy $config['auto_submit'])) {
            Write-YangStdout ('自动提交未启用(auto_submit=false)，保留 ' + $pendingKeys.Count + ' 条 pending。运行 setup --enable-auto 授权。')
            return 0
        }
        $submitted = 0
        $duplicate = 0
        foreach ($key in $pendingKeys) {
            $record = $records[$key]
            if (-not (Test-Obj $record)) { continue }
            $before = Get-MapValueOrDefault $record 'status' $null
            Update-FeedbackRecordsLock $lock
            Invoke-AttemptSubmit $record $config $records
            $after = Get-MapValueOrDefault $record 'status' $null
            if ($after -ceq 'submitted' -and $before -cne 'submitted') { $submitted++ }
            elseif ($after -ceq 'duplicate' -and $before -cne 'duplicate') { $duplicate++ }
        }
        Save-FeedbackRecords $records
        $remaining = 0
        foreach ($key in $records.Keys) {
            $val = $records[$key]
            if ((Test-Obj $val) -and ((Get-MapValueOrDefault $val 'status' $null) -ceq 'pending')) { $remaining++ }
        }
    } finally {
        Exit-FeedbackRecordsLock $lock
    }
    Write-YangStdout ('flush 完成: submitted=' + $submitted + ' duplicate=' + $duplicate + ' pending=' + $remaining)
    return 0
}

function Invoke-StatusCommand {
    param($Parsed)
    $config = Get-FeedbackConfig
    $warning = $null
    try {
        $records = Get-FeedbackRecords
    } catch {
        if (Test-ExceptionKind $_.Exception 'feedback') {
            $records = New-Obj
            $warning = $_.Exception.Message
        } else {
            throw
        }
    }
    $countPending = 0; $countSubmitted = 0; $countDuplicate = 0
    $pending = New-List
    foreach ($key in $records.Keys) {
        $record = $records[$key]
        if (-not (Test-Obj $record)) { continue }
        $statusVal = Get-MapValueOrDefault $record 'status' $null
        if (Test-InList $statusVal $script:Statuses) { $status = $statusVal } else { $status = 'pending' }
        if ($status -ceq 'pending') { $countPending++ }
        elseif ($status -ceq 'submitted') { $countSubmitted++ }
        else { $countDuplicate++ }
        if ($status -ceq 'pending') {
            $raw = Get-MapValueOrDefault $record 'summary' $null
            if ($raw -is [string]) { $summary = $raw } else { $summary = '' }
            $summary = Get-ClippedText (Get-CollapsedWhitespace (Get-SanitizedText $summary)) 80
            [void]$pending.Add([pscustomobject]@{ Key = $key; Record = $record; Summary = $summary })
        }
    }
    Write-YangStdout ('反馈目录(feedback_dir): ' + (Get-FeedbackDirRaw))
    Write-YangStdout ('仓库(repo): ' + $config['repo'])
    if ($config['auto_submit']) { Write-YangStdout '自动提交(auto_submit): 已启用' }
    else { Write-YangStdout '自动提交(auto_submit): 未启用' }
    $consent = $config['consent_at']
    if ($consent) { Write-YangStdout ('授权时间(consent_at): ' + $consent) }
    else { Write-YangStdout '授权时间(consent_at): 未授权' }
    Write-YangStdout ('每日上限(max_issues_per_day): ' + (ConvertTo-PyStr $config['max_issues_per_day']))
    Write-YangStdout ('状态统计: pending=' + $countPending + ' submitted=' + $countSubmitted + ' duplicate=' + $countDuplicate)
    if ($null -ne $warning -and $warning.Length -gt 0) {
        Write-YangStdout ('警告: ' + $warning)
    }
    if ($pending.Count -eq 0) {
        Write-YangStdout '待提交: 无'
        return 0
    }
    Write-YangStdout '待提交:'
    foreach ($entry in $pending) {
        $record = $entry.Record
        $fpVal = Get-MapValueOrDefault $record 'fingerprint' $null
        if (Test-PyTruthy $fpVal) { $fpSource = ConvertTo-PyStr $fpVal } else { $fpSource = ConvertTo-PyStr $entry.Key }
        $fpShort = Get-PyPrefix $fpSource 8
        $category = Get-SanitizedText (ConvertTo-PyStr (Get-MapValueOrDefault $record 'category' 'other'))
        $occVal = Get-MapValueOrDefault $record 'occurrences' $null
        if ((Test-PyInt $occVal) -and -not ($occVal -is [bool])) { $occ = ConvertTo-PyStr $occVal } else { $occ = '1' }
        Write-YangStdout ('  - ' + $fpShort + ' [' + $category + '] ' + $entry.Summary + ' (occurrences=' + $occ + ')')
    }
    return 0
}

function Get-TopHelp {
    return @(
        'usage: skill_feedback.py [-h] {report,setup,flush,status} ...',
        '',
        'yang-skill 自反馈：记录 Skill 自身问题并在授权后提交脱敏 GitHub issue。',
        '',
        'positional arguments:',
        '  {report,setup,flush,status}',
        '    report              记录一条 Skill 自身问题',
        '    setup               显式授权自动提交',
        '    flush               重试待提交反馈',
        '    status              查看本地反馈状态（只读）',
        '',
        'options:',
        '  -h, --help            show this help message and exit'
    )
}

function Get-ReportHelp {
    return @(
        'usage: skill_feedback.py report [-h] [--json] [--dry-run]',
        '                                [--category CATEGORY] [--summary SUMMARY]',
        '                                [--expected EXPECTED] [--actual ACTUAL]',
        '                                [--evidence PATH] [--mode MODE]',
        '                                [--target-profile KEY=VALUE]',
        '',
        'options:',
        '  -h, --help            show this help message and exit',
        '  --json                从 stdin 读取 JSON 对象',
        '  --dry-run             仅校验、脱敏并打印标题/正文',
        '  --category CATEGORY   问题类别: false_positive, false_negative, script_error,',
        '                        doc_conflict, legacy_mapping, template_gap,',
        '                        user_correction, other',
        '  --summary SUMMARY     问题摘要（必填）',
        '  --expected EXPECTED   期望行为',
        '  --actual ACTUAL       实际行为',
        '  --evidence PATH       Skill/仓库相对证据路径，可重复',
        '  --mode MODE           运行模式: audit, design, implement, verify, skip, other',
        '  --target-profile KEY=VALUE',
        '                        目标画像键值；支持逗号分隔或重复传入'
    )
}

function Get-SetupHelp {
    return @(
        'usage: skill_feedback.py setup [-h] [--enable-auto]',
        '',
        'options:',
        '  -h, --help     show this help message and exit',
        '  --enable-auto  启用自动提交（必须显式提供）'
    )
}

function Get-FlushHelp {
    return @(
        'usage: skill_feedback.py flush [-h] [--dry-run]',
        '',
        'options:',
        '  -h, --help  show this help message and exit',
        '  --dry-run   仅打印待提交载荷，不写入不联网'
    )
}

function Get-StatusHelp {
    return @(
        'usage: skill_feedback.py status [-h]',
        '',
        'options:',
        '  -h, --help  show this help message and exit'
    )
}

function Get-CommandOptionSpec {
    param([string]$Command)
    $spec = @{ Values = @(); Flags = @(); Append = @() }
    if ($Command -ceq 'report') {
        $spec.Values = @('--category', '--summary', '--expected', '--actual', '--evidence', '--mode', '--target-profile')
        $spec.Flags = @('--json', '--dry-run', '--help')
        $spec.Append = @('--evidence', '--target-profile')
    } elseif ($Command -ceq 'setup') {
        $spec.Values = @()
        $spec.Flags = @('--enable-auto', '--help')
    } elseif ($Command -ceq 'flush') {
        $spec.Values = @()
        $spec.Flags = @('--dry-run', '--help')
    } elseif ($Command -ceq 'status') {
        $spec.Values = @()
        $spec.Flags = @('--help')
    }
    return $spec
}

function Test-OptionLikeToken {
    param([string]$Token)
    if (-not $Token.StartsWith('-')) { return $false }
    if ($Token -ceq '-') { return $false }
    if ([regex]::IsMatch($Token, '\A-[0-9]+(\.[0-9]+)?\z')) { return $false }
    return $true
}

function Resolve-LongOption {
    param([string]$Name, $Spec)
    $all = @()
    foreach ($v in $Spec.Values) { $all += $v }
    foreach ($f in $Spec.Flags) { $all += $f }
    foreach ($item in $all) {
        if ($item -ceq $Name) { return $item }
    }
    $candidates = @()
    foreach ($item in $all) {
        if ($item.StartsWith($Name)) { $candidates += $item }
    }
    if ($candidates.Count -eq 1) { return $candidates[0] }
    if ($candidates.Count -gt 1) {
        Throw-Feedback ('ambiguous option: ' + $Name + ' could match ' + ($candidates -join ', '))
    }
    return $null
}

function Show-CommandHelp {
    param([string]$Command)
    $lines = $null
    if (-not $Command -or $Command.Length -eq 0) { $lines = Get-TopHelp }
    elseif ($Command -ceq 'report') { $lines = Get-ReportHelp }
    elseif ($Command -ceq 'setup') { $lines = Get-SetupHelp }
    elseif ($Command -ceq 'flush') { $lines = Get-FlushHelp }
    elseif ($Command -ceq 'status') { $lines = Get-StatusHelp }
    foreach ($line in $lines) { Write-YangStdout $line }
}

function Get-ParsedArguments {
    param([string[]]$Argv)
    if ($null -eq $Argv -or $Argv.Count -eq 0) {
        Throw-Feedback 'the following arguments are required: command'
    }
    $first = $Argv[0]
    if ($first -ceq '-h' -or $first -ceq '--help') {
        Show-CommandHelp ''
        return $null
    }
    if ($first.StartsWith('-')) {
        Throw-Feedback 'the following arguments are required: command'
    }
    $command = $first
    if (-not (Test-InList $command @('report', 'setup', 'flush', 'status'))) {
        Throw-Feedback ("argument command: invalid choice: '" + $command + "' (choose from 'report', 'setup', 'flush', 'status')")
    }
    $spec = Get-CommandOptionSpec $command
    $options = New-Obj
    $provided = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::Ordinal)
    if ($command -ceq 'report') {
        $options['json'] = $false
        $options['dry_run'] = $false
    } elseif ($command -ceq 'setup') {
        $options['enable_auto'] = $false
    } elseif ($command -ceq 'flush') {
        $options['dry_run'] = $false
    }
    $appendLists = @{}
    foreach ($name in $spec.Append) {
        $appendLists[$name] = New-List
        $dest = switch ($name) {
            '--evidence' { 'evidence' }
            '--target-profile' { 'target_profile' }
            default { $name.TrimStart('-') }
        }
    }
    $leftovers = New-List
    $i = 1
    while ($i -lt $Argv.Count) {
        $token = [string]$Argv[$i]
        if ($token -ceq '--') {
            [void]$leftovers.Add('--')
            $i++
            while ($i -lt $Argv.Count) {
                [void]$leftovers.Add([string]$Argv[$i])
                $i++
            }
            break
        }
        if ($token.StartsWith('--') -and $token.Length -gt 2) {
            $eq = $token.IndexOf('=')
            if ($eq -ge 0) {
                $rawName = $token.Substring(0, $eq)
                $inlineValue = $token.Substring($eq + 1)
                $hasInline = $true
            } else {
                $rawName = $token
                $inlineValue = $null
                $hasInline = $false
            }
            $optionName = Resolve-LongOption $rawName $spec
            if ($null -eq $optionName) {
                [void]$leftovers.Add($token)
                $i++
                continue
            }
            if ($optionName -ceq '--help') {
                if ($hasInline) {
                    Throw-Feedback ('argument -h/--help: ignored explicit argument ''' + $inlineValue + '''')
                }
                Show-CommandHelp $command
                return $null
            }
            $isFlag = $false
            foreach ($f in $spec.Flags) { if ($f -ceq $optionName) { $isFlag = $true; break } }
            if ($isFlag) {
                if ($hasInline) {
                    Throw-Feedback ('argument ' + $optionName + ': ignored explicit argument ''' + $inlineValue + '''')
                }
                $dest = switch ($optionName) {
                    '--json' { 'json' }
                    '--dry-run' { 'dry_run' }
                    '--enable-auto' { 'enable_auto' }
                    default { $optionName.TrimStart('-') }
                }
                $options[$dest] = $true
                $i++
                continue
            }
            if ($hasInline) {
                $value = $inlineValue
            } else {
                if (($i + 1) -ge $Argv.Count) {
                    Throw-Feedback ('argument ' + $optionName + ': expected one argument')
                }
                $next = [string]$Argv[$i + 1]
                if (Test-OptionLikeToken $next) {
                    Throw-Feedback ('argument ' + $optionName + ': expected one argument')
                }
                $value = $next
                $i++
            }
            if ($appendLists.ContainsKey($optionName)) {
                [void]$appendLists[$optionName].Add($value)
                $dest = switch ($optionName) {
                    '--evidence' { 'evidence' }
                    '--target-profile' { 'target_profile' }
                    default { $optionName.TrimStart('-') }
                }
                $options[$dest] = $appendLists[$optionName]
            } else {
                $dest = switch ($optionName) {
                    '--category' { 'category' }
                    '--summary' { 'summary' }
                    '--expected' { 'expected' }
                    '--actual' { 'actual' }
                    '--mode' { 'mode' }
                    default { $optionName.TrimStart('-') }
                }
                $options[$dest] = $value
            }
            [void]$provided.Add($dest)
            $i++
            continue
        }
        if ($token -ceq '-h') {
            Show-CommandHelp $command
            return $null
        }
        if ($token.StartsWith('-') -and $token.Length -gt 1) {
            [void]$leftovers.Add($token)
            $i++
            continue
        }
        [void]$leftovers.Add($token)
        $i++
    }
    if ($leftovers.Count -gt 0) {
        Throw-Feedback ('unrecognized arguments: ' + ($leftovers -join ' '))
    }
    return [pscustomobject]@{ Command = $command; Options = $options; Provided = $provided }
}

function Invoke-FeedbackMain {
    param([string[]]$Argv)
    $parsed = Get-ParsedArguments $Argv
    if ($null -eq $parsed) { return 0 }
    if ($parsed.Command -ceq 'report') { return (Invoke-ReportCommand $parsed) }
    if ($parsed.Command -ceq 'setup') { return (Invoke-SetupCommand $parsed) }
    if ($parsed.Command -ceq 'flush') { return (Invoke-FlushCommand $parsed) }
    if ($parsed.Command -ceq 'status') { return (Invoke-StatusCommand $parsed) }
    Throw-Feedback '未知子命令'
    return 2
}

$exitCode = 1
try {
    $argvList = @()
    if ($null -ne $args) { $argvList = @($args | ForEach-Object { [string]$_ }) }
    $exitCode = Invoke-FeedbackMain $argvList
} catch {
    $ex = $_.Exception
    if (Test-ExceptionKind $ex 'feedback') {
        Write-YangStderr (Get-SanitizedError $ex.Message)
        $exitCode = 2
    } else {
        Write-YangStderr (Get-SanitizedError ('操作失败: ' + $ex.GetType().Name + ': ' + $ex.Message))
        $exitCode = 1
    }
}
exit $exitCode
