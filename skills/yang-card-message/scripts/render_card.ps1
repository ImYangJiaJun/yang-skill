# Windows PowerShell 5.1+ renderer for yang-card-message generic Feishu Card 2.0 templates.
# No Python/Perl/Node runtime dependency.

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib\yang_common.ps1')
Initialize-YangIo

$script:RcMaxElements = 200
$script:RcMaxCardBytes = 30 * 1024
$script:RcTitlePrefix = '【AI 代发】'
$script:RcSenderMark = '非本人手动发送'
$script:RcDefaultSubtitle = 'AI 助手（Claude）代发'
$script:RcPlaceholderRegex = New-Object System.Text.RegularExpressions.Regex('\{\{([a-z0-9_]+)\}\}')
$script:RcElementIdRegex = New-Object System.Text.RegularExpressions.Regex('\A[A-Za-z][A-Za-z0-9_]{0,19}\z')
$script:RcControlRegex = New-Object System.Text.RegularExpressions.Regex('[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]')
$script:RcAtMentionRegex = New-Object System.Text.RegularExpressions.Regex('<(?=/?at\b)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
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

$script:CmValueKeys = @('title', 'subtitle', 'intro', 'footnote')
for ($i = 1; $i -le 10; $i++) { $script:CmValueKeys += ('item_' + $i) }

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
    if ($null -eq $Object) { return [pscustomobject]@{ Exists = $false; Value = $null } }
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
        if ([char]::IsHighSurrogate($ch) -and ($i + 1) -lt $n -and [char]::IsLowSurrogate($Text[$i + 1])) { $i += 2 } else { $i += 1 }
        $count += 1
    }
    return $count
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

function ConvertTo-RcSanitizedText {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $t = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $t = $script:RcControlRegex.Replace($t, '')
    $t = ConvertTo-RcCollapsed $t
    return $script:RcAtMentionRegex.Replace($t, '< ')
}

function Find-RcSecret {
    param([AllowNull()][string]$Text)
    if ($null -eq $Text) { return '' }
    for ($i = 0; $i -lt $script:RcSecretNames.Count; $i++) {
        if ([regex]::IsMatch($Text, $script:RcSecretPatterns[$i])) { return $script:RcSecretNames[$i] }
    }
    return ''
}

function Assert-RcNoSecret {
    param([AllowNull()][string]$Text)
    $found = Find-RcSecret $Text
    if ($found.Length -gt 0) {
        throw (New-RcError ('检测到疑似敏感凭据（' + $found + '），已拒绝渲染；请移除敏感内容。'))
    }
}

function Read-RcRequiredString {
    param([AllowNull()]$Value, [string]$Name, [int]$MaxLen = 0, [bool]$AllowEmpty = $false)
    if (-not ($Value -is [string])) { throw (New-RcError ("$Name 必须是字符串")) }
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

function Get-RcSortedStrings {
    param([AllowNull()]$Items)
    $arr = New-Object System.Collections.ArrayList
    if ($null -ne $Items) { foreach ($item in @($Items)) { [void]$arr.Add([string]$item) } }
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
        foreach ($a in $Allowed) { if ($name -ceq $a) { $ok = $true; break } }
        if (-not $ok) { [void]$extras.Add($name) }
    }
    return @(Get-RcSortedStrings $extras)
}

