# Windows PowerShell 5.1+ port of render_card.py (no Python runtime dependency).
# Renders the fixed Feishu Card 2.0 change-notification template.

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\yang_common.ps1')
Initialize-YangIo

$script:RcMaxItems = 10
$script:RcMaxItemChars = 100
$script:RcMaxSourceNameChars = 40
$script:RcMaxElements = 200
$script:RcMaxCardBytes = 30 * 1024
$script:RcMaxProjectChars = 80
$script:RcMaxTimeChars = 40
$script:RcMaxDeployInfoChars = 160
$script:RcMaxSystemUrlChars = 500

$script:RcPlaceholderRegex = New-Object System.Text.RegularExpressions.Regex('\{\{([a-z0-9_]+)\}\}')
$script:RcElementIdRegex = New-Object System.Text.RegularExpressions.Regex('\A[A-Za-z][A-Za-z0-9_]{0,19}\z')
$script:RcControlRegex = New-Object System.Text.RegularExpressions.Regex('[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]')
$script:RcAtMentionRegex = New-Object System.Text.RegularExpressions.Regex('<(?=/?at\b)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
$script:RcRecordUrlCharsRegex = New-Object System.Text.RegularExpressions.Regex('\A[A-Za-z0-9._~:/?&=+%-]+\z')
$script:RcRecordUrlPathRegex = New-Object System.Text.RegularExpressions.Regex('\A/base/[A-Za-z0-9_-]+\z')
$script:RcSystemUrlCharsRegex = New-Object System.Text.RegularExpressions.Regex('\A[A-Za-z0-9._~:/?#@!$&*+,;=%-]+\z')
$script:RcSensitiveQueryRegex = New-Object System.Text.RegularExpressions.Regex('(?:^|[?&])(?:access_token|token|password|passwd|secret|signature)=', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
$script:RcPyWsClass = '[\u0009-\u000D\u001C-\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]'
$script:RcPyWsRunRegex = New-Object System.Text.RegularExpressions.Regex($script:RcPyWsClass + '+')
$script:RcPyWsLeadingRegex = New-Object System.Text.RegularExpressions.Regex('\A' + $script:RcPyWsClass + '+')
$script:RcPyWsTrailingRegex = New-Object System.Text.RegularExpressions.Regex($script:RcPyWsClass + '+\z')

$script:RcSecretNames = @('私钥', 'API 密钥', 'GitHub 令牌', 'Slack 令牌', '云访问密钥', 'JWT', '飞书令牌')
$script:RcSecretPatterns = @(
    '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----',
    '\b(?:sk|rk)-[A-Za-z0-9_-]{16,}\b',
    '\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b',
    '\bxox[abprs]-[A-Za-z0-9-]{10,}\b',
    '\bAKIA[0-9A-Z]{16}\b',
    '\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b',
    '\b[tu]-[A-Za-z0-9]{20,}\b'
)

function New-RcError {
    param([string]$Message)
    return [System.Exception]::new($Message)
}

function Test-RcDict {
    param([AllowNull()]$Value)
    return ($null -ne $Value -and ($Value -is [System.Collections.IDictionary] -or $Value -is [System.Management.Automation.PSCustomObject]))
}

function Test-RcList {
    param([AllowNull()]$Value)
    return ($null -ne $Value -and $Value -is [System.Collections.IList] -and -not ($Value -is [string]))
}

function Get-RcField {
    param([AllowNull()]$Object, [string]$Name)
    if ($null -eq $Object) {
        return [pscustomobject]@{ Exists = $false; Value = $null }
    }
    foreach ($p in @(Get-YangObjectProperties $Object)) {
        if ([string]::Equals([string]$p.Name, $Name, [System.StringComparison]::Ordinal)) {
            return [pscustomobject]@{ Exists = $true; Value = $p.Value }
        }
    }
    return [pscustomobject]@{ Exists = $false; Value = $null }
}

function Get-RcCodePointLength {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return 0 }
    $count = 0
    $i = 0
    $n = $Text.Length
    while ($i -lt $n) {
        $ch = $Text[$i]
        if ([char]::IsHighSurrogate($ch) -and ($i + 1) -lt $n -and [char]::IsLowSurrogate($Text[$i + 1])) {
            $i += 2
        } else {
            $i += 1
        }
        $count += 1
    }
    return $count
}

function Get-RcCodePointPrefix {
    param([AllowNull()][string]$Text, [int]$Count)
    if ($null -eq $Text) { return '' }
    if ($Count -le 0) { return '' }
    $i = 0
    $taken = 0
    $n = $Text.Length
    while ($i -lt $n -and $taken -lt $Count) {
        $ch = $Text[$i]
        if ([char]::IsHighSurrogate($ch) -and ($i + 1) -lt $n -and [char]::IsLowSurrogate($Text[$i + 1])) {
            $i += 2
        } else {
            $i += 1
        }
        $taken += 1
    }
    return $Text.Substring(0, $i)
}

function ConvertTo-RcCollapsed {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text -or $Text.Length -eq 0) { return '' }
    $parts = $script:RcPyWsRunRegex.Split($Text)
    $sb = New-Object System.Text.StringBuilder
    foreach ($part in $parts) {
        if ($part.Length -eq 0) { continue }
        if ($sb.Length -gt 0) { [void]$sb.Append(' ') }
        [void]$sb.Append($part)
    }
    return $sb.ToString()
}

function Remove-RcPyStrip {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    $t = $script:RcPyWsLeadingRegex.Replace($Text, '')
    $t = $script:RcPyWsTrailingRegex.Replace($t, '')
    return $t
}

function Remove-RcPyRStrip {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    return $script:RcPyWsTrailingRegex.Replace($Text, '')
}

function ConvertTo-RcSanitizedText {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $t = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $t = $script:RcControlRegex.Replace($t, '')
    $t = ConvertTo-RcCollapsed $t
    return $script:RcAtMentionRegex.Replace($t, '< ')
}

function ConvertTo-RcTruncated {
    param([AllowNull()][string]$Text, [int]$Limit = 100)
    if ($null -eq $Text) { $Text = '' }
    if ((Get-RcCodePointLength $Text) -le $Limit) { return $Text }
    $prefix = Get-RcCodePointPrefix $Text ($Limit - 1)
    $prefix = Remove-RcPyRStrip $prefix
    return $prefix + [char]0x2026
}

