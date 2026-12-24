# Windows PowerShell 5.1+ port of notify_state.py (no Python runtime dependency).
# Local bookkeeping only: never calls Feishu and never writes requirements.

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\yang_common.ps1')
Initialize-YangIo

$script:StateEnv = 'YANG_CHANGE_NOTIFICATION_HOME'
$script:MaxTargets = 5
$script:MaxKeyChars = 50
$script:MaxSystemUrlChars = 500
$script:SystemUrlCharsRegex = [regex]::new('\A[A-Za-z0-9._~:/?#@!$&*+,;=%-]+\z')
$script:SensitiveQueryRegex = [regex]::new('(?:^|[?&])(?:access_token|token|password|passwd|secret|signature)=', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
$script:OriginRegex = [regex]::new('\Ahttps://([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+)\z')
$script:SafeIdRegex = [regex]::new('\A[A-Za-z0-9_-]+\z')
$script:SchemeRegex = [regex]::new('\A[A-Za-z][A-Za-z0-9+.-]*\z')
$script:FeishuSuffixes = @('feishu.cn', 'larksuite.com', 'larkoffice.com')

function Throw-Error {
    param([string]$Message)
    throw (New-Object System.Exception($Message))
}

function New-Obj {
    return (New-Object System.Collections.Specialized.OrderedDictionary ([System.StringComparer]::Ordinal))
}

function New-List {
    $list = New-Object System.Collections.ArrayList
    return ,$list
}

function New-StringSet {
    return (New-Obj)
}

function New-StringList {
    param([string[]]$Items)
    $list = New-Object System.Collections.ArrayList
    if ($null -ne $Items) {
        foreach ($item in $Items) { [void]$list.Add($item) }
    }
    return ,$list
}

function Test-Obj {
    param($Value)
    return ($Value -is [System.Collections.IDictionary])
}

function Test-List {
    param($Value)
    return ($Value -is [System.Collections.ArrayList])
}

function Get-ObjVal {
    param($Object, [string]$Key)
    if ($null -eq $Object -or -not ($Object -is [System.Collections.IDictionary])) { return $null }
    if (-not $Object.Contains($Key)) { return $null }
    $value = $Object[$Key]
    if ($null -ne $value -and ($value -is [System.Collections.IEnumerable]) -and -not ($value -is [string])) {
        return ,$value
    }
    return $value
}

function Test-StrEq {
    param($Left, $Right)
    return (
        ($Left -is [string]) -and ($Right -is [string]) -and
        [string]::Equals($Left, $Right, [System.StringComparison]::Ordinal)
    )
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

function Trim-Py {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    $start = 0
    $end = $Text.Length
    while ($start -lt $end -and (Test-PyWhitespace ([int]$Text[$start]))) { $start++ }
    while ($end -gt $start -and (Test-PyWhitespace ([int]$Text[$end - 1]))) { $end-- }
    if ($start -eq 0 -and $end -eq $Text.Length) { return $Text }
    return $Text.Substring($start, $end - $start)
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

function Test-PyTruthy {
    param($Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return [bool]$Value }
    if ($Value -is [string]) { return ($Value.Length -gt 0) }
    if (Test-YangNumber $Value) { return ($Value -ne 0) }
    if ($Value -is [System.Collections.IDictionary]) { return ($Value.Count -gt 0) }
    if ($Value -is [System.Collections.ArrayList]) { return ($Value.Count -gt 0) }
    return $true
}

function Test-PyNumber {
    param($Value)
    return (Test-YangNumber $Value)
}

function ConvertFrom-YangNative {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $obj = New-Obj
        foreach ($prop in @(Get-YangObjectProperties $Value)) {
            $child = ConvertFrom-YangNative $prop.Value
            $obj[$prop.Name] = $child
        }
        return $obj
    }
    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $Value) {
            $child = ConvertFrom-YangNative $item
            [void]$list.Add($child)
        }
        return ,$list
    }
    return $Value
}

function Parse-JsonDocument {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { $Text = '' }
    if ([regex]::IsMatch($Text, '\A[ \t\r\n]*\z')) {
        Throw-Error 'Expecting value: line 1 column 1 (char 0)'
    }
    $isArray = [regex]::IsMatch($Text, '\A[ \t\r\n]*\[')
    try {
        $parsed = $Text | ConvertFrom-Json -ErrorAction Stop
    } catch {
        Throw-Error $_.Exception.Message
    }
    $converted = ConvertFrom-YangNative $parsed
    return [pscustomobject]@{ IsArray = $isArray; Value = $converted }
}

function Read-InputFileRaw {
    param([string]$Path)
    if (-not [System.IO.File]::Exists($Path) -and -not [System.IO.Directory]::Exists($Path)) {
        Throw-Error ("无法读取输入: [Errno 2] No such file or directory: '" + $Path + "'")
    }
    try {
        return (Read-YangTextFile $Path)
    } catch {
        Throw-Error ("无法读取输入: " + $_.Exception.Message)
    }
}

function Read-InputJsonArg {
    param([string]$Value)
    $raw = $null
    if ($Value -ceq '-') {
        try { $raw = Read-YangStdin } catch { Throw-Error ("无法读取输入: " + $_.Exception.Message) }
    } elseif ($Value.StartsWith('@')) {
        $path = $Value.Substring(1)
        $raw = Read-InputFileRaw $path
    } else {
        $raw = $Value
    }
    try {
        $doc = Parse-JsonDocument $raw
    } catch {
        Throw-Error ("无法读取输入: " + $_.Exception.Message)
    }
    return $doc
}

