# validate-skills.awk — POSIX awk implementation of scripts/validate-skills.py
# Loaded after scripts/lib/json.awk (uses j_ord/j_utf8/j_hexval/j_parse).
# The shell core feeds a tab-separated manifest on stdin.

BEGIN {
    FS = "\t"
    WIN_MODE = 0
    STRICT = 0
    MISSING = 0
    SKILL_COUNT = 0
    NSKILL = 0
    NFILE = 0
    ERR_N = 0
    WARN_N = 0
    BOM_UTF8 = sprintf("%c%c%c", 239, 187, 191)
    BT = "`"
    CR = sprintf("%c", 13)

    ALLOWED_F["name"] = 1
    ALLOWED_F["description"] = 1
    ALLOWED_F["license"] = 1
    ALLOWED_F["allowed-tools"] = 1
    ALLOWED_F["compatibility"] = 1
    ALLOWED_F["metadata"] = 1

    _nsuf = split(".md .txt .json .py .rs .sh .ps1 .cmd .awk .ts .tsx .js .mjs .cjs .jsx .vue .yaml .yml .toml .sql .html .css .svg", _suf, " ")
    for (_si = 1; _si <= _nsuf; _si++) ALLOWED_SUFFIX[_suf[_si]] = 1

    BAN[1] = "步骤"
    BAN[2] = "流程是"
    BAN[3] = "workflow is"
    BAN[4] = "step 1"

    j_ord_init()
}

$1 == "MODE" { WIN_MODE = ($2 == "win") }
$1 == "STRICT" { STRICT = ($2 == "1") }
$1 == "MISSING" {
    MISSING = ($2 == "1")
    MISSING_DISPLAY = $3
}
$1 == "SKILL_COUNT" { SKILL_COUNT = $2 + 0 }
$1 == "SKILL" {
    NSKILL++
    SK_IDX[NSKILL] = $2 + 0
    SK_NAME[NSKILL] = $3
    SK_ABS[NSKILL] = $4
    SK_MD[$2 + 0] = ""
}
$1 == "SKILLMD" { SK_MD[$2 + 0] = $3 }
$1 == "FILE" {
    NFILE++
    FI_SK[NFILE] = $2 + 0
    FI_REL[NFILE] = $3
    FI_ABS[NFILE] = $4
}
$1 == "PLUGIN" { PLUGIN_PATH = $2 }
$1 == "MARKET" { MARKET_PATH = $2 }

END {
    if (MISSING) {
        add_err("找不到 " MISSING_DISPLAY)
    } else {
        prepare_lookups()
        validate_skills_tree()
        validate_plugin_manifests()
    }
    finish_output()
}

# ---------------------------------------------------------------------------
# Basic helpers
# ---------------------------------------------------------------------------

function scmp(a, b) {
    if (("x" a) < ("x" b)) return -1
    if (("x" a) > ("x" b)) return 1
    return 0
}

function add_err(msg) {
    ERR_N++
    ERR[ERR_N] = msg
}

function add_warn(msg) {
    WARN_N++
    WARN[WARN_N] = msg
}

function finish_output(    i, code) {
    for (i = 1; i <= WARN_N; i++) print "WARN " WARN[i]
    for (i = 1; i <= ERR_N; i++) print "FAIL " ERR[i]
    print ""
    print "skills: " SKILL_COUNT " | errors: " ERR_N " | warnings: " WARN_N
    if (ERR_N > 0) exit 1
    if (WARN_N > 0 && STRICT) exit 1
    print "validate-skills: passed"
    exit 0
}

function u_is_space(cp) {
    if (cp >= 9 && cp <= 13) return 1
    if (cp >= 28 && cp <= 31) return 1
    if (cp == 32) return 1
    if (cp == 0x85 || cp == 0xA0 || cp == 0x1680) return 1
    if (cp >= 0x2000 && cp <= 0x200A) return 1
    if (cp == 0x2028 || cp == 0x2029 || cp == 0x202F || cp == 0x205F || cp == 0x3000) return 1
    return 0
}

function u_width_at(s, i,    b) {
    b = j_ord(substr(s, i, 1))
    if (b < 128) return 1
    if (b >= 192 && b < 224) return 2
    if (b >= 224 && b < 240) return 3
    if (b >= 240) return 4
    return 1
}