function ConvertTo-RcMarkdownEscaped {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    $map = @{
        '&' = '&#38;'
        '<' = '&#60;'
        '>' = '&#62;'
        '*' = '&#42;'
        '~' = '&#126;'
        '[' = '&#91;'
        ']' = '&#93;'
        '(' = '&#40;'
        ')' = '&#41;'
        '#' = '&#35;'
        ':' = '&#58;'
        '_' = '&#95;'
        '`' = '&#96;'
    }
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Text.ToCharArray()) {
        $s = [string]$ch
        if ($map.ContainsKey($s)) {
            [void]$sb.Append($map[$s])
        } else {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString()
}

function Get-RcPyStringRepr {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $quote = "'"
    if ($Text.Contains("'") -and -not $Text.Contains('"')) { $quote = '"' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append($quote)
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int]$ch
        if ($ch -eq '\') {
            [void]$sb.Append('\\')
        } elseif ($ch -eq [char]39 -and $quote -eq "'") {
            [void]$sb.Append("\'")
        } elseif ($ch -eq [char]34 -and $quote -eq '"') {
            [void]$sb.Append('\"')
        } elseif ($code -eq 9) {
            [void]$sb.Append('\t')
        } elseif ($code -eq 10) {
            [void]$sb.Append('\n')
        } elseif ($code -eq 13) {
            [void]$sb.Append('\r')
        } elseif ($code -lt 32 -or $code -eq 127) {
            [void]$sb.Append(('\x{0:x2}' -f $code))
        } else {
            [void]$sb.Append($ch)
        }
    }
    [void]$sb.Append($quote)
    return $sb.ToString()
}

function Get-RcPyRepr {
    param([AllowNull()]$Value)
    if ($null -eq $Value) { return 'None' }
    if ($Value -is [bool]) {
        if ($Value) { return 'True' } else { return 'False' }
    }
    if ($Value -is [string]) { return (Get-RcPyStringRepr $Value) }
    if (Test-YangNumber $Value) { return (ConvertTo-YangNumberText $Value) }
    if (Test-RcList $Value) {
        $parts = New-Object System.Collections.ArrayList
        foreach ($item in $Value) { [void]$parts.Add((Get-RcPyRepr $item)) }
        return '[' + ([string]::Join(', ', [string[]]$parts.ToArray())) + ']'
    }
    if (Test-RcDict $Value) {
        $parts = New-Object System.Collections.ArrayList
        foreach ($p in @(Get-YangObjectProperties $Value)) {
            [void]$parts.Add((Get-RcPyStringRepr ([string]$p.Name)) + ': ' + (Get-RcPyRepr $p.Value))
        }
        return '{' + ([string]::Join(', ', [string[]]$parts.ToArray())) + '}'
    }
    return [string]$Value
}

function Get-RcSortedStrings {
    param([AllowNull()]$Items)
    $arr = New-Object System.Collections.ArrayList
    if ($null -ne $Items) {
        foreach ($item in @($Items)) { [void]$arr.Add([string]$item) }
    }
    $n = $arr.Count
    for ($i = 1; $i -lt $n; $i++) {
        $key = $arr[$i]
        $j = $i - 1
        while ($j -ge 0 -and [string]::CompareOrdinal([string]$arr[$j], [string]$key) -gt 0) {
            $arr[$j + 1] = $arr[$j]
            $j -= 1
        }
        $arr[$j + 1] = $key
    }
    return $arr.ToArray()
}

function Get-RcExtraKeys {
    param([AllowNull()]$Object, [string[]]$Allowed)
    $extras = New-Object System.Collections.ArrayList
    if ($null -eq $Object) { return @() }
    foreach ($p in @(Get-YangObjectProperties $Object)) {
        $name = [string]$p.Name
        $ok = $false
        foreach ($a in $Allowed) {
            if ($name -ceq $a) { $ok = $true; break }
        }
        if (-not $ok) { [void]$extras.Add($name) }
    }
    return @(Get-RcSortedStrings $extras)
}

function Test-RcFeishuHost {
    param([string]$HostName)
    $lowered = $HostName.ToLowerInvariant()
    foreach ($suffix in @('feishu.cn', 'larksuite.com', 'larkoffice.com')) {
        if ($lowered -ceq $suffix -or $lowered.EndsWith('.' + $suffix)) { return $true }
    }
    return $false
}

function Get-RcUrlParts {
    param([string]$Url)
    $scheme = ''
    $rest = $Url
    $firstPos = -1
    $firstChar = ''
    $n = $Url.Length
    for ($i = 0; $i -lt $n; $i++) {
        $ch = [string]$Url[$i]
        if ($ch -eq ':' -or $ch -eq '/' -or $ch -eq '?' -or $ch -eq '#') {
            $firstPos = $i
            $firstChar = $ch
            break
        }
    }
    if ($firstPos -gt 0 -and $firstChar -eq ':') {
        $cand = $Url.Substring(0, $firstPos)
        if ($cand -cmatch '\A[A-Za-z][A-Za-z0-9+.-]*\z') {
            $scheme = $cand.ToLowerInvariant()
            $rest = $Url.Substring($firstPos + 1)
        }
    }
    $netloc = ''
    $remainder = $rest
    if ($remainder.StartsWith('//')) {
        $remainder = $remainder.Substring(2)
        $cut = -1
        for ($i = 0; $i -lt $remainder.Length; $i++) {
            $ch = [string]$remainder[$i]
            if ($ch -eq '/' -or $ch -eq '?' -or $ch -eq '#') { $cut = $i; break }
        }
        if ($cut -ge 0) {
            $netloc = $remainder.Substring(0, $cut)
            $remainder = $remainder.Substring($cut)
        } else {
            $netloc = $remainder
            $remainder = ''
        }
    }
    $beforeFrag = $remainder
    $fragment = ''
    $hashIdx = $remainder.IndexOf('#')
    if ($hashIdx -ge 0) {
        $beforeFrag = $remainder.Substring(0, $hashIdx)
        $fragment = $remainder.Substring($hashIdx + 1)
    }
    $path = $beforeFrag
    $query = ''
    $qIdx = $beforeFrag.IndexOf('?')
    if ($qIdx -ge 0) {
        $path = $beforeFrag.Substring(0, $qIdx)
        $query = $beforeFrag.Substring($qIdx + 1)
    }
    return [pscustomobject]@{
        Scheme = $scheme
        Netloc = $netloc
        Path = $path
        Query = $query
        Fragment = $fragment
    }
}