function Invoke-CmValidatePayload {
    param([AllowNull()]$Payload)
    if (-not (Test-RcDict $Payload)) { throw (New-RcError 'payload 必须是 JSON 对象') }
    $extra = @(Get-RcExtraKeys $Payload @('kind', 'scope', 'title', 'subtitle', 'intro', 'items', 'footnote'))
    if ($extra.Count -gt 0) {
        throw (New-RcError ('payload 包含未知字段: ' + [string]::Join(', ', [string[]]$extra)))
    }

    $kindField = Get-RcField $Payload 'kind'
    if (-not $kindField.Exists -or -not ($kindField.Value -is [string]) -or (@('confirm', 'reply', 'progress', 'ack') -notcontains [string]$kindField.Value)) {
        throw (New-RcError 'kind 必须是 confirm、reply、progress 或 ack')
    }
    $kind = [string]$kindField.Value

    $scopeField = Get-RcField $Payload 'scope'
    if (-not $scopeField.Exists -or -not ($scopeField.Value -is [string]) -or (@('user', 'group') -notcontains [string]$scopeField.Value)) {
        throw (New-RcError "scope 必须是 'user' 或 'group'")
    }
    $scope = [string]$scopeField.Value

    $titleField = Get-RcField $Payload 'title'
    $title = Read-RcRequiredString -Value $titleField.Value -Name 'title' -MaxLen 60
    Assert-RcNoSecret $title

    $subtitleField = Get-RcField $Payload 'subtitle'
    if (-not $subtitleField.Exists -or $null -eq $subtitleField.Value) {
        $subtitle = $script:RcDefaultSubtitle
    } else {
        $subtitle = Read-RcRequiredString -Value $subtitleField.Value -Name 'subtitle' -MaxLen 80 -AllowEmpty $true
        if ($subtitle.Length -eq 0) { $subtitle = $script:RcDefaultSubtitle } else { Assert-RcNoSecret $subtitle }
    }

    $introField = Get-RcField $Payload 'intro'
    if (-not $introField.Exists -or $null -eq $introField.Value) {
        $intro = ''
    } else {
        $intro = Read-RcRequiredString -Value $introField.Value -Name 'intro' -MaxLen 500 -AllowEmpty $true
        if ($intro.Length -gt 0) { Assert-RcNoSecret $intro }
    }

    $footnoteField = Get-RcField $Payload 'footnote'
    if (-not $footnoteField.Exists -or $null -eq $footnoteField.Value) {
        $footnote = ''
    } else {
        $footnote = Read-RcRequiredString -Value $footnoteField.Value -Name 'footnote' -MaxLen 200 -AllowEmpty $true
        if ($footnote.Length -gt 0) { Assert-RcNoSecret $footnote }
    }

    $items = New-Object System.Collections.ArrayList
    $itemsField = Get-RcField $Payload 'items'
    if ($itemsField.Exists -and $null -ne $itemsField.Value) {
        if (-not (Test-RcList $itemsField.Value)) { throw (New-RcError 'items 必须是数组') }
        if ($itemsField.Value.Count -gt 10) { throw (New-RcError 'items 最多 10 条') }
        for ($i = 0; $i -lt $itemsField.Value.Count; $i++) {
            $raw = $itemsField.Value[$i]
            if (-not ($raw -is [string])) { throw (New-RcError ('items[' + ($i + 1) + '] 必须是字符串')) }
            $cleaned = ConvertTo-RcSanitizedText $raw
            if ($cleaned.Length -eq 0) { throw (New-RcError ('items[' + ($i + 1) + '] 不能为空')) }
            if ((Get-RcCodePointLength $cleaned) -gt 200) { throw (New-RcError ('items[' + ($i + 1) + '] 超过 200 字符上限')) }
            Assert-RcNoSecret $cleaned
            [void]$items.Add($cleaned)
        }
    }

    if ($kind -ceq 'ack' -and $intro.Length -eq 0) { throw (New-RcError 'ack 必须有非空 intro') }
    if ($intro.Length -eq 0 -and $items.Count -eq 0) { throw (New-RcError 'intro 与 items 不能同时为空') }

    return [pscustomobject]@{
        kind = $kind
        scope = $scope
        title = $title
        subtitle = $subtitle
        intro = $intro
        footnote = $footnote
        items = $items
    }
}

function Get-RcPlaceholderKeysFromText {
    param([string]$Text, $Set)
    if ($null -eq $Text) { return }
    foreach ($m in $script:RcPlaceholderRegex.Matches($Text)) { $Set[$m.Groups[1].Value] = $true }
}

function Get-RcTemplatePlaceholderSet {
    param([AllowNull()]$Node, $Set)
    if ($null -eq $Node) { return }
    if ($Node -is [string]) { Get-RcPlaceholderKeysFromText $Node $Set; return }
    if (Test-RcList $Node) { foreach ($item in $Node) { Get-RcTemplatePlaceholderSet $item $Set }; return }
    if (Test-RcDict $Node) {
        foreach ($p in @(Get-YangObjectProperties $Node)) {
            Get-RcPlaceholderKeysFromText ([string]$p.Name) $Set
            Get-RcTemplatePlaceholderSet $p.Value $Set
        }
    }
}

