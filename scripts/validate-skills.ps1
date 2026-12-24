# validate-skills.ps1 - Windows PowerShell 5.1 implementation of scripts/validate-skills.py
# Native implementation: no Python/Perl/Node dependency at runtime.

. (Join-Path $PSScriptRoot 'lib\yang_common.ps1')
Initialize-YangIo

$script:Prog = $MyInvocation.MyCommand.Name
if (-not $script:Prog) { $script:Prog = [System.IO.Path]::GetFileName($PSCommandPath) }

$script:Warnings = New-Object 'System.Collections.Generic.List[string]'
$script:Errors = New-Object 'System.Collections.Generic.List[string]'
$script:AllowedKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
foreach ($k in @('name','description','license','allowed-tools','compatibility','metadata')) { [void]$script:AllowedKeys.Add($k) }
$script:AllowedSuffixes = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
foreach ($s in @('.md','.txt','.json','.py','.rs','.sh','.ps1','.cmd','.awk','.ts','.tsx','.js','.mjs','.cjs','.jsx','.vue','.yaml','.yml','.toml','.sql','.html','.css','.svg')) { [void]$script:AllowedSuffixes.Add($s) }
$script:BannedPhrases = @('步骤', '流程是', 'workflow is', 'step 1')

# ---------------------------------------------------------------------------
# CLI (argparse-compatible)
# ---------------------------------------------------------------------------

function Write-Usage {
    Write-YangStdout ("usage: " + $script:Prog + " [-h] [--strict]")
}

function Show-Help {
    Write-YangStdout ("usage: " + $script:Prog + " [-h] [--strict]")
    Write-YangStdout ''
    Write-YangStdout 'options:'
    Write-YangStdout '  -h, --help  show this help message and exit'
    Write-YangStdout '  --strict    把警告也视为失败'
}

function Exit-CliError([string]$Message) {
    Write-YangStderr ("usage: " + $script:Prog + " [-h] [--strict]")
    Write-YangStderr ($script:Prog + ": error: " + $Message)
    exit 2
}

function Test-LongPrefix([string]$Bare, [string]$Canonical) {
    if ($Bare.Length -eq 0) { return $false }
    if ($Bare.Length -gt $Canonical.Length) { return $false }
    return $Canonical.StartsWith($Bare, [System.StringComparison]::Ordinal)
}

# ---------------------------------------------------------------------------
# Unicode / string helpers
# ---------------------------------------------------------------------------

function Test-PySpaceCode([int]$Code) {
    if (($Code -ge 9 -and $Code -le 13) -or ($Code -ge 28 -and $Code -le 31) -or $Code -eq 32) { return $true }
    if ($Code -eq 0x85 -or $Code -eq 0xA0 -or $Code -eq 0x1680) { return $true }
    if ($Code -ge 0x2000 -and $Code -le 0x200A) { return $true }
    if ($Code -eq 0x2028 -or $Code -eq 0x2029 -or $Code -eq 0x202F -or $Code -eq 0x205F -or $Code -eq 0x3000) { return $true }
    return $false
}

function Test-PySpaceChar([char]$C) {
    return (Test-PySpaceCode ([int]$C))
}

function TrimStart-Py([string]$S) {
    if ($null -eq $S) { return '' }
    $i = 0
    $len = $S.Length
    while ($i -lt $len -and (Test-PySpaceChar $S[$i])) { $i++ }
    if ($i -ge $len) { return '' }
    return $S.Substring($i)
}

function TrimEnd-Py([string]$S) {
    if ($null -eq $S) { return '' }
    $i = $S.Length - 1
    while ($i -ge 0 -and (Test-PySpaceChar $S[$i])) { $i-- }
    if ($i -lt 0) { return '' }
    return $S.Substring(0, $i + 1)
}

function Trim-Py([string]$S) {
    return (TrimEnd-Py (TrimStart-Py $S))
}

function Get-U-CpLength([string]$S) {
    if ($null -eq $S) { return 0 }
    $n = 0
    $i = 0
    $len = $S.Length
    while ($i -lt $len) {
        $n++
        if ([char]::IsHighSurrogate($S[$i]) -and ($i + 1) -lt $len -and [char]::IsLowSurrogate($S[$i + 1])) {
            $i += 2
        } else {
            $i++
        }
    }
    return $n
}

function Get-U-CpSliceFrom([string]$S, [int]$CpStart) {
    if ($CpStart -le 0) { return $S }
    $i = 0
    $len = $S.Length
    $count = 0
    while ($i -lt $len -and $count -lt $CpStart) {
        if ([char]::IsHighSurrogate($S[$i]) -and ($i + 1) -lt $len -and [char]::IsLowSurrogate($S[$i + 1])) {
            $i += 2
        } else {
            $i++
        }
        $count++
    }
    if ($i -ge $len) { return '' }
    return $S.Substring($i)
}

function Get-LeadingIndent([string]$Line) {
    $len = $Line.Length
    $i = 0
    while ($i -lt $len) {
        $c = $Line[$i]
        if ($c -ne [char]32 -and $c -ne [char]9) { break }
        $i++
    }
    return $i
}

function Test-CommentOrBlank([string]$Line) {
    if ((Trim-Py $Line) -eq '') { return $true }
    $l = TrimStart-Py $Line
    return ($l.Length -gt 0 -and $l[0] -eq [char]35)
}

function Split-LfLines([string]$S) {
    $list = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $S -or $S.Length -eq 0) { return ,$list }
    $len = $S.Length
    $start = 0
    for ($i = 0; $i -lt $len; $i++) {
        if ($S[$i] -eq [char]10) {
            $list.Add($S.Substring($start, $i - $start))
            $start = $i + 1
        }
    }
    if ($start -lt $len) {
        $list.Add($S.Substring($start, $len - $start))
    }
    return ,$list
}

function Compare-PyStr([string]$A, [string]$B) {
    $ia = 0
    $ib = 0
    $la = $A.Length
    $lb = $B.Length
    while ($ia -lt $la -and $ib -lt $lb) {
        $ca = [char]::ConvertToUtf32($A, $ia)
        $cb = [char]::ConvertToUtf32($B, $ib)
        if ($ca -ne $cb) { if ($ca -lt $cb) { return -1 } else { return 1 } }
        if ([char]::IsHighSurrogate($A[$ia]) -and ($ia + 1) -lt $la -and [char]::IsLowSurrogate($A[$ia + 1])) { $ia += 2 } else { $ia++ }
        if ([char]::IsHighSurrogate($B[$ib]) -and ($ib + 1) -lt $lb -and [char]::IsLowSurrogate($B[$ib + 1])) { $ib += 2 } else { $ib++ }
    }
    if ($ia -lt $la) { return 1 }
    if ($ib -lt $lb) { return -1 }
    return 0
}

function Get-PathParts([string]$P) {
    $list = New-Object 'System.Collections.Generic.List[string]'
    foreach ($part in $P.Split('/')) {
        if ($part.Length -gt 0) { $list.Add($part) }
    }
    return ,$list
}

function Compare-WinPath([string]$A, [string]$B) {
    $pa = Get-PathParts $A
    $pb = Get-PathParts $B
    $m = [Math]::Min($pa.Count, $pb.Count)
    for ($i = 0; $i -lt $m; $i++) {
        $ca = $pa[$i].ToLowerInvariant()
        $cb = $pb[$i].ToLowerInvariant()
        $c = Compare-PyStr $ca $cb
        if ($c -ne 0) { return $c }
    }
    if ($pa.Count -lt $pb.Count) { return -1 }
    if ($pa.Count -gt $pb.Count) { return 1 }
    return 0
}

function Get-PySuffix([string]$Name) {
    $len = $Name.Length
    $pos = -1
    for ($i = $len - 1; $i -ge 0; $i--) {
        if ($Name[$i] -eq [char]46) { $pos = $i; break }
    }
    if ($pos -ge 0 -and ($pos + 1) -lt ($len - 1)) { return $Name.Substring($pos) }
    return ''
}

function Test-NameOk([string]$S) {
    if ($S.Length -eq 0) { return $false }
    $needSeg = $true
    foreach ($ch in $S.ToCharArray()) {
        $b = [int]$ch
        if ($b -eq 45) {
            if ($needSeg) { return $false }
            $needSeg = $true
            continue
        }
        if (($b -ge 97 -and $b -le 122) -or ($b -ge 48 -and $b -le 57)) {
            $needSeg = $false
            continue
        }
        return $false
    }
    return (-not $needSeg)
}

function Test-TopKey([string]$S) {
    if ($S.Length -eq 0) { return $false }
    foreach ($ch in $S.ToCharArray()) {
        $b = [int]$ch
        if (($b -ge 48 -and $b -le 57) -or ($b -ge 65 -and $b -le 90) -or ($b -ge 97 -and $b -le 122) -or $b -eq 95 -or $b -eq 45) { continue }
        return $false
    }
    return $true
}