function ConvertFrom-RcUnquotePlus {
    param([string]$Text)
    if ($null -eq $Text -or $Text.Length -eq 0) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $i = 0
    $n = $Text.Length
    while ($i -lt $n) {
        $ch = $Text[$i]
        if ($ch -eq '+') {
            [void]$sb.Append(' ')
            $i += 1
        } elseif ($ch -eq '%' -and ($i + 2) -lt $n) {
            $hex = $Text.Substring($i + 1, 2)
            if ($hex -match '\A[0-9A-Fa-f]{2}\z') {
                $val = [Convert]::ToInt32($hex, 16)
                [void]$sb.Append([char]$val)
                $i += 3
            } else {
                [void]$sb.Append($ch)
                $i += 1
            }
        } else {
            [void]$sb.Append($ch)
            $i += 1
        }
    }
    return $sb.ToString()
}

function Test-RcRecordQuery {
    param([string]$Query)
    $tableCount = 0
    $recordCount = 0
    $viewCount = 0
    if ($Query.Length -eq 0) { return $false }
    $segments = $Query.Split('&')
    foreach ($seg in $segments) {
        $eq = $seg.IndexOf('=')
        if ($eq -ge 0) {
            $name = $seg.Substring(0, $eq)
            $val = $seg.Substring($eq + 1)
        } else {
            $name = $seg
            $val = ''
        }
        if ($val.Length -eq 0) { continue }
        $decoded = ConvertFrom-RcUnquotePlus $name
        if ($decoded -ceq 'table') { $tableCount += 1 }
        elseif ($decoded -ceq 'record') { $recordCount += 1 }
        elseif ($decoded -ceq 'view') { $viewCount += 1 }
    }
    return ($tableCount -eq 1 -and $recordCount -eq 1 -and $viewCount -le 1)
}

function Invoke-RcValidateRecordUrl {
    param([AllowNull()]$Value, [string]$Where)
    if (-not ($Value -is [string])) {
        throw (New-RcError ("$Where 必须是字符串"))
    }
    $url = Remove-RcPyStrip $Value
    if ($url.Length -eq 0) { return '' }
    if ((Get-RcCodePointLength $url) -gt 500) {
        throw (New-RcError ("$Where 超过 500 字符上限"))
    }
    if (-not $script:RcRecordUrlCharsRegex.IsMatch($url)) {
        throw (New-RcError ("$Where 含有不允许的字符，必须是规范的飞书记录链接"))
    }
    $parts = Get-RcUrlParts $url
    if ($parts.Scheme -cne 'https' -or $parts.Netloc.Length -eq 0 -or $parts.Netloc.Contains(':') -or -not (Test-RcFeishuHost $parts.Netloc)) {
        throw (New-RcError ("$Where 必须是 https://<飞书域名>/base/... 的链接"))
    }
    if (-not $script:RcRecordUrlPathRegex.IsMatch($parts.Path) -or $parts.Fragment.Length -gt 0) {
        throw (New-RcError ("$Where 必须是飞书 Base 记录链接"))
    }
    if (-not (Test-RcRecordQuery $parts.Query)) {
        throw (New-RcError ("$Where 必须包含唯一的 table 与 record 参数"))
    }
    return $url
}

function Invoke-RcValidateSystemUrl {
    param([AllowNull()]$Value, [string]$Where)
    if (-not ($Value -is [string])) {
        throw (New-RcError ("$Where 必须是字符串"))
    }
    $url = Remove-RcPyStrip $Value
    if ($url.Length -eq 0) { return '' }
    if ((Get-RcCodePointLength $url) -gt $script:RcMaxSystemUrlChars) {
        throw (New-RcError ("$Where 超过 $($script:RcMaxSystemUrlChars) 字符上限"))
    }
    if (-not $script:RcSystemUrlCharsRegex.IsMatch($url)) {
        throw (New-RcError ("$Where 含有不允许的字符，必须是规范的 http(s) 链接"))
    }
    $parts = Get-RcUrlParts $url
    $hostPart = $parts.Netloc
    $colon = $parts.Netloc.IndexOf(':')
    if ($colon -ge 0) { $hostPart = $parts.Netloc.Substring(0, $colon) }
    if (($parts.Scheme -cne 'http' -and $parts.Scheme -cne 'https') -or $parts.Netloc.Length -eq 0 -or $parts.Netloc.Contains('@') -or $hostPart.Length -eq 0) {
        throw (New-RcError ("$Where 必须是 http:// 或 https:// 开头的系统访问地址，且不能包含账号密码"))
    }
    if ($script:RcSensitiveQueryRegex.IsMatch($parts.Query)) {
        throw (New-RcError ("$Where 不能包含令牌、密码或签名参数"))
    }
    return $url
}

function Read-RcRequiredString {
    param([AllowNull()]$Value, [string]$Name, [int]$MaxLen = 0, [bool]$AllowEmpty = $false)
    if (-not ($Value -is [string])) {
        throw (New-RcError ("$Name 必须是字符串"))
    }
    $cleaned = ConvertTo-RcSanitizedText $Value
    if ($cleaned.Length -eq 0) {
        if ($AllowEmpty) { return '' }
        throw (New-RcError ("$Name 不能为空"))
    }
    if ($MaxLen -gt 0 -and (Get-RcCodePointLength $cleaned) -gt $MaxLen) {
        throw (New-RcError ("$Name 超过 $MaxLen 字符上限"))
    }
    return $cleaned
}

function Find-RcSecret {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    for ($i = 0; $i -lt $script:RcSecretNames.Count; $i++) {
        if ([regex]::IsMatch($Text, $script:RcSecretPatterns[$i])) {
            return $script:RcSecretNames[$i]
        }
    }
    return ''
}

