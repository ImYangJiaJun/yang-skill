# yang-system-architecture gate checks reference implementation (PowerShell 5.1+).
# Port of gate_checks.py with no Python/Perl/Node runtime dependency.

. (Join-Path $PSScriptRoot 'lib\yang_common.ps1')

$script:MIGRATE_SOURCE_GLOBS = @(
    'src/**/migrate.rs',
    'src/**/migrations.rs',
    'src/**/migrate/mod.rs'
)

function _is_ident_char([char]$ch) {
    return ([char]::IsLetterOrDigit($ch) -or [char]::IsNumber($ch) -or $ch -ceq '_')
}

function _blank([string]$span) {
    if ($null -eq $span) { return '' }
    $sb = New-Object System.Text.StringBuilder
    $n = $span.Length
    $i = 0
    while ($i -lt $n) {
        $ch = $span[$i]
        if ($ch -ceq "`r" -or $ch -ceq "`n") {
            [void]$sb.Append($ch)
            $i++
        } elseif ([char]::IsHighSurrogate($ch) -and ($i + 1) -lt $n -and [char]::IsLowSurrogate($span[$i + 1])) {
            [void]$sb.Append(' ')
            $i += 2
        } else {
            [void]$sb.Append(' ')
            $i++
        }
    }
    return $sb.ToString()
}

function _codepoint_to_string([int]$cp) {
    if ($cp -ge 0 -and $cp -le 65535) {
        return [string][char]$cp
    }
    if ($cp -gt 65535 -and $cp -le 1114111) {
        return [char]::ConvertFromUtf32($cp)
    }
    return ''
}

function _code_point_count([string]$s) {
    $n = 0
    $i = 0
    $len = $s.Length
    while ($i -lt $len) {
        if ([char]::IsHighSurrogate($s[$i]) -and ($i + 1) -lt $len -and [char]::IsLowSurrogate($s[$i + 1])) {
            $i += 2
        } else {
            $i++
        }
        $n++
    }
    return $n
}

function _hex_digit([char]$ch) {
    $code = [int]$ch
    if ($code -ge 48 -and $code -le 57) { return $code - 48 }
    if ($code -ge 97 -and $code -le 102) { return $code - 87 }
    if ($code -ge 65 -and $code -le 70) { return $code - 55 }
    return -1
}

function _python_int_hex([string]$text) {
    if ($null -eq $text) { return -1 }
    $s = $text.Trim()
    if ($s.Length -eq 0) { return -1 }
    $negative = $false
    if ($s[0] -ceq '+') {
        $s = $s.Substring(1)
    } elseif ($s[0] -ceq '-') {
        $negative = $true
        $s = $s.Substring(1)
    }
    if ($s.Length -eq 0) { return -1 }
    if ($s.Length -ge 2 -and $s[0] -ceq '0' -and ($s[1] -ceq 'x' -or $s[1] -ceq 'X')) {
        $s = $s.Substring(2)
    }
    if ($s.Length -eq 0) { return -1 }
    $value = [long]0
    $digits = 0
    for ($i = 0; $i -lt $s.Length; $i++) {
        $d = _hex_digit $s[$i]
        if ($d -lt 0) { return -1 }
        $digits++
        $value = $value * 16 + $d
        if ($value -gt 1114111) { $value = 1114112 }
    }
    if ($digits -eq 0) { return -1 }
    if ($negative) {
        if ($value -eq 0) { return 0 }
        return -1
    }
    return [int]$value
}

function _match_raw_string([string]$src, [int]$i) {
    $n = $src.Length
    if ($i -gt 0 -and (_is_ident_char $src[$i - 1])) { return $null }
    $j = $i
    if ($src[$j] -ceq 'b' -or $src[$j] -ceq 'c') {
        if (($j + 1) -ge $n -or $src[$j + 1] -cne 'r') { return $null }
        $j++
    }
    if ($j -ge $n -or $src[$j] -cne 'r') { return $null }
    $j++
    $hashes = 0
    while ($j -lt $n -and $src[$j] -ceq '#') {
        $hashes++
        $j++
    }
    if ($j -ge $n -or $src[$j] -cne '"') { return $null }
    $content_start = $j + 1
    $terminator = '"' + ('#' * $hashes)
    $end_pos = $src.IndexOf($terminator, $content_start, [System.StringComparison]::Ordinal)
    if ($end_pos -lt 0) {
        return [pscustomobject]@{ Content = $src.Substring($content_start); End = $n }
    }
    return [pscustomobject]@{
        Content = $src.Substring($content_start, $end_pos - $content_start)
        End = $end_pos + $terminator.Length
    }
}

