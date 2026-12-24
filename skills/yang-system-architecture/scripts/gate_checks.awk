# yang-system-architecture gate checks reference implementation (POSIX awk).
# Pure POSIX awk (no gawk extensions such as gensub/asort/systime/strtonum).
# Run with LC_ALL=C; binary stdin modes expect a trailing sentinel byte supplied
# by gate_checks.core.sh so the final newline can be preserved exactly.
#
# Hidden modes (used by gate_checks.core.sh self-test and differential checks):
#   lits-hex      stdin source -> one hex string per string literal
#   strip-hex     stdin source -> hex string of stripped source
#   normalize     stdin literal -> normalized path
#   migrate-lits  stdin source -> normalized literal paths (one per line)
#   migrate-check -v sql_file= -v lit_file= -v source_count=
#   resolve-super -v k= -v parts_file= -v tail_file=
#   ratchet       -v label= -v actual_file= -v baseline_file=
#   selftest      run core pure-function assertions (no stdout on success)

BEGIN {
    # Windows gawk: keep CR/LF bytes intact on stdin/files; ignored by POSIX awks.
    BINMODE = 3
    if (sent == "") sent = sprintf("%c", 1)
    if (mode == "selftest") {
        run_core_selftest()
        exit 0
    }
    if (mode == "ratchet") {
        run_ratchet_mode()
        exit 0
    }
    if (mode == "resolve-super") {
        run_resolve_super_mode()
        exit 0
    }
    if (mode == "migrate-check") {
        run_migrate_check_mode()
        exit 0
    }
    INPUT_TEXT = ""
    INPUT_SEEN = 0
}

{
    if (INPUT_SEEN == 0) {
        INPUT_TEXT = $0
        INPUT_SEEN = 1
    } else {
        INPUT_TEXT = INPUT_TEXT "\n" $0
    }
}

END {
    if (mode == "lits-hex" || mode == "strip-hex" || mode == "normalize" || mode == "migrate-lits") {
        _strip_sentinel()
        run_stdin_mode()
    }
}

function _strip_sentinel(   n) {
    n = length(INPUT_TEXT)
    if (n > 0 && sent != "" && substr(INPUT_TEXT, n, 1) == sent) {
        INPUT_TEXT = substr(INPUT_TEXT, 1, n - 1)
    }
}

function run_stdin_mode(   i) {
    if (mode == "lits-hex") {
        _scan_rust(INPUT_TEXT)
        for (i = 1; i <= SCAN_LIT_N; i++) {
            printf "%s\n", hex_encode(SCAN_LITS[i])
        }
    } else if (mode == "strip-hex") {
        printf "%s\n", hex_encode(strip_literals(INPUT_TEXT))
    } else if (mode == "normalize") {
        printf "%s\n", _normalize_literal_path(INPUT_TEXT)
    } else if (mode == "migrate-lits") {
        _scan_rust(INPUT_TEXT)
        for (i = 1; i <= SCAN_LIT_N; i++) {
            printf "%s\n", _normalize_literal_path(SCAN_LITS[i])
        }
    }
}

# ---------------------------------------------------------------------------
# Byte helpers and UTF-8 encoding
# ---------------------------------------------------------------------------

function ensure_ord(   i, ch) {
    if (ORD_READY) return
    ORD_READY = 1
    NUL_CHAR = sprintf("%c", 0)
    for (i = 1; i <= 255; i++) {
        ch = sprintf("%c", i)
        ORD[ch] = i
    }
}

function byte_ord(ch) {
    ensure_ord()
    if (ch == NUL_CHAR && length(ch) <= 1) return 0
    if (ch in ORD) return ORD[ch]
    return 0
}

function hex_digit(ch,   o) {
    o = byte_ord(ch)
    if (o >= 48 && o <= 57) return o - 48
    if (o >= 97 && o <= 102) return o - 87
    if (o >= 65 && o <= 70) return o - 55
    return -1
}

function utf8_encode(cp) {
    if (cp < 0) return ""
    if (cp < 128) return sprintf("%c", cp)
    if (cp < 2048) {
        return sprintf("%c%c", 192 + int(cp / 64), 128 + (cp % 64))
    }
    if (cp < 65536) {
        return sprintf("%c%c%c", 224 + int(cp / 4096), 128 + (int(cp / 64) % 64), 128 + (cp % 64))
    }
    if (cp <= 1114111) {
        return sprintf("%c%c%c%c", 240 + int(cp / 262144), 128 + (int(cp / 4096) % 64), 128 + (int(cp / 64) % 64), 128 + (cp % 64))
    }
    return ""
}

function utf8_char_len(s, i, n,   o, l, b, o2) {
    ensure_ord()
    o = byte_ord(substr(s, i, 1))
    if (o < 128) return 1
    if (o >= 194 && o <= 223) l = 2
    else if (o >= 224 && o <= 239) l = 3
    else if (o >= 240 && o <= 244) l = 4
    else return 1
    if (i + l - 1 > n) return 1
    for (b = 1; b < l; b++) {
        o2 = byte_ord(substr(s, i + b, 1))
        if (o2 < 128 || o2 > 191) return 1
    }
    return l
}