function Invoke-RcValidatePayload {
    param([AllowNull()]$Payload)
    if (-not (Test-RcDict $Payload)) {
        throw (New-RcError 'payload 必须是 JSON 对象')
    }
    $extra = @(Get-RcExtraKeys $Payload @('project_name', 'deploy_time', 'deploy_info', 'scope', 'allow_private_in_group', 'system_url', 'completed', 'questions'))
    if ($extra.Count -gt 0) {
        throw (New-RcError ('payload 包含未知字段: ' + [string]::Join(', ', [string[]]$extra)))
    }

    $f = Get-RcField $Payload 'project_name'
    $projectName = Read-RcRequiredString -Value $f.Value -Name 'project_name' -MaxLen $script:RcMaxProjectChars

    $f = Get-RcField $Payload 'deploy_time'
    $deployTime = Read-RcRequiredString -Value $f.Value -Name 'deploy_time' -MaxLen $script:RcMaxTimeChars

    $f = Get-RcField $Payload 'deploy_info'
    if ($f.Exists) {
        $deployInfo = Read-RcRequiredString -Value $f.Value -Name 'deploy_info' -AllowEmpty $true
    } else {
        $deployInfo = Read-RcRequiredString -Value '' -Name 'deploy_info' -AllowEmpty $true
    }
    if ((Get-RcCodePointLength $deployInfo) -gt $script:RcMaxDeployInfoChars) {
        $deployInfo = ConvertTo-RcTruncated $deployInfo $script:RcMaxDeployInfoChars
    }
    if ($deployInfo.Length -eq 0) { $deployInfo = '未提供' }

    $systemUrl = ''
    $f = Get-RcField $Payload 'system_url'
    if ($f.Exists -and $null -ne $f.Value) {
        $systemUrl = Invoke-RcValidateSystemUrl -Value $f.Value -Where 'system_url'
    }

    $f = Get-RcField $Payload 'scope'
    if (-not $f.Exists -or -not ($f.Value -is [string]) -or ($f.Value -cne 'user' -and $f.Value -cne 'group')) {
        throw (New-RcError "scope 必须是 'user' 或 'group'")
    }
    $scope = [string]$f.Value

    $f = Get-RcField $Payload 'allow_private_in_group'
    if ($f.Exists) {
        if (-not ($f.Value -is [bool])) {
            throw (New-RcError 'allow_private_in_group 必须是布尔值')
        }
        $allowPrivate = [bool]$f.Value
    } else {
        $allowPrivate = $false
    }

    $f = Get-RcField $Payload 'completed'
    $completed = New-Object System.Collections.ArrayList
    if ($f.Exists) {
        if (-not (Test-RcList $f.Value)) {
            throw (New-RcError 'completed 必须是数组')
        }
        $completedRaw = $f.Value
    } else {
        $completedRaw = @()
    }
    $index = 0
    foreach ($item in $completedRaw) {
        $index += 1
        $where = 'completed[' + $index + ']'
        if (-not (Test-RcDict $item)) {
            throw (New-RcError ("$where 必须是对象"))
        }
        $itemExtra = @(Get-RcExtraKeys $item @('title', 'record_id', 'record_url'))
        if ($itemExtra.Count -gt 0) {
            throw (New-RcError ("$where 包含未知字段: " + [string]::Join(', ', [string[]]$itemExtra)))
        }
        $tf = Get-RcField $item 'title'
        $title = Read-RcRequiredString -Value $tf.Value -Name ($where + '.title')
        $recordId = ''
        $rf = Get-RcField $item 'record_id'
        if ($rf.Exists) {
            $recordId = Read-RcRequiredString -Value $rf.Value -Name ($where + '.record_id')
        }
        $recordUrl = ''
        $uf = Get-RcField $item 'record_url'
        if ($uf.Exists -and $null -ne $uf.Value) {
            $recordUrl = Invoke-RcValidateRecordUrl -Value $uf.Value -Where ($where + '.record_url')
        }
        [void]$completed.Add([ordered]@{
            title = $title
            record_id = $recordId
            record_url = $recordUrl
        })
    }

    $f = Get-RcField $Payload 'questions'
    $questions = New-Object System.Collections.ArrayList
    if ($f.Exists) {
        if (-not (Test-RcList $f.Value)) {
            throw (New-RcError 'questions 必须是数组')
        }
        $questionsRaw = $f.Value
    } else {
        $questionsRaw = @()
    }
    $index = 0
    foreach ($item in $questionsRaw) {
        $index += 1
        $where = 'questions[' + $index + ']'
        if (-not (Test-RcDict $item)) {
            throw (New-RcError ("$where 必须是对象"))
        }
        $itemExtra = @(Get-RcExtraKeys $item @('text', 'source', 'message_id', 'source_name'))
        if ($itemExtra.Count -gt 0) {
            throw (New-RcError ("$where 包含未知字段: " + [string]::Join(', ', [string[]]$itemExtra)))
        }
        $tf = Get-RcField $item 'text'
        $text = Read-RcRequiredString -Value $tf.Value -Name ($where + '.text')
        $sf = Get-RcField $item 'source'
        if (-not $sf.Exists -or -not ($sf.Value -is [string]) -or ($sf.Value -cne 'group' -and $sf.Value -cne 'private')) {
            throw (New-RcError ("$where.source 必须是 'group' 或 'private'"))
        }
        $source = [string]$sf.Value
        $messageId = ''
        $mf = Get-RcField $item 'message_id'
        if ($mf.Exists) {
            $messageId = Read-RcRequiredString -Value $mf.Value -Name ($where + '.message_id')
        }
        $sourceName = ''
        $nf = Get-RcField $item 'source_name'
        if ($nf.Exists -and $null -ne $nf.Value) {
            $sourceName = Read-RcRequiredString -Value $nf.Value -Name ($where + '.source_name') -AllowEmpty $true
            if ((Get-RcCodePointLength $sourceName) -gt $script:RcMaxSourceNameChars) {
                $sourceName = ConvertTo-RcTruncated $sourceName $script:RcMaxSourceNameChars
            }
        }
        [void]$questions.Add([ordered]@{
            text = $text
            source = $source
            message_id = $messageId
            source_name = $sourceName
        })
    }

    if ($completed.Count -eq 0 -and $questions.Count -eq 0) {
        throw (New-RcError '没有可通知的已完成需求或已处理问题，不渲染空卡片。')
    }

    if ($scope -ceq 'group' -and -not $allowPrivate) {
        foreach ($q in $questions) {
            if ($q['source'] -ceq 'private') {
                throw (New-RcError '群聊卡片默认不能包含私聊来源的问题；请先从群聊卡片移除，仅在用户明确确认共享后才设置 allow_private_in_group=true。')
            }
        }
    }

    $dynamicTexts = New-Object System.Collections.ArrayList
    [void]$dynamicTexts.Add($projectName)
    [void]$dynamicTexts.Add($deployTime)
    [void]$dynamicTexts.Add($deployInfo)
    if ($systemUrl.Length -gt 0) { [void]$dynamicTexts.Add($systemUrl) }
    foreach ($item in $completed) { [void]$dynamicTexts.Add([string]$item['title']) }
    foreach ($item in $questions) { [void]$dynamicTexts.Add([string]$item['text']) }
    foreach ($item in $questions) {
        if (([string]$item['source_name']).Length -gt 0) { [void]$dynamicTexts.Add([string]$item['source_name']) }
    }
    foreach ($item in $completed) {
        if (([string]$item['record_id']).Length -gt 0) { [void]$dynamicTexts.Add([string]$item['record_id']) }
        if (([string]$item['record_url']).Length -gt 0) { [void]$dynamicTexts.Add([string]$item['record_url']) }
    }
    foreach ($item in $questions) {
        if (([string]$item['message_id']).Length -gt 0) { [void]$dynamicTexts.Add([string]$item['message_id']) }
    }
    foreach ($text in $dynamicTexts) {
        $found = Find-RcSecret ([string]$text)
        if ($found.Length -gt 0) {
            throw (New-RcError ('检测到疑似敏感凭据（' + $found + '），已拒绝渲染；请移除敏感内容。'))
        }
    }

    return [pscustomobject]@{
        project_name = $projectName
        deploy_time = $deployTime
        deploy_info = $deployInfo
        system_url = $systemUrl
        scope = $scope
        allow_private_in_group = $allowPrivate
        completed = $completed
        questions = $questions
    }
}