function Expand-CmPlaceholders {
    param([string]$Text, $Values, $Seen)
    if ($Text.Length -eq 0) { return '' }
    $matches = $script:RcPlaceholderRegex.Matches($Text)
    if ($matches.Count -eq 0) { return $Text }
    $sb = New-Object System.Text.StringBuilder
    $last = 0
    foreach ($m in $matches) {
        [void]$sb.Append($Text.Substring($last, $m.Index - $last))
        $key = $m.Groups[1].Value
        if (-not $Values.Contains($key)) { throw (New-RcError ('模板包含未知占位符: ' + $key)) }
        $Seen[$key] = $true
        [void]$sb.Append([string]$Values[$key])
        $last = $m.Index + $m.Length
    }
    [void]$sb.Append($Text.Substring($last))
    return $sb.ToString()
}

function Copy-CmFilledNode {
    param([AllowNull()]$Node, $Values, $Seen)
    if ($null -eq $Node) { return $null }
    if ($Node -is [string]) { return (Expand-CmPlaceholders -Text $Node -Values $Values -Seen $Seen) }
    if (Test-RcList $Node) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $Node) { [void]$list.Add((Copy-CmFilledNode -Node $item -Values $Values -Seen $Seen)) }
        return ,$list
    }
    if (Test-RcDict $Node) {
        $obj = [ordered]@{}
        foreach ($p in @(Get-YangObjectProperties $Node)) {
            $obj.Add([string]$p.Name, (Copy-CmFilledNode -Node $p.Value -Values $Values -Seen $Seen))
        }
        return $obj
    }
    return $Node
}

function Invoke-CmHideEmptyElements {
    param($Card, [int]$ItemCount, [bool]$HasIntro, [bool]$HasFootnote)
    $bodyField = Get-RcField $Card 'body'
    if (-not $bodyField.Exists -or -not (Test-RcDict $bodyField.Value)) { throw (New-RcError '卡片 body.elements 无效') }
    $body = $bodyField.Value
    $elsField = Get-RcField $body 'elements'
    if (-not $elsField.Exists -or -not (Test-RcList $elsField.Value)) { throw (New-RcError '卡片 body.elements 无效') }
    $filtered = New-Object System.Collections.ArrayList
    foreach ($el in $elsField.Value) {
        $remove = $false
        if (Test-RcDict $el) {
            $idField = Get-RcField $el 'element_id'
            if ($idField.Exists -and ($idField.Value -is [string])) {
                $eid = [string]$idField.Value
                if ($eid -ceq 'intro' -and -not $HasIntro) { $remove = $true }
                elseif ($eid -ceq 'footnote' -and -not $HasFootnote) { $remove = $true }
                elseif ($eid -ceq 'items_heading' -and $ItemCount -eq 0) { $remove = $true }
                elseif ($eid -match '^item_[0-9]+$') {
                    if ([int]$eid.Substring(5) -gt $ItemCount) { $remove = $true }
                }
            }
        }
        if (-not $remove) { [void]$filtered.Add($el) }
    }
    $body['elements'] = $filtered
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
                throw (New-RcError ('非法 element_id: ' + [string]$eid))
            }
            if ($State.Seen.ContainsKey([string]$eid)) { throw (New-RcError ('element_id 重复: ' + [string]$eid)) }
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
        if ($Node.Contains('{{') -or $Node.Contains('}}')) { throw (New-RcError '卡片仍包含双花括号，可能存在未替换占位符或非法动态内容') }
        return
    }
    if (Test-RcList $Node) { foreach ($item in $Node) { Test-RcDoubleBraces $item }; return }
    if (Test-RcDict $Node) { foreach ($p in @(Get-YangObjectProperties $Node)) { Test-RcDoubleBraces $p.Value } }
}