function Read-InputJsonFile {
    param([string]$Spec)
    $raw = $null
    if ($Spec -ceq '-') {
        try { $raw = Read-YangStdin } catch { Throw-Error ("无法读取输入: " + $_.Exception.Message) }
    } else {
        $raw = Read-InputFileRaw $Spec
    }
    try {
        $doc = Parse-JsonDocument $raw
    } catch {
        Throw-Error ("无法读取输入: " + $_.Exception.Message)
    }
    return $doc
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

function Normalize-WindowsPath {
    param([AllowNull()][string]$InputPath)
    if ($null -eq $InputPath) { $InputPath = '' }
    $p = $InputPath.Replace('/', '\')
    if ($p.Length -eq 0) { return '.' }

    $prefix = ''
    $drive = ''
    $rest = $p

    if ($p.StartsWith('\\')) {
        $count = 0
        while ($count -lt $p.Length -and $p[$count] -eq '\') { $count++ }
        $prefix = $p.Substring(0, $count)
        $rest = $p.Substring($count)
    } elseif ($p.Length -ge 2 -and [char]::IsLetter($p[0]) -and $p[1] -eq ':') {
        $drive = $p.Substring(0, 2)
        $rest = $p.Substring(2)
    }

    $rooted = $false
    if ($rest.StartsWith('\')) {
        $rooted = $true
        while ($rest.StartsWith('\')) { $rest = $rest.Substring(1) }
    }

    $segments = New-List
    foreach ($part in $rest.Split([char]'\')) {
        if ($part.Length -eq 0 -or $part -ceq '.') { continue }
        [void]$segments.Add($part)
    }
    $joined = ''
    for ($i = 0; $i -lt $segments.Count; $i++) {
        if ($i -gt 0) { $joined += '\' }
        $joined += $segments[$i]
    }

    if ($prefix.Length -gt 0) {
        if ($joined.Length -eq 0) { return $prefix }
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

function Get-StateDir {
    $override = Get-YangEnv $script:StateEnv
    if ($override) {
        return (Normalize-WindowsPath (Expand-TildePath $override))
    }
    $base = Get-YangEnv 'LOCALAPPDATA'
    if (-not $base) {
        $base = (Get-UserHomeDir) + '\AppData\Local'
    }
    return (Normalize-WindowsPath ($base + '\yang-skill\change-notification'))
}

function Get-StatePath {
    $dir = Get-StateDir
    if ($dir.EndsWith('\')) { return (Normalize-WindowsPath ($dir + 'state.json')) }
    return (Normalize-WindowsPath ($dir + '\state.json'))
}

function New-EmptyState {
    $state = New-Obj
    $state['schema'] = 1
    $state['profiles'] = New-Obj
    $state['deliveries'] = New-List
    $state['last_targets'] = New-List
    $state['last_notified_at'] = New-Obj
    return $state
}

function Read-StateText {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Load-State {
    $path = Get-StatePath
    if (-not [System.IO.File]::Exists($path) -and -not [System.IO.Directory]::Exists($path)) {
        return (New-EmptyState)
    }
    try {
        $raw = Read-StateText $path
    } catch {
        Throw-Error ("无法读取状态文件 " + $path + ": " + $_.Exception.Message)
    }
    try {
        $doc = Parse-JsonDocument $raw
    } catch {
        Throw-Error ("无法读取状态文件 " + $path + ": " + $_.Exception.Message)
    }
    if ($doc.IsArray -or -not (Test-Obj $doc.Value)) {
        Throw-Error '状态文件格式无效：根节点必须是对象'
    }
    $state = $doc.Value
    if (-not $state.Contains('schema')) { $state['schema'] = 1 }
    if (-not $state.Contains('profiles')) { $state['profiles'] = New-Obj }
    if (-not $state.Contains('deliveries')) { $state['deliveries'] = New-List }
    if (-not $state.Contains('last_targets')) { $state['last_targets'] = New-List }
    if (-not $state.Contains('last_notified_at')) { $state['last_notified_at'] = New-Obj }
    if (
        -not (Test-Obj $state['profiles']) -or
        -not (Test-List $state['deliveries']) -or
        -not (Test-List $state['last_targets']) -or
        -not (Test-Obj $state['last_notified_at'])
    ) {
        Throw-Error '状态文件结构无效'
    }
    return $state
}

function Save-State {
    param($State)
    $dir = Get-StateDir
    $path = Get-StatePath
    $content = (ConvertTo-YangJson $State 'pretty') + "`n"
    try {
        # Local workaround for Write-YangTextFileAtomic: its File.Replace(..., $null)
        # throws "The path is not of a legal form" on Windows PowerShell 5.1 when the
        # destination already exists. Use an explicit backup path instead.
        $full = [System.IO.Path]::GetFullPath($path)
        $fullDir = [System.IO.Path]::GetDirectoryName($full)
        if ($fullDir -and -not [System.IO.Directory]::Exists($fullDir)) {
            [void][System.IO.Directory]::CreateDirectory($fullDir)
        }
        $token = [System.Guid]::NewGuid().ToString('N')
        $tmp = [System.IO.Path]::Combine($fullDir, 'state.' + $token + '.tmp')
        $backup = [System.IO.Path]::Combine($fullDir, 'state.' + $token + '.bak')
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        try {
            [System.IO.File]::WriteAllText($tmp, $content, $utf8)
            if ([System.IO.File]::Exists($full)) {
                [System.IO.File]::Replace($tmp, $full, $backup)
                if ([System.IO.File]::Exists($backup)) {
                    try { [System.IO.File]::Delete($backup) } catch { }
                }
            } else {
                [System.IO.File]::Move($tmp, $full)
            }
        } catch {
            if ([System.IO.File]::Exists($tmp)) { try { [System.IO.File]::Delete($tmp) } catch { } }
            throw
        }
    } catch {
        Throw-Error ("无法读取输入: " + $_.Exception.Message)
    }
}

function Get-UtcNow {
    return [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
}

function Require-NonemptyString {
    param($Value, [string]$Name)
    if (-not ($Value -is [string])) { Throw-Error ($Name + ' 必须是非空字符串') }
    $trimmed = Trim-Py $Value
    if ($trimmed.Length -eq 0) { Throw-Error ($Name + ' 必须是非空字符串') }
    return $trimmed
}

function Get-OptionalStr {
    param($Value, [string]$Name)
    if ($null -eq $Value) { return '' }
    if (-not ($Value -is [string])) { Throw-Error ($Name + ' 必须是字符串') }
    return (Trim-Py $Value)
}

function Get-ObjNonempty {
    param($Object, [string]$Key, [string]$Name)
    return (Require-NonemptyString (Get-ObjVal $Object $Key) $Name)
}

function Get-ObjOptionalStr {
    param($Object, [string]$Key, [string]$Name)
    return (Get-OptionalStr (Get-ObjVal $Object $Key) $Name)
}

function Test-InList {
    param([string]$Value, [string[]]$Allowed)
    foreach ($item in $Allowed) {
        if ([string]::Equals($Value, $item, [System.StringComparison]::Ordinal)) { return $true }
    }
    return $false
}

function Split-CsvValue {
    param($Value)
    $items = New-List
    if ($null -eq $Value) {
        $empty = New-List
        return ,$empty
    }
    if ($Value -is [string]) {
        foreach ($part in $Value.Split([char]',')) { [void]$items.Add($part) }
    } elseif (Test-List $Value) {
        foreach ($item in $Value) {
            if (-not ($item -is [string])) { Throw-Error '列表项必须是字符串' }
            [void]$items.Add($item)
        }
    } elseif ($Value -is [bool]) {
        $text = if ($Value) { 'True' } else { 'False' }
        foreach ($part in $text.Split([char]',')) { [void]$items.Add($part) }
    } elseif (Test-YangNumber $Value) {
        $text = ConvertTo-YangNumberText $Value
        foreach ($part in $text.Split([char]',')) { [void]$items.Add($part) }
    } elseif ($Value -is [System.Collections.IDictionary]) {
        $text = ConvertTo-YangJson $Value 'spaced'
        foreach ($part in $text.Split([char]',')) { [void]$items.Add($part) }
    } else {
        foreach ($part in ([string]$Value).Split([char]',')) { [void]$items.Add($part) }
    }
    $result = New-List
    $seen = New-StringSet
    foreach ($item in $items) {
        $cleaned = Trim-Py $item
        if ($cleaned.Length -gt 0 -and -not $seen.Contains($cleaned)) {
            $seen[$cleaned] = $true
            [void]$result.Add($cleaned)
        }
    }
    return ,$result
}

function Test-ListContainsOrdinal {
    param($List, [string]$Value)
    foreach ($item in $List) {
        if ($item -is [string] -and [string]::Equals($item, $Value, [System.StringComparison]::Ordinal)) {
            return $true
        }
    }
    return $false
}

function Sort-OrdinalStrings {
    param($List)
    $arr = New-List
    foreach ($item in $List) { [void]$arr.Add([string]$item) }
    for ($i = 1; $i -lt $arr.Count; $i++) {
        $current = $arr[$i]
        $j = $i - 1
        while ($j -ge 0 -and [string]::CompareOrdinal([string]$arr[$j], [string]$current) -gt 0) {
            $arr[$j + 1] = $arr[$j]
            $j--
        }
        $arr[$j + 1] = $current
    }
    return ,$arr
}

function Test-SafeId {
    param($Value)
    if (-not ($Value -is [string])) { return $false }
    return $script:SafeIdRegex.IsMatch($Value)
}

function Test-ValidOrigin {
    param($Value)
    if (-not ($Value -is [string])) { return $false }
    $match = $script:OriginRegex.Match($Value)
    if (-not $match.Success) { return $false }
    $hostName = $match.Groups[1].Value.ToLowerInvariant()
    foreach ($suffix in $script:FeishuSuffixes) {
        if ([string]::Equals($hostName, $suffix, [System.StringComparison]::Ordinal)) { return $true }
        if ($hostName.EndsWith('.' + $suffix, [System.StringComparison]::Ordinal)) { return $true }
    }
    return $false
}

function Validate-SystemUrl {
    param($Value, [string]$Name = 'system_url')
    if ($null -eq $Value) { return '' }
    if (-not ($Value -is [string])) { Throw-Error ($Name + ' 必须是字符串') }
    $url = Trim-Py $Value
    if ($url.Length -eq 0) { return '' }
    if ((Get-PyLength $url) -gt $script:MaxSystemUrlChars) {
        Throw-Error ($Name + ' 超过 500 字符上限')
    }
    if (-not $script:SystemUrlCharsRegex.IsMatch($url)) {
        Throw-Error ($Name + ' 含有不允许的字符，必须是规范的 http(s) 链接')
    }
    $colon = $url.IndexOf(':')
    $scheme = ''
    $rest = $url
    if ($colon -gt 0) {
        $prefix = $url.Substring(0, $colon)
        if ($script:SchemeRegex.IsMatch($prefix)) {
            $scheme = $prefix.ToLowerInvariant()
            $rest = $url.Substring($colon + 1)
        }
    }
    $badPrefixMessage = $Name + ' 必须是 http:// 或 https:// 开头的系统访问地址，且不能包含账号密码'
    if (($scheme -cne 'http' -and $scheme -cne 'https') -or -not $rest.StartsWith('//', [System.StringComparison]::Ordinal)) {
        Throw-Error $badPrefixMessage
    }
    $afterSlashes = $rest.Substring(2)
    $delimiter = $afterSlashes.IndexOfAny([char[]]'/?#')
    if ($delimiter -ge 0) {
        $netloc = $afterSlashes.Substring(0, $delimiter)
        $remaining = $afterSlashes.Substring($delimiter)
    } else {
        $netloc = $afterSlashes
        $remaining = ''
    }
    if ($netloc.Length -eq 0 -or $netloc.IndexOf('@') -ge 0) { Throw-Error $badPrefixMessage }
    $colonInNetloc = $netloc.IndexOf(':')
    if ($colonInNetloc -ge 0) {
        $hostPart = $netloc.Substring(0, $colonInNetloc)
    } else {
        $hostPart = $netloc
    }
    if ($hostPart.Length -eq 0) { Throw-Error $badPrefixMessage }

    $beforeHash = $remaining
    $hashIndex = $remaining.IndexOf('#')
    if ($hashIndex -ge 0) { $beforeHash = $remaining.Substring(0, $hashIndex) }
    $query = ''
    $queryIndex = $beforeHash.IndexOf('?')
    if ($queryIndex -ge 0) { $query = $beforeHash.Substring($queryIndex + 1) }
    if ($script:SensitiveQueryRegex.IsMatch($query)) {
        Throw-Error ($Name + ' 不能包含令牌、密码或签名参数')
    }
    return $url
}

function Test-ProfileKeyAllowed {
    param([string]$Key)
    $allowed = @(
        'source_kind', 'locator', 'title_field', 'completion_field',
        'completion_kind', 'completion_value', 'notes', 'system_url',
        'notified_record_ids', 'created_at', 'updated_at'
    )
    foreach ($item in $allowed) {
        if ([string]::Equals($Key, $item, [System.StringComparison]::Ordinal)) { return $true }
    }
    return $false
}

function Validate-Profile {
    param($Config)
    if (-not (Test-Obj $Config)) { Throw-Error 'profile 必须是 JSON 对象' }
    $extra = New-List
    foreach ($key in $Config.Keys) {
        $keyText = [string]$key
        if (-not (Test-ProfileKeyAllowed $keyText)) { [void]$extra.Add($keyText) }
    }
    if ($extra.Count -gt 0) {
        $sorted = Sort-OrdinalStrings $extra
        Throw-Error ('profile 包含未知字段: ' + ($sorted -join ', '))
    }

    $sourceKind = Get-ObjNonempty $Config 'source_kind' 'source_kind'

    $locatorRaw = $null
    if ($Config.Contains('locator')) { $locatorRaw = $Config['locator'] }
    if ($null -eq $locatorRaw) { $locatorRaw = New-Obj }
    if (-not (Test-Obj $locatorRaw)) { Throw-Error 'locator 必须是对象' }
    $locator = New-Obj
    foreach ($rawKey in $locatorRaw.Keys) {
        if (-not ($rawKey -is [string]) -or (Trim-Py $rawKey).Length -eq 0) {
            Throw-Error 'locator 的键必须是非空字符串'
        }
        $rawValue = $locatorRaw[$rawKey]
        if (-not ($rawValue -is [string])) {
            Throw-Error ('locator.' + $rawKey + ' 必须是字符串')
        }
        $trimmedValue = Trim-Py $rawValue
        if ($trimmedValue.Length -gt 0) {
            $locator[(Trim-Py $rawKey)] = $trimmedValue
        }
    }

    if ($sourceKind -ceq 'base') {
        if (-not $locator.Contains('base_token')) {
            Throw-Error 'source_kind=base 时 locator 必须包含 base_token'
        }
        if (-not $locator.Contains('table_id')) {
            Throw-Error 'source_kind=base 时 locator 必须包含 table_id'
        }
        if ($locator.Contains('origin') -and -not (Test-ValidOrigin $locator['origin'])) {
            Throw-Error 'locator.origin 必须是 https://<飞书租户域名>（仅协议与域名，不含路径或查询参数）'
        }
        if ($locator.Contains('view_id') -and -not (Test-SafeId $locator['view_id'])) {
            Throw-Error 'locator.view_id 只能包含字母、数字、下划线和连字符'
        }
    } elseif ($sourceKind -ceq 'sheet') {
        if (-not $locator.Contains('spreadsheet_token')) {
            Throw-Error 'source_kind=sheet 时 locator 必须包含 spreadsheet_token'
        }
        if (-not $locator.Contains('sheet_id')) {
            Throw-Error 'source_kind=sheet 时 locator 必须包含 sheet_id'
        }
    }

    $titleField = ''
    $completionField = ''
    $kind = $null
    if ($sourceKind -ceq 'manual') {
        $titleField = Get-ObjOptionalStr $Config 'title_field' 'title_field'
        if ($titleField.Length -eq 0) { $titleField = '需求标题' }
        $completionField = Get-ObjOptionalStr $Config 'completion_field' 'completion_field'
        if ($completionField.Length -eq 0) { $completionField = '完成' }
        $kindRaw = Get-ObjVal $Config 'completion_kind'
        if (Test-PyTruthy $kindRaw) { $kind = $kindRaw } else { $kind = 'checkbox' }
    } else {
        $titleField = Get-ObjNonempty $Config 'title_field' 'title_field'
        $completionField = Get-ObjNonempty $Config 'completion_field' 'completion_field'
        $kind = Get-ObjVal $Config 'completion_kind'
    }
    if (-not ($kind -is [string]) -or -not (Test-InList $kind @('checkbox', 'select', 'text'))) {
        Throw-Error 'completion_kind 必须是 checkbox、select 或 text'
    }

    $valueRaw = ''
    if ($Config.Contains('completion_value')) { $valueRaw = $Config['completion_value'] }
    if ($kind -ceq 'checkbox') {
        if ($null -eq $valueRaw -or ($valueRaw -is [string] -and (Trim-Py $valueRaw).Length -eq 0)) {
            $value = 'true'
        } elseif (-not ($valueRaw -is [string])) {
            Throw-Error 'completion_value 必须是字符串'
        } else {
            $value = (Trim-Py $valueRaw).ToLowerInvariant()
        }
    } else {
        $value = Require-NonemptyString $valueRaw 'completion_value'
    }

    $notes = Get-ObjOptionalStr $Config 'notes' 'notes'
    $systemUrl = Validate-SystemUrl (Get-ObjVal $Config 'system_url') 'system_url'

    $profile = New-Obj
    $profile['source_kind'] = $sourceKind
    $profile['locator'] = $locator
    $profile['title_field'] = $titleField
    $profile['completion_field'] = $completionField
    $profile['completion_kind'] = $kind
    $profile['completion_value'] = $value
    $profile['notes'] = $notes
    $profile['system_url'] = $systemUrl
    return $profile
}

function Build-RecordUrl {
    param($Prof, [string]$RecordId)
    if (-not (Test-Obj $Prof)) { return $null }
    if (-not (Test-StrEq (Get-ObjVal $Prof 'source_kind') 'base')) { return $null }
    if (-not (Test-SafeId $RecordId)) { return $null }
    $locator = Get-ObjVal $Prof 'locator'
    if (-not (Test-Obj $locator)) { return $null }
    $origin = Get-ObjVal $locator 'origin'
    $baseToken = Get-ObjVal $locator 'base_token'
    $tableId = Get-ObjVal $locator 'table_id'
    if (-not ($origin -is [string]) -or $origin.Length -eq 0) { return $null }
    if (-not ($baseToken -is [string]) -or $baseToken.Length -eq 0) { return $null }
    if (-not ($tableId -is [string]) -or $tableId.Length -eq 0) { return $null }
    if (-not (Test-ValidOrigin $origin)) { return $null }
    if (-not (Test-SafeId $baseToken) -or -not (Test-SafeId $tableId)) { return $null }
    $hasView = $locator.Contains('view_id')
    $viewId = $null
    if ($hasView) { $viewId = $locator['view_id'] }
    if ($hasView -and $null -ne $viewId) {
        if (-not ($viewId -is [string]) -or -not (Test-SafeId $viewId)) { return $null }
    }
    $url = $origin + '/base/' + $baseToken + '?table=' + $tableId
    if ($hasView -and ($viewId -is [string]) -and $viewId.Length -gt 0) {
        $url += '&view=' + $viewId
    }
    $url += '&record=' + $RecordId
    return $url
}

function Test-OptionalStrValue {
    param($Value, [string]$Name)
    return (Get-OptionalStr $Value $Name)
}

function Get-KeyArgs {
    param($Options)
    $project = Require-NonemptyString $Options['project'] 'project'
    $contentHash = Require-NonemptyString $Options['content_hash'] 'content_hash'
    $targetType = $Options['target_type']
    if (-not ($targetType -is [string]) -or -not (Test-InList $targetType @('user', 'group'))) {
        Throw-Error "target_type 必须是 'user' 或 'group'"
    }
    $targetId = Require-NonemptyString $Options['target_id'] 'target_id'
    return [pscustomobject]@{
        Project = $project
        ContentHash = $contentHash
        TargetType = $targetType
        TargetId = $targetId
    }
}

function Test-DeliveryMatches {
    param($Item, $KeyInfo)
    if (-not (Test-Obj $Item)) { return $false }
    if (-not (Test-StrEq (Get-ObjVal $Item 'project') $KeyInfo.Project)) { return $false }
    if (-not (Test-StrEq (Get-ObjVal $Item 'content_hash') $KeyInfo.ContentHash)) { return $false }
    if (-not (Test-StrEq (Get-ObjVal $Item 'target_type') $KeyInfo.TargetType)) { return $false }
    if (-not (Test-StrEq (Get-ObjVal $Item 'target_id') $KeyInfo.TargetId)) { return $false }
    return $true
}

function Test-DeliveryStatusFailed {
    param($Item)
    if (-not (Test-Obj $Item)) { return $false }
    $status = Get-ObjVal $Item 'status'
    return (Test-StrEq $status 'failed')
}

function Cmd-Status {
    $state = Load-State
    $profiles = $state['profiles']
    $keys = New-List
    foreach ($k in $profiles.Keys) { [void]$keys.Add([string]$k) }
    $sortedKeys = Sort-OrdinalStrings $keys
    $outProfiles = New-Obj
    foreach ($project in $sortedKeys) {
        $prof = $profiles[$project]
        if (-not (Test-Obj $prof)) { continue }
        $summary = New-Obj
        foreach ($field in @('source_kind', 'locator', 'title_field', 'completion_field', 'completion_kind', 'completion_value', 'notes', 'system_url')) {
            if ($prof.Contains($field)) { $summary[$field] = $prof[$field] } else { $summary[$field] = $null }
        }
        $watermark = Get-ObjVal $prof 'notified_record_ids'
        if (Test-List $watermark) { $summary['notified_count'] = $watermark.Count } else { $summary['notified_count'] = 0 }
        if ($prof.Contains('updated_at')) { $summary['updated_at'] = $prof['updated_at'] } else { $summary['updated_at'] = $null }
        $outProfiles[$project] = $summary
    }
    $result = New-Obj
    $result['ok'] = $true
    $result['state_dir'] = Get-StateDir
    $result['profiles'] = $outProfiles
    $result['delivery_count'] = $state['deliveries'].Count
    $result['last_targets'] = $state['last_targets']
    $result['last_notified_at'] = $state['last_notified_at']
    return $result
}

function Cmd-ProfileGet {
    param($Options)
    $project = Require-NonemptyString $Options['project'] 'project'
    $state = Load-State
    $prof = $null
    if ($state['profiles'].Contains($project)) { $prof = $state['profiles'][$project] }
    $result = New-Obj
    $result['ok'] = $true
    if (-not (Test-Obj $prof)) {
        $result['found'] = $false
        $result['project'] = $project
        return $result
    }
    $result['found'] = $true
    $result['project'] = $project
    $result['profile'] = $prof
    return $result
}

function Cmd-ProfileSet {
    param($Options)
    $project = Require-NonemptyString $Options['project'] 'project'
    $configDoc = Read-InputJsonArg $Options['json']
    $configProf = Validate-Profile $configDoc.Value
    $state = Load-State
    $existing = $null
    if ($state['profiles'].Contains($project)) { $existing = $state['profiles'][$project] }
    $kept = New-List
    if ((Test-Obj $existing) -and -not $Options['reset_watermark']) {
        $rawWatermark = Get-ObjVal $existing 'notified_record_ids'
        $kept = Split-CsvValue $rawWatermark
    }
    $now = Get-UtcNow
    $profile = $configProf
    $profile['notified_record_ids'] = $kept
    if (Test-Obj $existing) {
        if ($existing.Contains('created_at')) {
            $profile['created_at'] = $existing['created_at']
        } else {
            $profile['created_at'] = $now
        }
    } else {
        $profile['created_at'] = $now
    }
    $profile['updated_at'] = $now
    $state['profiles'][$project] = $profile
    Save-State $state
    $result = New-Obj
    $result['ok'] = $true
    $result['project'] = $project
    $result['profile'] = $profile
    $result['watermark_kept'] = $kept.Count
    $result['watermark_reset'] = [bool]$Options['reset_watermark']
    return $result
}

function Cmd-Baseline {
    param($Options)
    $project = Require-NonemptyString $Options['project'] 'project'
    $state = Load-State
    $prof = $null
    if ($state['profiles'].Contains($project)) { $prof = $state['profiles'][$project] }
    if (-not (Test-Obj $prof)) { Throw-Error ('项目尚无 profile: ' + $project) }
    $current = Split-CsvValue (Get-ObjVal $prof 'notified_record_ids')
    $added = New-List
    $requested = Split-CsvValue $Options['record_ids']
    foreach ($recordId in $requested) {
        if (-not (Test-ListContainsOrdinal $current $recordId)) {
            [void]$current.Add($recordId)
            [void]$added.Add($recordId)
        }
    }
    $prof['notified_record_ids'] = $current
    $prof['updated_at'] = Get-UtcNow
    Save-State $state
    $result = New-Obj
    $result['ok'] = $true
    $result['project'] = $project
    $result['added'] = $added
    $result['notified_count'] = $current.Count
    return $result
}

function Cmd-Pending {
    param($Options)
    $project = Require-NonemptyString $Options['project'] 'project'
    $state = Load-State
    $prof = $null
    if ($state['profiles'].Contains($project)) { $prof = $state['profiles'][$project] }
    if (-not (Test-Obj $prof)) { Throw-Error ('项目尚无 profile: ' + $project) }
    $recordsDoc = Read-InputJsonFile $Options['records']
    if (-not $recordsDoc.IsArray) { Throw-Error 'records 必须是 JSON 数组' }
    $notifiedList = Split-CsvValue (Get-ObjVal $prof 'notified_record_ids')
    $notified = New-StringSet
    foreach ($rid in $notifiedList) { $notified[$rid] = $true }
    $completedCount = 0
    $alreadyNotified = 0
    $pending = New-List
    $records = $recordsDoc.Value
    $index = 0
    foreach ($item in $records) {
        $index++
        $where = 'records[' + $index + ']'
        if (-not (Test-Obj $item)) { Throw-Error ($where + ' 必须是对象') }
        $recordId = Require-NonemptyString (Get-ObjVal $item 'record_id') ($where + '.record_id')
        $title = Get-ObjVal $item 'title'
        if (-not ($title -is [string])) { Throw-Error ($where + '.title 必须是字符串') }
        $completed = Get-ObjVal $item 'completed'
        if (-not ($completed -is [bool])) { Throw-Error ($where + '.completed 必须是布尔值') }
        if (-not $completed) { continue }
        $completedCount++
        if ($notified.Contains($recordId)) {
            $alreadyNotified++
            continue
        }
        $entry = New-Obj
        $entry['record_id'] = $recordId
        $entry['title'] = $title
        $url = Build-RecordUrl $prof $recordId
        if ($url) { $entry['record_url'] = $url }
        [void]$pending.Add($entry)
    }
    $systemUrl = ''
    $systemRaw = Get-ObjVal $prof 'system_url'
    if ($systemRaw -is [string]) { $systemUrl = $systemRaw }
    $result = New-Obj
    $result['ok'] = $true
    $result['project'] = $project
    $result['system_url'] = $systemUrl
    $result['completed_count'] = $completedCount
    $result['already_notified_count'] = $alreadyNotified
    $result['pending_count'] = $pending.Count
    $result['pending'] = $pending
    return $result
}

function Cmd-Key {
    param($Options)
    $keyInfo = Get-KeyArgs $Options
    $joined = $keyInfo.Project + [char]0 + $keyInfo.ContentHash + [char]0 + $keyInfo.TargetType + [char]0 + $keyInfo.TargetId
    $digest = Get-YangSha256Hex $joined
    $key = 'dcn-' + $digest.Substring(0, 20)
    $result = New-Obj
    $result['ok'] = $true
    $result['idempotency_key'] = $key
    $result['length'] = Get-PyLength $key
    return $result
}

function Cmd-CheckDuplicate {
    param($Options)
    $keyInfo = Get-KeyArgs $Options
    $state = Load-State
    $delivery = $null
    foreach ($item in $state['deliveries']) {
        if ((Test-DeliveryMatches $item $keyInfo) -and -not (Test-DeliveryStatusFailed $item)) {
            $delivery = $item
        }
    }
    $result = New-Obj
    $result['ok'] = $true
    $result['duplicate'] = ($null -ne $delivery)
    $result['blocked'] = ($null -ne $delivery)
    if ($null -ne $delivery) {
        if ($delivery.Contains('status')) { $result['status'] = $delivery['status'] } else { $result['status'] = $null }
        $result['delivery'] = $delivery
    } else {
        $result['status'] = $null
        $result['delivery'] = $null
    }
    return $result
}

function Cmd-Record {
    param($Options)
    $keyInfo = Get-KeyArgs $Options
    $status = $Options['status']
    if (-not ($status -is [string]) -or -not (Test-InList $status @('pending', 'sent', 'unknown', 'failed'))) {
        Throw-Error 'status 必须是 pending、sent、unknown 或 failed'
    }
    $idempotencyKey = Require-NonemptyString $Options['idempotency_key'] 'idempotency_key'
    if ((Get-PyLength $idempotencyKey) -gt $script:MaxKeyChars) {
        Throw-Error 'idempotency_key 超过 50 字符上限'
    }
    $messageId = Get-OptionalStr $Options['message_id'] 'message_id'
    $chatId = Get-OptionalStr $Options['chat_id'] 'chat_id'
    $targetLabel = Get-OptionalStr $Options['target_label'] 'target_label'
    if ($status -ceq 'sent' -and $messageId.Length -eq 0) {
        Throw-Error 'status=sent 时必须提供 message_id'
    }
    $recordIds = Split-CsvValue $Options['record_ids']
    $questionKeys = Split-CsvValue $Options['question_keys']

    $state = Load-State
    $now = Get-UtcNow
    $existing = $null
    foreach ($item in $state['deliveries']) {
        if ((Test-DeliveryMatches $item $keyInfo) -and (Test-StrEq (Get-ObjVal $item 'idempotency_key') $idempotencyKey)) {
            $existing = $item
        }
    }
    $idempotent = $false
    $watermarkAdded = New-List
    $record = $null
    $allRecordIds = New-List

    if ($null -ne $existing) {
        $previous = Get-ObjVal $existing 'status'
        if (Test-StrEq $previous 'sent') {
            if ($status -ceq 'sent' -and (Test-StrEq $messageId (Get-ObjVal $existing 'message_id'))) {
                $early = New-Obj
                $early['ok'] = $true
                $early['idempotent'] = $true
                $early['delivery'] = $existing
                $early['watermark_added'] = New-List
                return $early
            }
            Throw-Error '该目标已有成功回执，禁止覆盖或重复记录'
        }
        if ($status -ceq 'pending' -and (Test-StrEq $previous 'pending')) { $idempotent = $true }
        $mergedRecordIds = Split-CsvValue (Get-ObjVal $existing 'record_ids')
        foreach ($rid in $recordIds) {
            if (-not (Test-ListContainsOrdinal $mergedRecordIds $rid)) { [void]$mergedRecordIds.Add($rid) }
        }
        $mergedQuestionKeys = Split-CsvValue (Get-ObjVal $existing 'question_keys')
        foreach ($qk in $questionKeys) {
            if (-not (Test-ListContainsOrdinal $mergedQuestionKeys $qk)) { [void]$mergedQuestionKeys.Add($qk) }
        }
        if (-not $idempotent) {
            $existing['status'] = $status
            $existing['updated_at'] = $now
            if ($messageId.Length -gt 0) { $existing['message_id'] = $messageId }
            if ($chatId.Length -gt 0) { $existing['chat_id'] = $chatId }
            if ($targetLabel.Length -gt 0) { $existing['target_label'] = $targetLabel }
            $existing['record_ids'] = $mergedRecordIds
            $existing['question_keys'] = $mergedQuestionKeys
            if ($status -ceq 'sent') { $existing['sent_at'] = $now }
        }
        $record = $existing
        $allRecordIds = $mergedRecordIds
    } else {
        foreach ($item in $state['deliveries']) {
            if ((Test-DeliveryMatches $item $keyInfo) -and -not (Test-DeliveryStatusFailed $item)) {
                Throw-Error '该内容与目标已有 pending/unknown/sent 记录；请先核对，不要换幂等键重复登记'
            }
        }
        $record = New-Obj
        $record['project'] = $keyInfo.Project
        $record['content_hash'] = $keyInfo.ContentHash
        $record['target_type'] = $keyInfo.TargetType
        $record['target_id'] = $keyInfo.TargetId
        $record['target_label'] = $targetLabel
        $record['idempotency_key'] = $idempotencyKey
        $record['status'] = $status
        $record['message_id'] = $messageId
        $record['chat_id'] = $chatId
        $record['record_ids'] = $recordIds
        $record['question_keys'] = $questionKeys
        $record['created_at'] = $now
        $record['updated_at'] = $now
        if ($status -ceq 'sent') { $record['sent_at'] = $now }
        [void]$state['deliveries'].Add($record)
        $allRecordIds = $recordIds
    }

    if ($status -ceq 'sent') {
        $prof = $null
        if ($state['profiles'].Contains($keyInfo.Project)) { $prof = $state['profiles'][$keyInfo.Project] }
        if ($allRecordIds.Count -gt 0 -and -not (Test-Obj $prof)) {
            Throw-Error '项目尚无需求表 profile，无法登记已完成需求水位；请先配置 profile'
        }
        if (Test-Obj $prof) {
            $current = Split-CsvValue (Get-ObjVal $prof 'notified_record_ids')
            foreach ($rid in $allRecordIds) {
                if (-not (Test-ListContainsOrdinal $current $rid)) {
                    [void]$current.Add($rid)
                    [void]$watermarkAdded.Add($rid)
                }
            }
            $prof['notified_record_ids'] = $current
            $prof['updated_at'] = $now
        }
        $state['last_notified_at'][$keyInfo.Project] = $now

        $previousLabel = ''
        foreach ($item in $state['last_targets']) {
            if (-not (Test-Obj $item)) { continue }
            if (-not (Test-StrEq (Get-ObjVal $item 'target_type') $keyInfo.TargetType)) { continue }
            if (-not (Test-StrEq (Get-ObjVal $item 'target_id') $keyInfo.TargetId)) { continue }
            $label = Get-ObjVal $item 'target_label'
            if ($label -is [string]) { $previousLabel = $label }
        }
        $remaining = New-List
        foreach ($item in $state['last_targets']) {
            if ((Test-Obj $item) -and
                (Test-StrEq (Get-ObjVal $item 'target_type') $keyInfo.TargetType) -and
                (Test-StrEq (Get-ObjVal $item 'target_id') $keyInfo.TargetId)) {
                continue
            }
            [void]$remaining.Add($item)
        }
        $newTarget = New-Obj
        $newTarget['target_type'] = $keyInfo.TargetType
        $newTarget['target_id'] = $keyInfo.TargetId
        if ($targetLabel.Length -gt 0) { $newTarget['target_label'] = $targetLabel }
        else { $newTarget['target_label'] = $previousLabel }
        $newTarget['project'] = $keyInfo.Project
        $newTarget['used_at'] = $now
        $newTargets = New-List
        [void]$newTargets.Add($newTarget)
        foreach ($item in $remaining) {
            if ($newTargets.Count -ge $script:MaxTargets) { break }
            [void]$newTargets.Add($item)
        }
        $state['last_targets'] = $newTargets
    }

    Save-State $state
    $result = New-Obj
    $result['ok'] = $true
    $result['idempotent'] = $idempotent
    $result['delivery'] = $record
    $result['watermark_added'] = $watermarkAdded
    return $result
}

function Cmd-Targets {
    $state = Load-State
    $result = New-Obj
    $result['ok'] = $true
    $result['last_targets'] = $state['last_targets']
    return $result
}

function Get-CommandSpec {
    param([string]$Name)
    $spec = $null
    if ($Name -ceq 'status') {
        $spec = @{ Values = @(); Flags = @(); Required = @() }
    } elseif ($Name -ceq 'profile-get') {
        $spec = @{ Values = @('--project'); Flags = @(); Required = @('--project') }
    } elseif ($Name -ceq 'profile-set') {
        $spec = @{ Values = @('--project', '--json'); Flags = @('--reset-watermark'); Required = @('--project', '--json') }
    } elseif ($Name -ceq 'baseline') {
        $spec = @{ Values = @('--project', '--record-ids'); Flags = @(); Required = @('--project', '--record-ids') }
    } elseif ($Name -ceq 'pending') {
        $spec = @{ Values = @('--project', '--records'); Flags = @(); Required = @('--project', '--records') }
    } elseif ($Name -ceq 'key' -or $Name -ceq 'check-duplicate') {
        $spec = @{ Values = @('--project', '--content-hash', '--target-type', '--target-id'); Flags = @(); Required = @('--project', '--content-hash', '--target-type', '--target-id') }
    } elseif ($Name -ceq 'record') {
        $spec = @{
            Values = @('--project', '--content-hash', '--target-type', '--target-id', '--idempotency-key', '--status', '--message-id', '--chat-id', '--target-label', '--record-ids', '--question-keys')
            Flags = @()
            Required = @('--project', '--content-hash', '--target-type', '--target-id', '--idempotency-key', '--status')
        }
    } elseif ($Name -ceq 'targets') {
        $spec = @{ Values = @(); Flags = @(); Required = @() }
    }
    return $spec
}

function Test-AllowedOption {
    param($Spec, [string]$Name)
    foreach ($item in $Spec.Values) {
        if ([string]::Equals($item, $Name, [System.StringComparison]::Ordinal)) { return $true }
    }
    foreach ($item in $Spec.Flags) {
        if ([string]::Equals($item, $Name, [System.StringComparison]::Ordinal)) { return $true }
    }
    return $false
}

function Test-OptionLikeValue {
    param([string]$Token)
    if (-not $Token.StartsWith('-')) { return $false }
    if ($Token -ceq '-') { return $false }
    if ([regex]::IsMatch($Token, '\A-[0-9]+(\.[0-9]+)?\z')) { return $false }
    return $true
}

function Show-Usage {
    param([string]$CommandName)
    $scriptName = 'notify_state.ps1'
    $commands = 'status, profile-get, profile-set, baseline, pending, key, check-duplicate, record, targets'
    Write-YangStdout ("usage: " + $scriptName + " [-h] {" + $commands + "} ...")
    if ($CommandName) {
        Write-YangStdout ("usage: " + $scriptName + " " + $CommandName + " [-h]")
    }
    Write-YangStdout ''
    Write-YangStdout '管理部署完成通知的私有状态、需求表 profile 与通知水位'
    exit 0
}

function ConvertTo-OptionName {
    param([string]$Flag)
    $map = [ordered]@{
        '--project' = 'project'
        '--json' = 'json'
        '--reset-watermark' = 'reset_watermark'
        '--record-ids' = 'record_ids'
        '--records' = 'records'
        '--content-hash' = 'content_hash'
        '--target-type' = 'target_type'
        '--target-id' = 'target_id'
        '--idempotency-key' = 'idempotency_key'
        '--status' = 'status'
        '--message-id' = 'message_id'
        '--chat-id' = 'chat_id'
        '--target-label' = 'target_label'
        '--question-keys' = 'question_keys'
    }
    if ($map.Contains($Flag)) { return [string]$map[$Flag] }
    return $Flag
}

function Invoke-Main {
    param([string[]]$Argv)
    if ($null -eq $Argv -or $Argv.Count -eq 0) {
        Throw-Error '缺少子命令'
    }
    $command = $Argv[0]
    if ($command -ceq '-h' -or $command -ceq '--help') { Show-Usage '' }
    $spec = Get-CommandSpec $command
    if ($null -eq $spec) {
        Throw-Error ('未知子命令: ' + $command)
    }
    $options = New-Obj
    $options['reset_watermark'] = $false
    $provided = New-StringSet

    $i = 1
    while ($i -lt $Argv.Count) {
        $token = $Argv[$i]
        if ($token -ceq '-h' -or $token -ceq '--help') { Show-Usage $command }
        if ($token -ceq '--') {
            if (($i + 1) -lt $Argv.Count) {
                $rest = ($Argv[($i + 1)..($Argv.Count - 1)]) -join ' '
                Throw-Error ('无法识别的参数: ' + $rest)
            }
            break
        }
        if ($token.StartsWith('--')) {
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
            if (-not (Test-AllowedOption $spec $rawName)) {
                Throw-Error ('未知参数: ' + $rawName)
            }
            $isFlag = $false
            foreach ($flag in $spec.Flags) {
                if ([string]::Equals($flag, $rawName, [System.StringComparison]::Ordinal)) { $isFlag = $true; break }
            }
            if ($isFlag) {
                if ($hasInline) { Throw-Error ('参数 ' + $rawName + ' 不接受取值') }
                $options[(ConvertTo-OptionName $rawName)] = $true
                $provided[$rawName] = $true
                $i++
                continue
            }
            if ($hasInline) {
                $value = $inlineValue
            } else {
                if (($i + 1) -ge $Argv.Count) { Throw-Error ('参数 ' + $rawName + ' 缺少取值') }
                $next = $Argv[$i + 1]
                if (Test-OptionLikeValue $next) { Throw-Error ('参数 ' + $rawName + ' 缺少取值') }
                $value = $next
                $i++
            }
            $options[(ConvertTo-OptionName $rawName)] = $value
            $provided[$rawName] = $true
            $i++
            continue
        }
        if ($token.StartsWith('-') -and -not ($token -ceq '-')) {
            Throw-Error ('未知参数: ' + $token)
        }
        Throw-Error ('无法识别的参数: ' + $token)
    }

    foreach ($required in $spec.Required) {
        if (-not $provided.Contains($required)) {
            Throw-Error ('缺少必需参数 ' + $required)
        }
    }

    if ($command -ceq 'status') { return (Cmd-Status) }
    if ($command -ceq 'profile-get') { return (Cmd-ProfileGet $options) }
    if ($command -ceq 'profile-set') { return (Cmd-ProfileSet $options) }
    if ($command -ceq 'baseline') { return (Cmd-Baseline $options) }
    if ($command -ceq 'pending') { return (Cmd-Pending $options) }
    if ($command -ceq 'key') { return (Cmd-Key $options) }
    if ($command -ceq 'check-duplicate') { return (Cmd-CheckDuplicate $options) }
    if ($command -ceq 'record') { return (Cmd-Record $options) }
    if ($command -ceq 'targets') { return (Cmd-Targets) }
    Throw-Error ('未知子命令: ' + $command)
}

try {
    $result = Invoke-Main $args
    Write-YangStdout (ConvertTo-YangJson $result 'spaced')
    exit 0
} catch {
    $err = New-Obj
    $err['ok'] = $false
    $err['error'] = $_.Exception.Message
    Write-YangStderr (ConvertTo-YangJson $err 'spaced')
    exit 2
}