function Format-RcItems {
    param($Completed, $Questions)
    $completedLines = New-Object System.Collections.ArrayList
    $limit = $script:RcMaxItems
    $cCount = $Completed.Count
    $take = [Math]::Min($limit, $cCount)
    for ($i = 0; $i -lt $take; $i++) {
        $item = $Completed[$i]
        $title = ConvertTo-RcMarkdownEscaped (ConvertTo-RcTruncated ([string]$item['title']) $script:RcMaxItemChars)
        $url = [string]$item['record_url']
        if ($url.Length -gt 0) {
            $label = '[' + $title + '](' + $url + ')'
        } else {
            $label = $title
        }
        [void]$completedLines.Add((($i + 1).ToString([System.Globalization.CultureInfo]::InvariantCulture) + '. ' + $label))
    }
    if ($cCount -gt $limit) {
        [void]$completedLines.Add('另有 ' + ($cCount - $limit) + ' 项未展示')
    }
    $completedText = ''
    if ($completedLines.Count -gt 0) { $completedText = [string]::Join("`n", [string[]]$completedLines.ToArray()) }

    $questionLines = New-Object System.Collections.ArrayList
    $qCount = $Questions.Count
    $qTake = [Math]::Min($limit, $qCount)
    for ($i = 0; $i -lt $qTake; $i++) {
        $item = $Questions[$i]
        if ([string]$item['source'] -ceq 'group') { $sourceTag = '群聊' } else { $sourceTag = '私聊' }
        $sourceName = [string]$item['source_name']
        if ($sourceName.Length -gt 0) { $sourceTag = $sourceTag + '·' + $sourceName }
        $text = ConvertTo-RcTruncated ([string]$item['text']) $script:RcMaxItemChars
        $line = ($i + 1).ToString([System.Globalization.CultureInfo]::InvariantCulture) + '. [' + $sourceTag + '] ' + $text
        [void]$questionLines.Add($line)
    }
    if ($qCount -gt $limit) {
        [void]$questionLines.Add('另有 ' + ($qCount - $limit) + ' 项未展示')
    }
    $questionsText = ''
    if ($questionLines.Count -gt 0) { $questionsText = [string]::Join("`n", [string[]]$questionLines.ToArray()) }
    return [pscustomobject]@{ Completed = $completedText; Questions = $questionsText }
}

function Get-RcSummaryContent {
    param([string]$ProjectName, [int]$CompletedCount, [int]$QuestionCount)
    if ($CompletedCount -gt 0) {
        $detail = '本次完成 ' + $CompletedCount + ' 项需求'
        if ($QuestionCount -gt 0) { $detail += '、处理 ' + $QuestionCount + ' 个问题' }
    } else {
        $detail = '本次处理 ' + $QuestionCount + ' 个问题'
    }
    return '部署完成通知：' + $ProjectName + ' ' + $detail
}

function Test-RcValueKey {
    param([string]$Key)
    switch -CaseSensitive ($Key) {
        'project_name' { return $true }
        'deploy_time' { return $true }
        'deploy_info' { return $true }
        'completed_count' { return $true }
        'question_count' { return $true }
        'completed_items' { return $true }
        'questions_items' { return $true }
        'system_link' { return $true }
        'summary_content' { return $true }
    }
    return $false
}

function Get-RcPlaceholderKeysFromText {
    param([string]$Text, $Set)
    if ($null -eq $Text) { return }
    foreach ($m in $script:RcPlaceholderRegex.Matches($Text)) {
        $Set[$m.Groups[1].Value] = $true
    }
}

function Get-RcTemplatePlaceholderSet {
    param([AllowNull()]$Node, $Set)
    if ($null -eq $Node) { return }
    if ($Node -is [string]) {
        Get-RcPlaceholderKeysFromText $Node $Set
        return
    }
    if (Test-RcList $Node) {
        foreach ($item in $Node) { Get-RcTemplatePlaceholderSet $item $Set }
        return
    }
    if (Test-RcDict $Node) {
        foreach ($p in @(Get-YangObjectProperties $Node)) {
            Get-RcPlaceholderKeysFromText ([string]$p.Name) $Set
            Get-RcTemplatePlaceholderSet $p.Value $Set
        }
    }
}

function Expand-RcPlaceholders {
    param([string]$Text, $Values, $Seen)
    if ($Text.Length -eq 0) { return '' }
    $matches = $script:RcPlaceholderRegex.Matches($Text)
    if ($matches.Count -eq 0) { return $Text }
    $sb = New-Object System.Text.StringBuilder
    $last = 0
    foreach ($m in $matches) {
        [void]$sb.Append($Text.Substring($last, $m.Index - $last))
        $key = $m.Groups[1].Value
        if (-not $Values.Contains($key)) {
            throw (New-RcError ('模板包含未知占位符: ' + $key))
        }
        $Seen[$key] = $true
        [void]$sb.Append([string]$Values[$key])
        $last = $m.Index + $m.Length
    }
    [void]$sb.Append($Text.Substring($last))
    return $sb.ToString()
}

function Copy-RcFilledNode {
    param([AllowNull()]$Node, $Values, $Seen)
    if ($null -eq $Node) { return $null }
    if ($Node -is [string]) {
        return (Expand-RcPlaceholders -Text $Node -Values $Values -Seen $Seen)
    }
    if (Test-RcList $Node) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $Node) {
            [void]$list.Add((Copy-RcFilledNode -Node $item -Values $Values -Seen $Seen))
        }
        return ,$list
    }
    if (Test-RcDict $Node) {
        $obj = [ordered]@{}
        foreach ($p in @(Get-YangObjectProperties $Node)) {
            $filled = Copy-RcFilledNode -Node $p.Value -Values $Values -Seen $Seen
            $obj.Add([string]$p.Name, $filled)
        }
        return $obj
    }
    return $Node
}