function _match_normal_string([string]$src, [int]$i) {
    $n = $src.Length
    if ($i -ge $n) { return $null }
    if ($src[$i] -ceq '"') {
        $j = $i
    } elseif (($src[$i] -ceq 'b' -or $src[$i] -ceq 'c') -and ($i + 1) -lt $n -and $src[$i + 1] -ceq '"' -and -not ($i -gt 0 -and (_is_ident_char $src[$i - 1]))) {
        $j = $i + 1
    } else {
        return $null
    }
    $k = $j + 1
    $sb = New-Object System.Text.StringBuilder
    while ($k -lt $n) {
        $ch = $src[$k]
        if ($ch -ceq '"') {
            return [pscustomobject]@{ Content = $sb.ToString(); End = $k + 1 }
        }
        if ($ch -cne '\') {
            [void]$sb.Append($ch)
            $k++
            continue
        }
        if (($k + 1) -ge $n) {
            [void]$sb.Append('\')
            return [pscustomobject]@{ Content = $sb.ToString(); End = $n }
        }
        $esc = $src[$k + 1]
        if ($esc -ceq "`n") {
            $k += 2
            while ($k -lt $n -and ($src[$k] -ceq ' ' -or $src[$k] -ceq "`t" -or $src[$k] -ceq "`r" -or $src[$k] -ceq "`n")) {
                $k++
            }
            continue
        }
        if ($esc -ceq "`r" -and ($k + 2) -lt $n -and $src[$k + 2] -ceq "`n") {
            $k += 3
            while ($k -lt $n -and ($src[$k] -ceq ' ' -or $src[$k] -ceq "`t" -or $src[$k] -ceq "`r" -or $src[$k] -ceq "`n")) {
                $k++
            }
            continue
        }
        if ($esc -ceq 'n') { [void]$sb.Append("`n"); $k += 2; continue }
        if ($esc -ceq 'r') { [void]$sb.Append("`r"); $k += 2; continue }
        if ($esc -ceq 't') { [void]$sb.Append("`t"); $k += 2; continue }
        if ($esc -ceq '\') { [void]$sb.Append('\'); $k += 2; continue }
        if ($esc -ceq '0') { [void]$sb.Append([char]0); $k += 2; continue }
        if ($esc -ceq "'") { [void]$sb.Append("'"); $k += 2; continue }
        if ($esc -ceq '"') { [void]$sb.Append('"'); $k += 2; continue }
        if ($esc -ceq 'x' -and ($k + 3) -lt $n) {
            $cp = _python_int_hex $src.Substring($k + 2, 2)
            if ($cp -ge 0 -and $cp -le 1114111) {
                [void]$sb.Append((_codepoint_to_string $cp))
                $k += 4
                continue
            }
        }
        if ($esc -ceq 'u' -and ($k + 2) -lt $n -and $src[$k + 2] -ceq '{') {
            $close = $src.IndexOf([char]'}', $k + 3)
            if ($close -ge 0) {
                $hexs = $src.Substring($k + 3, $close - ($k + 3)).Replace('_', '')
                $cp = _python_int_hex $hexs
                if ($cp -ge 0 -and $cp -le 1114111) {
                    [void]$sb.Append((_codepoint_to_string $cp))
                    $k = $close + 1
                    continue
                }
            }
        }
        [void]$sb.Append($esc)
        $k += 2
    }
    return [pscustomobject]@{ Content = $sb.ToString(); End = $n }
}

function _match_char_literal([string]$src, [int]$i) {
    $n = $src.Length
    if ($i -ge $n) { return $null }
    $j = $i
    if ($src[$j] -ceq 'b') {
        if ($i -gt 0 -and (_is_ident_char $src[$i - 1])) { return $null }
        if (($j + 1) -lt $n -and $src[$j + 1] -ceq "'") {
            $j++
        } else {
            return $null
        }
    }
    if ($j -ge $n -or $src[$j] -cne "'") { return $null }
    $p = $j + 1
    if ($p -ge $n) { return $null }
    if ($src[$p] -ceq '\') {
        $q = $p + 1
        if ($q -ge $n) { return $null }
        $esc = $src[$q]
        if ($esc -ceq 'u' -and ($q + 1) -lt $n -and $src[$q + 1] -ceq '{') {
            $close = $src.IndexOf([char]'}', $q + 2)
            if ($close -lt 0) { return $null }
            $q = $close + 1
        } elseif ($esc -ceq 'x') {
            $q += 3
        } else {
            $q += 1
        }
        if ($q -lt $n -and $src[$q] -ceq "'") { return $q + 1 }
        return $null
    }
    if ($src[$p] -ceq "`r" -or $src[$p] -ceq "`n" -or $src[$p] -ceq "'") { return $null }
    if (($p + 1) -lt $n -and $src[$p + 1] -ceq "'") { return $p + 2 }
    return $null
}

function _scan_rust([string]$src) {
    $out = New-Object System.Text.StringBuilder
    $literals = New-Object 'System.Collections.Generic.List[string]'
    $i = 0
    $n = $src.Length
    while ($i -lt $n) {
        $ch = $src[$i]
        if ($ch -ceq '/' -and ($i + 1) -lt $n -and $src[$i + 1] -ceq '/') {
            $j = $i + 2
            while ($j -lt $n -and $src[$j] -cne "`r" -and $src[$j] -cne "`n") {
                $j++
            }
            [void]$out.Append((_blank $src.Substring($i, $j - $i)))
            $i = $j
            continue
        }
        if ($ch -ceq '/' -and ($i + 1) -lt $n -and $src[$i + 1] -ceq '*') {
            $depth = 1
            $j = $i + 2
            while ($j -lt $n -and $depth -gt 0) {
                if (($j + 1) -lt $n -and $src[$j] -ceq '/' -and $src[$j + 1] -ceq '*') {
                    $depth++
                    $j += 2
                } elseif (($j + 1) -lt $n -and $src[$j] -ceq '*' -and $src[$j + 1] -ceq '/') {
                    $depth--
                    $j += 2
                } else {
                    $j++
                }
            }
            [void]$out.Append((_blank $src.Substring($i, $j - $i)))
            $i = $j
            continue
        }
        $raw = _match_raw_string $src $i
        if ($null -ne $raw) {
            [void]$literals.Add([string]$raw.Content)
            [void]$out.Append((_blank $src.Substring($i, $raw.End - $i)))
            $i = [int]$raw.End
            continue
        }
        $normal = _match_normal_string $src $i
        if ($null -ne $normal) {
            [void]$literals.Add([string]$normal.Content)
            [void]$out.Append((_blank $src.Substring($i, $normal.End - $i)))
            $i = [int]$normal.End
            continue
        }
        $char_end = _match_char_literal $src $i
        if ($null -ne $char_end) {
            [void]$out.Append((_blank $src.Substring($i, $char_end - $i)))
            $i = [int]$char_end
            continue
        }
        [void]$out.Append($ch)
        $i++
    }
    return [pscustomobject]@{
        Stripped = $out.ToString()
        Literals = $literals.ToArray()
    }
}

function rust_string_literals([string]$src) {
    $scan = _scan_rust $src
    return $scan.Literals
}

function strip_literals([string]$src) {
    $scan = _scan_rust $src
    return $scan.Stripped
}

function resolve_super_segments([string[]]$module_parts, [int]$super_count, [string[]]$tail) {
    if ($null -eq $module_parts) { $module_parts = @() }
    if ($null -eq $tail) { $tail = @() }
    $depth = $module_parts.Count
    if ($super_count -lt 0 -or $super_count -gt $depth) {
        throw (New-Object System.Exception ("super:: 深度越界: depth={0}, k={1}" -f $depth, $super_count))
    }
    $out = New-Object 'System.Collections.Generic.List[string]'
    for ($i = 0; $i -lt ($depth - $super_count); $i++) {
        [void]$out.Add($module_parts[$i])
    }
    foreach ($item in $tail) {
        [void]$out.Add($item)
    }
    return $out.ToArray()
}

function _sort_strings([string[]]$items, [System.StringComparer]$comparer) {
    if ($null -eq $items) { return @() }
    $arr = @($items)
    for ($i = 1; $i -lt $arr.Count; $i++) {
        $cur = $arr[$i]
        $j = $i - 1
        while ($j -ge 0 -and $comparer.Compare($arr[$j], $cur) -gt 0) {
            $arr[$j + 1] = $arr[$j]
            $j--
        }
        $arr[$j + 1] = $cur
    }
    return $arr
}

function ratchet_violation_identities($actual, $baseline, [string]$label) {
    $a = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    $b = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    if ($null -ne $actual) { foreach ($item in $actual) { [void]$a.Add([string]$item) } }
    if ($null -ne $baseline) { foreach ($item in $baseline) { [void]$b.Add([string]$item) } }
    $added = New-Object 'System.Collections.Generic.List[string]'
    $removed = New-Object 'System.Collections.Generic.List[string]'
    foreach ($id in $a) {
        if (-not $b.Contains($id)) { [void]$added.Add($id) }
    }
    foreach ($id in $b) {
        if (-not $a.Contains($id)) { [void]$removed.Add($id) }
    }
    $addedArr = _sort_strings $added.ToArray() ([System.StringComparer]::Ordinal)
    $removedArr = _sort_strings $removed.ToArray() ([System.StringComparer]::Ordinal)
    $errors = New-Object 'System.Collections.Generic.List[string]'
    foreach ($id in $addedArr) {
        [void]$errors.Add(("{0}: 新增违规 {1}（禁止新增）" -f $label, $id))
    }
    foreach ($id in $removedArr) {
        [void]$errors.Add(("{0}: 基线违规 {1} 已消失，请同步收紧基线（防止残留已清理条目）" -f $label, $id))
    }
    return $errors.ToArray()
}

function _normalize_literal_path([string]$literal) {
    if ($null -eq $literal) { $literal = '' }
    $value = $literal.Replace('\', '/')
    while ($value.StartsWith('./', [System.StringComparison]::Ordinal)) {
        $value = $value.Substring(2)
    }
    if ($value.StartsWith('migrations/', [System.StringComparison]::Ordinal)) {
        $value = $value.Substring(11)
    }
    return $value
}

function _find_migrate_sources([string]$root) {
    $srcDir = Join-Path $root 'src'
    if (-not [System.IO.Directory]::Exists($srcDir)) { return @() }
    $isWindowsOs = ([System.IO.Path]::DirectorySeparatorChar -eq '\')
    $eqCmp = if ($isWindowsOs) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    $sortCmp = if ($isWindowsOs) { [System.StringComparer]::OrdinalIgnoreCase } else { [System.StringComparer]::Ordinal }
    $rootFull = [System.IO.Path]::GetFullPath($root).TrimEnd('\', '/')
    $found = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    $files = @(Get-ChildItem -LiteralPath $srcDir -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($file in $files) {
        if ($null -eq $file) { continue }
        $full = $file.FullName
        if ($full.Length -le $rootFull.Length) { continue }
        $rel = $full.Substring($rootFull.Length).TrimStart('\', '/').Replace('\', '/')
        $parts = @($rel.Split('/'))
        if ($parts.Count -lt 2) { continue }
        if (-not [string]::Equals($parts[0], 'src', $eqCmp)) { continue }
        $last = [string]$parts[$parts.Count - 1]
        $matchedRel = $null
        if ([string]::Equals($last, 'migrate.rs', $eqCmp)) {
            $mid = if ($parts.Count -gt 2) { (@($parts[1..($parts.Count - 2)]) -join '/') + '/' } else { '' }
            $matchedRel = 'src/' + $mid + 'migrate.rs'
        } elseif ([string]::Equals($last, 'migrations.rs', $eqCmp)) {
            $mid = if ($parts.Count -gt 2) { (@($parts[1..($parts.Count - 2)]) -join '/') + '/' } else { '' }
            $matchedRel = 'src/' + $mid + 'migrations.rs'
        } elseif ($parts.Count -ge 3 -and [string]::Equals($last, 'mod.rs', $eqCmp) -and [string]::Equals([string]$parts[$parts.Count - 2], 'migrate', $eqCmp)) {
            $mid = if ($parts.Count -gt 3) { (@($parts[1..($parts.Count - 3)]) -join '/') + '/' } else { '' }
            $matchedRel = 'src/' + $mid + 'migrate/mod.rs'
        }
        if ($null -eq $matchedRel) { continue }
        $sep = [System.IO.Path]::DirectorySeparatorChar
        $built = Join-Path $rootFull ($matchedRel.Replace('/', $sep))
        [void]$found.Add($built)
    }
    $foundArr = @($found)
    return _sort_strings $foundArr $sortCmp
}

function check_registered_migrations([string]$root) {
    $migrationsDir = Join-Path $root 'migrations'
    if (-not [System.IO.Directory]::Exists($migrationsDir)) { return @() }
    $isWindowsOs = ([System.IO.Path]::DirectorySeparatorChar -eq '\')
    $nameCmp = if ($isWindowsOs) { [System.StringComparison]::OrdinalIgnoreCase } else { [System.StringComparison]::Ordinal }
    $baseFull = [System.IO.Path]::GetFullPath($migrationsDir).TrimEnd('\', '/')
    $sqlItems = New-Object 'System.Collections.Generic.List[object]'
    $files = @(Get-ChildItem -LiteralPath $migrationsDir -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($file in $files) {
        if ($null -eq $file) { continue }
        if ($file.Name.Length -lt 4) { continue }
        if (-not [string]::Equals($file.Name.Substring($file.Name.Length - 4), '.sql', $nameCmp)) { continue }
        $full = $file.FullName
        $relRaw = if ($full.Length -gt $baseFull.Length) { $full.Substring($baseFull.Length) } else { $file.Name }
        $rel = $relRaw.TrimStart('\', '/').Replace('\', '/')
        [void]$sqlItems.Add([pscustomobject]@{ Rel = $rel; Name = $file.Name })
    }
    if ($sqlItems.Count -eq 0) { return @() }
    # Python sorted() order is ordinal by relative posix path.
    for ($i = 1; $i -lt $sqlItems.Count; $i++) {
        $cur = $sqlItems[$i]
        $j = $i - 1
        while ($j -ge 0 -and [System.StringComparer]::Ordinal.Compare($sqlItems[$j].Rel, $cur.Rel) -gt 0) {
            $sqlItems[$j + 1] = $sqlItems[$j]
            $j--
        }
        $sqlItems[$j + 1] = $cur
    }

    $sources = @(_find_migrate_sources $root)
    if ($sources.Count -eq 0) {
        return @('migrations/: 发现 SQL 迁移文件但找不到 migrate 源（src/**/migrate.rs | src/**/migrations.rs | src/**/migrate/mod.rs），拒绝静默返回空结果')
    }

    $registeredPaths = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    $registeredBasenames = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($source in $sources) {
        $text = Read-YangTextFile $source
        foreach ($lit in @(rust_string_literals $text)) {
            $norm = _normalize_literal_path ([string]$lit)
            [void]$registeredPaths.Add($norm)
            if ($norm.IndexOf('/') -lt 0) { [void]$registeredBasenames.Add($norm) }
        }
    }
    $basenameCounts = New-Object 'System.Collections.Generic.Dictionary[string,int]' -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($item in $sqlItems) {
        if ($basenameCounts.ContainsKey($item.Name)) {
            $basenameCounts[$item.Name] = $basenameCounts[$item.Name] + 1
        } else {
            $basenameCounts[$item.Name] = 1
        }
    }
    $errors = New-Object 'System.Collections.Generic.List[string]'
    foreach ($item in $sqlItems) {
        $rel = $item.Rel
        $byPath = $registeredPaths.Contains($rel)
        $byUnique = ($basenameCounts[$item.Name] -eq 1 -and $registeredBasenames.Contains($item.Name))
        if (-not ($byPath -or $byUnique)) {
            [void]$errors.Add(("migrations/{0}: SQL 迁移文件未在 migrate 源中登记，启动时会被静默漏执行" -f $rel))
        }
    }
    return $errors.ToArray()
}

# ---------------------------------------------------------------------------
# Self-test
# ---------------------------------------------------------------------------

function _assert_true([bool]$condition, [string]$message) {
    if (-not $condition) {
        throw (New-Object System.Exception ("AssertionError: {0}" -f $message))
    }
}

function _assert_string_equal([string]$actual, [string]$expected, [string]$message) {
    if ($null -eq $actual) { $actual = '' }
    if ($null -eq $expected) { $expected = '' }
    if (-not [string]::Equals($actual, $expected, [System.StringComparison]::Ordinal)) {
        throw (New-Object System.Exception ("AssertionError: {0}: expected [{1}] got [{2}]" -f $message, $expected, $actual))
    }
}

function _assert_int_equal([int]$actual, [int]$expected, [string]$message) {
    if ($actual -ne $expected) {
        throw (New-Object System.Exception ("AssertionError: {0}: expected {1} got {2}" -f $message, $expected, $actual))
    }
}

function _assert_array_equal([object[]]$actual, [object[]]$expected, [string]$message) {
    if ($null -eq $actual) { $actual = @() }
    if ($null -eq $expected) { $expected = @() }
    if ($actual.Count -ne $expected.Count) {
        throw (New-Object System.Exception ("AssertionError: {0}: expected count {1} got {2}" -f $message, $expected.Count, $actual.Count))
    }
    for ($i = 0; $i -lt $expected.Count; $i++) {
        if (-not [string]::Equals([string]$actual[$i], [string]$expected[$i], [System.StringComparison]::Ordinal)) {
            throw (New-Object System.Exception ("AssertionError: {0}[{1}]: expected [{2}] got [{3}]" -f $message, $i, $expected[$i], $actual[$i]))
        }
    }
}

function _assert_contains([string]$haystack, [string]$needle, [string]$message) {
    if ($null -eq $haystack) { $haystack = '' }
    if ($haystack.IndexOf($needle, [System.StringComparison]::Ordinal) -lt 0) {
        throw (New-Object System.Exception ("AssertionError: {0}: missing [{1}]" -f $message, $needle))
    }
}

function _assert_not_contains([string]$haystack, [string]$needle, [string]$message) {
    if ($null -eq $haystack) { $haystack = '' }
    if ($haystack.IndexOf($needle, [System.StringComparison]::Ordinal) -ge 0) {
        throw (New-Object System.Exception ("AssertionError: {0}: still contains [{1}]" -f $message, $needle))
    }
}

function _assert_literals([string]$source, [object[]]$expected, [string]$label) {
    $got = @(rust_string_literals $source)
    _assert_array_equal $got $expected $label
}

function _test_write([string]$root, [string]$rel, [string]$content) {
    $path = Join-Path $root ($rel.Replace('/', '\'))
    $parent = [System.IO.Path]::GetDirectoryName($path)
    if (-not [System.IO.Directory]::Exists($parent)) {
        [void][System.IO.Directory]::CreateDirectory($parent)
    }
    [System.IO.File]::WriteAllText($path, $content, (New-Object System.Text.UTF8Encoding($false)))
}

function _test_new_root([string]$base, [string]$name) {
    $path = Join-Path $base $name
    [void][System.IO.Directory]::CreateDirectory($path)
    return $path
}

function _unregistered_error([string]$rel) {
    return ("migrations/{0}: SQL 迁移文件未在 migrate 源中登记，启动时会被静默漏执行" -f $rel)
}

function self_test() {
    # Main fixture: line comment / nested block comment / escapes / raw / chars / lifetime.
    $src = @(
        '',
        '// "line_comment.sql"',
        '/* outer "block_comment.sql" /* inner "nested_comment.sql" */ still comment */',
        'const A: &str = "normal \"escaped\" \\ \u{4E2D}";',
        'const B: &str = r#"raw "quoted" // not comment /* nope */"#;',
        'const C: &[u8] = br##"raw bytes "# still"##;',
        "const D: char = '`"';",
        "const E: char = '\'';",
        "const F: char = '\u{1F600}';",
        "fn f<'a>(x: &'a str) -> &'a crate::addon::Secret { x }",
        ''
    ) -join "`n"
    $expected = @(
        'normal "escaped" \ 中',
        'raw "quoted" // not comment /* nope */',
        'raw bytes "# still'
    )
    _assert_literals $src $expected 'fixture literals'

    $stripped = strip_literals $src
    _assert_int_equal (_code_point_count $stripped) (_code_point_count $src) 'strip code point length'
    _assert_int_equal ([regex]::Matches($stripped, "`n").Count) ([regex]::Matches($src, "`n").Count) 'strip newline count'
    foreach ($hidden in @('line_comment.sql', 'block_comment.sql', 'nested_comment.sql', 'raw bytes', 'nope', 'still comment')) {
        _assert_not_contains $stripped $hidden 'fixture hidden'
    }
    _assert_contains $stripped "&'a crate::addon::Secret" 'fixture lifetime preserved'
    _assert_contains $stripped 'const E: char = ' 'fixture char blanked'

    # test_gate_checks.py char-literal / lifetime cases.
    _assert_contains (strip_literals "let q = '`"'; let p = crate::addon::X;") 'crate::addon::X' 'char quote strip'
    _assert_contains (strip_literals "let q = '\''; let p = crate::addon::X;") 'crate::addon::X' 'char squote strip'
    _assert_contains (strip_literals "let q = '\u{1F600}'; let p = crate::addon::X;") 'crate::addon::X' 'char unicode strip'
    _assert_string_equal (strip_literals "fn f<'a>(x: &'a crate::addon::Secret) {}") "fn f<'a>(x: &'a crate::addon::Secret) {}" 'lifetime strip exact'

    # Python self_test string/comment cases.
    _assert_literals ('const S: &str = "a\' + "`n" + '   b";') @('ab') 'line continuation LF'
    _assert_literals ('const S: &str = "a\' + "`r`n" + '  b";') @('ab') 'line continuation CRLF'
    _assert_literals 'const S: &str = "tab\tline\n";' @("tab`tline`n") 'simple escapes'
    _assert_literals 'let s = "https://example.com // not comment";' @('https://example.com // not comment') 'https literal'
    _assert_literals '/* "gone" /* "gone2" */ "gone3" */ let s = "kept";' @('kept') 'nested comments'
    _assert_literals 'let a = r#"x"#; let b = r##"y"# z"##;' @('x', 'y"# z') 'raw hash variants'

    # Stronger lexer edge cases.
    _assert_literals 'let a = b"byte"; let b = c"cstr";' @('byte', 'cstr') 'byte and C strings'
    _assert_literals 'let r = br#"raw-b"#; let c = cr##"raw-c"##;' @('raw-b', 'raw-c') 'raw byte and C strings'
    _assert_literals 'let s = "\q\xZZ";' @('qxZZ') 'unknown escape and bad \x fallback'
    _assert_literals 'let s = "\x41";' @('A') 'hex escape'
    _assert_literals 'let s = "\u{1_F600}";' @('😀') 'unicode underscore escape'
    _assert_literals 'let s = "\u{}";' @('u{}') 'invalid unicode escape fallback'
    _assert_literals 'let s = r"";' @('') 'empty raw literal'
    _assert_literals 'let a = r#"unterminated' @('unterminated') 'unterminated raw literal'
    _assert_literals 'let a = "unterminated' @('unterminated') 'unterminated normal literal'
    _assert_literals 'let r = 1; let s = "ok";' @('ok') 'lone r identifier'
    $char_src = "let a = b'x'; let b = '\x41'; let p = crate::addon::X;"
    _assert_literals $char_src @() 'byte and hex char literal'
    $char_stripped = strip_literals $char_src
    _assert_contains $char_stripped 'crate::addon::X' 'char literal prefix strip'
    _assert_not_contains $char_stripped 'x41' 'char literal content hidden'
    _assert_string_equal (strip_literals "let x = 'ab';") "let x = 'ab';" 'multi-char quote not a char literal'
    _assert_string_equal (strip_literals 'let x = foo + bar;') 'let x = foo + bar;' 'plain code unchanged'

    $emoji_src = 'let s = "😀"; let p = crate::addon::X;'
    _assert_literals $emoji_src @('😀') 'astral literal extraction'
    $emoji_stripped = strip_literals $emoji_src
    _assert_int_equal (_code_point_count $emoji_stripped) (_code_point_count $emoji_src) 'astral strip preserves code point count'
    _assert_string_equal $emoji_stripped ('let s = ' + '   ' + '; let p = crate::addon::X;') 'astral literal blanking'
    _assert_string_equal (_blank "a`r`nb") " `r`n " 'blank preserves CRLF'
    _assert_string_equal (_blank '😀') ' ' 'blank uses code points'

    # resolve_super_segments.
    $parts = @('addon', 'feishu', 'domain')
    $tail = @('feishu', 'runtime')
    $r = @(resolve_super_segments $parts 2 $tail)
    _assert_array_equal $r @('addon', 'feishu', 'runtime') 'resolve super prefix'
    $parts = @('infrastructure', 'schema')
    $tail = @('addon', 'x')
    $r = @(resolve_super_segments $parts 2 $tail)
    _assert_array_equal $r @('addon', 'x') 'resolve super to root'
    $tail = @('sqlx')
    $r = @(resolve_super_segments $parts 0 $tail)
    _assert_array_equal $r @('infrastructure', 'schema', 'sqlx') 'resolve super zero'
    $tail = @('addon')
    foreach ($bad in @(3, 4, -1)) {
        $caught = $null
        try {
            $null = resolve_super_segments $parts $bad $tail
        } catch {
            $caught = $_.Exception.Message
        }
        _assert_true ($null -ne $caught) ("resolve super out of range {0}" -f $bad)
        _assert_string_equal $caught ("super:: 深度越界: depth=2, k={0}" -f $bad) ("resolve super message {0}" -f $bad)
    }
    $empty = @()
    $r = @(resolve_super_segments $parts 2 $empty)
    _assert_int_equal $r.Count 0 'resolve super empty tail'

    # ratchet_violation_identities.
    $id_a = 'infrastructure->addon|src/infrastructure/schema.rs|crate::addon::feishu::A'
    $id_b = 'infrastructure->addon|src/infrastructure/schema.rs|crate::addon::feishu::B'
    $id_c = 'infrastructure->addon|src/infrastructure/schema.rs|crate::addon::feishu::C'

    $actual = @($id_a); $baseline = @($id_a)
    _assert_int_equal (@(ratchet_violation_identities $actual $baseline 'infra')).Count 0 'ratchet unchanged'

    $actual = @($id_a, $id_b); $baseline = @($id_a)
    $r = @(ratchet_violation_identities $actual $baseline 'infra')
    _assert_array_equal $r @(("infra: 新增违规 {0}（禁止新增）" -f $id_b)) 'ratchet added'

    $actual = @($id_a); $baseline = @($id_a, $id_b)
    $r = @(ratchet_violation_identities $actual $baseline 'infra')
    _assert_array_equal $r @(("infra: 基线违规 {0} 已消失，请同步收紧基线（防止残留已清理条目）" -f $id_b)) 'ratchet removed'

    $actual = @($id_b); $baseline = @($id_a)
    $r = @(ratchet_violation_identities $actual $baseline 'infra')
    _assert_array_equal $r @(
        ("infra: 新增违规 {0}（禁止新增）" -f $id_b),
        ("infra: 基线违规 {0} 已消失，请同步收紧基线（防止残留已清理条目）" -f $id_a)
    ) 'ratchet replaced'

    $actual = @($id_c, $id_a); $baseline = @($id_b)
    $r = @(ratchet_violation_identities $actual $baseline 'infra')
    _assert_array_equal $r @(
        ("infra: 新增违规 {0}（禁止新增）" -f $id_a),
        ("infra: 新增违规 {0}（禁止新增）" -f $id_c),
        ("infra: 基线违规 {0} 已消失，请同步收紧基线（防止残留已清理条目）" -f $id_b)
    ) 'ratchet mixed sorted'

    # _normalize_literal_path.
    _assert_string_equal (_normalize_literal_path '././migrations/a/b.sql') 'a/b.sql' 'normalize dots and prefix'
    _assert_string_equal (_normalize_literal_path 'migrations\x\y.sql') 'x/y.sql' 'normalize backslash'
    _assert_string_equal (_normalize_literal_path 'migrations/migrations/x.sql') 'migrations/x.sql' 'normalize single prefix strip'
    _assert_string_equal (_normalize_literal_path './migrations/./x.sql') './x.sql' 'normalize keeps inner dot'
    _assert_string_equal (_normalize_literal_path 'migrations/') '' 'normalize prefix only'
    _assert_string_equal (_normalize_literal_path 'a\b') 'a/b' 'normalize plain backslash'

    # Migration registration boundary cases (real temp files).
    $tmpBase = Join-Path ([System.IO.Path]::GetTempPath()) ('yang-gatechecks-' + [System.Guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($tmpBase)
    try {
        $missingSrcErr = 'migrations/: 发现 SQL 迁移文件但找不到 migrate 源（src/**/migrate.rs | src/**/migrations.rs | src/**/migrate/mod.rs），拒绝静默返回空结果'

        $root = _test_new_root $tmpBase 'repo_empty'
        _assert_array_equal @(check_registered_migrations $root) @() 'empty repo'

        $root = _test_new_root $tmpBase 'repo_empty_migrations'
        [void][System.IO.Directory]::CreateDirectory((Join-Path $root 'migrations'))
        _assert_array_equal @(check_registered_migrations $root) @() 'empty migrations dir'

        $root = _test_new_root $tmpBase 'repo_migrations_file'
        [System.IO.File]::WriteAllText((Join-Path $root 'migrations'), 'not a dir', (New-Object System.Text.UTF8Encoding($false)))
        _assert_array_equal @(check_registered_migrations $root) @() 'migrations is file'

        $root = _test_new_root $tmpBase 'repo_no_source'
        _test_write $root 'migrations/001_init.sql' "SELECT 1;`n"
        _assert_array_equal @(check_registered_migrations $root) @($missingSrcErr) 'SQL without migrate source'

        $root = _test_new_root $tmpBase 'repo_comments'
        _test_write $root 'migrations/001_init.sql' "SELECT 1;`n"
        _test_write $root 'src/migrate.rs' (@(
            '// "001_init.sql"',
            '/* "001_init.sql" /* r#"001_init.sql"# */ */',
            "const Q: char = '0';",
            'const S: &str = "unrelated.sql";'
        ) -join "`n")
        _assert_array_equal @(check_registered_migrations $root) @((_unregistered_error '001_init.sql')) 'comments not registrations'

        $root = _test_new_root $tmpBase 'repo_substring'
        _test_write $root 'migrations/init.sql' "SELECT 1;`n"
        _test_write $root 'src/migrate.rs' 'const FILES: &[&str] = &["01_init.sql"];'
        _assert_array_equal @(check_registered_migrations $root) @((_unregistered_error 'init.sql')) 'substring not a match'

        $root = _test_new_root $tmpBase 'repo_recursive'
        _test_write $root 'migrations/001_init.sql' "SELECT 1;`n"
        _test_write $root 'migrations/sub/002_ext.sql' "SELECT 2;`n"
        _test_write $root 'migrations/deep/003_more.sql' "SELECT 3;`n"
        _test_write $root 'src/infrastructure/migrate.rs' (@(
            'const A: &str = r#"001_init.sql"#;',
            'const B: &str = "sub\\002_ext.sql";',
            'const C: &str = r#"migrations/deep/003_more.sql"#;'
        ) -join "`n")
        _assert_array_equal @(check_registered_migrations $root) @() 'recursive migrations registered'

        $root = _test_new_root $tmpBase 'repo_unique_basename'
        _test_write $root 'migrations/sub/002_ext.sql' "SELECT 2;`n"
        _test_write $root 'src/infrastructure/migrate.rs' 'const B: &str = "002_ext.sql";'
        _assert_array_equal @(check_registered_migrations $root) @() 'unique basename registration'

        $root = _test_new_root $tmpBase 'repo_wrong_dir'
        _test_write $root 'migrations/sub/init.sql' "SELECT 1;`n"
        _test_write $root 'src/migrate.rs' 'const S: &str = "wrong/init.sql";'
        _assert_array_equal @(check_registered_migrations $root) @((_unregistered_error 'sub/init.sql')) 'wrong directory registration'
        _test_write $root 'src/migrate.rs' 'const S: &str = "sub/init.sql";'
        _assert_array_equal @(check_registered_migrations $root) @() 'exact directory registration'

        $root = _test_new_root $tmpBase 'repo_duplicate_basename'
        _test_write $root 'migrations/a/dup.sql' "SELECT 1;`n"
        _test_write $root 'migrations/b/dup.sql' "SELECT 2;`n"
        _test_write $root 'src/infrastructure/migrate/mod.rs' 'const A: &str = "dup.sql";'
        $dupErr1 = _unregistered_error 'a/dup.sql'
        $dupErr2 = _unregistered_error 'b/dup.sql'
        _assert_array_equal @(check_registered_migrations $root) @($dupErr1, $dupErr2) 'duplicate basename errors'
        _test_write $root 'src/infrastructure/migrate/mod.rs' (@(
            'const A: &str = "a/dup.sql";',
            'const B: &str = "migrations/b/dup.sql";'
        ) -join "`n")
        _assert_array_equal @(check_registered_migrations $root) @() 'duplicate basename exact paths'

        $root = _test_new_root $tmpBase 'repo_migrations_rs'
        _test_write $root 'migrations/001.sql' "SELECT 1;`n"
        _test_write $root 'src/migrations.rs' 'const M: &str = r#"001.sql"#;'
        _assert_array_equal @(check_registered_migrations $root) @() 'src/migrations.rs discovery'
        _test_write $root 'src/nested/migrations.rs' 'const M: &str = "./migrations/001.sql";'
        _assert_array_equal @(check_registered_migrations $root) @() 'nested migrations.rs and ./migrations prefix'
    } finally {
        Remove-Item -LiteralPath $tmpBase -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------------------
# CLI (argparse-compatible for gate_checks.py)
# ---------------------------------------------------------------------------

function Write-HelpText {
    Write-YangStdout 'usage: gate_checks.py [-h] [--self-test]'
    Write-YangStdout ''
    Write-YangStdout 'yang-system-architecture 架构门禁参考实现自测'
    Write-YangStdout ''
    Write-YangStdout 'options:'
    Write-YangStdout '  -h, --help   show this help message and exit'
    Write-YangStdout '  --self-test  运行内置断言自测'
}

function _is_help_prefix([string]$name) {
    return ($name -cin @('--h', '--he', '--hel', '--help'))
}

function _is_self_test_prefix([string]$name) {
    return ($name -cin @('--s', '--se', '--sel', '--self', '--self-', '--self-t', '--self-te', '--self-tes', '--self-test'))
}

function Exit-YangArgumentExplicit([string]$canonical, [string]$value) {
    Write-YangStderr 'usage: gate_checks.py [-h] [--self-test]'
    Write-YangStderr ("gate_checks.py: error: argument {0}: ignored explicit argument '{1}'" -f $canonical, $value)
    return 2
}

function Exit-YangArgumentExtra([string]$extra) {
    Write-YangStderr 'usage: gate_checks.py [-h] [--self-test]'
    Write-YangStderr ("gate_checks.py: error: unrecognized arguments: {0}" -f $extra)
    return 2
}

function Exit-YangArgumentAmbiguous([string]$raw) {
    Write-YangStderr 'usage: gate_checks.py [-h] [--self-test]'
    Write-YangStderr ("gate_checks.py: error: ambiguous option: {0} could match --help, --self-test" -f $raw)
    return 2
}

function Invoke-GateChecksMain([object[]]$argList) {
    Initialize-YangIo
    $selfTest = $false
    $endOfOptions = $false
    $extras = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $argList) { $argList = @() }
    foreach ($rawArg in $argList) {
        $arg = [string]$rawArg
        if ($endOfOptions) {
            [void]$extras.Add($arg)
            continue
        }
        if ($arg -ceq '--') {
            [void]$extras.Add($arg)
            $endOfOptions = $true
            continue
        }
        if ($arg.StartsWith('--') -and $arg.Contains('=')) {
            $eq = $arg.IndexOf('=')
            $name = $arg.Substring(0, $eq)
            $val = $arg.Substring($eq + 1)
            if ($name -ceq '--') {
                return (Exit-YangArgumentAmbiguous $arg)
            } elseif (_is_help_prefix $name) {
                return (Exit-YangArgumentExplicit '-h/--help' $val)
            } elseif (_is_self_test_prefix $name) {
                return (Exit-YangArgumentExplicit '--self-test' $val)
            } else {
                [void]$extras.Add($arg)
            }
            continue
        }
        if (_is_help_prefix $arg) {
            Write-HelpText
            return 0
        }
        if (_is_self_test_prefix $arg) {
            $selfTest = $true
            continue
        }
        if ($arg.StartsWith('-h')) {
            $rest = $arg.Substring(2)
            if ($rest.StartsWith('=')) {
                return (Exit-YangArgumentExplicit '-h/--help' $rest.Substring(1))
            }
            Write-HelpText
            return 0
        }
        [void]$extras.Add($arg)
    }
    if ($extras.Count -gt 0) {
        return (Exit-YangArgumentExtra ([string]::Join(' ', $extras.ToArray())))
    }
    if (-not $selfTest) {
        Write-HelpText
        return 2
    }
    try {
        self_test
    } catch {
        $msg = $_.Exception.Message
        Write-YangStderr 'Traceback (most recent call last):'
        Write-YangStderr ("AssertionError: {0}" -f $msg)
        Write-YangStderr ("gate_checks self-test: FAILED ({0})" -f $msg)
        return 1
    }
    Write-YangStdout 'gate_checks self-test: OK'
    return 0
}

if ($MyInvocation.InvocationName -ne '.') {
    exit (Invoke-GateChecksMain $args)
}