function Test-RcMarkdownTag {
    param([AllowNull()]$Node)
    if ($null -eq $Node) { return $false }
    if (Test-RcDict $Node) {
        $tf = Get-RcField $Node 'tag'
        if ($tf.Exists -and ($tf.Value -is [string]) -and ([string]$tf.Value -ceq 'lark_md')) { return $true }
        foreach ($p in @(Get-YangObjectProperties $Node)) { if (Test-RcMarkdownTag $p.Value) { return $true } }
        return $false
    }
    if (Test-RcList $Node) { foreach ($item in $Node) { if (Test-RcMarkdownTag $item) { return $true } } }
    return $false
}

function Test-CmContainsText {
    param([AllowNull()]$Node, [string]$Needle)
    if ($null -eq $Node) { return $false }
    if ($Node -is [string]) { return $Node.Contains($Needle) }
    if (Test-RcDict $Node) {
        foreach ($p in @(Get-YangObjectProperties $Node)) {
            if (([string]$p.Name).Contains($Needle)) { return $true }
            if (Test-CmContainsText $p.Value $Needle) { return $true }
        }
        return $false
    }
    if (Test-RcList $Node) {
        foreach ($item in $Node) { if (Test-CmContainsText $item $Needle) { return $true } }
    }
    return $false
}

function Invoke-CmValidateCard {
    param([AllowNull()]$Card)
    if (-not (Test-RcDict $Card)) { throw (New-RcError '卡片必须是 JSON 对象') }
    $schemaField = Get-RcField $Card 'schema'
    if (-not $schemaField.Exists -or -not ($schemaField.Value -is [string]) -or ([string]$schemaField.Value -cne '2.0')) {
        throw (New-RcError "卡片 schema 必须是字符串 '2.0'")
    }
    $headerField = Get-RcField $Card 'header'
    if (-not $headerField.Exists -or -not (Test-RcDict $headerField.Value)) { throw (New-RcError '卡片缺少 header') }
    $bodyField = Get-RcField $Card 'body'
    if (-not $bodyField.Exists -or -not (Test-RcDict $bodyField.Value)) { throw (New-RcError '卡片缺少 body') }
    $header = $headerField.Value
    $titleField = Get-RcField $header 'title'
    if (-not $titleField.Exists -or -not (Test-RcDict $titleField.Value)) { throw (New-RcError '卡片缺少 header.title.content') }
    $contentField = Get-RcField $titleField.Value 'content'
    if (-not $contentField.Exists -or -not ($contentField.Value -is [string])) { throw (New-RcError '卡片缺少 header.title.content') }
    $titleText = [string]$contentField.Value
    if ((Remove-RcPyStrip $titleText).Length -eq 0) { throw (New-RcError '卡片标题不能为空') }
    if (-not $titleText.StartsWith($script:RcTitlePrefix, [System.StringComparison]::Ordinal)) {
        throw (New-RcError ('卡片标题必须以 ' + $script:RcTitlePrefix + ' 开头，以明确告知接收方由 AI 代发'))
    }
    if (-not (Test-CmContainsText $Card $script:RcSenderMark)) {
        throw (New-RcError ('卡片必须包含「' + $script:RcSenderMark + '」的代发说明'))
    }
    $body = $bodyField.Value
    $elsField = Get-RcField $body 'elements'
    if (-not $elsField.Exists -or -not (Test-RcList $elsField.Value) -or $elsField.Value.Count -eq 0) {
        throw (New-RcError '卡片 body.elements 不能为空')
    }
    $state = [pscustomobject]@{ Count = 0; Seen = @{} }
    Visit-RcComponents -Elements $elsField.Value -State $state
    if ($state.Count -gt $script:RcMaxElements) {
        throw (New-RcError ('卡片元素数 ' + $state.Count + ' 超过上限 ' + $script:RcMaxElements))
    }
    Test-RcDoubleBraces $Card
    if (Test-RcMarkdownTag $Card) { throw (New-RcError '卡片不得使用 lark_md 标签；动态文本只能放入 plain_text') }

    $compact = [string](ConvertTo-YangJson -Value $Card -Mode 'compact' -Level 0)
    $bytes = [System.Text.Encoding]::UTF8.GetByteCount($compact)
    if ($bytes -gt $script:RcMaxCardBytes) {
        throw (New-RcError ('卡片大小 ' + $bytes + ' 字节超过上限 ' + $script:RcMaxCardBytes))
    }
    return [pscustomobject]@{
        elements = $state.Count
        bytes = $bytes
        content_hash = (Get-YangSha256Hex $compact)
    }
}