function Test-BlockHeader([string]$S) {
    return ($S -ceq '|' -or $S -ceq '>' -or $S -ceq '|+' -or $S -ceq '|-' -or $S -ceq '>+' -or $S -ceq '>-')
}

function Sort-PyStringList($List) {
    for ($i = 1; $i -lt $List.Count; $i++) {
        $key = $List[$i]
        $j = $i - 1
        while ($j -ge 0 -and (Compare-PyStr $List[$j] $key) -gt 0) {
            $List[$j + 1] = $List[$j]
            $j--
        }
        $List[$j + 1] = $key
    }
}

function Sort-FileListByRel($List) {
    for ($i = 1; $i -lt $List.Count; $i++) {
        $key = $List[$i]
        $j = $i - 1
        while ($j -ge 0 -and (Compare-PyStr $List[$j].Rel $key.Rel) -gt 0) {
            $List[$j + 1] = $List[$j]
            $j--
        }
        $List[$j + 1] = $key
    }
}

function Sort-FileListByWinPath($List) {
    for ($i = 1; $i -lt $List.Count; $i++) {
        $key = $List[$i]
        $j = $i - 1
        while ($j -ge 0 -and (Compare-WinPath $List[$j].Rel $key.Rel) -gt 0) {
            $List[$j + 1] = $List[$j]
            $j--
        }
        $List[$j + 1] = $key
    }
}

function Sort-SkillList($List) {
    for ($i = 1; $i -lt $List.Count; $i++) {
        $key = $List[$i]
        $j = $i - 1
        while ($j -ge 0 -and (Compare-WinPath $List[$j].Name $key.Name) -gt 0) {
            $List[$j + 1] = $List[$j]
            $j--
        }
        $List[$j + 1] = $key
    }
}

# ---------------------------------------------------------------------------
# File reading
# ---------------------------------------------------------------------------

function Test-FileHasDoubleBom([string]$Path) {
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        try {
            $buf = New-Object byte[] 6
            $n = $fs.Read($buf, 0, 6)
        } finally {
            $fs.Close()
        }
        return ($n -eq 6 -and $buf[0] -eq 0xEF -and $buf[1] -eq 0xBB -and $buf[2] -eq 0xBF -and $buf[3] -eq 0xEF -and $buf[4] -eq 0xBB -and $buf[5] -eq 0xBF)
    } catch {
        return $false
    }
}

function Read-NormText([string]$Path) {
    $script:RT_Ok = $false
    $script:RT_Err = ''
    $script:RT_Text = ''
    try {
        $raw = Read-YangTextFile -Path $Path
    } catch {
        $script:RT_Err = $_.Exception.Message
        return $false
    }
    if ($null -eq $raw) { $raw = '' }
    # Read-YangTextFile strips up to two leading UTF-8 BOMs (StreamReader + explicit
    # U+FEFF strip); Python's utf-8-sig strips exactly one. Restore one when the file
    # began with two or more BOM sequences.
    if (Test-FileHasDoubleBom $Path) { $raw = [char]0xFEFF + $raw }
    $raw = $raw.Replace("`r`n", "`n").Replace("`r", "`n")
    $script:RT_Text = $raw
    $script:RT_Ok = $true
    return $true
}

# ---------------------------------------------------------------------------
# Frontmatter parsing
# ---------------------------------------------------------------------------

function Test-DashLine([string]$Line) {
    if ($Line.Length -lt 3) { return $false }
    if ($Line.Substring(0, 3) -cne '---') { return $false }
    for ($i = 3; $i -lt $Line.Length; $i++) {
        $c = $Line[$i]
        if ($c -ne [char]32 -and $c -ne [char]9) { return $false }
    }
    return $true
}

function Split-FrontmatterPrepare([string]$Text) {
    $script:SF_Ok = $false
    $script:SF_BodyLines = 0
    $script:PF_Lines = New-Object 'System.Collections.Generic.List[string]'
    if ($Text.Length -gt 0 -and [int]$Text[0] -eq 0xFEFF) { $Text = $Text.Substring(1) }
    $lines = Split-LfLines $Text
    if ($lines.Count -lt 2) { return $false }
    if (-not (Test-DashLine $lines[0])) { return $false }
    $close = -1
    for ($j = 1; $j -lt $lines.Count; $j++) {
        if (Test-DashLine $lines[$j]) { $close = $j; break }
    }
    if ($close -lt 0) { return $false }
    $front = New-Object 'System.Collections.Generic.List[string]'
    for ($i = 1; $i -lt $close; $i++) { $front.Add($lines[$i]) }
    if ($front.Count -gt 0 -and $front[$front.Count - 1] -eq '') { $front.RemoveAt($front.Count - 1) }
    $script:PF_Lines = $front
    $script:SF_BodyLines = $lines.Count - $close - 1
    $script:SF_Ok = $true
    return $true
}

function Reset-FrontmatterData {
    $script:F_Keys = New-Object 'System.Collections.Generic.List[string]'
    $script:F_Exists = [System.Collections.Generic.Dictionary[string,bool]]::new([System.StringComparer]::Ordinal)
    $script:F_Type = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::Ordinal)
    $script:F_Val = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::Ordinal)
    $script:MD_Order = New-Object 'System.Collections.Generic.List[string]'
    $script:MD_Exists = [System.Collections.Generic.Dictionary[string,bool]]::new([System.StringComparer]::Ordinal)
    $script:MD_Type = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::Ordinal)
    $script:MD_Val = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::Ordinal)
}

function Add-FrontField([string]$Key, [string]$Type, [string]$Val) {
    $script:F_Keys.Add($Key)
    $script:F_Exists[$Key] = $true
    $script:F_Type[$Key] = $Type
    $script:F_Val[$Key] = $Val
}

function Add-MetaEntry([string]$Key, [string]$Type, [string]$Val) {
    $script:MD_Order.Add($Key)
    $script:MD_Exists[$Key] = $true
    $script:MD_Type[$Key] = $Type
    $script:MD_Val[$Key] = $Val
}

function Strip-PlainComment([string]$Value) {
    $len = $Value.Length
    $prevSpace = $false
    $started = $false
    for ($i = 0; $i -lt $len; $i++) {
        $cp = [int]$Value[$i]
        if ($cp -eq 35) {
            if ((-not $started) -or $prevSpace) { return (TrimEnd-Py $Value.Substring(0, $i)) }
        }
        $prevSpace = Test-PySpaceChar $Value[$i]
        $started = $true
    }
    return $Value
}

function Test-HasColonSpace([string]$Value) {
    $len = $Value.Length
    for ($i = 0; $i -lt $len; $i++) {
        if ($Value[$i] -eq [char]58 -and ($i + 1) -lt $len) {
            if (Test-PySpaceChar $Value[$i + 1]) { return $true }
        }
    }
    return $false
}

function Test-PlainNumber([string]$V) {
    $pattern = '\A[-+]?(?:[0-9][0-9_]*(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][-+]?[0-9]+)?\z'
    return [System.Text.RegularExpressions.Regex]::IsMatch($V, $pattern, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)
}

function Parse-QuotedScalar([string]$Raw) {
    $script:QS_Ok = $false
    $script:QS_Val = ''
    $quote = $Raw[0]
    $len = $Raw.Length
    $sb = New-Object 'System.Text.StringBuilder'
    if ($quote -eq [char]39) {
        $i = 1
        while ($i -lt $len) {
            $c = $Raw[$i]
            if ($c -eq [char]39) {
                if (($i + 1) -lt $len -and $Raw[$i + 1] -eq [char]39) {
                    [void]$sb.Append([char]39)
                    $i += 2
                    continue
                }
                $trailing = Trim-Py $Raw.Substring($i + 1)
                if ($trailing -ne '' -and $trailing[0] -ne [char]35) { return }
                $script:QS_Ok = $true
                $script:QS_Val = $sb.ToString()
                return
            }
            [void]$sb.Append($c)
            $i++
        }
        return
    }
    $i = 1
    while ($i -lt $len) {
        $c = $Raw[$i]
        if ($c -eq [char]92) {
            if (($i + 1) -ge $len) { return }
            $nxt = $Raw[$i + 1]
            $nb = [int]$nxt
            if ($nb -eq 117) {
                if (($i + 5) -ge $len) { return }
                $hex = $Raw.Substring($i + 2, 4)
                if ($hex -notmatch '\A[0-9A-Fa-f]{4}\z') { return }
                $cp = [Convert]::ToInt32($hex, 16)
                [void]$sb.Append([char]$cp)
                $i += 6
                continue
            }
            if ($nb -eq 120) {
                if (($i + 3) -ge $len) { return }
                $hex = $Raw.Substring($i + 2, 2)
                if ($hex -notmatch '\A[0-9A-Fa-f]{2}\z') { return }
                $cp = [Convert]::ToInt32($hex, 16)
                [void]$sb.Append([char]$cp)
                $i += 4
                continue
            }
            if ($nb -eq 110) { [void]$sb.Append([char]10); $i += 2; continue }
            if ($nb -eq 116) { [void]$sb.Append([char]9); $i += 2; continue }
            if ($nb -eq 114) { [void]$sb.Append([char]13); $i += 2; continue }
            if ($nb -eq 34) { [void]$sb.Append([char]34); $i += 2; continue }
            if ($nb -eq 92) { [void]$sb.Append([char]92); $i += 2; continue }
            if ($nb -eq 47) { [void]$sb.Append([char]47); $i += 2; continue }
            if ($nb -eq 98) { [void]$sb.Append([char]8); $i += 2; continue }
            if ($nb -eq 102) { [void]$sb.Append([char]12); $i += 2; continue }
            if ($nb -eq 48) { [void]$sb.Append([char]0); $i += 2; continue }
            return
        }
        if ($c -eq [char]34) {
            $trailing = Trim-Py $Raw.Substring($i + 1)
            if ($trailing -ne '' -and $trailing[0] -ne [char]35) { return }
            $script:QS_Ok = $true
            $script:QS_Val = $sb.ToString()
            return
        }
        [void]$sb.Append($c)
        $i++
    }
}