function Invoke-RcHideEmptySections {
    param($Card, [bool]$HasCompleted, [bool]$HasQuestions, [bool]$HasSystemUrl)
    $bodyField = Get-RcField $Card 'body'
    if (-not $bodyField.Exists -or -not (Test-RcDict $bodyField.Value)) {
        throw (New-RcError '卡片 body.elements 无效')
    }
    $body = $bodyField.Value
    $elsField = Get-RcField $body 'elements'
    if (-not $elsField.Exists -or -not (Test-RcList $elsField.Value)) {
        throw (New-RcError '卡片 body.elements 无效')
    }
    $elements = $elsField.Value

    $stats = $null
    foreach ($el in $elements) {
        if (Test-RcDict $el) {
            $idField = Get-RcField $el 'element_id'
            if ($idField.Exists -and ($idField.Value -is [string]) -and ([string]$idField.Value -ceq 'stats_block')) {
                $stats = $el
                break
            }
        }
    }
    if ($null -ne $stats) {
        $colsField = Get-RcField $stats 'columns'
        if ($colsField.Exists -and (Test-RcList $colsField.Value) -and $colsField.Value.Count -eq 2) {
            $columns = $colsField.Value
            if (-not $HasCompleted) {
                $newCols = New-Object System.Collections.ArrayList
                [void]$newCols.Add($columns[1])
                $stats['columns'] = $newCols
            } elseif (-not $HasQuestions) {
                $newCols = New-Object System.Collections.ArrayList
                [void]$newCols.Add($columns[0])
                $stats['columns'] = $newCols
            }
        }
    }

    $hidden = New-Object System.Collections.ArrayList
    if (-not $HasCompleted) {
        [void]$hidden.Add('completed_title')
        [void]$hidden.Add('completed_items')
    }
    if (-not $HasQuestions) {
        [void]$hidden.Add('questions_title')
        [void]$hidden.Add('questions_items')
    }
    if (-not $HasSystemUrl) {
        [void]$hidden.Add('system_link')
    }
    if ($hidden.Count -gt 0) {
        $filtered = New-Object System.Collections.ArrayList
        foreach ($el in $elements) {
            $remove = $false
            if (Test-RcDict $el) {
                $idField = Get-RcField $el 'element_id'
                if ($idField.Exists -and ($idField.Value -is [string])) {
                    foreach ($hid in $hidden) {
                        if ([string]$idField.Value -ceq [string]$hid) { $remove = $true; break }
                    }
                }
            }
            if (-not $remove) { [void]$filtered.Add($el) }
        }
        $body['elements'] = $filtered
    }
}

function Visit-RcComponents {
    param([AllowNull()]$Elements, $State)
    if (-not (Test-RcList $Elements)) { return }
    foreach ($el in $Elements) {
        if (-not (Test-RcDict $el)) { continue }
        $State.Count += 1
        $idField = Get-RcField $el 'element_id'
        if ($idField.Exists -and $null -ne $idField.Value) {
            $eid = $idField.Value
            if (-not ($eid -is [string]) -or -not $script:RcElementIdRegex.IsMatch([string]$eid)) {
                throw (New-RcError ('非法 element_id: ' + (Get-RcPyRepr $eid)))
            }
            if ($State.Seen.ContainsKey([string]$eid)) {
                throw (New-RcError ('element_id 重复: ' + [string]$eid))
            }
            $State.Seen[[string]$eid] = $true
        }
        $ef = Get-RcField $el 'elements'
        if ($ef.Exists) { Visit-RcComponents -Elements $ef.Value -State $State }
        $cf = Get-RcField $el 'columns'
        if ($cf.Exists) { Visit-RcComponents -Elements $cf.Value -State $State }
    }
}

function Test-RcDoubleBraces {
    param([AllowNull()]$Node)
    if ($null -eq $Node) { return }
    if ($Node -is [string]) {
        if ($Node.Contains('{{') -or $Node.Contains('}}')) {
            throw (New-RcError '卡片仍包含双花括号，可能存在未替换占位符或非法动态内容')
        }
        return
    }
    if (Test-RcList $Node) {
        foreach ($item in $Node) { Test-RcDoubleBraces $item }
        return
    }
    if (Test-RcDict $Node) {
        foreach ($p in @(Get-YangObjectProperties $Node)) { Test-RcDoubleBraces $p.Value }
    }
}

function Test-RcMarkdownTag {
    param([AllowNull()]$Node)
    if ($null -eq $Node) { return $false }
    if (Test-RcDict $Node) {
        $tf = Get-RcField $Node 'tag'
        if ($tf.Exists -and ($tf.Value -is [string]) -and ([string]$tf.Value -ceq 'lark_md')) { return $true }
        foreach ($p in @(Get-YangObjectProperties $Node)) {
            if (Test-RcMarkdownTag $p.Value) { return $true }
        }
        return $false
    }
    if (Test-RcList $Node) {
        foreach ($item in $Node) {
            if (Test-RcMarkdownTag $item) { return $true }
        }
    }
    return $false
}