function Invoke-CmRenderCard {
    param([AllowNull()]$Template, [AllowNull()]$Payload)
    if (-not (Test-RcDict $Template)) { throw (New-RcError '模板必须是 JSON 对象') }
    $normalized = Invoke-CmValidatePayload -Payload $Payload

    $values = [ordered]@{}
    $values.Add('title', $normalized.title)
    $values.Add('subtitle', $normalized.subtitle)
    $values.Add('intro', $normalized.intro)
    $values.Add('footnote', $normalized.footnote)
    for ($i = 1; $i -le 10; $i++) {
        if ($i -le $normalized.items.Count) { $values.Add(('item_' + $i), ($i.ToString([System.Globalization.CultureInfo]::InvariantCulture) + '. ' + [string]$normalized.items[$i - 1])) }
        else { $values.Add(('item_' + $i), '') }
    }

    $templateKeySet = @{}
    Get-RcTemplatePlaceholderSet -Node $Template -Set $templateKeySet
    $unknown = New-Object System.Collections.ArrayList
    foreach ($k in @($templateKeySet.Keys)) {
        if ($script:CmValueKeys -notcontains [string]$k) { [void]$unknown.Add([string]$k) }
    }
    if ($unknown.Count -gt 0) {
        $sorted = @(Get-RcSortedStrings $unknown)
        throw (New-RcError ('模板包含未知占位符: ' + [string]::Join(', ', [string[]]$sorted)))
    }
    $missing = New-Object System.Collections.ArrayList
    foreach ($k in $script:CmValueKeys) { if (-not $templateKeySet.ContainsKey($k)) { [void]$missing.Add($k) } }
    if ($missing.Count -gt 0) {
        $sorted = @(Get-RcSortedStrings $missing)
        throw (New-RcError ('模板缺少占位符: ' + [string]::Join(', ', [string[]]$sorted)))
    }

    $seen = @{}
    $card = Copy-CmFilledNode -Node $Template -Values $values -Seen $seen
    foreach ($k in $script:CmValueKeys) { if (-not $seen.ContainsKey($k)) { throw (New-RcError '模板占位符未被完整替换') } }
    Invoke-CmHideEmptyElements -Card $card -ItemCount $normalized.items.Count -HasIntro ($normalized.intro.Length -gt 0) -HasFootnote ($normalized.footnote.Length -gt 0)
    $stats = Invoke-CmValidateCard -Card $card
    return [pscustomobject]@{
        card = $card
        summary = [ordered]@{
            ok = $true
            kind = $normalized.kind
            scope = $normalized.scope
            items_count = $normalized.items.Count
            elements = $stats.elements
            bytes = $stats.bytes
            content_hash = $stats.content_hash
        }
    }
}

function Read-CmFileText {
    param([AllowNull()][string]$Path)
    if ($null -eq $Path) { $Path = '' }
    if ([System.IO.Directory]::Exists($Path)) { throw (New-RcError ('无法读取输入: 是一个目录: ' + $Path)) }
    if (-not [System.IO.File]::Exists($Path)) { throw (New-RcError ('无法读取输入: 找不到文件: ' + $Path)) }
    return (Read-YangTextFile -Path $Path)
}

function ConvertFrom-RcJsonText {
    param([AllowNull()][string]$Text, [bool]$FromStdin)
    if ($null -eq $Text) { $Text = '' }
    if ($FromStdin -and $Text.Length -gt 0 -and [int]$Text[0] -eq 0xFEFF) {
        throw (New-RcError '无法读取输入: Unexpected UTF-8 BOM (decode using utf-8-sig): line 1 column 1 (char 0)')
    }
    if ($Text -match '\A[ \t\r\n]*\z') { throw (New-RcError '无法读取输入: Expecting value: line 1 column 1 (char 0)') }
    try { return ($Text | ConvertFrom-Json -ErrorAction Stop) }
    catch { throw (New-RcError ('无法读取输入: ' + $_.Exception.Message)) }
}