function Parse-Scalar([string]$Raw) {
    $script:SC_Ok = $true
    $script:SC_Type = 'str'
    $script:SC_Val = ''
    $raw = Trim-Py $Raw
    if ($raw -eq '') { return }
    $c = $raw[0]
    if ($c -eq [char]39 -or $c -eq [char]34) {
        Parse-QuotedScalar $raw
        if ($script:QS_Ok) {
            $script:SC_Type = 'str'
            $script:SC_Val = $script:QS_Val
        } else {
            $script:SC_Ok = $false
        }
        return
    }
    $value = Strip-PlainComment $raw
    if ($value -eq '') { return }
    $c = $value[0]
    if ($c -eq [char]91 -or $c -eq [char]123) {
        $script:SC_Type = 'list'
        $script:SC_Val = ''
        return
    }
    if (Test-HasColonSpace $value) {
        $script:SC_Ok = $false
        return
    }
    $value = Trim-Py $value
    if ($value -ceq '~' -or $value.ToLowerInvariant() -ceq 'null') {
        $script:SC_Type = 'null'
        $script:SC_Val = ''
        return
    }
    $low = $value.ToLowerInvariant()
    if ($low -ceq 'true' -or $low -ceq 'false') {
        $script:SC_Type = 'bool'
        $script:SC_Val = $low
        return
    }
    if (Test-PlainNumber $value) {
        $script:SC_Type = 'num'
        $script:SC_Val = ''
        return
    }
    $script:SC_Type = 'str'
    $script:SC_Val = $value
}

function Parse-BlockScalar([int]$Start, [int]$ParentIndent, [string]$Header) {
    $script:BS_Ok = $false
    $script:BS_Val = ''
    $script:BS_Next = $Start
    $style = $Header[0]
    $chomp = ''
    if ($Header.Length -ge 2) { $chomp = $Header[1] }
    $raw = New-Object 'System.Collections.Generic.List[string]'
    $idx = $Start
    while ($idx -lt $script:PF_Lines.Count) {
        $line = $script:PF_Lines[$idx]
        if ((Trim-Py $line) -eq '') {
            $raw.Add('')
            $idx++
            continue
        }
        if ((Get-LeadingIndent $line) -le $ParentIndent) { break }
        $raw.Add($line)
        $idx++
    }
    $ci = -1
    for ($k = 0; $k -lt $raw.Count; $k++) {
        if ($raw[$k] -ne '') { $ci = Get-LeadingIndent $raw[$k]; break }
    }
    $content = New-Object 'System.Collections.Generic.List[string]'
    if ($ci -ne -1) {
        for ($k = 0; $k -lt $raw.Count; $k++) {
            if ($raw[$k] -eq '') {
                $content.Add('')
            } elseif ((Get-U-CpLength $raw[$k]) -ge $ci) {
                $content.Add((Get-U-CpSliceFrom $raw[$k] $ci))
            } else {
                $content.Add((TrimStart-Py $raw[$k]))
            }
        }
    }
    if ($chomp -cne '+') {
        while ($content.Count -gt 0 -and $content[$content.Count - 1] -eq '') { $content.RemoveAt($content.Count - 1) }
    }
    $out = ''
    if ($style -eq [char]124) {
        $out = [string]::Join("`n", $content.ToArray())
    } else {
        $i = 0
        while ($i -lt $content.Count) {
            if ($content[$i] -eq '') {
                $cnt = 0
                while ($i -lt $content.Count -and $content[$i] -eq '') { $cnt++; $i++ }
                for ($k = 0; $k -lt $cnt; $k++) { $out += "`n" }
                continue
            }
            $chunk = ''
            $first = $true
            while ($i -lt $content.Count -and $content[$i] -ne '') {
                if (-not $first) { $chunk += ' ' }
                $chunk += $content[$i]
                $first = $false
                $i++
            }
            $out += $chunk
        }
    }
    if ($content.Count -gt 0 -and $chomp -cne '-') { $out += "`n" }
    $script:BS_Ok = $true
    $script:BS_Val = $out
    $script:BS_Next = $idx
}

function Parse-MetadataBlock([int]$Start) {
    $script:MB_Ok = $false
    $script:MB_Next = $Start
    $idx = $Start
    $base = -1
    while ($idx -lt $script:PF_Lines.Count) {
        $line = $script:PF_Lines[$idx]
        if (Test-CommentOrBlank $line) { $idx++; continue }
        $indent = Get-LeadingIndent $line
        if ($indent -eq 0) { break }
        if ($base -eq -1) { $base = $indent }
        elseif ($indent -ne $base) { return }
        $content = Trim-Py $line.Substring($indent)
        $colon = $content.IndexOf(':')
        if ($colon -lt 0) { return }
        $keyPart = $content.Substring(0, $colon)
        $rest = $content.Substring($colon + 1)
        $key = Trim-Py $keyPart
        if ($key -eq '' -or $script:MD_Exists.ContainsKey($key)) { return }
        $rest = Trim-Py $rest
        $restClean = Trim-Py (Strip-PlainComment $rest)
        if (Test-BlockHeader $restClean) {
            Parse-BlockScalar ($idx + 1) $indent $restClean
            if (-not $script:BS_Ok) { return }
            Add-MetaEntry $key 'str' $script:BS_Val
            $idx = $script:BS_Next
            continue
        }
        if ($restClean -eq '') {
            $nxt = $idx + 1
            while ($nxt -lt $script:PF_Lines.Count -and (Test-CommentOrBlank $script:PF_Lines[$nxt])) { $nxt++ }
            if ($nxt -lt $script:PF_Lines.Count -and (Get-LeadingIndent $script:PF_Lines[$nxt]) -gt $indent) { return }
            Add-MetaEntry $key 'str' ''
            $idx++
            continue
        }
        Parse-Scalar $rest
        if (-not $script:SC_Ok) { return }
        Add-MetaEntry $key $script:SC_Type $script:SC_Val
        $idx++
    }
    $script:MB_Ok = $true
    $script:MB_Next = $idx
}

function Parse-FrontmatterPrepared {
    Reset-FrontmatterData
    $script:FP_Ok = $false
    $idx = 0
    while ($idx -lt $script:PF_Lines.Count) {
        $line = $script:PF_Lines[$idx]
        if (Test-CommentOrBlank $line) { $idx++; continue }
        if ((Get-LeadingIndent $line) -gt 0 -or $line.IndexOf(':') -lt 0) { return $false }
        $colon = $line.IndexOf(':')
        $keyPart = $line.Substring(0, $colon)
        $rest = $line.Substring($colon + 1)
        $key = Trim-Py $keyPart
        if ($key -eq '' -or -not (Test-TopKey $key) -or $script:F_Exists.ContainsKey($key)) { return $false }
        $rest = Trim-Py $rest
        $restClean = Trim-Py (Strip-PlainComment $rest)
        if ($key -ceq 'metadata') {
            if ($restClean -eq '') {
                Parse-MetadataBlock ($idx + 1)
                if (-not $script:MB_Ok) { return $false }
                $idx = $script:MB_Next
                if ($script:MD_Order.Count -gt 0) { Add-FrontField $key 'map' '' }
                else { Add-FrontField $key 'null' '' }
            } elseif ($restClean -ceq '{}') {
                Add-FrontField $key 'map' ''
                $idx++
            } else {
                Parse-Scalar $rest
                if (-not $script:SC_Ok) { return $false }
                Add-FrontField $key $script:SC_Type $script:SC_Val
                $idx++
            }
            continue
        }
        if (Test-BlockHeader $restClean) {
            Parse-BlockScalar ($idx + 1) 0 $restClean
            if (-not $script:BS_Ok) { return $false }
            Add-FrontField $key 'str' $script:BS_Val
            $idx = $script:BS_Next
            continue
        }
        if ($restClean -eq '') {
            $nxt = $idx + 1
            while ($nxt -lt $script:PF_Lines.Count -and (Test-CommentOrBlank $script:PF_Lines[$nxt])) { $nxt++ }
            if ($nxt -lt $script:PF_Lines.Count -and (Get-LeadingIndent $script:PF_Lines[$nxt]) -gt 0) { return $false }
            Add-FrontField $key 'str' ''
            $idx++
            continue
        }
        Parse-Scalar $rest
        if (-not $script:SC_Ok) { return $false }
        Add-FrontField $key $script:SC_Type $script:SC_Val
        $idx++
    }
    $script:FP_Ok = $true
    return $true
}