function u_cp_at(s, i,    b1, b2, b3, b4) {
    b1 = j_ord(substr(s, i, 1))
    if (b1 < 128) return b1
    if (b1 >= 192 && b1 < 224) {
        b2 = j_ord(substr(s, i + 1, 1))
        return (b1 - 192) * 64 + (b2 - 128)
    }
    if (b1 >= 224 && b1 < 240) {
        b2 = j_ord(substr(s, i + 1, 1))
        b3 = j_ord(substr(s, i + 2, 1))
        return (b1 - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
    }
    if (b1 >= 240) {
        b2 = j_ord(substr(s, i + 1, 1))
        b3 = j_ord(substr(s, i + 2, 1))
        b4 = j_ord(substr(s, i + 3, 1))
        return (b1 - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128)
    }
    return b1
}

function u_cp_len(s,    len, i, n) {
    len = length(s)
    i = 1
    n = 0
    while (i <= len) {
        i += u_width_at(s, i)
        n++
    }
    return n
}

function u_lstrip(s,    len, i, cp) {
    len = length(s)
    i = 1
    while (i <= len) {
        cp = u_cp_at(s, i)
        if (!u_is_space(cp)) break
        i += u_width_at(s, i)
    }
    if (i > len) return ""
    return substr(s, i)
}

function u_rstrip(s,    len, i, cp, w, end) {
    len = length(s)
    i = 1
    end = 0
    while (i <= len) {
        cp = u_cp_at(s, i)
        w = u_width_at(s, i)
        if (!u_is_space(cp)) end = i + w - 1
        i += w
    }
    if (end == 0) return ""
    return substr(s, 1, end)
}

function u_strip(s,    len, i, start, cp) {
    len = length(s)
    i = 1
    start = 0
    while (i <= len) {
        cp = u_cp_at(s, i)
        if (!u_is_space(cp)) {
            start = i
            break
        }
        i += u_width_at(s, i)
    }
    if (start == 0) return ""
    return u_rstrip(substr(s, start))
}

function u_ascii_lstrip_sp_tab(s,    len, i, c) {
    len = length(s)
    i = 1
    while (i <= len) {
        c = substr(s, i, 1)
        if (c != " " && c != "\t") break
        i++
    }
    if (i > len) return ""
    return substr(s, i)
}

function u_cp_slice_from(s, n,    len, i, count) {
    len = length(s)
    i = 1
    count = 0
    while (i <= len && count < n) {
        i += u_width_at(s, i)
        count++
    }
    if (i > len) return ""
    return substr(s, i)
}

function leading_indent(line,    len, i, c) {
    len = length(line)
    i = 1
    while (i <= len) {
        c = substr(line, i, 1)
        if (c != " " && c != "\t") break
        i++
    }
    return i - 1
}

function base_name(p,    len, i, c) {
    len = length(p)
    for (i = len; i >= 1; i--) {
        if (substr(p, i, 1) == "/") return substr(p, i + 1)
    }
    return p
}

function py_suffix(name,    len, i, pos) {
    len = length(name)
    pos = 0
    for (i = len; i >= 1; i--) {
        if (substr(name, i, 1) == ".") {
            pos = i
            break
        }
    }
    if (pos > 1 && pos < len) return substr(name, pos)
    return ""
}

function has_utf8_prefix(s, p) {
    return (length(s) >= length(p) && substr(s, 1, length(p)) == p)
}

function path_cmp(p, q,    ap, aq, np, nq, m, i, ca, cb, c) {
    np = split(p, ap, "/")
    nq = split(q, aq, "/")
    m = (np < nq ? np : nq)
    for (i = 1; i <= m; i++) {
        ca = ap[i]
        cb = aq[i]
        if (WIN_MODE) {
            ca = tolower(ca)
            cb = tolower(cb)
        }
        c = scmp(ca, cb)
        if (c != 0) return c
    }
    if (np < nq) return -1
    if (np > nq) return 1
    return 0
}

function sort_indices_by_str(arr, n,    i, j, key) {
    for (i = 2; i <= n; i++) {
        key = arr[i]
        j = i - 1
        while (j >= 1 && scmp(FI_REL[arr[j]], FI_REL[key]) > 0) {
            arr[j + 1] = arr[j]
            j--
        }
        arr[j + 1] = key
    }
}

function sort_indices_by_path(arr, n,    i, j, key) {
    for (i = 2; i <= n; i++) {
        key = arr[i]
        j = i - 1
        while (j >= 1 && path_cmp(FI_REL[arr[j]], FI_REL[key]) > 0) {
            arr[j + 1] = arr[j]
            j--
        }
        arr[j + 1] = key
    }
}

function sort_strings(arr, n,    i, j, key) {
    for (i = 2; i <= n; i++) {
        key = arr[i]
        j = i - 1
        while (j >= 1 && scmp(arr[j], key) > 0) {
            arr[j + 1] = arr[j]
            j--
        }
        arr[j + 1] = key
    }
}

function join_array(arr, n, sep,    i, out) {
    if (n <= 0) return ""
    out = arr[1]
    for (i = 2; i <= n; i++) out = out sep arr[i]
    return out
}

function split_py_lines(s,    len, i, start, count) {
    split("", SL)
    SLN = 0
    if (s == "") return 0
    len = length(s)
    start = 1
    count = 0
    for (i = 1; i <= len; i++) {
        if (substr(s, i, 1) == "\n") {
            SL[++count] = substr(s, start, i - start)
            start = i + 1
        }
    }
    if (start <= len) SL[++count] = substr(s, start, len - start + 1)
    SLN = count
    return count
}

# ---------------------------------------------------------------------------
# File reading
# ---------------------------------------------------------------------------

function read_file_raw(path,    oldrs, chunk, first, text, rc) {
    oldrs = RS
    RS = "\034"
    first = 1
    text = ""
    while (1) {
        rc = (getline chunk < path)
        if (rc <= 0) break
        if (first) {
            text = chunk
            first = 0
        } else {
            text = text "\034" chunk
        }
    }
    close(path)
    RS = oldrs
    if (rc < 0) {
        RF_OK = 0
        return ""
    }
    RF_OK = 1
    return text
}

function read_text(path,    raw) {
    raw = read_file_raw(path)
    if (!RF_OK) {
        RT_OK = 0
        RT_ERR = "读取失败"
        RT_TEXT = ""
        return 0
    }
    if (substr(raw, 1, 3) == BOM_UTF8) raw = substr(raw, 4)
    gsub(CR "\n", "\n", raw)
    gsub(CR, "\n", raw)
    RT_TEXT = raw
    RT_ERR = ""
    RT_OK = 1
    return 1
}

# ---------------------------------------------------------------------------
# Frontmatter parsing
# ---------------------------------------------------------------------------

function is_dash_line(line,    len, i, c) {
    if (length(line) < 3) return 0
    if (substr(line, 1, 3) != "---") return 0
    len = length(line)
    for (i = 4; i <= len; i++) {
        c = substr(line, i, 1)
        if (c != " " && c != "\t") return 0
    }
    return 1
}

function split_frontmatter_prepare(text,    len, i, j, count) {
    SF_OK = 0
    SF_BODY_LINES = 0
    PF_N = 0
    split("", PF_LINES)
    if (substr(text, 1, 3) == BOM_UTF8) text = substr(text, 4)
    split_py_lines(text)
    if (SLN < 2) return 0
    if (!is_dash_line(SL[1])) return 0
    for (j = 2; j <= SLN; j++) {
        if (is_dash_line(SL[j])) break
    }
    if (j > SLN) return 0
    count = 0
    for (i = 2; i < j; i++) {
        count++
        PF_LINES[count] = SL[i]
    }
    if (count > 0 && PF_LINES[count] == "") count--
    PF_N = count
    SF_BODY_LINES = SLN - j
    SF_OK = 1
    return 1
}

function is_comment_or_blank(line,    l) {
    if (u_strip(line) == "") return 1
    l = u_lstrip(line)
    return substr(l, 1, 1) == "#"
}

function top_key_ok(s,    len, i, b) {
    len = length(s)
    if (len == 0) return 0
    for (i = 1; i <= len; i++) {
        b = j_ord(substr(s, i, 1))
        if ((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95 || b == 45) continue
        return 0
    }
    return 1
}

function is_block_header(s) {
    return (s == "|" || s == ">" || s == "|+" || s == "|-" || s == ">+" || s == ">-")
}

function name_ok(s,    len, i, b, need_seg) {
    len = length(s)
    if (len == 0) return 0
    need_seg = 1
    for (i = 1; i <= len; i++) {
        b = j_ord(substr(s, i, 1))
        if (b == 45) {
            if (need_seg) return 0
            need_seg = 1
            continue
        }
        if ((b >= 97 && b <= 122) || (b >= 48 && b <= 57)) {
            need_seg = 0
            continue
        }
        return 0
    }
    return !need_seg
}

function is_hex_n(s, n,    len, i) {
    len = length(s)
    if (len != n) return 0
    for (i = 1; i <= len; i++) {
        if (j_hexval(substr(s, i, 1)) < 0) return 0
    }
    return 1
}

function hex_parse(s, n,    i, v, out) {
    out = 0
    for (i = 1; i <= n; i++) out = out * 16 + j_hexval(substr(s, i, 1))
    return out
}

function strip_plain_comment(value,    len, i, cp, w, prev_space, started) {
    len = length(value)
    i = 1
    prev_space = 0
    started = 0
    while (i <= len) {
        cp = u_cp_at(value, i)
        w = u_width_at(value, i)
        if (cp == 35) {
            if (!started || prev_space) return u_rstrip(substr(value, 1, i - 1))
        }
        prev_space = u_is_space(cp)
        started = 1
        i += w
    }
    return value
}

function has_colon_space(value,    len, i, cp, w, j, cp2) {
    len = length(value)
    i = 1
    while (i <= len) {
        cp = u_cp_at(value, i)
        w = u_width_at(value, i)
        if (cp == 58) {
            j = i + w
            if (j <= len) {
                cp2 = u_cp_at(value, j)
                if (u_is_space(cp2)) return 1
            }
        }
        i += w
    }
    return 0
}

function is_plain_number(v,    len, i, c, start, b) {
    len = length(v)
    i = 1
    if (i <= len) {
        c = substr(v, i, 1)
        if (c == "+" || c == "-") i++
    }
    if (i > len) return 0
    c = substr(v, i, 1)
    b = j_ord(c)
    if (c == ".") {
        i++
        start = i
        while (i <= len) {
            b = j_ord(substr(v, i, 1))
            if (b >= 48 && b <= 57) i++
            else break
        }
        if (i == start) return 0
    } else if (b >= 48 && b <= 57) {
        i++
        while (i <= len) {
            b = j_ord(substr(v, i, 1))
            if ((b >= 48 && b <= 57) || b == 95) i++
            else break
        }
        if (i <= len && substr(v, i, 1) == ".") {
            i++
            while (i <= len) {
                b = j_ord(substr(v, i, 1))
                if (b >= 48 && b <= 57) i++
                else break
            }
        }
    } else {
        return 0
    }
    if (i <= len) {
        c = substr(v, i, 1)
        if (c == "e" || c == "E") {
            i++
            if (i <= len) {
                c = substr(v, i, 1)
                if (c == "+" || c == "-") i++
            }
            start = i
            while (i <= len) {
                b = j_ord(substr(v, i, 1))
                if (b >= 48 && b <= 57) i++
                else break
            }
            if (i == start) return 0
        }
    }
    return i > len
}

function parse_quoted_scalar(raw,    quote, len, i, c, out, trailing, nxt, h, cp) {
    QS_OK = 0
    QS_VAL = ""
    quote = substr(raw, 1, 1)
    len = length(raw)
    out = ""
    if (quote == "'") {
        i = 2
        while (i <= len) {
            c = substr(raw, i, 1)
            if (c == "'") {
                if (i + 1 <= len && substr(raw, i + 1, 1) == "'") {
                    out = out "'"
                    i += 2
                    continue
                }
                trailing = u_strip(substr(raw, i + 1))
                if (trailing != "" && substr(trailing, 1, 1) != "#") return
                QS_OK = 1
                QS_VAL = out
                return
            }
            out = out c
            i++
        }
        return
    }
    i = 2
    while (i <= len) {
        c = substr(raw, i, 1)
        if (c == "\\") {
            if (i + 1 > len) return
            nxt = substr(raw, i + 1, 1)
            if (nxt == "u") {
                h = substr(raw, i + 2, 4)
                if (!is_hex_n(h, 4)) return
                cp = hex_parse(h, 4)
                out = out j_utf8(cp)
                i += 6
                continue
            }
            if (nxt == "x") {
                h = substr(raw, i + 2, 2)
                if (!is_hex_n(h, 2)) return
                cp = hex_parse(h, 2)
                out = out j_utf8(cp)
                i += 4
                continue
            }
            if (nxt == "n") { out = out "\n"; i += 2; continue }
            if (nxt == "t") { out = out "\t"; i += 2; continue }
            if (nxt == "r") { out = out "\r"; i += 2; continue }
            if (nxt == "\"") { out = out "\""; i += 2; continue }
            if (nxt == "\\") { out = out "\\"; i += 2; continue }
            if (nxt == "/") { out = out "/"; i += 2; continue }
            if (nxt == "b") { out = out "\b"; i += 2; continue }
            if (nxt == "f") { out = out "\f"; i += 2; continue }
            if (nxt == "0") { out = out sprintf("%c", 0); i += 2; continue }
            return
        }
        if (c == "\"") {
            trailing = u_strip(substr(raw, i + 1))
            if (trailing != "" && substr(trailing, 1, 1) != "#") return
            QS_OK = 1
            QS_VAL = out
            return
        }
        out = out c
        i++
    }
}

function parse_scalar(raw,    c, value, low) {
    SC_OK = 1
    SC_TYPE = "str"
    SC_VAL = ""
    raw = u_strip(raw)
    if (raw == "") return
    c = substr(raw, 1, 1)
    if (c == "'" || c == "\"") {
        parse_quoted_scalar(raw)
        if (QS_OK) {
            SC_TYPE = "str"
            SC_VAL = QS_VAL
        } else {
            SC_OK = 0
        }
        return
    }
    value = strip_plain_comment(raw)
    if (value == "") return
    c = substr(value, 1, 1)
    if (c == "[" || c == "{") {
        SC_TYPE = "list"
        SC_VAL = ""
        return
    }
    if (has_colon_space(value)) {
        SC_OK = 0
        return
    }
    value = u_strip(value)
    if (value == "~" || tolower(value) == "null") {
        SC_TYPE = "null"
        SC_VAL = ""
        return
    }
    low = tolower(value)
    if (low == "true" || low == "false") {
        SC_TYPE = "bool"
        SC_VAL = low
        return
    }
    if (is_plain_number(value)) {
        SC_TYPE = "num"
        SC_VAL = ""
        return
    }
    SC_TYPE = "str"
    SC_VAL = value
}

function parse_block_scalar(start, parent_indent, header,    style, chomp, idx, line, rn, raw, k, ci, cn, content, i, out, cnt, chunk, first) {
    BS_OK = 0
    BS_VAL = ""
    BS_NEXT = start
    style = substr(header, 1, 1)
    chomp = (length(header) >= 2 ? substr(header, 2, 1) : "")
    rn = 0
    split("", raw)
    idx = start
    while (idx <= PF_N) {
        line = PF_LINES[idx]
        if (u_strip(line) == "") {
            raw[++rn] = ""
            idx++
            continue
        }
        if (leading_indent(line) <= parent_indent) break
        raw[++rn] = line
        idx++
    }
    ci = -1
    for (k = 1; k <= rn; k++) {
        if (raw[k] != "") {
            ci = leading_indent(raw[k])
            break
        }
    }
    cn = 0
    split("", content)
    if (ci != -1) {
        for (k = 1; k <= rn; k++) {
            if (raw[k] == "") content[++cn] = ""
            else if (u_cp_len(raw[k]) >= ci) content[++cn] = u_cp_slice_from(raw[k], ci)
            else content[++cn] = u_ascii_lstrip_sp_tab(raw[k])
        }
    }
    if (chomp != "+") {
        while (cn > 0 && content[cn] == "") cn--
    }
    if (style == "|") {
        out = join_array(content, cn, "\n")
    } else {
        out = ""
        i = 1
        while (i <= cn) {
            if (content[i] == "") {
                cnt = 0
                while (i <= cn && content[i] == "") {
                    cnt++
                    i++
                }
                for (k = 1; k <= cnt; k++) out = out "\n"
                continue
            }
            chunk = ""
            first = 1
            while (i <= cn && content[i] != "") {
                if (!first) chunk = chunk " "
                chunk = chunk content[i]
                first = 0
                i++
            }
            out = out chunk
        }
    }
    if (cn > 0 && chomp != "-") out = out "\n"
    BS_OK = 1
    BS_VAL = out
    BS_NEXT = idx
}

function add_meta_entry(key, type, val) {
    MD_COUNT++
    MD_ORDER[MD_COUNT] = key
    MD_EXISTS[key] = 1
    MD_TYPE[key] = type
    MD_VAL[key] = val
}

function parse_metadata_block(start,    idx, base, line, indent, content, cp, key_part, key, rest, rest_clean, nxt, val_ok) {
    MB_OK = 0
    MB_NEXT = start
    idx = start
    base = -1
    while (idx <= PF_N) {
        line = PF_LINES[idx]
        if (is_comment_or_blank(line)) {
            idx++
            continue
        }
        indent = leading_indent(line)
        if (indent == 0) break
        if (base == -1) base = indent
        else if (indent != base) return
        content = u_strip(substr(line, indent + 1))
        if (index(content, ":") == 0) return
        cp = index(content, ":")
        key_part = substr(content, 1, cp - 1)
        rest = substr(content, cp + 1)
        key = u_strip(key_part)
        if (key == "" || (key in MD_EXISTS)) return
        rest = u_strip(rest)
        rest_clean = u_strip(strip_plain_comment(rest))
        if (is_block_header(rest_clean)) {
            parse_block_scalar(idx + 1, indent, rest_clean)
            if (!BS_OK) return
            add_meta_entry(key, "str", BS_VAL)
            idx = BS_NEXT
            continue
        }
        if (rest_clean == "") {
            nxt = idx + 1
            while (nxt <= PF_N && is_comment_or_blank(PF_LINES[nxt])) nxt++
            if (nxt <= PF_N && leading_indent(PF_LINES[nxt]) > indent) return
            add_meta_entry(key, "str", "")
            idx++
            continue
        }
        parse_scalar(rest)
        if (!SC_OK) return
        add_meta_entry(key, SC_TYPE, SC_VAL)
        idx++
    }
    MB_OK = 1
    MB_NEXT = idx
}

function add_front_field(key, type, val) {
    F_COUNT++
    F_KEYS[F_COUNT] = key
    F_EXISTS[key] = 1
    F_TYPE[key] = type
    F_VAL[key] = val
}

function parse_frontmatter_prepared(    idx, line, colon, key_part, key, rest, rest_clean, nxt) {
    split("", F_KEYS)
    split("", F_EXISTS)
    split("", F_TYPE)
    split("", F_VAL)
    F_COUNT = 0
    split("", MD_ORDER)
    split("", MD_EXISTS)
    split("", MD_TYPE)
    split("", MD_VAL)
    MD_COUNT = 0
    FP_OK = 0
    idx = 1
    while (idx <= PF_N) {
        line = PF_LINES[idx]
        if (is_comment_or_blank(line)) {
            idx++
            continue
        }
        if (leading_indent(line) > 0 || index(line, ":") == 0) return 0
        colon = index(line, ":")
        key_part = substr(line, 1, colon - 1)
        rest = substr(line, colon + 1)
        key = u_strip(key_part)
        if (key == "" || !top_key_ok(key) || (key in F_EXISTS)) return 0
        rest = u_strip(rest)
        rest_clean = u_strip(strip_plain_comment(rest))
        if (key == "metadata") {
            if (rest_clean == "") {
                parse_metadata_block(idx + 1)
                if (!MB_OK) return 0
                idx = MB_NEXT
                if (MD_COUNT > 0) add_front_field(key, "map", "")
                else add_front_field(key, "null", "")
            } else if (rest_clean == "{}") {
                add_front_field(key, "map", "")
                idx++
            } else {
                parse_scalar(rest)
                if (!SC_OK) return 0
                add_front_field(key, SC_TYPE, SC_VAL)
                idx++
            }
            continue
        }
        if (is_block_header(rest_clean)) {
            parse_block_scalar(idx + 1, 0, rest_clean)
            if (!BS_OK) return 0
            add_front_field(key, "str", BS_VAL)
            idx = BS_NEXT
            continue
        }
        if (rest_clean == "") {
            nxt = idx + 1
            while (nxt <= PF_N && is_comment_or_blank(PF_LINES[nxt])) nxt++
            if (nxt <= PF_N && leading_indent(PF_LINES[nxt]) > 0) return 0
            add_front_field(key, "str", "")
            idx++
            continue
        }
        parse_scalar(rest)
        if (!SC_OK) return 0
        add_front_field(key, SC_TYPE, SC_VAL)
        idx++
    }
    FP_OK = 1
    return 1
}

# ---------------------------------------------------------------------------
# JSON validation (Python 3.14 decoder-compatible messages)
# ---------------------------------------------------------------------------

function pj_format_error(msg, bpos,    i, b, w, cp_idx, line, last_nl) {
    cp_idx = 0
    line = 1
    last_nl = -1
    i = 1
    while (i < bpos && i <= PJ_LEN) {
        b = j_ord(substr(PJ_T, i, 1))
        if (b == 10) {
            line++
            last_nl = cp_idx
        }
        w = u_width_at(PJ_T, i)
        i += w
        cp_idx++
    }
    return msg ": line " line " column " (cp_idx - last_nl) " (char " cp_idx ")"
}

function pj_error(msg, bpos) {
    if (!PJ_FAIL) PJ_ERR = pj_format_error(msg, bpos)
    PJ_FAIL = 1
    return 0
}

function pj_ws(    c) {
    while (PJ_P <= PJ_LEN) {
        c = substr(PJ_T, PJ_P, 1)
        if (c == " " || c == "\t" || c == "\n" || c == "\r") PJ_P++
        else break
    }
}

function pj_match_number(pos,    i, c, b, j) {
    i = pos
    if (i <= PJ_LEN && substr(PJ_T, i, 1) == "-") i++
    if (i > PJ_LEN) return pos
    c = substr(PJ_T, i, 1)
    b = j_ord(c)
    if (c == "0") {
        i++
    } else if (b >= 49 && b <= 57) {
        i++
        while (i <= PJ_LEN) {
            b = j_ord(substr(PJ_T, i, 1))
            if (b >= 48 && b <= 57) i++
            else break
        }
    } else {
        return pos
    }
    if (i <= PJ_LEN && substr(PJ_T, i, 1) == ".") {
        j = i + 1
        if (j <= PJ_LEN) {
            b = j_ord(substr(PJ_T, j, 1))
            if (b >= 48 && b <= 57) {
                i = j + 1
                while (i <= PJ_LEN) {
                    b = j_ord(substr(PJ_T, i, 1))
                    if (b >= 48 && b <= 57) i++
                    else break
                }
            }
        }
    }
    if (i <= PJ_LEN) {
        c = substr(PJ_T, i, 1)
        if (c == "e" || c == "E") {
            j = i + 1
            if (j <= PJ_LEN) {
                c = substr(PJ_T, j, 1)
                if (c == "+" || c == "-") j++
            }
            if (j <= PJ_LEN) {
                b = j_ord(substr(PJ_T, j, 1))
                if (b >= 48 && b <= 57) {
                    i = j + 1
                    while (i <= PJ_LEN) {
                        b = j_ord(substr(PJ_T, i, 1))
                        if (b >= 48 && b <= 57) i++
                        else break
                    }
                }
            }
        }
    }
    return i
}

function pj_scan_string(    begin, i, c, b, nxt, h) {
    begin = PJ_P
    i = begin + 1
    while (i <= PJ_LEN) {
        c = substr(PJ_T, i, 1)
        if (c == "\"") {
            PJ_P = i + 1
            return 1
        }
        b = j_ord(c)
        if (b < 32) return pj_error("Invalid control character at", i)
        if (c == "\\") {
            if (i + 1 > PJ_LEN) return pj_error("Unterminated string starting at", begin)
            nxt = substr(PJ_T, i + 1, 1)
            if (index("\"\\/bfnrt", nxt) > 0) {
                i += 2
                continue
            }
            if (nxt == "u") {
                if (i + 5 > PJ_LEN || !is_hex_n(substr(PJ_T, i + 2, 4), 4)) {
                    return pj_error("Invalid \\uXXXX escape", i + 1)
                }
                i += 6
                continue
            }
            return pj_error("Invalid \\escape", i)
        }
        i++
    }
    return pj_error("Unterminated string starting at", begin)
}

function pj_scan_object(    i, c, comma_idx) {
    i = PJ_P + 1
    PJ_P = i
    pj_ws()
    i = PJ_P
    if (i <= PJ_LEN) {
        c = substr(PJ_T, i, 1)
        if (c == "}") {
            PJ_P = i + 1
            return 1
        }
        if (c != "\"") return pj_error("Expecting property name enclosed in double quotes", i)
    } else {
        return pj_error("Expecting property name enclosed in double quotes", i)
    }
    while (1) {
        PJ_P = i
        if (!pj_scan_string()) return 0
        i = PJ_P
        PJ_P = i
        pj_ws()
        i = PJ_P
        if (i > PJ_LEN || substr(PJ_T, i, 1) != ":") return pj_error("Expecting ':' delimiter", i)
        i++
        PJ_P = i
        pj_ws()
        if (!pj_scan_value()) return 0
        i = PJ_P
        PJ_P = i
        pj_ws()
        i = PJ_P
        if (i > PJ_LEN) return pj_error("Expecting ',' delimiter", i)
        c = substr(PJ_T, i, 1)
        if (c == "}") {
            PJ_P = i + 1
            return 1
        }
        if (c != ",") return pj_error("Expecting ',' delimiter", i)
        comma_idx = i
        i++
        PJ_P = i
        pj_ws()
        i = PJ_P
        if (i <= PJ_LEN && substr(PJ_T, i, 1) == "}") {
            return pj_error("Illegal trailing comma before end of object", comma_idx)
        }
        if (i > PJ_LEN || substr(PJ_T, i, 1) != "\"") {
            return pj_error("Expecting property name enclosed in double quotes", i)
        }
    }
}

function pj_scan_array(    i, c, comma_idx) {
    i = PJ_P + 1
    PJ_P = i
    pj_ws()
    i = PJ_P
    if (i <= PJ_LEN && substr(PJ_T, i, 1) == "]") {
        PJ_P = i + 1
        return 1
    }
    while (1) {
        PJ_P = i
        pj_ws()
        if (!pj_scan_value()) return 0
        i = PJ_P
        PJ_P = i
        pj_ws()
        i = PJ_P
        if (i > PJ_LEN) return pj_error("Expecting ',' delimiter", i)
        c = substr(PJ_T, i, 1)
        if (c == "]") {
            PJ_P = i + 1
            return 1
        }
        if (c != ",") return pj_error("Expecting ',' delimiter", i)
        comma_idx = i
        i++
        PJ_P = i
        pj_ws()
        i = PJ_P
        if (i <= PJ_LEN && substr(PJ_T, i, 1) == "]") {
            return pj_error("Illegal trailing comma before end of array", comma_idx)
        }
    }
}

function pj_scan_value(    i, end, c) {
    if (PJ_P > PJ_LEN) return pj_error("Expecting value", PJ_P)
    c = substr(PJ_T, PJ_P, 1)
    if (c == "\"") return pj_scan_string()
    if (c == "{") return pj_scan_object()
    if (c == "[") return pj_scan_array()
    end = pj_match_number(PJ_P)
    if (end > PJ_P) {
        PJ_P = end
        return 1
    }
    if (substr(PJ_T, PJ_P, 4) == "true") { PJ_P += 4; return 1 }
    if (substr(PJ_T, PJ_P, 5) == "false") { PJ_P += 5; return 1 }
    if (substr(PJ_T, PJ_P, 4) == "null") { PJ_P += 4; return 1 }
    if (substr(PJ_T, PJ_P, 3) == "NaN") { PJ_P += 3; return 1 }
    if (substr(PJ_T, PJ_P, 8) == "Infinity") { PJ_P += 8; return 1 }
    if (substr(PJ_T, PJ_P, 9) == "-Infinity") { PJ_P += 9; return 1 }
    return pj_error("Expecting value", PJ_P)
}

function py_json_check(text,    result) {
    PJ_T = text
    PJ_LEN = length(text)
    PJ_ERR = ""
    PJ_FAIL = 0
    if (substr(text, 1, 3) == BOM_UTF8) {
        pj_error("Unexpected UTF-8 BOM (decode using utf-8-sig)", 1)
        return PJ_ERR
    }
    PJ_P = 1
    pj_ws()
    if (PJ_P > PJ_LEN) {
        pj_error("Expecting value", PJ_P)
        return PJ_ERR
    }
    if (!pj_scan_value()) return PJ_ERR
    pj_ws()
    if (PJ_P <= PJ_LEN) {
        pj_error("Extra data", PJ_P)
        return PJ_ERR
    }
    return ""
}

# ---------------------------------------------------------------------------
# Markdown links
# ---------------------------------------------------------------------------

function fence_open(line,    len, j, lead, c, run) {
    FO_CHAR = ""
    FO_LEN = 0
    len = length(line)
    j = 1
    lead = 0
    while (lead < 3 && j <= len) {
        c = substr(line, j, 1)
        if (c == " " || c == "\t") {
            lead++
            j++
        } else break
    }
    if (j > len) return 0
    c = substr(line, j, 1)
    if (c != "`" && c != "~") return 0
    run = 0
    while (j <= len && substr(line, j, 1) == c) {
        run++
        j++
    }
    if (run < 3) return 0
    FO_CHAR = c
    FO_LEN = run
    return 1
}

function fence_close(line, fc, flen,    len, j, lead, c, run) {
    len = length(line)
    j = 1
    lead = 0
    while (lead < 3 && j <= len) {
        c = substr(line, j, 1)
        if (c == " " || c == "\t") {
            lead++
            j++
        } else break
    }
    if (j > len || substr(line, j, 1) != fc) return 0
    run = 0
    while (j <= len && substr(line, j, 1) == fc) {
        run++
        j++
    }
    if (run < flen) return 0
    while (j <= len) {
        c = substr(line, j, 1)
        if (c != " " && c != "\t") return 0
        j++
    }
    return 1
}

function strip_fenced_code(text,    i, fc, flen, n, out, k) {
    split_py_lines(text)
    n = SLN
    fc = ""
    flen = 0
    split("", out)
    for (k = 1; k <= n; k++) {
        if (fc == "") {
            if (fence_open(SL[k])) {
                fc = FO_CHAR
                flen = FO_LEN
                out[k] = ""
            } else {
                out[k] = SL[k]
            }
            continue
        }
        if (fence_close(SL[k], fc, flen)) {
            fc = ""
            flen = 0
        }
        out[k] = ""
    }
    return join_array(out, n, "\n")
}

function strip_inline_code(s,    len, i, run_end, run_len, cursor, cand_end, close_end, segment, chunks, cn, k, out) {
    len = length(s)
    i = 1
    cn = 0
    split("", chunks)
    while (i <= len) {
        if (substr(s, i, 1) != BT) {
            chunks[++cn] = substr(s, i, 1)
            i++
            continue
        }
        run_end = i
        while (run_end <= len && substr(s, run_end, 1) == BT) run_end++
        run_len = run_end - i
        cursor = run_end
        close_end = 0
        while (cursor <= len) {
            if (substr(s, cursor, 1) != BT) {
                cursor++
                continue
            }
            cand_end = cursor
            while (cand_end <= len && substr(s, cand_end, 1) == BT) cand_end++
            if (cand_end - cursor == run_len) {
                close_end = cand_end
                break
            }
            cursor = cand_end
        }
        if (close_end == 0) {
            chunks[++cn] = substr(s, i, run_len)
            i = run_end
            continue
        }
        segment = substr(s, i, close_end - i)
        gsub(/[^\n]/, " ", segment)
        chunks[++cn] = segment
        i = close_end
    }
    out = ""
    for (k = 1; k <= cn; k++) out = out chunks[k]
    return out
}

function skip_py_ws(text, i,    len, cp) {
    len = length(text)
    while (i <= len) {
        cp = u_cp_at(text, i)
        if (!u_is_space(cp)) break
        i += u_width_at(text, i)
    }
    return i
}

function match_link_at(text, s,    len, i, j, c, cp, w, angle_ok, target, after, j_ws, q, k, title_ok, after_title, close_rel) {
    len = length(text)
    i = s
    if (substr(text, i, 1) == "!") i++
    if (substr(text, i, 1) != "[") return 0
    i++
    close_rel = index(substr(text, i), "]")
    if (close_rel == 0) return 0
    i = i + close_rel
    if (i > len || substr(text, i, 1) != "(") return 0
    i++
    i = skip_py_ws(text, i)
    angle_ok = 0
    target = ""
    if (i <= len && substr(text, i, 1) == "<") {
        j = i + 1
        while (j <= len) {
            c = substr(text, j, 1)
            if (c == "\n") break
            if (c == ">") {
                if (j > i + 1) {
                    angle_ok = 1
                    target = substr(text, i + 1, j - i - 1)
                    after = j + 1
                }
                break
            }
            j++
        }
    }
    if (angle_ok) {
        i = after
    } else {
        j = i
        while (j <= len) {
            c = substr(text, j, 1)
            if (c == ")") break
            cp = u_cp_at(text, j)
            if (u_is_space(cp)) break
            w = u_width_at(text, j)
            j += w
        }
        if (j == i) return 0
        target = substr(text, i, j - i)
        i = j
    }
    j_ws = skip_py_ws(text, i)
    title_ok = 0
    after_title = 0
    if (j_ws > i) {
        q = substr(text, j_ws, 1)
        if (q == "\"" || q == "'") {
            k = index(substr(text, j_ws + 1), q)
            if (k > 0) {
                title_ok = 1
                after_title = j_ws + k + 1
            }
        }
    }
    if (title_ok) {
        k = skip_py_ws(text, after_title)
        if (k <= len && substr(text, k, 1) == ")") {
            LK_TARGET = target
            LK_END = k + 1
            return 1
        }
        return 0
    }
    k = skip_py_ws(text, i)
    if (k <= len && substr(text, k, 1) == ")") {
        LK_TARGET = target
        LK_END = k + 1
        return 1
    }
    return 0
}

function find_next_link(text, startpos,    len, s, c) {
    len = length(text)
    s = startpos
    while (s <= len) {
        c = substr(text, s, 1)
        if (c == "[" || (c == "!" && substr(text, s + 1, 1) == "[")) {
            if (match_link_at(text, s)) return 1
        }
        s++
    }
    return 0
}

function is_external_link(raw,    low, n) {
    n = length(raw)
    if (n >= 7 && tolower(substr(raw, 1, 7)) == "http://") return 1
    if (n >= 8 && tolower(substr(raw, 1, 8)) == "https://") return 1
    if (n >= 7 && tolower(substr(raw, 1, 7)) == "mailto:") return 1
    return 0
}

function prepare_lookups(    s, k, fi, key) {
    for (k = 1; k <= NSKILL; k++) {
        s = SK_IDX[k]
        ROOT_N[s] = 0
        split(SK_ABS[k], _rc, "/")
        for (_ri = 1; _ri <= length(_rc); _ri++) {
            if (_rc[_ri] == "") continue
            ROOT_N[s]++
            ROOT_C[s, ROOT_N[s]] = _rc[_ri]
        }
    }
    for (fi = 1; fi <= NFILE; fi++) {
        key = FI_REL[fi]
        if (WIN_MODE) key = tolower(key)
        FILE_LOOK[FI_SK[fi], key] = 1
    }
}

function resolve_candidate(skidx, mdrel, path_part,    pnorm, raw, raw_n, parts, np, k, out, outn, comp, rn, i, a, b, rel, key, drive) {
    pnorm = path_part
    if (WIN_MODE) {
        gsub(/\\/, "/", pnorm)
        if (pnorm ~ /^[A-Za-z]:/) {
            LINK_OUTSIDE = 1
            LINK_EXISTS = 0
            return
        }
    }
    raw_n = 0
    split("", raw)
    if (substr(pnorm, 1, 1) == "/") {
        # absolute path
    } else {
        for (k = 1; k <= ROOT_N[skidx]; k++) raw[++raw_n] = ROOT_C[skidx, k]
        if (index(mdrel, "/") > 0) {
            np = split(mdrel, parts, "/")
            for (k = 1; k < np; k++) {
                if (parts[k] != "") raw[++raw_n] = parts[k]
            }
        }
    }
    np = split(pnorm, parts, "/")
    for (k = 1; k <= np; k++) {
        if (parts[k] != "") raw[++raw_n] = parts[k]
    }
    outn = 0
    split("", out)
    for (k = 1; k <= raw_n; k++) {
        comp = raw[k]
        if (comp == "" || comp == ".") continue
        if (comp == "..") {
            if (outn > 0) outn--
            continue
        }
        out[++outn] = comp
    }
    rn = ROOT_N[skidx]
    if (outn < rn) {
        LINK_OUTSIDE = 1
        LINK_EXISTS = 0
        return
    }
    for (i = 1; i <= rn; i++) {
        a = out[i]
        b = ROOT_C[skidx, i]
        if (WIN_MODE) {
            a = tolower(a)
            b = tolower(b)
        }
        if (a != b) {
            LINK_OUTSIDE = 1
            LINK_EXISTS = 0
            return
        }
    }
    rel = ""
    for (i = rn + 1; i <= outn; i++) {
        if (rel == "") rel = out[i]
        else rel = rel "/" out[i]
    }
    LINK_OUTSIDE = 0
    key = rel
    if (WIN_MODE) key = tolower(key)
    LINK_EXISTS = ((skidx, key) in FILE_LOOK) ? 1 : 0
}

function validate_markdown_links(skidx, rel,    i, fi, mx, mdrel, text, cleaned, pos, raw, path_part, h, q, s1, s2, k) {
    split("", WORK)
    WORK_N = 0
    for (i = 1; i <= CUR_AN; i++) {
        fi = CUR_ALL[i]
        if (tolower(substr(base_name(FI_REL[fi]), length(base_name(FI_REL[fi])) - 2)) == ".md" && length(base_name(FI_REL[fi])) >= 3) {
            if (WIN_MODE) {
                WORK_N++
                WORK[WORK_N] = fi
            } else if (substr(base_name(FI_REL[fi]), length(base_name(FI_REL[fi])) - 2) == ".md") {
                WORK_N++
                WORK[WORK_N] = fi
            }
        }
    }
    sort_indices_by_str(WORK, WORK_N)
    for (mx = 1; mx <= WORK_N; mx++) {
        fi = WORK[mx]
        mdrel = FI_REL[fi]
        if (!read_text(FI_ABS[fi])) {
            add_err(rel "/" mdrel ": 无法读取（" RT_ERR "）")
            continue
        }
        text = RT_TEXT
        cleaned = strip_inline_code(strip_fenced_code(text))
        split("", MD_SEEN)
        pos = 1
        while (find_next_link(cleaned, pos)) {
            pos = LK_END
            raw = u_strip(LK_TARGET)
            if (raw == "" || substr(raw, 1, 1) == "#") continue
            if (is_external_link(raw)) continue
            h = index(raw, "#")
            s1 = (h > 0 ? substr(raw, 1, h - 1) : raw)
            q = index(s1, "?")
            s2 = (q > 0 ? substr(s1, 1, q - 1) : s1)
            path_part = u_strip(s2)
            if (path_part == "" || (path_part in MD_SEEN)) continue
            MD_SEEN[path_part] = 1
            resolve_candidate(skidx, mdrel, path_part)
            if (LINK_OUTSIDE) {
                add_err(rel "/" mdrel ": 引用路径超出技能目录 " path_part)
            } else if (!LINK_EXISTS) {
                add_err(rel "/" mdrel ": 引用文件不存在 " path_part)
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Frontmatter validation
# ---------------------------------------------------------------------------

function u_is_word_cp(cp) {
    if (cp < 128) {
        if ((cp >= 48 && cp <= 57) || (cp >= 65 && cp <= 90) || (cp >= 97 && cp <= 122) || cp == 95) return 1
        return 0
    }
    if (u_is_space(cp)) return 0
    if (cp >= 0x2000 && cp <= 0x206F) return 0
    if (cp >= 0x3000 && cp <= 0x303F) return 0
    if (cp >= 0xFF00 && cp <= 0xFF0F) return 0
    if (cp >= 0xFF1A && cp <= 0xFF20) return 0
    if (cp >= 0x1F000 && cp <= 0x1FAFF) return 0
    return 1
}

function trigger_prefix_ok(desc,    n, cp) {
    n = length(desc)
    if (n >= 8 && tolower(substr(desc, 1, 8)) == "use when") {
        if (n == 8) return 1
        cp = u_cp_at(desc, 9)
        if (!u_is_word_cp(cp)) return 1
    }
    if (has_utf8_prefix(desc, "适用于")) return 1
    if (has_utf8_prefix(desc, "用于")) return 1
    if (n >= 4 && tolower(substr(desc, 1, 4)) == "when") {
        if (n == 4) return 1
        cp = u_cp_at(desc, 5)
        if (!u_is_word_cp(cp)) return 1
    }
    return 0
}

function validate_front_fields(rel, dirname,    i, j, key, keys, kn, ktmp, name, desc, len, lowd, ph, s) {
    kn = 0
    split("", keys)
    for (i = 1; i <= F_COUNT; i++) {
        kn++
        keys[kn] = F_KEYS[i]
    }
    sort_strings(keys, kn)
    for (i = 1; i <= kn; i++) {
        key = keys[i]
        if (!(key in ALLOWED_F)) add_err(rel "/SKILL.md: frontmatter 包含未知字段 '" key "'")
    }
    for (i = 1; i <= 2; i++) {
        key = (i == 1 ? "license" : "allowed-tools")
        if ((key in F_EXISTS) && F_TYPE[key] != "str") add_err(rel "/SKILL.md: " key " 必须是字符串")
    }

    if (!("name" in F_EXISTS) || F_TYPE["name"] == "null" || (F_TYPE["name"] == "str" && u_strip(F_VAL["name"]) == "")) {
        add_err(rel "/SKILL.md: frontmatter 缺少 name")
    } else if (F_TYPE["name"] != "str") {
        add_err(rel "/SKILL.md: name 必须是字符串")
    } else {
        name = F_VAL["name"]
        if (u_cp_len(name) > 64 || !name_ok(name)) {
            add_err(rel "/SKILL.md: name '" name "' 不合法（需匹配 ^[a-z0-9]+(?:-[a-z0-9]+)*$ 且不超过 64 字符）")
        } else if (name != dirname) {
            add_err(rel "/SKILL.md: name '" name "' 与目录名 '" dirname "' 不一致")
        }
    }

    if (!("description" in F_EXISTS) || F_TYPE["description"] == "null" || (F_TYPE["description"] == "str" && u_strip(F_VAL["description"]) == "")) {
        add_err(rel "/SKILL.md: frontmatter 缺少 description")
    } else if (F_TYPE["description"] != "str") {
        add_err(rel "/SKILL.md: description 必须是字符串")
    } else {
        desc = F_VAL["description"]
        len = u_cp_len(desc)
        if (len > 1024) add_err(rel "/SKILL.md: description 长度 " len " > 1024 上限")
        if (len > 500) add_warn(rel "/SKILL.md: description 长度 " len " > 500，建议精简")
        if (!trigger_prefix_ok(desc)) add_warn(rel "/SKILL.md: description 建议以 'Use when' / '适用于' / '用于' / 'When' 开头")
        lowd = tolower(desc)
        for (i = 1; i <= 4; i++) {
            ph = BAN[i]
            if (index(lowd, tolower(ph)) > 0) {
                add_warn(rel "/SKILL.md: description 疑似复述流程（含 '" ph "'），应只描述触发条件")
                break
            }
        }
        if (index(desc, "<") > 0 || index(desc, ">") > 0) add_err(rel "/SKILL.md: description 不能包含 '<' 或 '>' 字符")
    }

    if ("compatibility" in F_EXISTS) {
        if (F_TYPE["compatibility"] != "str") {
            add_err(rel "/SKILL.md: compatibility 必须是字符串")
        } else if (u_cp_len(F_VAL["compatibility"]) > 500) {
            add_err(rel "/SKILL.md: compatibility 长度 " u_cp_len(F_VAL["compatibility"]) " > 500")
        }
    }

    if ("metadata" in F_EXISTS) {
        if (F_TYPE["metadata"] != "map") {
            add_err(rel "/SKILL.md: metadata 必须是嵌套键值映射")
        } else {
            for (i = 1; i <= MD_COUNT; i++) {
                key = MD_ORDER[i]
                if (u_strip(key) == "") add_err(rel "/SKILL.md: metadata 的键必须是非空字符串")
                if (MD_TYPE[key] != "str") {
                    add_warn(rel "/SKILL.md: metadata." key " 的值建议为字符串")
                }
            }
        }
    }
}

# ---------------------------------------------------------------------------
# JSON files & extras
# ---------------------------------------------------------------------------

function validate_json_files(skidx, rel,    i, fi, jn, jrel, err) {
    split("", WORK)
    WORK_N = 0
    for (i = 1; i <= CUR_AN; i++) {
        fi = CUR_ALL[i]
        jn = base_name(FI_REL[fi])
        if (length(jn) >= 5 && substr(WIN_MODE ? tolower(jn) : jn, length(jn) - 4) == ".json") {
            WORK_N++
            WORK[WORK_N] = fi
        }
    }
    sort_indices_by_str(WORK, WORK_N)
    for (i = 1; i <= WORK_N; i++) {
        fi = WORK[i]
        jrel = FI_REL[fi]
        if (!read_text(FI_ABS[fi])) {
            add_err(rel ": JSON 文件无效 " jrel ": " RT_ERR)
            continue
        }
        err = py_json_check(RT_TEXT)
        if (err != "") {
            add_err(rel ": JSON 文件无效 " jrel ": " err)
        } else {
            j_parse(RT_TEXT)
        }
    }
}

function validate_extras(rel,    i, fi, bn, suf, low) {
    split("", WORK)
    for (i = 1; i <= CUR_AN; i++) WORK[i] = CUR_ALL[i]
    sort_indices_by_path(WORK, CUR_AN)
    for (i = 1; i <= CUR_AN; i++) {
        fi = WORK[i]
        bn = base_name(FI_REL[fi])
        suf = py_suffix(bn)
        low = tolower(suf)
        if (!(low in ALLOWED_SUFFIX)) {
            add_warn(rel ": 非文本资源 " FI_REL[fi] "（确认确实需要）")
        }
    }
}

# ---------------------------------------------------------------------------
# Plugin manifests
# ---------------------------------------------------------------------------

function py_number_str(raw,    s, v) {
    if (raw == "NaN" || raw == "-987654321098765432109876543210") return "nan"
    if (raw == "Infinity" || raw == "-987654321098765432109876543211") return "inf"
    if (raw == "-Infinity" || raw == "-987654321098765432109876543212") return "-inf"
    if (index(raw, ".") == 0 && index(raw, "e") == 0 && index(raw, "E") == 0) {
        if (raw == "-0") return "0"
        return raw
    }
    v = raw + 0
    s = sprintf("%.15g", v)
    if (s !~ /[\.eE]/) s = s ".0"
    return s
}

function py_repr_string(s,    out, len, i, c, b) {
    out = "'"
    len = length(s)
    for (i = 1; i <= len; i++) {
        c = substr(s, i, 1)
        b = j_ord(c)
        if (c == "\\") out = out "\\\\"
        else if (c == "'") out = out "\\'"
        else if (c == "\n") out = out "\\n"
        else if (c == "\r") out = out "\\r"
        else if (c == "\t") out = out "\\t"
        else if (b < 32) out = out sprintf("\\x%02x", b)
        else out = out c
    }
    return out "'"
}

function json_py_repr(id,    t, out, i, n, key) {
    t = J_TYPE[id]
    if (t == "string") return py_repr_string(J_STR[id])
    if (t == "null") return "None"
    if (t == "bool") return (J_STR[id] == "true" ? "True" : "False")
    if (t == "number") return py_number_str(J_STR[id])
    n = J_LEN[id] + 0
    if (t == "array") {
        out = "["
        for (i = 1; i <= n; i++) {
            if (i > 1) out = out ", "
            out = out json_py_repr(J_CHILD[id, i])
        }
        return out "]"
    }
    if (t == "object") {
        out = "{"
        for (i = 1; i <= n; i++) {
            if (i > 1) out = out ", "
            key = J_KEY[id, i]
            out = out py_repr_string(key) ": " json_py_repr(J_MAP[id, key])
        }
        return out "}"
    }
    return "None"
}

function json_py_str(id) {
    if (J_TYPE[id] == "string") return J_STR[id]
    return json_py_repr(id)
}

function semver_ok(s,    plus, mainb, build, dash, core, pre, ids, n, k, ident, len, i, b, allnum) {
    if (s == "") return 0
    plus = index(s, "+")
    if (plus > 0) {
        mainb = substr(s, 1, plus - 1)
        build = substr(s, plus + 1)
        if (build == "") return 0
        n = split(build, ids, ".")
        for (k = 1; k <= n; k++) {
            ident = ids[k]
            if (ident == "") return 0
            len = length(ident)
            for (i = 1; i <= len; i++) {
                b = j_ord(substr(ident, i, 1))
                if (!((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45)) return 0
            }
        }
    } else {
        mainb = s
    }
    dash = index(mainb, "-")
    if (dash > 0) {
        core = substr(mainb, 1, dash - 1)
        pre = substr(mainb, dash + 1)
        if (pre == "") return 0
        n = split(pre, ids, ".")
        for (k = 1; k <= n; k++) {
            ident = ids[k]
            if (ident == "") return 0
            len = length(ident)
            allnum = 1
            for (i = 1; i <= len; i++) {
                b = j_ord(substr(ident, i, 1))
                if (!((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45)) return 0
                if (!(b >= 48 && b <= 57)) allnum = 0
            }
            if (allnum && len > 1 && substr(ident, 1, 1) == "0") return 0
        }
    } else {
        core = mainb
    }
    n = split(core, ids, ".")
    if (n != 3) return 0
    for (k = 1; k <= n; k++) {
        ident = ids[k]
        if (ident == "") return 0
        len = length(ident)
        for (i = 1; i <= len; i++) {
            b = j_ord(substr(ident, i, 1))
            if (!(b >= 48 && b <= 57)) return 0
        }
        if (len > 1 && substr(ident, 1, 1) == "0") return 0
    }
    return 1
}

# lib/json.awk rejects Python's json.loads extensions (NaN/Infinity/-Infinity)
# even though py_json_check accepts them. Rewrite those tokens outside strings
# to unique numeric sentinels so j_parse can still build the manifest tree.
function sanitize_py_json(text,    i, len, c, out, instr, esc) {
    out = ""
    len = length(text)
    instr = 0
    esc = 0
    for (i = 1; i <= len; i++) {
        c = substr(text, i, 1)
        if (instr) {
            out = out c
            if (esc) esc = 0
            else if (c == "\\") esc = 1
            else if (c == "\"") instr = 0
            continue
        }
        if (c == "\"") {
            instr = 1
            out = out c
            continue
        }
        if (substr(text, i, 9) == "-Infinity") {
            out = out "-987654321098765432109876543212"
            i += 8
            continue
        }
        if (substr(text, i, 8) == "Infinity") {
            out = out "-987654321098765432109876543211"
            i += 7
            continue
        }
        if (substr(text, i, 3) == "NaN") {
            out = out "-987654321098765432109876543210"
            i += 2
            continue
        }
        out = out c
    }
    return out
}

function validate_one_plugin(path,    root, nameid, verid, name, ver, child) {
    if (!read_text(path)) {
        add_err(".claude-plugin/plugin.json: JSON 无效: " RT_ERR)
        return
    }
    _pj = py_json_check(RT_TEXT)
    if (_pj != "") {
        add_err(".claude-plugin/plugin.json: JSON 无效: " _pj)
        return
    }
    root = j_parse(sanitize_py_json(RT_TEXT))
    if (J_ERR != "" || root == 0 || J_TYPE[root] != "object") {
        add_err(".claude-plugin/plugin.json: 顶层必须是对象")
        return
    }
    nameid = j_obj_get(root, "name")
    verid = j_obj_get(root, "version")
    if (nameid == 0 || J_TYPE[nameid] != "string" || u_strip(J_STR[nameid]) == "") {
        add_err(".claude-plugin/plugin.json: 缺少非空 name")
    } else {
        PLUGIN_NAME = J_STR[nameid]
        PLUGIN_NAME_SET = 1
    }
    if (verid == 0 || J_TYPE[verid] != "string" || !semver_ok(J_STR[verid])) {
        add_err(".claude-plugin/plugin.json: version 必须是 semver")
    } else {
        PLUGIN_VERSION = J_STR[verid]
        PLUGIN_VERSION_SET = 1
    }
}

function validate_marketplace(path,    root, plugins, n, i, eid, nid, mcount, matches, vid, ev) {
    if (!read_text(path)) {
        add_err(".claude-plugin/marketplace.json: JSON 无效: " RT_ERR)
        return
    }
    _pj = py_json_check(RT_TEXT)
    if (_pj != "") {
        add_err(".claude-plugin/marketplace.json: JSON 无效: " _pj)
        return
    }
    root = j_parse(sanitize_py_json(RT_TEXT))
    if (J_ERR != "" || root == 0 || J_TYPE[root] != "object") {
        add_err(".claude-plugin/marketplace.json: 顶层必须是对象")
        return
    }
    plugins = j_obj_get(root, "plugins")
    if (plugins == 0 || J_TYPE[plugins] != "array") {
        add_err(".claude-plugin/marketplace.json: plugins 必须是数组")
        return
    }
    if (PLUGIN_NAME_SET) {
        mcount = 0
        split("", matches)
        n = J_LEN[plugins] + 0
        for (i = 1; i <= n; i++) {
            eid = J_CHILD[plugins, i]
            if (J_TYPE[eid] != "object") continue
            nid = j_obj_get(eid, "name")
            if (nid != 0 && J_TYPE[nid] == "string" && J_STR[nid] == PLUGIN_NAME) {
                matches[++mcount] = eid
            }
        }
        if (mcount == 0) {
            add_err(".claude-plugin/marketplace.json: plugins 列表缺少 '" PLUGIN_NAME "'")
        } else if (PLUGIN_VERSION_SET) {
            for (i = 1; i <= mcount; i++) {
                eid = matches[i]
                vid = j_obj_get(eid, "version")
                if (vid == 0 || J_TYPE[vid] == "null") continue
                ev = json_py_str(vid)
                if (ev != PLUGIN_VERSION) {
                    add_warn(".claude-plugin/marketplace.json: '" PLUGIN_NAME "' 的 version '" ev "' 与 plugin.json 的 '" PLUGIN_VERSION "' 不一致")
                    break
                }
            }
        }
    }
}

function validate_plugin_manifests() {
    PLUGIN_NAME = ""
    PLUGIN_NAME_SET = 0
    PLUGIN_VERSION = ""
    PLUGIN_VERSION_SET = 0
    if (PLUGIN_PATH != "") validate_one_plugin(PLUGIN_PATH)
    if (MARKET_PATH != "") validate_marketplace(MARKET_PATH)
}

# ---------------------------------------------------------------------------
# Tree validation
# ---------------------------------------------------------------------------

function validate_skills_tree(    i, j, order, tmp, k, skidx, name, rel, mdpath) {
    # Sort skill records by directory name (Windows component casefold, POSIX bytes)
    for (i = 1; i <= NSKILL; i++) order[i] = i
    for (i = 2; i <= NSKILL; i++) {
        tmp = order[i]
        j = i - 1
        while (j >= 1 && path_cmp(SK_NAME[order[j]], SK_NAME[tmp]) > 0) {
            order[j + 1] = order[j]
            j--
        }
        order[j + 1] = tmp
    }
    if (NSKILL == 0) add_err("skills/ 下没有任何技能目录")

    for (k = 1; k <= NSKILL; k++) {
        skidx = SK_IDX[order[k]]
        name = SK_NAME[order[k]]
        rel = "skills/" name
        mdpath = SK_MD[skidx]
        if (mdpath == "") {
            add_err(rel ": 缺少 SKILL.md")
            continue
        }
        if (u_cp_len(name) > 64 || !name_ok(name)) {
            add_err(rel ": 目录名必须匹配 ^[a-z0-9]+(?:-[a-z0-9]+)*$ 且不超过 64 字符")
        }
        if (!read_text(mdpath)) {
            add_err(rel "/SKILL.md: 无法读取（" RT_ERR "）")
            continue
        }
        split_frontmatter_prepare(RT_TEXT)
        if (!SF_OK || !parse_frontmatter_prepared()) {
            add_err(rel "/SKILL.md: 缺少合法的 YAML frontmatter")
            continue
        }
        validate_front_fields(rel, name)
        if (SF_BODY_LINES > 500) {
            add_warn(rel "/SKILL.md: 正文 " SF_BODY_LINES " 行超过 500 行，建议把重参考拆到 references/")
        }
        CUR_AN = 0
        split("", CUR_ALL)
        for (i = 1; i <= NFILE; i++) {
            if (FI_SK[i] == skidx) {
                CUR_AN++
                CUR_ALL[CUR_AN] = i
            }
        }
        validate_markdown_links(skidx, rel)
        validate_json_files(skidx, rel)
        validate_extras(rel)
    }
}