function utf8_count(s,   n, i, c) {
    n = length(s)
    i = 1
    c = 0
    while (i <= n) {
        i += utf8_char_len(s, i, n)
        c++
    }
    return c
}

function hex_encode(s,   n, i, out) {
    n = length(s)
    out = ""
    for (i = 1; i <= n; i++) {
        out = out sprintf("%02x", byte_ord(substr(s, i, 1)))
    }
    return out
}

function count_newlines(s,   n, i, c, ch) {
    n = length(s)
    c = 0
    for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        if (ch == "\n") c++
    }
    return c
}

function _is_ident_byte(ch,   o) {
    if (ch == "_") return 1
    o = byte_ord(ch)
    if (o >= 48 && o <= 57) return 1
    if (o >= 65 && o <= 90) return 1
    if (o >= 97 && o <= 122) return 1
    return 0
}

# Approximate Python str.isalnum for a decoded Unicode code point. Exact
# Unicode tables are impractical in POSIX awk; common letter/number ranges
# are accepted and major punctuation/symbol/emoji/combining ranges rejected.
function _is_alnum_cp(cp) {
    if (cp < 0) return 0
    if (cp < 128) {
        return (cp >= 48 && cp <= 57) || (cp >= 65 && cp <= 90) || (cp >= 97 && cp <= 122)
    }
    if (cp == 170 || cp == 181 || cp == 186) return 1
    if (cp >= 178 && cp <= 179) return 1
    if (cp == 185) return 1
    if (cp >= 188 && cp <= 190) return 1
    if (cp < 192) return 0
    if (cp == 215 || cp == 247) return 0
    if (cp >= 768 && cp <= 879) return 0       # combining diacritical marks
    if (cp >= 8192 && cp <= 11263) return 0    # punctuation, symbols, arrows, math
    if (cp >= 65024 && cp <= 65039) return 0   # variation selectors
    if (cp >= 917760 && cp <= 917999) return 0 # variation selectors supplement
    if (cp >= 127744 && cp <= 129535) return 0 # emoji / pictographs
    return 1
}