function Test-TriggerPrefix([string]$Desc) {
    $pattern = '\A(?:Use when\b|适用于|用于|When\b)'
    $opts = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    return [System.Text.RegularExpressions.Regex]::IsMatch($Desc, $pattern, $opts)
}

function Add-Err([string]$Message) { $script:Errors.Add($Message) }
function Add-Warn([string]$Message) { $script:Warnings.Add($Message) }

function Validate-FrontFields([string]$Rel, [string]$DirName) {
    $keys = New-Object 'System.Collections.Generic.List[string]'
    foreach ($k in $script:F_Keys) { $keys.Add($k) }
    Sort-PyStringList $keys
    foreach ($key in $keys) {
        if (-not $script:AllowedKeys.Contains($key)) {
            Add-Err ($Rel + "/SKILL.md: frontmatter 包含未知字段 '" + $key + "'")
        }
    }
    foreach ($key in @('license', 'allowed-tools')) {
        if ($script:F_Exists.ContainsKey($key) -and $script:F_Type[$key] -cne 'str') {
            Add-Err ($Rel + '/SKILL.md: ' + $key + ' 必须是字符串')
        }
    }

    if ((-not $script:F_Exists.ContainsKey('name')) -or $script:F_Type['name'] -ceq 'null' -or ($script:F_Type['name'] -ceq 'str' -and (Trim-Py $script:F_Val['name']) -eq '')) {
        Add-Err ($Rel + '/SKILL.md: frontmatter 缺少 name')
    } elseif ($script:F_Type['name'] -cne 'str') {
        Add-Err ($Rel + '/SKILL.md: name 必须是字符串')
    } else {
        $name = $script:F_Val['name']
        $namePattern = '\A[a-z0-9]+(?:-[a-z0-9]+)*\z'
        if ((Get-U-CpLength $name) -gt 64 -or -not [System.Text.RegularExpressions.Regex]::IsMatch($name, $namePattern, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)) {
            Add-Err ($Rel + "/SKILL.md: name '" + $name + "' 不合法（需匹配 ^[a-z0-9]+(?:-[a-z0-9]+)*`$ 且不超过 64 字符）")
        } elseif ($name -cne $DirName) {
            Add-Err ($Rel + "/SKILL.md: name '" + $name + "' 与目录名 '" + $DirName + "' 不一致")
        }
    }

    if ((-not $script:F_Exists.ContainsKey('description')) -or $script:F_Type['description'] -ceq 'null' -or ($script:F_Type['description'] -ceq 'str' -and (Trim-Py $script:F_Val['description']) -eq '')) {
        Add-Err ($Rel + '/SKILL.md: frontmatter 缺少 description')
    } elseif ($script:F_Type['description'] -cne 'str') {
        Add-Err ($Rel + '/SKILL.md: description 必须是字符串')
    } else {
        $desc = $script:F_Val['description']
        $len = Get-U-CpLength $desc
        if ($len -gt 1024) { Add-Err ($Rel + '/SKILL.md: description 长度 ' + $len + ' > 1024 上限') }
        if ($len -gt 500) { Add-Warn ($Rel + '/SKILL.md: description 长度 ' + $len + ' > 500，建议精简') }
        if (-not (Test-TriggerPrefix $desc)) {
            Add-Warn ($Rel + "/SKILL.md: description 建议以 'Use when' / '适用于' / '用于' / 'When' 开头")
        }
        $lowd = $desc.ToLowerInvariant()
        foreach ($ph in $script:BannedPhrases) {
            if ($lowd.IndexOf($ph.ToLowerInvariant(), [System.StringComparison]::Ordinal) -ge 0) {
                Add-Warn ($Rel + "/SKILL.md: description 疑似复述流程（含 '" + $ph + "'），应只描述触发条件")
                break
            }
        }
        if ($desc.IndexOf('<') -ge 0 -or $desc.IndexOf('>') -ge 0) {
            Add-Err ($Rel + "/SKILL.md: description 不能包含 '<' 或 '>' 字符")
        }
    }

    if ($script:F_Exists.ContainsKey('compatibility')) {
        if ($script:F_Type['compatibility'] -cne 'str') {
            Add-Err ($Rel + '/SKILL.md: compatibility 必须是字符串')
        } elseif ((Get-U-CpLength $script:F_Val['compatibility']) -gt 500) {
            Add-Err ($Rel + '/SKILL.md: compatibility 长度 ' + (Get-U-CpLength $script:F_Val['compatibility']) + ' > 500')
        }
    }

    if ($script:F_Exists.ContainsKey('metadata')) {
        if ($script:F_Type['metadata'] -cne 'map') {
            Add-Err ($Rel + '/SKILL.md: metadata 必须是嵌套键值映射')
        } else {
            foreach ($key in $script:MD_Order) {
                if ((Trim-Py $key) -eq '') { Add-Err ($Rel + '/SKILL.md: metadata 的键必须是非空字符串') }
                if ($script:MD_Type[$key] -cne 'str') {
                    Add-Warn ($Rel + '/SKILL.md: metadata.' + $key + ' 的值建议为字符串')
                }
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Python-compatible JSON parser / checker
# ---------------------------------------------------------------------------

function ConvertTo-CpList([string]$Text) {
    $cp = New-Object 'System.Collections.Generic.List[int]'
    $i = 0
    $len = $Text.Length
    while ($i -lt $len) {
        if ([char]::IsHighSurrogate($Text[$i]) -and ($i + 1) -lt $len -and [char]::IsLowSurrogate($Text[$i + 1])) {
            $cp.Add([char]::ConvertToUtf32($Text, $i))
            $i += 2
        } else {
            $cp.Add([int]$Text[$i])
            $i++
        }
    }
    return ,$cp
}

function Get-PjCh([int]$Pos) {
    if ($Pos -lt 0 -or $Pos -ge $script:PJ_LEN) { return -1 }
    return $script:PJ_CP[$Pos]
}

function Format-PjError([string]$Msg, [int]$ErrPos) {
    $line = 1
    $lastNl = -1
    for ($i = 0; $i -lt $ErrPos -and $i -lt $script:PJ_LEN; $i++) {
        if ($script:PJ_CP[$i] -eq 10) { $line++; $lastNl = $i }
    }
    $col = $ErrPos - $lastNl
    return ($Msg + ': line ' + $line + ' column ' + $col + ' (char ' + $ErrPos + ')')
}

function Set-PjError([string]$Msg, [int]$Pos) {
    if (-not $script:PJ_Fail) { $script:PJ_Err = Format-PjError $Msg $Pos }
    $script:PJ_Fail = $true
    return $null
}

function Skip-PjWs {
    while ($script:PJ_Pos -lt $script:PJ_LEN) {
        $c = $script:PJ_CP[$script:PJ_Pos]
        if ($c -eq 32 -or $c -eq 9 -or $c -eq 10 -or $c -eq 13) { $script:PJ_Pos++ } else { break }
    }
}

function Test-PjHex4([int]$Pos) {
    if (($Pos + 4) -gt $script:PJ_LEN) { return $false }
    for ($i = 0; $i -lt 4; $i++) {
        $c = $script:PJ_CP[$Pos + $i]
        $ok = (($c -ge 48 -and $c -le 57) -or ($c -ge 65 -and $c -le 70) -or ($c -ge 97 -and $c -le 102))
        if (-not $ok) { return $false }
    }
    return $true
}

function Get-PjCpsAsString([int]$Start, [int]$End) {
    $sb = New-Object 'System.Text.StringBuilder'
    for ($i = $Start; $i -lt $End; $i++) { [void]$sb.Append([char]$script:PJ_CP[$i]) }
    return $sb.ToString()
}

function Scan-PjString {
    $begin = $script:PJ_Pos
    $i = $begin + 1
    $sb = New-Object 'System.Text.StringBuilder'
    while ($i -lt $script:PJ_LEN) {
        $c = $script:PJ_CP[$i]
        if ($c -eq 34) {
            $script:PJ_Pos = $i + 1
            return @{ Kind = 'string'; Value = $sb.ToString() }
        }
        if ($c -lt 32) { return (Set-PjError 'Invalid control character at' $i) }
        if ($c -eq 92) {
            if (($i + 1) -ge $script:PJ_LEN) { return (Set-PjError 'Unterminated string starting at' $begin) }
            $nxt = $script:PJ_CP[$i + 1]
            if ($nxt -eq 34) { [void]$sb.Append([char]34); $i += 2; continue }
            if ($nxt -eq 92) { [void]$sb.Append([char]92); $i += 2; continue }
            if ($nxt -eq 47) { [void]$sb.Append([char]47); $i += 2; continue }
            if ($nxt -eq 98) { [void]$sb.Append([char]8); $i += 2; continue }
            if ($nxt -eq 102) { [void]$sb.Append([char]12); $i += 2; continue }
            if ($nxt -eq 110) { [void]$sb.Append([char]10); $i += 2; continue }
            if ($nxt -eq 114) { [void]$sb.Append([char]13); $i += 2; continue }
            if ($nxt -eq 116) { [void]$sb.Append([char]9); $i += 2; continue }
            if ($nxt -eq 117) {
                if (-not (Test-PjHex4 ($i + 2))) { return (Set-PjError 'Invalid \uXXXX escape' ($i + 1)) }
                $hex = Get-PjCpsAsString ($i + 2) ($i + 6)
                $cp = [Convert]::ToInt32($hex, 16)
                [void]$sb.Append([char]$cp)
                $i += 6
                continue
            }
            return (Set-PjError 'Invalid \escape' $i)
        }
        if ($c -lt 65536) {
            [void]$sb.Append([char]$c)
        } else {
            [void]$sb.Append([char]::ConvertFromUtf32($c))
        }
        $i++
    }
    return (Set-PjError 'Unterminated string starting at' $begin)
}

function Test-PjDigits([int]$Pos) {
    if ($Pos -ge $script:PJ_LEN) { return $false }
    $c = $script:PJ_CP[$Pos]
    return ($c -ge 48 -and $c -le 57)
}

function Find-PjNumberEnd([int]$Pos) {
    $i = $Pos
    if ($i -lt $script:PJ_LEN -and $script:PJ_CP[$i] -eq 45) { $i++ }
    if ($i -ge $script:PJ_LEN) { return $Pos }
    $c = $script:PJ_CP[$i]
    if ($c -eq 48) {
        $i++
    } elseif ($c -ge 49 -and $c -le 57) {
        $i++
        while ($i -lt $script:PJ_LEN -and (Test-PjDigits $i)) { $i++ }
    } else {
        return $Pos
    }
    if ($i -lt $script:PJ_LEN -and $script:PJ_CP[$i] -eq 46) {
        $j = $i + 1
        if ($j -lt $script:PJ_LEN -and (Test-PjDigits $j)) {
            $i = $j + 1
            while ($i -lt $script:PJ_LEN -and (Test-PjDigits $i)) { $i++ }
        }
    }
    if ($i -lt $script:PJ_LEN) {
        $c = $script:PJ_CP[$i]
        if ($c -eq 101 -or $c -eq 69) {
            $j = $i + 1
            if ($j -lt $script:PJ_LEN -and ($script:PJ_CP[$j] -eq 43 -or $script:PJ_CP[$j] -eq 45)) { $j++ }
            if ($j -lt $script:PJ_LEN -and (Test-PjDigits $j)) {
                $i = $j + 1
                while ($i -lt $script:PJ_LEN -and (Test-PjDigits $i)) { $i++ }
            }
        }
    }
    return $i
}

function Test-PjLiteral([string]$Lit, [int]$Pos) {
    $n = $Lit.Length
    if (($Pos + $n) -gt $script:PJ_LEN) { return $false }
    for ($k = 0; $k -lt $n; $k++) {
        if ($script:PJ_CP[$Pos + $k] -ne [int]$Lit[$k]) { return $false }
    }
    return $true
}

function Scan-PjValue {
    if ($script:PJ_Pos -ge $script:PJ_LEN) { return (Set-PjError 'Expecting value' $script:PJ_Pos) }
    $c = $script:PJ_CP[$script:PJ_Pos]
    if ($c -eq 34) { return (Scan-PjString) }
    if ($c -eq 123) { return (Scan-PjObject) }
    if ($c -eq 91) { return (Scan-PjArray) }
    $end = Find-PjNumberEnd $script:PJ_Pos
    if ($end -gt $script:PJ_Pos) {
        $raw = Get-PjCpsAsString $script:PJ_Pos $end
        $script:PJ_Pos = $end
        return @{ Kind = 'number'; Raw = $raw }
    }
    if (Test-PjLiteral 'true' $script:PJ_Pos) { $script:PJ_Pos += 4; return @{ Kind = 'bool'; Value = $true } }
    if (Test-PjLiteral 'false' $script:PJ_Pos) { $script:PJ_Pos += 5; return @{ Kind = 'bool'; Value = $false } }
    if (Test-PjLiteral 'null' $script:PJ_Pos) { $script:PJ_Pos += 4; return @{ Kind = 'null' } }
    if (Test-PjLiteral 'NaN' $script:PJ_Pos) { $script:PJ_Pos += 3; return @{ Kind = 'number'; Raw = 'NaN' } }
    if (Test-PjLiteral 'Infinity' $script:PJ_Pos) { $script:PJ_Pos += 8; return @{ Kind = 'number'; Raw = 'Infinity' } }
    if (Test-PjLiteral '-Infinity' $script:PJ_Pos) { $script:PJ_Pos += 9; return @{ Kind = 'number'; Raw = '-Infinity' } }
    return (Set-PjError 'Expecting value' $script:PJ_Pos)
}

function Scan-PjObject {
    $map = [System.Collections.Generic.Dictionary[string,object]]::new([System.StringComparer]::Ordinal)
    $node = @{ Kind = 'object'; Map = $map }
    $script:PJ_Pos++
    Skip-PjWs
    $i = $script:PJ_Pos
    if ($i -lt $script:PJ_LEN -and $script:PJ_CP[$i] -eq 125) {
        $script:PJ_Pos = $i + 1
        return $node
    }
    if ($i -ge $script:PJ_LEN -or $script:PJ_CP[$i] -ne 34) {
        return (Set-PjError 'Expecting property name enclosed in double quotes' $i)
    }
    while ($true) {
        $script:PJ_Pos = $i
        $keyNode = Scan-PjString
        if ($script:PJ_Fail) { return $null }
        $key = $keyNode.Value
        $i = $script:PJ_Pos
        $script:PJ_Pos = $i
        Skip-PjWs
        $i = $script:PJ_Pos
        if ($i -ge $script:PJ_LEN -or $script:PJ_CP[$i] -ne 58) {
            return (Set-PjError "Expecting ':' delimiter" $i)
        }
        $i++
        $script:PJ_Pos = $i
        Skip-PjWs
        $valNode = Scan-PjValue
        if ($script:PJ_Fail) { return $null }
        $map[$key] = $valNode
        $i = $script:PJ_Pos
        $script:PJ_Pos = $i
        Skip-PjWs
        $i = $script:PJ_Pos
        if ($i -ge $script:PJ_LEN) {
            return (Set-PjError "Expecting ',' delimiter" $i)
        }
        $c = $script:PJ_CP[$i]
        if ($c -eq 125) {
            $script:PJ_Pos = $i + 1
            return $node
        }
        if ($c -ne 44) {
            return (Set-PjError "Expecting ',' delimiter" $i)
        }
        $commaIdx = $i
        $i++
        $script:PJ_Pos = $i
        Skip-PjWs
        $i = $script:PJ_Pos
        if ($i -lt $script:PJ_LEN -and $script:PJ_CP[$i] -eq 125) {
            return (Set-PjError 'Illegal trailing comma before end of object' $commaIdx)
        }
        if ($i -ge $script:PJ_LEN -or $script:PJ_CP[$i] -ne 34) {
            return (Set-PjError 'Expecting property name enclosed in double quotes' $i)
        }
    }
}

function Scan-PjArray {
    $items = New-Object 'System.Collections.Generic.List[object]'
    $node = @{ Kind = 'array'; Items = $items }
    $script:PJ_Pos++
    Skip-PjWs
    $i = $script:PJ_Pos
    if ($i -lt $script:PJ_LEN -and $script:PJ_CP[$i] -eq 93) {
        $script:PJ_Pos = $i + 1
        return $node
    }
    while ($true) {
        $script:PJ_Pos = $i
        Skip-PjWs
        $valNode = Scan-PjValue
        if ($script:PJ_Fail) { return $null }
        $items.Add($valNode)
        $i = $script:PJ_Pos
        $script:PJ_Pos = $i
        Skip-PjWs
        $i = $script:PJ_Pos
        if ($i -ge $script:PJ_LEN) {
            return (Set-PjError "Expecting ',' delimiter" $i)
        }
        $c = $script:PJ_CP[$i]
        if ($c -eq 93) {
            $script:PJ_Pos = $i + 1
            return $node
        }
        if ($c -ne 44) {
            return (Set-PjError "Expecting ',' delimiter" $i)
        }
        $commaIdx = $i
        $i++
        $script:PJ_Pos = $i
        Skip-PjWs
        $i = $script:PJ_Pos
        if ($i -lt $script:PJ_LEN -and $script:PJ_CP[$i] -eq 93) {
            return (Set-PjError 'Illegal trailing comma before end of array' $commaIdx)
        }
    }
}

function Parse-PyJson([string]$Text) {
    $script:PJ_CP = ConvertTo-CpList $Text
    $script:PJ_LEN = $script:PJ_CP.Count
    $script:PJ_Pos = 0
    $script:PJ_Err = ''
    $script:PJ_Fail = $false
    if ($script:PJ_LEN -gt 0 -and $script:PJ_CP[0] -eq 0xFEFF) {
        Set-PjError 'Unexpected UTF-8 BOM (decode using utf-8-sig)' 0 | Out-Null
        return @{ Error = $script:PJ_Err; Node = $null }
    }
    Skip-PjWs
    if ($script:PJ_Pos -ge $script:PJ_LEN) {
        Set-PjError 'Expecting value' $script:PJ_Pos | Out-Null
        return @{ Error = $script:PJ_Err; Node = $null }
    }
    $node = Scan-PjValue
    if ($script:PJ_Fail) {
        return @{ Error = $script:PJ_Err; Node = $null }
    }
    Skip-PjWs
    if ($script:PJ_Pos -lt $script:PJ_LEN) {
        Set-PjError 'Extra data' $script:PJ_Pos | Out-Null
        return @{ Error = $script:PJ_Err; Node = $null }
    }
    return @{ Error = ''; Node = $node }
}

function Convert-PyNumberStr([string]$Raw) {
    if ($Raw -ceq 'NaN') { return 'nan' }
    if ($Raw -ceq 'Infinity') { return 'inf' }
    if ($Raw -ceq '-Infinity') { return '-inf' }
    if ($Raw.IndexOf('.') -lt 0 -and $Raw.IndexOf('e') -lt 0 -and $Raw.IndexOf('E') -lt 0) {
        if ($Raw -ceq '-0') { return '0' }
        return $Raw
    }
    try {
        $d = [double]::Parse($Raw, [System.Globalization.CultureInfo]::InvariantCulture)
    } catch {
        return $Raw
    }
    if ([double]::IsNaN($d)) { return 'nan' }
    if ([double]::IsPositiveInfinity($d)) { return 'inf' }
    if ([double]::IsNegativeInfinity($d)) { return '-inf' }
    $s = $d.ToString('R', [System.Globalization.CultureInfo]::InvariantCulture)
    $s = $s.Replace('E', 'e')
    if ($s.IndexOf('.') -lt 0 -and $s.IndexOf('e') -lt 0) { $s += '.0' }
    return $s
}

function Convert-PyReprString([string]$S) {
    $sb = New-Object 'System.Text.StringBuilder'
    [void]$sb.Append("'")
    foreach ($ch in $S.ToCharArray()) {
        $b = [int]$ch
        if ($ch -eq [char]92) { [void]$sb.Append('\\') }
        elseif ($ch -eq [char]39) { [void]$sb.Append("\'") }
        elseif ($b -eq 10) { [void]$sb.Append('\n') }
        elseif ($b -eq 13) { [void]$sb.Append('\r') }
        elseif ($b -eq 9) { [void]$sb.Append('\t') }
        elseif ($b -lt 32) { [void]$sb.Append(('\x{0:x2}' -f $b)) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append("'")
    return $sb.ToString()
}

function Convert-PyJsonRepr($Node) {
    $kind = $Node.Kind
    if ($kind -ceq 'string') { return (Convert-PyReprString $Node.Value) }
    if ($kind -ceq 'null') { return 'None' }
    if ($kind -ceq 'bool') { if ($Node.Value) { return 'True' } else { return 'False' } }
    if ($kind -ceq 'number') { return (Convert-PyNumberStr $Node.Raw) }
    if ($kind -ceq 'array') {
        $parts = New-Object 'System.Collections.Generic.List[string]'
        foreach ($item in $Node.Items) { $parts.Add((Convert-PyJsonRepr $item)) }
        return ('[' + [string]::Join(', ', $parts.ToArray()) + ']')
    }
    if ($kind -ceq 'object') {
        $parts = New-Object 'System.Collections.Generic.List[string]'
        foreach ($kv in $Node.Map.GetEnumerator()) {
            $parts.Add((Convert-PyReprString $kv.Key) + ': ' + (Convert-PyJsonRepr $kv.Value))
        }
        return ('{' + [string]::Join(', ', $parts.ToArray()) + '}')
    }
    return 'None'
}

function Convert-PyJsonStr($Node) {
    if ($Node.Kind -ceq 'string') { return $Node.Value }
    return (Convert-PyJsonRepr $Node)
}

# ---------------------------------------------------------------------------
# Markdown links
# ---------------------------------------------------------------------------

function Test-FenceOpen([string]$Line) {
    $script:FO_Char = [char]0
    $script:FO_Len = 0
    $len = $Line.Length
    $j = 0
    $lead = 0
    while ($lead -lt 3 -and $j -lt $len) {
        $c = $Line[$j]
        if ($c -eq [char]32 -or $c -eq [char]9) { $lead++; $j++ } else { break }
    }
    if ($j -ge $len) { return $false }
    $c = $Line[$j]
    if ($c -ne [char]96 -and $c -ne [char]126) { return $false }
    $run = 0
    while ($j -lt $len -and $Line[$j] -eq $c) { $run++; $j++ }
    if ($run -lt 3) { return $false }
    $script:FO_Char = $c
    $script:FO_Len = $run
    return $true
}

function Test-FenceClose([string]$Line, [char]$Fc, [int]$Flen) {
    $len = $Line.Length
    $j = 0
    $lead = 0
    while ($lead -lt 3 -and $j -lt $len) {
        $c = $Line[$j]
        if ($c -eq [char]32 -or $c -eq [char]9) { $lead++; $j++ } else { break }
    }
    if ($j -ge $len -or $Line[$j] -ne $Fc) { return $false }
    $run = 0
    while ($j -lt $len -and $Line[$j] -eq $Fc) { $run++; $j++ }
    if ($run -lt $Flen) { return $false }
    while ($j -lt $len) {
        $c = $Line[$j]
        if ($c -ne [char]32 -and $c -ne [char]9) { return $false }
        $j++
    }
    return $true
}

function Strip-FencedCode([string]$Text) {
    $lines = Split-LfLines $Text
    $fc = [char]0
    $flen = 0
    $out = New-Object 'System.Collections.Generic.List[string]'
    for ($k = 0; $k -lt $lines.Count; $k++) {
        if ($fc -eq [char]0) {
            if (Test-FenceOpen $lines[$k]) {
                $fc = $script:FO_Char
                $flen = $script:FO_Len
                $out.Add('')
            } else {
                $out.Add($lines[$k])
            }
            continue
        }
        if (Test-FenceClose $lines[$k] $fc $flen) {
            $fc = [char]0
            $flen = 0
        }
        $out.Add('')
    }
    return [string]::Join("`n", $out.ToArray())
}

function Strip-InlineCode([string]$S) {
    $chars = $S.ToCharArray()
    $len = $chars.Length
    $i = 0
    while ($i -lt $len) {
        if ($chars[$i] -ne [char]96) { $i++; continue }
        $runEnd = $i
        while ($runEnd -lt $len -and $chars[$runEnd] -eq [char]96) { $runEnd++ }
        $runLen = $runEnd - $i
        $cursor = $runEnd
        $closeEnd = -1
        while ($cursor -lt $len) {
            if ($chars[$cursor] -ne [char]96) { $cursor++; continue }
            $candEnd = $cursor
            while ($candEnd -lt $len -and $chars[$candEnd] -eq [char]96) { $candEnd++ }
            if (($candEnd - $cursor) -eq $runLen) { $closeEnd = $candEnd; break }
            $cursor = $candEnd
        }
        if ($closeEnd -lt 0) { $i = $runEnd; continue }
        for ($k = $i; $k -lt $closeEnd; $k++) {
            if ($chars[$k] -ne [char]10) { $chars[$k] = [char]32 }
        }
        $i = $closeEnd
    }
    return (-join $chars)
}

function Skip-PyWs([string]$Text, [int]$I) {
    $len = $Text.Length
    while ($I -lt $len) {
        if (-not (Test-PySpaceChar $Text[$I])) { break }
        $I++
    }
    return $I
}

function Test-MatchLinkAt([string]$Text, [int]$Start) {
    $len = $Text.Length
    $i = $Start
    if ($i -lt $len -and $Text[$i] -eq [char]33) { $i++ }
    if ($i -ge $len -or $Text[$i] -ne [char]91) { return $false }
    $i++
    $closeRel = $Text.IndexOf([char]93, $i)
    if ($closeRel -lt 0) { return $false }
    $i = $closeRel + 1
    if ($i -ge $len -or $Text[$i] -ne [char]40) { return $false }
    $i++
    $i = Skip-PyWs $Text $i
    $angleOk = $false
    $target = ''
    $after = -1
    if ($i -lt $len -and $Text[$i] -eq [char]60) {
        $j = $i + 1
        while ($j -lt $len) {
            $c = $Text[$j]
            if ($c -eq [char]10) { break }
            if ($c -eq [char]62) {
                if ($j -gt ($i + 1)) {
                    $angleOk = $true
                    $target = $Text.Substring($i + 1, $j - $i - 1)
                    $after = $j + 1
                }
                break
            }
            $j++
        }
    }
    if ($angleOk) {
        $i = $after
    } else {
        $j = $i
        while ($j -lt $len) {
            $c = $Text[$j]
            if ($c -eq [char]41) { break }
            if (Test-PySpaceChar $c) { break }
            $j++
        }
        if ($j -eq $i) { return $false }
        $target = $Text.Substring($i, $j - $i)
        $i = $j
    }
    $jWs = Skip-PyWs $Text $i
    $titleOk = $false
    $afterTitle = -1
    if ($jWs -gt $i) {
        $q = $Text[$jWs]
        if ($q -eq [char]34 -or $q -eq [char]39) {
            $k = $Text.IndexOf($q, $jWs + 1)
            if ($k -ge 0) {
                $titleOk = $true
                $afterTitle = $k + 1
            }
        }
    }
    if ($titleOk) {
        $k = Skip-PyWs $Text $afterTitle
        if ($k -lt $len -and $Text[$k] -eq [char]41) {
            $script:LK_Target = $target
            $script:LK_End = $k + 1
            return $true
        }
        return $false
    }
    $k = Skip-PyWs $Text $i
    if ($k -lt $len -and $Text[$k] -eq [char]41) {
        $script:LK_Target = $target
        $script:LK_End = $k + 1
        return $true
    }
    return $false
}

function Test-ExternalLink([string]$Raw) {
    $low = $Raw.ToLowerInvariant()
    if ($low.StartsWith('http://') -or $low.StartsWith('https://') -or $low.StartsWith('mailto:')) { return $true }
    return $false
}

function Resolve-SkillLink([string]$SkillDir, [string]$MdRel, [string]$PathPart, $Lookup) {
    $script:LINK_Outside = $false
    $script:LINK_Exists = $false
    $partNorm = $PathPart.Replace('/', '\')
    if ([System.IO.Path]::IsPathRooted($partNorm)) {
        $script:LINK_Outside = $true
        return
    }
    try {
        $mdFull = [System.IO.Path]::GetFullPath((Join-Path $SkillDir ($MdRel.Replace('/', '\'))))
        $mdParent = [System.IO.Path]::GetDirectoryName($mdFull)
        $cand = Join-Path $mdParent $partNorm
        $full = [System.IO.Path]::GetFullPath($cand)
        $rootFull = [System.IO.Path]::GetFullPath($SkillDir).TrimEnd('\')
        $cmp = [System.StringComparison]::OrdinalIgnoreCase
        if ($full.Length -lt $rootFull.Length -or -not [string]::Equals($full.Substring(0, $rootFull.Length), $rootFull, $cmp)) {
            $script:LINK_Outside = $true
            return
        }
        if ($full.Length -gt $rootFull.Length -and $full[$rootFull.Length] -ne [char]92) {
            $script:LINK_Outside = $true
            return
        }
        $relCand = ''
        if ($full.Length -gt $rootFull.Length) {
            $relCand = $full.Substring($rootFull.Length + 1).Replace('\', '/')
        }
        if ($relCand -ne '' -and $Lookup.Contains($relCand)) { $script:LINK_Exists = $true }
    } catch {
        $script:LINK_Exists = $false
    }
}

# ---------------------------------------------------------------------------
# Plugin manifests
# ---------------------------------------------------------------------------

function Test-Semver([string]$S) {
    $pattern = '\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-((?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*))*))?(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?\z'
    return [System.Text.RegularExpressions.Regex]::IsMatch($S, $pattern, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)
}

function Get-JsonProp($Node, [string]$Key) {
    if ($null -eq $Node -or $Node.Kind -cne 'object') { return $null }
    if (-not $Node.Map.ContainsKey($Key)) { return $null }
    return $Node.Map[$Key]
}

function Validate-PluginManifests([string]$Root) {
    $pluginPath = Join-Path (Join-Path $Root '.claude-plugin') 'plugin.json'
    $marketPath = Join-Path (Join-Path $Root '.claude-plugin') 'marketplace.json'
    $pluginName = $null
    $pluginVersion = $null
    if (Test-Path -LiteralPath $pluginPath -PathType Leaf) {
        if (-not (Read-NormText $pluginPath)) {
            Add-Err ('.claude-plugin/plugin.json: JSON 无效: ' + $script:RT_Err)
        } else {
            $res = Parse-PyJson $script:RT_Text
            if ($res.Error -ne '') {
                Add-Err ('.claude-plugin/plugin.json: JSON 无效: ' + $res.Error)
            } elseif ($null -eq $res.Node -or $res.Node.Kind -cne 'object') {
                Add-Err '.claude-plugin/plugin.json: 顶层必须是对象'
            } else {
                $nameNode = Get-JsonProp $res.Node 'name'
                $verNode = Get-JsonProp $res.Node 'version'
                if ($null -eq $nameNode -or $nameNode.Kind -cne 'string' -or (Trim-Py $nameNode.Value) -eq '') {
                    Add-Err '.claude-plugin/plugin.json: 缺少非空 name'
                } else {
                    $pluginName = $nameNode.Value
                }
                if ($null -eq $verNode -or $verNode.Kind -cne 'string' -or -not (Test-Semver $verNode.Value)) {
                    Add-Err '.claude-plugin/plugin.json: version 必须是 semver'
                } else {
                    $pluginVersion = $verNode.Value
                }
            }
        }
    }
    if (Test-Path -LiteralPath $marketPath -PathType Leaf) {
        if (-not (Read-NormText $marketPath)) {
            Add-Err ('.claude-plugin/marketplace.json: JSON 无效: ' + $script:RT_Err)
        } else {
            $res = Parse-PyJson $script:RT_Text
            if ($res.Error -ne '') {
                Add-Err ('.claude-plugin/marketplace.json: JSON 无效: ' + $res.Error)
            } elseif ($null -eq $res.Node -or $res.Node.Kind -cne 'object') {
                Add-Err '.claude-plugin/marketplace.json: 顶层必须是对象'
            } else {
                $pluginsNode = Get-JsonProp $res.Node 'plugins'
                if ($null -eq $pluginsNode -or $pluginsNode.Kind -cne 'array') {
                    Add-Err '.claude-plugin/marketplace.json: plugins 必须是数组'
                } elseif ($null -ne $pluginName) {
                    $matches = New-Object 'System.Collections.Generic.List[object]'
                    foreach ($entry in $pluginsNode.Items) {
                        if ($null -eq $entry -or $entry.Kind -cne 'object') { continue }
                        $n = Get-JsonProp $entry 'name'
                        if ($null -ne $n -and $n.Kind -ceq 'string' -and $n.Value -ceq $pluginName) {
                            $matches.Add($entry)
                        }
                    }
                    if ($matches.Count -eq 0) {
                        Add-Err (".claude-plugin/marketplace.json: plugins 列表缺少 '" + $pluginName + "'")
                    } elseif ($null -ne $pluginVersion) {
                        foreach ($entry in $matches) {
                            $v = Get-JsonProp $entry 'version'
                            if ($null -eq $v -or $v.Kind -ceq 'null') { continue }
                            $ev = Convert-PyJsonStr $v
                            if ($ev -cne $pluginVersion) {
                                Add-Warn (".claude-plugin/marketplace.json: '" + $pluginName + "' 的 version '" + $ev + "' 与 plugin.json 的 '" + $pluginVersion + "' 不一致")
                                break
                            }
                        }
                    }
                }
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Validation of one skill / tree
# ---------------------------------------------------------------------------

function Invoke-MarkdownValidation([string]$SkillDir, [string]$Rel, $Files) {
    $mdFiles = New-Object 'System.Collections.Generic.List[object]'
    foreach ($f in $Files) {
        if ($f.Base.ToLowerInvariant().EndsWith('.md')) { $mdFiles.Add($f) }
    }
    Sort-FileListByRel $mdFiles
    $lookup = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($f in $Files) { [void]$lookup.Add($f.Rel) }
    foreach ($f in $mdFiles) {
        $mdrel = $f.Rel
        if (-not (Read-NormText $f.Abs)) {
            Add-Err ($Rel + '/' + $mdrel + ': 无法读取（' + $script:RT_Err + '）')
            continue
        }
        $text = $script:RT_Text
        $cleaned = Strip-InlineCode (Strip-FencedCode $text)
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
        $pos = 0
        $len = $cleaned.Length
        while ($pos -lt $len) {
            $found = $false
            $s = $pos
            while ($s -lt $len) {
                $c = $cleaned[$s]
                if ($c -eq [char]91 -or ($c -eq [char]33 -and ($s + 1) -lt $len -and $cleaned[$s + 1] -eq [char]91)) {
                    if (Test-MatchLinkAt $cleaned $s) { $found = $true; break }
                }
                $s++
            }
            if (-not $found) { break }
            $pos = $script:LK_End
            $raw = Trim-Py $script:LK_Target
            if ($raw -eq '' -or $raw[0] -eq [char]35) { continue }
            if (Test-ExternalLink $raw) { continue }
            $h = $raw.IndexOf('#')
            $s1 = $raw
            if ($h -ge 0) { $s1 = $raw.Substring(0, $h) }
            $q = $s1.IndexOf('?')
            $s2 = $s1
            if ($q -ge 0) { $s2 = $s1.Substring(0, $q) }
            $pathPart = Trim-Py $s2
            if ($pathPart -eq '' -or $seen.Contains($pathPart)) { continue }
            [void]$seen.Add($pathPart)
            Resolve-SkillLink $SkillDir $mdrel $pathPart $lookup
            if ($script:LINK_Outside) {
                Add-Err ($Rel + '/' + $mdrel + ': 引用路径超出技能目录 ' + $pathPart)
            } elseif (-not $script:LINK_Exists) {
                Add-Err ($Rel + '/' + $mdrel + ': 引用文件不存在 ' + $pathPart)
            }
        }
    }
}

function Invoke-JsonValidation([string]$Rel, $Files) {
    $jsonFiles = New-Object 'System.Collections.Generic.List[object]'
    foreach ($f in $Files) {
        if ($f.Base.ToLowerInvariant().EndsWith('.json')) { $jsonFiles.Add($f) }
    }
    Sort-FileListByRel $jsonFiles
    foreach ($f in $jsonFiles) {
        if (-not (Read-NormText $f.Abs)) {
            Add-Err ($Rel + ': JSON 文件无效 ' + $f.Rel + ': ' + $script:RT_Err)
            continue
        }
        $res = Parse-PyJson $script:RT_Text
        if ($res.Error -ne '') {
            Add-Err ($Rel + ': JSON 文件无效 ' + $f.Rel + ': ' + $res.Error)
        }
    }
}

function Invoke-ExtrasValidation([string]$Rel, $Files) {
    $sorted = New-Object 'System.Collections.Generic.List[object]'
    foreach ($f in $Files) { $sorted.Add($f) }
    Sort-FileListByWinPath $sorted
    foreach ($f in $sorted) {
        $suf = Get-PySuffix $f.Base
        $low = $suf.ToLowerInvariant()
        if (-not $script:AllowedSuffixes.Contains($low)) {
            Add-Warn ($Rel + ': 非文本资源 ' + $f.Rel + '（确认确实需要）')
        }
    }
}

function Invoke-TreeValidation([string]$Root, [string]$SkillsDir) {
    $count = 0
    if (-not (Test-Path -LiteralPath $SkillsDir -PathType Container)) {
        Add-Err ('找不到 ' + $SkillsDir)
        return 0
    }
    $entries = @()
    try {
        $entries = @(Get-ChildItem -LiteralPath $SkillsDir -Force -ErrorAction Stop)
    } catch {
        $entries = @()
    }
    $dirs = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $entries) {
        if (Test-Path -LiteralPath $entry.FullName -PathType Container) {
            $dirs.Add(@{ Name = $entry.Name; FullName = $entry.FullName })
        }
    }
    $count = $dirs.Count
    if ($count -eq 0) { Add-Err 'skills/ 下没有任何技能目录' }
    Sort-SkillList $dirs
    foreach ($entry in $dirs) {
        $name = $entry.Name
        $rel = 'skills/' + $name
        $mdPath = Join-Path $entry.FullName 'SKILL.md'
        if (-not (Test-Path -LiteralPath $mdPath -PathType Leaf)) {
            Add-Err ($rel + ': 缺少 SKILL.md')
            continue
        }
        if ((Get-U-CpLength $name) -gt 64 -or -not (Test-NameOk $name)) {
            Add-Err ($rel + ': 目录名必须匹配 ^[a-z0-9]+(?:-[a-z0-9]+)*$ 且不超过 64 字符')
        }
        if (-not (Read-NormText $mdPath)) {
            Add-Err ($rel + '/SKILL.md: 无法读取（' + $script:RT_Err + '）')
            continue
        }
        $sf = Split-FrontmatterPrepare $script:RT_Text
        $pf = $false
        if ($sf) { $pf = Parse-FrontmatterPrepared }
        if (-not $sf -or -not $pf) {
            Add-Err ($rel + '/SKILL.md: 缺少合法的 YAML frontmatter')
            continue
        }
        Validate-FrontFields $rel $name
        if ($script:SF_BodyLines -gt 500) {
            Add-Warn ($rel + '/SKILL.md: 正文 ' + $script:SF_BodyLines + ' 行超过 500 行，建议把重参考拆到 references/')
        }
        $files = New-Object 'System.Collections.Generic.List[object]'
        try {
            $all = @(Get-ChildItem -LiteralPath $entry.FullName -Recurse -Force -ErrorAction SilentlyContinue)
        } catch {
            $all = @()
        }
        foreach ($item in $all) {
            if ($item.PSIsContainer) { continue }
            if (-not (Test-Path -LiteralPath $item.FullName -PathType Leaf)) { continue }
            $relFile = $item.FullName.Substring($entry.FullName.Length + 1).Replace('\', '/')
            $files.Add(@{ Rel = $relFile; Abs = $item.FullName; Base = [System.IO.Path]::GetFileName($item.FullName) })
        }
        Invoke-MarkdownValidation $entry.FullName $rel $files
        Invoke-JsonValidation $rel $files
        Invoke-ExtrasValidation $rel $files
    }
    Validate-PluginManifests $Root
    return $count
}

# ---------------------------------------------------------------------------
# CLI parse and main
# ---------------------------------------------------------------------------

$strict = $false
$unrec = New-Object 'System.Collections.Generic.List[string]'
$seenDashDash = $false
if ($null -ne $args) {
    foreach ($argObj in $args) {
        $arg = [string]$argObj
        if ($seenDashDash) { $unrec.Add($arg); continue }
        if ($arg -ceq '--') { $unrec.Add($arg); $seenDashDash = $true; continue }
        if ($arg.StartsWith('--') -and $arg.Contains('=')) {
            $eq = $arg.IndexOf('=')
            $name = $arg.Substring(0, $eq)
            $val = $arg.Substring($eq + 1)
            $bare = $name.Substring(2)
            if (Test-LongPrefix $bare 'help') {
                Exit-CliError ("argument -h/--help: ignored explicit argument '" + $val + "'")
            } elseif (Test-LongPrefix $bare 'strict') {
                Exit-CliError ("argument --strict: ignored explicit argument '" + $val + "'")
            } elseif ($bare.Length -eq 0) {
                Exit-CliError ('ambiguous option: ' + $arg + ' could match --help, --strict')
            } else {
                $unrec.Add($arg)
            }
            continue
        }
        if ($arg.StartsWith('--')) {
            $bare = $arg.Substring(2)
            if (Test-LongPrefix $bare 'help') { Show-Help; exit 0 }
            elseif (Test-LongPrefix $bare 'strict') { $strict = $true }
            else { $unrec.Add($arg) }
            continue
        }
        if ($arg.StartsWith('-') -and $arg.Length -gt 1) {
            if ($arg.Substring(0, 2) -ceq '-h') { Show-Help; exit 0 }
            $unrec.Add($arg)
            continue
        }
        $unrec.Add($arg)
    }
}
if ($unrec.Count -gt 0) {
    Exit-CliError ('unrecognized arguments: ' + [string]::Join(' ', $unrec.ToArray()))
}

$root = [System.IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot))
$skillsDir = Join-Path $root 'skills'
$skillCount = Invoke-TreeValidation $root $skillsDir

foreach ($w in $script:Warnings) { Write-YangStdout ('WARN ' + $w) }
foreach ($e in $script:Errors) { Write-YangStdout ('FAIL ' + $e) }
Write-YangStdout ''
$summary = 'skills: ' + $skillCount + ' | errors: ' + $script:Errors.Count + ' | warnings: ' + $script:Warnings.Count
Write-YangStdout $summary
if ($script:Errors.Count -gt 0) { exit 1 }
if ($script:Warnings.Count -gt 0 -and $strict) { exit 1 }
Write-YangStdout 'validate-skills: passed'
exit 0