function Invoke-CmCli {
    param([string[]]$ArgList)
    $inputPath = $null
    $inputSet = $false
    $outputPath = ''
    $templatePath = $null
    $templateSet = $false
    $i = 0
    while ($i -lt $ArgList.Count) {
        $a = [string]$ArgList[$i]
        if ($a.StartsWith('--') -and $a.Contains('=')) {
            $eq = $a.IndexOf('='); $flag = $a.Substring(0, $eq); $val = $a.Substring($eq + 1)
            if ($flag -ceq '--input') { $inputPath = $val; $inputSet = $true }
            elseif ($flag -ceq '--output') { $outputPath = $val }
            elseif ($flag -ceq '--template') { $templatePath = $val; $templateSet = $true }
            else { Write-YangStderr ('render_card: 未知参数: ' + $flag); return 2 }
            $i += 1
            continue
        }
        if ($a -ceq '--input' -or $a -ceq '--output' -or $a -ceq '--template') {
            if (($i + 1) -ge $ArgList.Count) { Write-YangStderr ('render_card: ' + $a + ' 缺少参数值'); return 2 }
            $val = [string]$ArgList[$i + 1]
            if ($a -ceq '--input') { $inputPath = $val; $inputSet = $true }
            elseif ($a -ceq '--output') { $outputPath = $val }
            else { $templatePath = $val; $templateSet = $true }
            $i += 2
            continue
        }
        if ($a -ceq '--help' -or $a -ceq '-h') {
            Write-YangStdout 'usage: render_card --input INPUT [--output OUTPUT] [--template TEMPLATE]'
            return 0
        }
        Write-YangStderr ('render_card: 未知参数: ' + $a)
        return 2
    }
    if (-not $inputSet) { Write-YangStderr 'render_card: 缺少必填参数 --input'; return 2 }

    $isStdin = ($inputPath -ceq '-') -or ($inputPath -ceq '"-"')
    $payload = $null
    try {
        if ($isStdin) { [string]$raw = Read-YangStdin } else { [string]$raw = Read-CmFileText -Path $inputPath }
        $payload = ConvertFrom-RcJsonText -Text $raw -FromStdin $isStdin
    } catch {
        Write-YangStderr ('render_card: ' + $_.Exception.Message)
        return 2
    }

    $normalized = $null
    try { $normalized = Invoke-CmValidatePayload -Payload $payload }
    catch { Write-YangStderr ('render_card: ' + $_.Exception.Message); return 2 }

    if (-not $templateSet -or $null -eq $templatePath -or $templatePath.Length -eq 0) {
        $templatePath = [System.IO.Path]::GetFullPath((Join-Path (Join-Path $PSScriptRoot '..\assets') ($normalized.kind + '-card.json')))
    }

    $template = $null
    try {
        [string]$tplRaw = Read-YangTextFile -Path $templatePath
        $template = ConvertFrom-RcJsonText -Text $tplRaw -FromStdin $false
    } catch {
        Write-YangStderr ('render_card: 无法读取模板: ' + $_.Exception.Message)
        return 2
    }

    $result = $null
    try { $result = Invoke-CmRenderCard -Template $template -Payload $payload }
    catch { Write-YangStderr ('render_card: ' + $_.Exception.Message); return 2 }

    $pretty = [string](ConvertTo-YangJson -Value $result.card -Mode 'pretty' -Level 0)
    $prettyCrlf = $pretty.Replace("`n", "`r`n")

    if ([string]::IsNullOrEmpty($outputPath)) {
        Write-YangStdout $prettyCrlf
        return 0
    }

    try { Write-YangTextFile -Path $outputPath -Content ($prettyCrlf + "`r`n") }
    catch { Write-YangStderr ('render_card: 无法写入输出: ' + $_.Exception.Message); return 2 }

    $summary = $result.summary
    $summary['output'] = $outputPath
    $summaryJson = [string](ConvertTo-YangJson -Value $summary -Mode 'spaced' -Level 0)
    Write-YangStdout $summaryJson
    return 0
}

$code = Invoke-CmCli -ArgList ([string[]]$args)
exit $code