function _prev_codepoint(s, pos,   n, p, b, b2, b3, b4, steps) {
    n = length(s)
    p = pos - 1
    if (p < 1) return -1
    steps = 0
    while (p > 1 && steps < 3) {
        b = byte_ord(substr(s, p, 1))
        if (b >= 128 && b <= 191) {
            p--
            steps++
        } else {
            break
        }
    }
    b = byte_ord(substr(s, p, 1))
    if (b < 128) return b
    if (b >= 194 && b <= 223) {
        if (p + 1 > n) return -1
        b2 = byte_ord(substr(s, p + 1, 1))
        if (b2 < 128 || b2 > 191) return -1
        return (b - 192) * 64 + (b2 - 128)
    }
    if (b >= 224 && b <= 239) {
        if (p + 2 > n) return -1
        b2 = byte_ord(substr(s, p + 1, 1))
        b3 = byte_ord(substr(s, p + 2, 1))
        if (b2 < 128 || b2 > 191 || b3 < 128 || b3 > 191) return -1
        return (b - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
    }
    if (b >= 240 && b <= 244) {
        if (p + 3 > n) return -1
        b2 = byte_ord(substr(s, p + 1, 1))
        b3 = byte_ord(substr(s, p + 2, 1))
        b4 = byte_ord(substr(s, p + 3, 1))
        if (b2 < 128 || b2 > 191 || b3 < 128 || b3 > 191 || b4 < 128 || b4 > 191) return -1
        return (b - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128)
    }
    return -1
}

function _is_ident_before(s, pos,   cp) {
    cp = _prev_codepoint(s, pos)
    if (cp < 0) return 0
    return _is_alnum_cp(cp)
}

function _blank(span,   n, i, ch, out, l) {
    n = length(span)
    out = ""
    i = 1
    while (i <= n) {
        ch = substr(span, i, 1)
        if (ch == "\r" || ch == "\n") {
            out = out ch
            i++
        } else {
            l = utf8_char_len(span, i, n)
            out = out " "
            i += l
        }
    }
    return out
}

function _python_int_hex(text,   s, v, i, ch, d, digits, prev_us) {
    s = text
    sub(/^[ \t\r\n]+/, "", s)
    sub(/[ \t\r\n]+$/, "", s)
    if (s == "") return -1
    if (substr(s, 1, 1) == "+") s = substr(s, 2)
    else if (substr(s, 1, 1) == "-") return -1
    if (s == "") return -1
    if (length(s) >= 2 && (substr(s, 1, 2) == "0x" || substr(s, 1, 2) == "0X")) {
        s = substr(s, 3)
    }
    if (s == "") return -1
    v = 0
    digits = 0
    prev_us = 0
    for (i = 1; i <= length(s); i++) {
        ch = substr(s, i, 1)
        if (ch == "_") {
            if (i == 1 || i == length(s) || prev_us) return -1
            prev_us = 1
            continue
        }
        d = hex_digit(ch)
        if (d < 0) return -1
        prev_us = 0
        digits++
        v = v * 16 + d
        if (v > 1114111) v = 1114112
    }
    if (digits == 0) return -1
    return v
}

# ---------------------------------------------------------------------------
# Rust literal scanners (byte-wise / UTF-8 preserving)
# ---------------------------------------------------------------------------

function _match_raw_string(i,   n, j, ch, hashes, content_start, p, found, ok, h) {
    n = SCAN_N
    if (i > 1 && _is_ident_before(SCAN_SRC, i)) return 0
    j = i
    ch = substr(SCAN_SRC, j, 1)
    if (ch == "b" || ch == "c") {
        if (j + 1 > n || substr(SCAN_SRC, j + 1, 1) != "r") return 0
        j++
    }
    if (j > n || substr(SCAN_SRC, j, 1) != "r") return 0
    j++
    hashes = 0
    while (j <= n && substr(SCAN_SRC, j, 1) == "#") {
        hashes++
        j++
    }
    if (j > n || substr(SCAN_SRC, j, 1) != "\"") return 0
    content_start = j + 1
    p = content_start
    found = 0
    while (p <= n) {
        if (substr(SCAN_SRC, p, 1) == "\"") {
            if (hashes == 0) {
                found = p
                break
            }
            ok = 1
            for (h = 1; h <= hashes; h++) {
                if (p + h > n || substr(SCAN_SRC, p + h, 1) != "#") {
                    ok = 0
                    break
                }
            }
            if (ok) {
                found = p
                break
            }
        }
        p++
    }
    if (!found) {
        MR_CONTENT = substr(SCAN_SRC, content_start)
        MR_END = n + 1
        return 1
    }
    MR_CONTENT = substr(SCAN_SRC, content_start, found - content_start)
    MR_END = found + 1 + hashes
    return 1
}

function _match_normal_string(i,   n, j, k, ch, esc, content, hexs, cp, close_rel, close_pos) {
    n = SCAN_N
    if (i > n) return 0
    ch = substr(SCAN_SRC, i, 1)
    if (ch == "\"") {
        j = i
    } else if ((ch == "b" || ch == "c") && i + 1 <= n && substr(SCAN_SRC, i + 1, 1) == "\"" && !(i > 1 && _is_ident_before(SCAN_SRC, i))) {
        j = i + 1
    } else {
        return 0
    }
    k = j + 1
    content = ""
    while (k <= n) {
        ch = substr(SCAN_SRC, k, 1)
        if (ch == "\"") {
            MN_CONTENT = content
            MN_END = k + 1
            return 1
        }
        if (ch != "\\") {
            content = content ch
            k++
            continue
        }
        if (k >= n) {
            content = content "\\"
            MN_CONTENT = content
            MN_END = n + 1
            return 1
        }
        esc = substr(SCAN_SRC, k + 1, 1)
        if (esc == "\n") {
            k += 2
            while (k <= n) {
                ch = substr(SCAN_SRC, k, 1)
                if (ch == " " || ch == "\t" || ch == "\r" || ch == "\n") k++
                else break
            }
            continue
        }
        if (esc == "\r" && k + 2 <= n && substr(SCAN_SRC, k + 2, 1) == "\n") {
            k += 3
            while (k <= n) {
                ch = substr(SCAN_SRC, k, 1)
                if (ch == " " || ch == "\t" || ch == "\r" || ch == "\n") k++
                else break
            }
            continue
        }
        if (esc == "n") {
            content = content "\n"
            k += 2
            continue
        }
        if (esc == "r") {
            content = content "\r"
            k += 2
            continue
        }
        if (esc == "t") {
            content = content "\t"
            k += 2
            continue
        }
        if (esc == "\\") {
            content = content "\\"
            k += 2
            continue
        }
        if (esc == "0") {
            content = content sprintf("%c", 0)
            k += 2
            continue
        }
        if (esc == "'") {
            content = content "'"
            k += 2
            continue
        }
        if (esc == "\"") {
            content = content "\""
            k += 2
            continue
        }
        if (esc == "x" && k + 3 <= n) {
            hexs = substr(SCAN_SRC, k + 2, 2)
            cp = _python_int_hex(hexs)
            if (cp >= 0 && cp <= 1114111) {
                content = content utf8_encode(cp)
                k += 4
                continue
            }
        }
        if (esc == "u" && k + 2 <= n && substr(SCAN_SRC, k + 2, 1) == "{") {
            close_rel = index(substr(SCAN_SRC, k + 3), "}")
            if (close_rel > 0) {
                close_pos = k + 3 + close_rel - 1
                hexs = substr(SCAN_SRC, k + 3, close_pos - (k + 3))
                gsub(/_/, "", hexs)
                cp = _python_int_hex(hexs)
                if (cp >= 0 && cp <= 1114111) {
                    content = content utf8_encode(cp)
                    k = close_pos + 1
                    continue
                }
            }
        }
        content = content esc
        k += 2
    }
    MN_CONTENT = content
    MN_END = n + 1
    return 1
}

function _match_char_literal(i,   n, j, p, q, esc, c, close_rel) {
    n = SCAN_N
    if (i > n) return 0
    j = i
    if (substr(SCAN_SRC, j, 1) == "b") {
        if (i > 1 && _is_ident_before(SCAN_SRC, i)) return 0
        if (j + 1 <= n && substr(SCAN_SRC, j + 1, 1) == "'") j++
        else return 0
    }
    if (j > n || substr(SCAN_SRC, j, 1) != "'") return 0
    p = j + 1
    if (p > n) return 0
    c = substr(SCAN_SRC, p, 1)
    if (c == "\\") {
        q = p + 1
        if (q > n) return 0
        esc = substr(SCAN_SRC, q, 1)
        if (esc == "u" && q + 1 <= n && substr(SCAN_SRC, q + 1, 1) == "{") {
            close_rel = index(substr(SCAN_SRC, q + 2), "}")
            if (close_rel == 0) return 0
            q = (q + 2) + close_rel - 1 + 1
        } else if (esc == "x") {
            q += 3
        } else {
            q += 1
        }
        if (q <= n && substr(SCAN_SRC, q, 1) == "'") return q + 1
        return 0
    }
    if (c == "\r" || c == "\n" || c == "'") return 0
    if (p + 1 <= n && substr(SCAN_SRC, p + 1, 1) == "'") return p + 2
    return 0
}

function _scan_rust(src,   n, out, plain, i, ch, j, depth, end_i) {
    SCAN_SRC = src
    n = length(src)
    SCAN_N = n
    out = ""
    plain = ""
    SCAN_LIT_N = 0
    split("", SCAN_LITS)
    i = 1
    while (i <= n) {
        ch = substr(src, i, 1)
        if (ch == "/" && i + 1 <= n && substr(src, i + 1, 1) == "/") {
            if (plain != "") {
                out = out plain
                plain = ""
            }
            j = i + 2
            while (j <= n) {
                ch = substr(src, j, 1)
                if (ch == "\r" || ch == "\n") break
                j++
            }
            out = out _blank(substr(src, i, j - i))
            i = j
            continue
        }
        if (ch == "/" && i + 1 <= n && substr(src, i + 1, 1) == "*") {
            if (plain != "") {
                out = out plain
                plain = ""
            }
            depth = 1
            j = i + 2
            while (j <= n && depth > 0) {
                if (j + 1 <= n && substr(src, j, 1) == "/" && substr(src, j + 1, 1) == "*") {
                    depth++
                    j += 2
                } else if (j + 1 <= n && substr(src, j, 1) == "*" && substr(src, j + 1, 1) == "/") {
                    depth--
                    j += 2
                } else {
                    j++
                }
            }
            out = out _blank(substr(src, i, j - i))
            i = j
            continue
        }
        if (_match_raw_string(i)) {
            if (plain != "") {
                out = out plain
                plain = ""
            }
            SCAN_LITS[++SCAN_LIT_N] = MR_CONTENT
            end_i = MR_END
            out = out _blank(substr(src, i, end_i - i))
            i = end_i
            continue
        }
        if (_match_normal_string(i)) {
            if (plain != "") {
                out = out plain
                plain = ""
            }
            SCAN_LITS[++SCAN_LIT_N] = MN_CONTENT
            end_i = MN_END
            out = out _blank(substr(src, i, end_i - i))
            i = end_i
            continue
        }
        end_i = _match_char_literal(i)
        if (end_i > 0) {
            if (plain != "") {
                out = out plain
                plain = ""
            }
            out = out _blank(substr(src, i, end_i - i))
            i = end_i
            continue
        }
        plain = plain ch
        i++
    }
    if (plain != "") out = out plain
    SCAN_OUT = out
    return out
}

function rust_string_literals(src) {
    _scan_rust(src)
    return SCAN_LIT_N
}

function strip_literals(src) {
    _scan_rust(src)
    return SCAN_OUT
}

# ---------------------------------------------------------------------------
# Path / super / ratchet / migration logic
# ---------------------------------------------------------------------------

function _normalize_literal_path(literal,   value) {
    value = literal
    gsub(/\\/, "/", value)
    while (substr(value, 1, 2) == "./") value = substr(value, 3)
    if (substr(value, 1, 11) == "migrations/") value = substr(value, 12)
    return value
}

function resolve_super_segments(parts, nparts, super_count, tail, ntail, out,   i, idx) {
    RS_OUT_N = 0
    RS_ERROR = ""
    split("", out)
    if (super_count < 0 || super_count > nparts) {
        RS_ERROR = sprintf("super:: 深度越界: depth=%d, k=%d", nparts, super_count)
        return -1
    }
    idx = 0
    for (i = 1; i <= nparts - super_count; i++) {
        idx++
        out[idx] = parts[i]
    }
    for (i = 1; i <= ntail; i++) {
        idx++
        out[idx] = tail[i]
    }
    RS_OUT_N = idx
    return 0
}

function ratchet_violation_identities(actual, na, baseline, nb, label,   i, j, id, tmp, nadd, nrem) {
    split("", RAT_ASET)
    split("", RAT_BSET)
    split("", RAT_ADD)
    split("", RAT_REM)
    split("", RAT_ERR)
    RAT_ERR_N = 0
    for (i = 1; i <= na; i++) RAT_ASET[actual[i]] = 1
    for (i = 1; i <= nb; i++) RAT_BSET[baseline[i]] = 1
    nadd = 0
    for (id in RAT_ASET) {
        if (!(id in RAT_BSET)) RAT_ADD[++nadd] = id
    }
    nrem = 0
    for (id in RAT_BSET) {
        if (!(id in RAT_ASET)) RAT_REM[++nrem] = id
    }
    for (i = 2; i <= nadd; i++) {
        tmp = RAT_ADD[i]
        j = i - 1
        while (j >= 1 && ("" RAT_ADD[j]) > ("" tmp)) {
            RAT_ADD[j + 1] = RAT_ADD[j]
            j--
        }
        RAT_ADD[j + 1] = tmp
    }
    for (i = 2; i <= nrem; i++) {
        tmp = RAT_REM[i]
        j = i - 1
        while (j >= 1 && ("" RAT_REM[j]) > ("" tmp)) {
            RAT_REM[j + 1] = RAT_REM[j]
            j--
        }
        RAT_REM[j + 1] = tmp
    }
    for (i = 1; i <= nadd; i++) {
        RAT_ERR[++RAT_ERR_N] = label ": 新增违规 " RAT_ADD[i] "（禁止新增）"
    }
    for (i = 1; i <= nrem; i++) {
        RAT_ERR[++RAT_ERR_N] = label ": 基线违规 " RAT_REM[i] " 已消失，请同步收紧基线（防止残留已清理条目）"
    }
    return RAT_ERR_N
}

function run_ratchet_mode(   n1, n2, line, i, env_val) {
    env_val = ENVIRON["GC_ACTUAL_FILE"]; if (env_val != "") actual_file = env_val
    env_val = ENVIRON["GC_BASELINE_FILE"]; if (env_val != "") baseline_file = env_val
    env_val = ENVIRON["GC_LABEL"]; if (env_val != "") label = env_val
    split("", RAT_IN_ACT)
    split("", RAT_IN_BAS)
    n1 = 0
    if (actual_file != "") {
        while ((getline line < actual_file) > 0) {
            RAT_IN_ACT[++n1] = line
        }
        close(actual_file)
    }
    n2 = 0
    if (baseline_file != "") {
        while ((getline line < baseline_file) > 0) {
            RAT_IN_BAS[++n2] = line
        }
        close(baseline_file)
    }
    ratchet_violation_identities(RAT_IN_ACT, n1, RAT_IN_BAS, n2, label)
    for (i = 1; i <= RAT_ERR_N; i++) {
        printf "%s\n", RAT_ERR[i]
    }
}

function run_resolve_super_mode(   n1, n2, line, i, rc, env_val) {
    env_val = ENVIRON["GC_PARTS_FILE"]; if (env_val != "") parts_file = env_val
    env_val = ENVIRON["GC_TAIL_FILE"]; if (env_val != "") tail_file = env_val
    env_val = ENVIRON["GC_K"]; if (env_val != "") k = env_val
    split("", RS_IN_PARTS)
    split("", RS_IN_TAIL)
    split("", RS_OUT)
    n1 = 0
    if (parts_file != "") {
        while ((getline line < parts_file) > 0) {
            RS_IN_PARTS[++n1] = line
        }
        close(parts_file)
    }
    n2 = 0
    if (tail_file != "") {
        while ((getline line < tail_file) > 0) {
            RS_IN_TAIL[++n2] = line
        }
        close(tail_file)
    }
    rc = resolve_super_segments(RS_IN_PARTS, n1, k + 0, RS_IN_TAIL, n2, RS_OUT)
    if (rc < 0) {
        printf "%s\n", RS_ERROR > "/dev/stderr"
        exit 2
    }
    for (i = 1; i <= RS_OUT_N; i++) {
        printf "%s\n", RS_OUT[i]
    }
}

function run_migrate_check_mode(   line, rel, base, i, by_path, by_unique, sql_n, count, env_val) {
    env_val = ENVIRON["GC_SQL_FILE"]; if (env_val != "") sql_file = env_val
    env_val = ENVIRON["GC_LIT_FILE"]; if (env_val != "") lit_file = env_val
    env_val = ENVIRON["GC_SOURCE_COUNT"]; if (env_val != "") source_count = env_val
    split("", SQL_REL)
    split("", REG_PATH)
    split("", REG_BASE)
    split("", BASE_COUNT)
    sql_n = 0
    if (sql_file != "") {
        while ((getline line < sql_file) > 0) {
            sql_n++
            SQL_REL[sql_n] = line
        }
        close(sql_file)
    }
    if (sql_n == 0) return
    if (source_count + 0 == 0) {
        printf "%s\n", "migrations/: 发现 SQL 迁移文件但找不到 migrate 源（src/**/migrate.rs | src/**/migrations.rs | src/**/migrate/mod.rs），拒绝静默返回空结果"
        return
    }
    if (lit_file != "") {
        while ((getline line < lit_file) > 0) {
            REG_PATH[line] = 1
            if (index(line, "/") == 0) REG_BASE[line] = 1
        }
        close(lit_file)
    }
    for (i = 1; i <= sql_n; i++) {
        base = SQL_REL[i]
        if (index(base, "/") > 0) sub(/^.*\//, "", base)
        BASE_COUNT[base]++
    }
    for (i = 1; i <= sql_n; i++) {
        rel = SQL_REL[i]
        base = rel
        if (index(base, "/") > 0) sub(/^.*\//, "", base)
        by_path = (rel in REG_PATH)
        by_unique = (BASE_COUNT[base] == 1 && (base in REG_BASE))
        if (!by_path && !by_unique) {
            printf "%s\n", "migrations/" rel ": SQL 迁移文件未在 migrate 源中登记，启动时会被静默漏执行"
        }
    }
}

# ---------------------------------------------------------------------------
# Core self-test (pure functions; temp-repo migration checks live in core.sh)
# ---------------------------------------------------------------------------

function st_fail(msg) {
    printf "AssertionError: %s\n", msg > "/dev/stderr"
    exit 1
}

function st_assert(cond, label) {
    if (!cond) st_fail(label)
}

function st_eq(actual, expected, label) {
    if (("" actual) != ("" expected)) {
        st_fail(label ": expected [" expected "] got [" actual "]")
    }
}

function st_true(cond, label) {
    if (cond != 1) st_fail(label)
}

function st_contains(hay, needle, label) {
    if (index(hay, needle) == 0) st_fail(label ": missing [" needle "]")
}

function st_not_contains(hay, needle, label) {
    if (index(hay, needle) > 0) st_fail(label ": still contains [" needle "]")
}

function st_check_lits(src, n, e1, e2, e3, label) {
    _scan_rust(src)
    if (SCAN_LIT_N != n) {
        st_fail(label ": literal count expected " n " got " SCAN_LIT_N)
    }
    if (n >= 1) st_eq(SCAN_LITS[1], e1, label " literal 1")
    if (n >= 2) st_eq(SCAN_LITS[2], e2, label " literal 2")
    if (n >= 3) st_eq(SCAN_LITS[3], e3, label " literal 3")
}

function run_core_selftest(   src, expected, stripped, hidden, i, hidden_list, n,
                             bad, rc, parts, tail, out, kt, case_src, case_stripped,
                             emoji_src, emoji_stripped, crlf_src, id_a, id_b, id_c,
                             actual_lits, no_lits) {
    # ---- Python self_test fixture ----
    src = "\n" \
        "// \"line_comment.sql\"\n" \
        "/* outer \"block_comment.sql\" /* inner \"nested_comment.sql\" */ still comment */\n" \
        "const A: &str = \"normal \\\"escaped\\\" \\\\ \\u{4E2D}\";\n" \
        "const B: &str = r#\"raw \"quoted\" // not comment /* nope */\"#;\n" \
        "const C: &[u8] = br##\"raw bytes \"# still\"##;\n" \
        "const D: char = '\"';" "\n" \
        "const E: char = '\\'';" "\n" \
        "const F: char = '\\u{1F600}';" "\n" \
        "fn f<'a>(x: &'a str) -> &'a crate::addon::Secret { x }\n"
    st_check_lits(src, 3, \
        "normal \"escaped\" \\ 中", \
        "raw \"quoted\" // not comment /* nope */", \
        "raw bytes \"# still", \
        "fixture")
    stripped = strip_literals(src)
    st_assert(utf8_count(stripped) == utf8_count(src), "strip length differs")
    st_assert(count_newlines(stripped) == count_newlines(src), "strip newline count differs")
    st_not_contains(stripped, "line_comment.sql", "comment hidden")
    st_not_contains(stripped, "block_comment.sql", "block comment hidden")
    st_not_contains(stripped, "nested_comment.sql", "nested comment hidden")
    st_not_contains(stripped, "raw bytes", "raw literal hidden")
    st_not_contains(stripped, "nope", "raw comment hidden")
    st_not_contains(stripped, "still comment", "nested outer comment hidden")
    st_contains(stripped, "&'a crate::addon::Secret", "lifetime preserved")
    st_contains(stripped, "const E: char = ", "char literal blanked")

    # ---- test_gate_checks.py cases and stronger lexer edge cases ----
    st_check_lits("/* \"gone\" /* \"gone2\" */ \"gone3\" */ let s = \"https://x/y // ok\";", \
        1, "https://x/y // ok", "", "", "nested comment keeps https literal")
    st_check_lits("let q = '\"'; let p = crate::addon::X;", 0, "", "", "", "char quote")
    st_contains(strip_literals("let q = '\"'; let p = crate::addon::X;"), "crate::addon::X", "char dquote strip")
    st_contains(strip_literals("let q = '\\''; let p = crate::addon::X;"), "crate::addon::X", "char squote strip")
    st_contains(strip_literals("let q = '\\u{1F600}'; let p = crate::addon::X;"), "crate::addon::X", "char unicode strip")
    st_eq(strip_literals("fn f<'a>(x: &'a crate::addon::Secret) {}"), \
        "fn f<'a>(x: &'a crate::addon::Secret) {}", "lifetime strip exact")

    st_check_lits("const S: &str = \"a" "\\" "\n   b\";", 1, "ab", "", "", "line continuation LF")
    crlf_src = "const S: &str = \"a" "\\" "\r\n  b\";"
    st_check_lits(crlf_src, 1, "ab", "", "", "line continuation CRLF")
    st_check_lits("const S: &str = \"tab\\tline\\n\";", 1, "tab\tline\n", "", "", "simple escapes")
    st_check_lits("let s = \"https://example.com // not comment\";", 1, \
        "https://example.com // not comment", "", "", "https literal")
    st_check_lits("/* \"gone\" /* \"gone2\" */ \"gone3\" */ let s = \"kept\";", 1, "kept", "", "", "nested comments")
    st_check_lits("let a = r#\"x\"#; let b = r##\"y\"# z\"##;", 2, "x", "y\"# z", "", "raw hash variants")
    st_check_lits("let a = b\"byte\"; let b = c\"cstr\";", 2, "byte", "cstr", "", "byte and C strings")
    st_check_lits("let r = br#\"raw-b\"#; let c = cr##\"raw-c\"##;", 2, "raw-b", "raw-c", "", "raw byte and C strings")
    st_check_lits("let s = \"\\q\\xZZ\";", 1, "qxZZ", "", "", "unknown escape and bad \\x fallback")
    st_check_lits("let s = \"\\x41\";", 1, "A", "", "", "hex escape")
    st_check_lits("let s = \"\\u{1_F600}\";", 1, "😀", "", "", "unicode underscore escape")
    st_check_lits("let s = \"\\u{}\";", 1, "u{}", "", "", "invalid unicode escape fallback")
    st_check_lits("let s = r\"\";", 1, "", "", "", "empty raw literal")
    st_check_lits("let a = r#\"unterminated", 1, "unterminated", "", "", "unterminated raw literal")
    st_check_lits("let a = \"unterminated", 1, "unterminated", "", "", "unterminated normal literal")
    st_check_lits("let r = 1; let s = \"ok\";", 1, "ok", "", "", "lone r identifier")
    st_check_lits("let a = b'x'; let b = '\\x41'; let p = crate::addon::X;", 0, "", "", "", "byte and hex char literal")
    st_contains(strip_literals("let a = b'x'; let b = '\\x41'; let p = crate::addon::X;"), "crate::addon::X", "char literal prefix strip")
    st_not_contains(strip_literals("let a = b'x'; let b = '\\x41'; let p = crate::addon::X;"), "x41", "char literal content hidden")
    st_eq(strip_literals("let x = 'ab';"), "let x = 'ab';", "multi-char quote not a char literal")
    st_eq(strip_literals("let x = foo + bar;"), "let x = foo + bar;", "plain code unchanged")

    emoji_src = "let s = \"😀\"; let p = crate::addon::X;"
    st_check_lits(emoji_src, 1, "😀", "", "", "astral literal extraction")
    emoji_stripped = strip_literals(emoji_src)
    st_assert(utf8_count(emoji_stripped) == utf8_count(emoji_src), "astral strip preserves code point count")
    st_eq(emoji_stripped, "let s = " "   " "; let p = crate::addon::X;", "astral literal blanking")
    st_eq(_blank("a\r\nb"), " \r\n ", "blank preserves CRLF")
    st_eq(_blank("😀"), " ", "blank uses code points")

    # ---- resolve_super_segments ----
    split("", parts)
    split("", tail)
    split("", out)
    parts[1] = "addon"; parts[2] = "feishu"; parts[3] = "domain"
    tail[1] = "feishu"; tail[2] = "runtime"
    rc = resolve_super_segments(parts, 3, 2, tail, 2, out)
    st_assert(rc == 0 && RS_OUT_N == 3 && out[1] == "addon" && out[2] == "feishu" && out[3] == "runtime", "resolve super prefix")

    split("", parts); split("", tail); split("", out)
    parts[1] = "infrastructure"; parts[2] = "schema"
    tail[1] = "addon"; tail[2] = "x"
    rc = resolve_super_segments(parts, 2, 2, tail, 2, out)
    st_assert(rc == 0 && RS_OUT_N == 2 && out[1] == "addon" && out[2] == "x", "resolve super to root")

    split("", parts); split("", tail); split("", out)
    parts[1] = "infrastructure"; parts[2] = "schema"
    tail[1] = "sqlx"
    rc = resolve_super_segments(parts, 2, 0, tail, 1, out)
    st_assert(rc == 0 && RS_OUT_N == 3 && out[1] == "infrastructure" && out[2] == "schema" && out[3] == "sqlx", "resolve super zero")

    split("", parts); split("", tail); split("", out)
    parts[1] = "infrastructure"; parts[2] = "schema"
    tail[1] = "addon"
    for (kt = 3; kt <= 4; kt++) {
        rc = resolve_super_segments(parts, 2, kt, tail, 1, out)
        st_assert(rc < 0 && RS_ERROR == ("super:: 深度越界: depth=2, k=" kt), "resolve super out of range")
    }
    rc = resolve_super_segments(parts, 2, -1, tail, 1, out)
    st_assert(rc < 0 && RS_ERROR == "super:: 深度越界: depth=2, k=-1", "resolve super negative")
    split("", tail)
    rc = resolve_super_segments(parts, 2, 2, tail, 0, out)
    st_assert(rc == 0 && RS_OUT_N == 0, "resolve super empty tail")

    # ---- ratchet_violation_identities ----
    id_a = "infrastructure->addon|src/infrastructure/schema.rs|crate::addon::feishu::A"
    id_b = "infrastructure->addon|src/infrastructure/schema.rs|crate::addon::feishu::B"
    id_c = "infrastructure->addon|src/infrastructure/schema.rs|crate::addon::feishu::C"

    split("", RAT_IN_ACT); split("", RAT_IN_BAS)
    RAT_IN_ACT[1] = id_a; RAT_IN_BAS[1] = id_a
    n = ratchet_violation_identities(RAT_IN_ACT, 1, RAT_IN_BAS, 1, "infra")
    st_assert(n == 0, "ratchet unchanged")

    split("", RAT_IN_ACT); split("", RAT_IN_BAS)
    RAT_IN_ACT[1] = id_a; RAT_IN_ACT[2] = id_b; RAT_IN_BAS[1] = id_a
    n = ratchet_violation_identities(RAT_IN_ACT, 2, RAT_IN_BAS, 1, "infra")
    st_assert(n == 1, "ratchet added count")
    st_eq(RAT_ERR[1], "infra: 新增违规 " id_b "（禁止新增）", "ratchet added message")

    split("", RAT_IN_ACT); split("", RAT_IN_BAS)
    RAT_IN_ACT[1] = id_a; RAT_IN_BAS[1] = id_a; RAT_IN_BAS[2] = id_b
    n = ratchet_violation_identities(RAT_IN_ACT, 1, RAT_IN_BAS, 2, "infra")
    st_assert(n == 1, "ratchet removed count")
    st_eq(RAT_ERR[1], "infra: 基线违规 " id_b " 已消失，请同步收紧基线（防止残留已清理条目）", "ratchet removed message")

    split("", RAT_IN_ACT); split("", RAT_IN_BAS)
    RAT_IN_ACT[1] = id_b; RAT_IN_BAS[1] = id_a
    n = ratchet_violation_identities(RAT_IN_ACT, 1, RAT_IN_BAS, 1, "infra")
    st_assert(n == 2, "ratchet replaced count")
    st_eq(RAT_ERR[1], "infra: 新增违规 " id_b "（禁止新增）", "ratchet replaced added")
    st_eq(RAT_ERR[2], "infra: 基线违规 " id_a " 已消失，请同步收紧基线（防止残留已清理条目）", "ratchet replaced removed")

    split("", RAT_IN_ACT); split("", RAT_IN_BAS)
    RAT_IN_ACT[1] = id_c; RAT_IN_ACT[2] = id_a; RAT_IN_BAS[1] = id_b
    n = ratchet_violation_identities(RAT_IN_ACT, 2, RAT_IN_BAS, 1, "infra")
    st_assert(n == 3, "ratchet mixed count")
    st_eq(RAT_ERR[1], "infra: 新增违规 " id_a "（禁止新增）", "ratchet sorted added 1")
    st_eq(RAT_ERR[2], "infra: 新增违规 " id_c "（禁止新增）", "ratchet sorted added 2")
    st_eq(RAT_ERR[3], "infra: 基线违规 " id_b " 已消失，请同步收紧基线（防止残留已清理条目）", "ratchet sorted removed")

    # ---- _normalize_literal_path ----
    st_eq(_normalize_literal_path("././migrations/a/b.sql"), "a/b.sql", "normalize dots and prefix")
    st_eq(_normalize_literal_path("migrations\\x\\y.sql"), "x/y.sql", "normalize backslash")
    st_eq(_normalize_literal_path("migrations/migrations/x.sql"), "migrations/x.sql", "normalize single prefix strip")
    st_eq(_normalize_literal_path("./migrations/./x.sql"), "./x.sql", "normalize keeps inner dot")
    st_eq(_normalize_literal_path("migrations/"), "", "normalize prefix only")
    st_eq(_normalize_literal_path("a\\b"), "a/b", "normalize plain backslash")
}

# ---------------------------------------------------------------------------
# Simple unused-variable guards are unnecessary; keep malloc of globals implicit.
# ---------------------------------------------------------------------------