function Invoke-RcValidateCard {
    param([AllowNull()]$Card)
    if (-not (Test-RcDict $Card)) {
        throw (New-RcError '卡片必须是 JSON 对象')
    }
    $schemaField = Get-RcField $Card 'schema'
    if (-not $schemaField.Exists -or -not ($schemaField.Value -is [string]) -or ([string]$schemaField.Value -cne '2.0')) {
        throw (New-RcError "卡片 schema 必须是字符串 '2.0'")
    }
    $headerField = Get-RcField $Card 'header'
    if (-not $headerField.Exists -or -not (Test-RcDict $headerField.Value)) {
        throw (New-RcError '卡片缺少 header')
    }
    $bodyField = Get-RcField $Card 'body'
    if (-not $bodyField.Exists -or -not (Test-RcDict $bodyField.Value)) {
        throw (New-RcError '卡片缺少 body')
    }
    $header = $headerField.Value
    $titleField = Get-RcField $header 'title'
    if (-not $titleField.Exists -or -not (Test-RcDict $titleField.Value)) {
        throw (New-RcError '卡片缺少 header.title.content')
    }
    $contentField = Get-RcField $titleField.Value 'content'
    if (-not $contentField.Exists -or -not ($contentField.Value -is [string])) {
        throw (New-RcError '卡片缺少 header.title.content')
    }
    if ((Remove-RcPyStrip ([string]$contentField.Value)).Length -eq 0) {
        throw (New-RcError '卡片标题不能为空')
    }
    $body = $bodyField.Value
    $elsField = Get-RcField $body 'elements'
    if (-not $elsField.Exists -or -not (Test-RcList $elsField.Value) -or $elsField.Value.Count -eq 0) {
        throw (New-RcError '卡片 body.elements 不能为空')
    }

    $state = [pscustomobject]@{
        Count = 0
        Seen = @{}
    }
    Visit-RcComponents -Elements $elsField.Value -State $state
    if ($state.Count -gt $script:RcMaxElements) {
        throw (New-RcError ('卡片元素数 ' + $state.Count + ' 超过上限 ' + $script:RcMaxElements))
    }

    Test-RcDoubleBraces $Card
    if (Test-RcMarkdownTag $Card) {
        throw (New-RcError '卡片不得使用 lark_md 标签；动态文本只能放入 plain_text 或固定 completed_items / system_link markdown 组件')
    }

    $compact = [string](ConvertTo-YangJson -Value $Card -Mode 'compact' -Level 0)
    $bytes = [System.Text.Encoding]::UTF8.GetByteCount($compact)
    if ($bytes -gt $script:RcMaxCardBytes) {
        throw (New-RcError ('卡片大小 ' + $bytes + ' 字节超过上限 ' + $script:RcMaxCardBytes))
    }
    return [pscustomobject]@{
        elements = $state.Count
        bytes = $bytes
        content_hash = (Get-YangSha256Hex $compact)
        compact = $compact
    }
}

function Invoke-RcRenderCard {
    param([AllowNull()]$Template, [AllowNull()]$Payload)
    if (-not (Test-RcDict $Template)) {
        throw (New-RcError '模板必须是 JSON 对象')
    }
    $normalized = Invoke-RcValidatePayload -Payload $Payload
    $formatted = Format-RcItems -Completed $normalized.completed -Questions $normalized.questions

    $cCount = $normalized.completed.Count
    $qCount = $normalized.questions.Count
    $systemLink = ''
    if ($normalized.system_url.Length -gt 0) {
        $systemLink = '系统访问地址：[打开系统](' + $normalized.system_url + ')'
    }
    $values = [ordered]@{}
    $values.Add('project_name', $normalized.project_name)
    $values.Add('deploy_time', $normalized.deploy_time)
    $values.Add('deploy_info', $normalized.deploy_info)
    $values.Add('completed_count', $cCount.ToString([System.Globalization.CultureInfo]::InvariantCulture))
    $values.Add('question_count', $qCount.ToString([System.Globalization.CultureInfo]::InvariantCulture))
    $values.Add('completed_items', $formatted.Completed)
    $values.Add('questions_items', $formatted.Questions)
    $values.Add('system_link', $systemLink)
    $values.Add('summary_content', (Get-RcSummaryContent -ProjectName $normalized.project_name -CompletedCount $cCount -QuestionCount $qCount))

    $templateKeySet = @{}
    Get-RcTemplatePlaceholderSet -Node $Template -Set $templateKeySet
    $unknown = New-Object System.Collections.ArrayList
    foreach ($k in @($templateKeySet.Keys)) {
        if (-not (Test-RcValueKey ([string]$k))) { [void]$unknown.Add([string]$k) }
    }
    if ($unknown.Count -gt 0) {
        $sortedUnknown = @(Get-RcSortedStrings $unknown)
        throw (New-RcError ('模板包含未知占位符: ' + [string]::Join(', ', [string[]]$sortedUnknown)))
    }
    $missing = New-Object System.Collections.ArrayList
    foreach ($k in @('project_name', 'deploy_time', 'deploy_info', 'completed_count', 'question_count', 'completed_items', 'questions_items', 'system_link', 'summary_content')) {
        if (-not $templateKeySet.ContainsKey($k)) { [void]$missing.Add($k) }
    }
    if ($missing.Count -gt 0) {
        $sortedMissing = @(Get-RcSortedStrings $missing)
        throw (New-RcError ('模板缺少占位符: ' + [string]::Join(', ', [string[]]$sortedMissing)))
    }

    $seen = @{}
    $card = Copy-RcFilledNode -Node $Template -Values $values -Seen $seen
    foreach ($k in $values.Keys) {
        if (-not $seen.ContainsKey([string]$k)) {
            throw (New-RcError '模板占位符未被完整替换')
        }
    }
    Invoke-RcHideEmptySections -Card $card -HasCompleted ($cCount -gt 0) -HasQuestions ($qCount -gt 0) -HasSystemUrl ($normalized.system_url.Length -gt 0)
    $stats = Invoke-RcValidateCard -Card $card
    return [pscustomobject]@{
        card = $card
        summary = [ordered]@{
            ok = $true
            project_name = $normalized.project_name
            scope = $normalized.scope
            completed_count = $cCount
            question_count = $qCount
            elements = $stats.elements
            bytes = $stats.bytes
            content_hash = $stats.content_hash
        }
    }
}

function ConvertTo-RcDisplayPath {
    param([AllowNull()][string]$Path)
    if ($null -eq $Path) { $Path = '' }
    $p = $Path.Replace('/', '\')
    if ($p.Length -eq 0) { return '.' }
    if ($p.StartsWith('\\')) {
        $rest = $p.Substring(2)
        $parts = New-Object System.Collections.ArrayList
        foreach ($part in $rest.Split('\')) {
            if ($part.Length -eq 0 -or $part -eq '.') { continue }
            [void]$parts.Add($part)
        }
        if ($parts.Count -eq 0) { return '\\' }
        return '\\' + [string]::Join('\', [string[]]$parts.ToArray())
    }
    $drive = ''
    $rest = $p
    if ($p.Length -ge 2 -and $p[1] -eq ':' -and (($p[0] -ge 'A' -and $p[0] -le 'Z') -or ($p[0] -ge 'a' -and $p[0] -le 'z'))) {
        $drive = $p.Substring(0, 2)
        $rest = $p.Substring(2)
    }
    $rooted = $false
    if ($rest.StartsWith('\')) {
        $rooted = $true
        $rest = $rest.Substring(1)
    }
    $parts = New-Object System.Collections.ArrayList
    foreach ($part in $rest.Split('\')) {
        if ($part.Length -eq 0 -or $part -eq '.') { continue }
        [void]$parts.Add($part)
    }
    $joined = [string]::Join('\', [string[]]$parts.ToArray())
    if ($drive.Length -gt 0) {
        if ($rooted) {
            if ($joined.Length -eq 0) { return $drive + '\' }
            return $drive + '\' + $joined
        }
        return $drive + $joined
    }
    if ($rooted) {
        if ($joined.Length -eq 0) { return '\' }
        return '\' + $joined
    }
    if ($joined.Length -eq 0) { return '.' }
    return $joined
}

function Read-RcFileText {
    param([AllowNull()][string]$Path)
    if ($null -eq $Path) { $Path = '' }
    $display = ConvertTo-RcDisplayPath $Path
    $checkPath = $Path
    if ($checkPath.Length -eq 0) { $checkPath = '.' }
    if ([System.IO.Directory]::Exists($checkPath)) {
        throw (New-RcError ('[Errno 13] Permission denied: ' + (Get-RcPyStringRepr $display)))
    }
    if (-not [System.IO.File]::Exists($checkPath)) {
        throw (New-RcError ('[Errno 2] No such file or directory: ' + (Get-RcPyStringRepr $display)))
    }
    try {
        return (Read-YangTextFile -Path $Path)
    } catch {
        $ex = $_.Exception
        if ($ex -is [System.IO.FileNotFoundException] -or $ex -is [System.IO.DirectoryNotFoundException]) {
            throw (New-RcError ('[Errno 2] No such file or directory: ' + (Get-RcPyStringRepr $display)))
        }
        if ($ex -is [System.UnauthorizedAccessException]) {
            throw (New-RcError ('[Errno 13] Permission denied: ' + (Get-RcPyStringRepr $display)))
        }
        throw
    }
}

function ConvertFrom-RcJsonText {
    param([AllowNull()][string]$Text, [bool]$FromStdin)
    if ($null -eq $Text) { $Text = '' }
    if ($FromStdin -and $Text.Length -gt 0 -and [int]$Text[0] -eq 0xFEFF) {
        throw (New-RcError 'Unexpected UTF-8 BOM (decode using utf-8-sig): line 1 column 1 (char 0)')
    }
    if ($Text -match '\A[ \t\r\n]*\z') {
        throw (New-RcError 'Expecting value: line 1 column 1 (char 0)')
    }
    try {
        return ($Text | ConvertFrom-Json -ErrorAction Stop)
    } catch {
        throw (New-RcError $_.Exception.Message)
    }
}

function Write-RcStderr {
    param([string]$Message)
    $text = $Message.Replace("`r`n", "`n").Replace("`r", "`n").Replace("`n", "`r`n")
    Write-YangStderr $text
}

function Invoke-RcCli {
    param([string[]]$ArgList)
    $inputPath = $null
    $inputSet = $false
    $outputPath = ''
    $templatePath = $null
    $templateSet = $false
    $i = 0
    while ($i -lt $ArgList.Count) {
        $a = [string]$ArgList[$i]
        if ($a -ceq '--input' -or $a -ceq '--output' -or $a -ceq '--template') {
            if (($i + 1) -ge $ArgList.Count) {
                Write-RcStderr ('render_card: ' + $a + ' 缺少参数值')
                return 2
            }
            $val = [string]$ArgList[$i + 1]
            if ($a -ceq '--input') { $inputPath = $val; $inputSet = $true }
            elseif ($a -ceq '--output') { $outputPath = $val }
            else { $templatePath = $val; $templateSet = $true }
            $i += 2
            continue
        }
        if ($a.StartsWith('--input=') -or $a.StartsWith('--output=') -or $a.StartsWith('--template=')) {
            $eq = $a.IndexOf('=')
            $flag = $a.Substring(0, $eq)
            $val = $a.Substring($eq + 1)
            if ($flag -ceq '--input') { $inputPath = $val; $inputSet = $true }
            elseif ($flag -ceq '--output') { $outputPath = $val }
            else { $templatePath = $val; $templateSet = $true }
            $i += 1
            continue
        }
        if ($a -ceq '--help' -or $a -ceq '-h') {
            Write-YangStdout 'usage: render_card --input INPUT [--output OUTPUT] [--template TEMPLATE]'
            return 0
        }
        Write-RcStderr ('render_card: 未知参数: ' + $a)
        return 2
    }
    if (-not $inputSet) {
        Write-RcStderr 'render_card: 缺少必填参数 --input'
        return 2
    }
    if (-not $templateSet -or $null -eq $templatePath) {
        $templatePath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\assets\change-card.json'))
    }

    $isStdin = ($inputPath -ceq '-') -or ($inputPath -ceq '"-"')

    $payload = $null
    try {
        if ($isStdin) {
            [string]$raw = Read-YangStdin
            if ($null -eq $raw) { $raw = '' }
        } else {
            [string]$raw = Read-RcFileText -Path $inputPath
        }
        $payload = ConvertFrom-RcJsonText -Text $raw -FromStdin $isStdin
    } catch {
        Write-RcStderr ('render_card: 无法读取输入: ' + $_.Exception.Message)
        return 2
    }

    $template = $null
    try {
        [string]$tplRaw = Read-RcFileText -Path $templatePath
        $template = ConvertFrom-RcJsonText -Text $tplRaw -FromStdin $false
    } catch {
        Write-RcStderr ('render_card: 无法读取输入: ' + $_.Exception.Message)
        return 2
    }

    $result = $null
    try {
        $result = Invoke-RcRenderCard -Template $template -Payload $payload
    } catch {
        Write-RcStderr ('render_card: ' + $_.Exception.Message)
        return 2
    }

    $pretty = [string](ConvertTo-YangJson -Value $result.card -Mode 'pretty' -Level 0)
    $prettyCrlf = $pretty.Replace("`n", "`r`n")

    if ([string]::IsNullOrEmpty($outputPath)) {
        Write-YangStdout $prettyCrlf
        return 0
    }

    try {
        Write-YangTextFile -Path $outputPath -Content ($prettyCrlf + "`r`n")
    } catch {
        Write-RcStderr ('render_card: 无法写入输出: ' + $_.Exception.Message)
        return 2
    }
    $summary = $result.summary
    $summary['output'] = ConvertTo-RcDisplayPath $outputPath
    $summaryJson = [string](ConvertTo-YangJson -Value $summary -Mode 'spaced' -Level 0)
    Write-YangStdout $summaryJson
    return 0
}

$code = Invoke-RcCli -ArgList ([string[]]$args)
exit $code
