# POSIX awk port of render_card.py (no Python/Perl/Node dependency).
# Run with: LC_ALL=C awk -f lib/json.awk -f render_card.awk
# The shell entry supplies paths/flags via environment variables.

BEGIN {
    RC_MODE = ENVIRON["RC_MODE"]
    if (RC_MODE == "summary") {
        rc_main_summary()
        exit RC_EXIT
    }
    rc_main_render()
    exit RC_EXIT
}

function rc_init_constants(   i, k, kk) {
    split("project_name deploy_time deploy_info scope allow_private_in_group system_url completed questions", RC_TMP, " ")
    for (i = 1; i <= 9; i++) ALLOWED_PAYLOAD[RC_TMP[i]] = 1
    split("title record_id record_url", RC_TMP, " ")
    for (i = 1; i <= 3; i++) ALLOWED_COMPLETED[RC_TMP[i]] = 1
    split("text source message_id source_name", RC_TMP, " ")
    for (i = 1; i <= 4; i++) ALLOWED_QUESTION[RC_TMP[i]] = 1

    MD_MAP["&"] = "&#38;"
    MD_MAP["<"] = "&#60;"
    MD_MAP[">"] = "&#62;"
    MD_MAP["*"] = "&#42;"
    MD_MAP["~"] = "&#126;"
    MD_MAP["["] = "&#91;"
    MD_MAP["]"] = "&#93;"
    MD_MAP["("] = "&#40;"
    MD_MAP[")"] = "&#41;"
    MD_MAP["#"] = "&#35;"
    MD_MAP[":"] = "&#58;"
    MD_MAP["_"] = "&#95;"
    MD_MAP["`"] = "&#96;"

    FEISHU_SUFFIX[1] = "feishu.cn"
    FEISHU_SUFFIX[2] = "larksuite.com"
    FEISHU_SUFFIX[3] = "larkoffice.com"

    VALUE_KEY_LIST[1] = "project_name"
    VALUE_KEY_LIST[2] = "deploy_time"
    VALUE_KEY_LIST[3] = "deploy_info"
    VALUE_KEY_LIST[4] = "completed_count"
    VALUE_KEY_LIST[5] = "question_count"
    VALUE_KEY_LIST[6] = "completed_items"
    VALUE_KEY_LIST[7] = "questions_items"
    VALUE_KEY_LIST[8] = "system_link"
    VALUE_KEY_LIST[9] = "summary_content"

    RECORD_CHARS_RE = "^[A-Za-z0-9._~:/?&=+%-]+$"
    RECORD_PATH_RE = "^/base/[A-Za-z0-9_-]+$"
    SYS_CHARS_RE = "^[A-Za-z0-9._~:/?#@!$&*+,;=%-]+$"
    SENSITIVE_QUERY_RE = "(^|[?&])(access_token|token|password|passwd|secret|signature)="

    RC_ERR = ""
    RC_EXIT = 0
    RC_COUNT = 0
    RC_ULEN = 1
    RC_UCP = 0
    RC_NL = "\n"
}

function rc_error(msg) {
    if (RC_ERR == "") RC_ERR = msg
}

function rc_fatal(msg) {
    printf "render_card: %s\n", msg > "/dev/stderr"
    exit 2
}

function rc_decode_utf8_at(s, i,   n, b1, b2, b3, b4, cp) {
    n = length(s)
    b1 = j_ord(substr(s, i, 1))
    if (b1 < 128) { RC_UCP = b1; RC_ULEN = 1; return }
    if (b1 >= 194 && b1 <= 223) {
        if (i + 1 <= n) {
            b2 = j_ord(substr(s, i + 1, 1))
            if (b2 >= 128 && b2 <= 191) {
                RC_UCP = (b1 - 192) * 64 + (b2 - 128)
                RC_ULEN = 2
                return
            }
        }
    } else if (b1 >= 224 && b1 <= 239) {
        if (i + 2 <= n) {
            b2 = j_ord(substr(s, i + 1, 1))
            b3 = j_ord(substr(s, i + 2, 1))
            if (b2 >= 128 && b2 <= 191 && b3 >= 128 && b3 <= 191) {
                cp = (b1 - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
                if (cp >= 2048) { RC_UCP = cp; RC_ULEN = 3; return }
            }
        }
    } else if (b1 >= 240 && b1 <= 244) {
        if (i + 3 <= n) {
            b2 = j_ord(substr(s, i + 1, 1))
            b3 = j_ord(substr(s, i + 2, 1))
            b4 = j_ord(substr(s, i + 3, 1))
            if (b2 >= 128 && b2 <= 191 && b3 >= 128 && b3 <= 191 && b4 >= 128 && b4 <= 191) {
                cp = (b1 - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128)
                if (cp >= 65536 && cp <= 1114111) { RC_UCP = cp; RC_ULEN = 4; return }
            }
        }
    }
    RC_UCP = 65533
    RC_ULEN = 1
}

function rc_is_py_ws(cp) {
    if (cp == 32) return 1
    if (cp >= 9 && cp <= 13) return 1
    if (cp >= 28 && cp <= 32) return 1
    if (cp == 133 || cp == 160 || cp == 5760) return 1
    if (cp >= 8192 && cp <= 8202) return 1
    if (cp == 8232 || cp == 8233 || cp == 8239 || cp == 8287 || cp == 12288) return 1
    return 0
}

function rc_is_word_cp(cp) {
    if (cp == 95) return 1
    if (cp >= 48 && cp <= 57) return 1
    if (cp >= 65 && cp <= 90) return 1
    if (cp >= 97 && cp <= 122) return 1
    if (cp >= 128) return 1
    return 0
}

function rc_codepoint_len(s,   n, i, cnt) {
    n = length(s)
    i = 1
    cnt = 0
    while (i <= n) {
        rc_decode_utf8_at(s, i)
        i += RC_ULEN
        cnt++
    }
    return cnt
}

function rc_prefix_cp(s, count,   n, i, taken, endpos) {
    if (count <= 0) return ""
    n = length(s)
    i = 1
    taken = 0
    endpos = 0
    while (i <= n && taken < count) {
        rc_decode_utf8_at(s, i)
        i += RC_ULEN
        taken++
        endpos = i - 1
    }
    return substr(s, 1, endpos)
}

function rc_rstrip(s,   n, i, last) {
    n = length(s)
    i = 1
    last = 0
    while (i <= n) {
        rc_decode_utf8_at(s, i)
        if (!rc_is_py_ws(RC_UCP)) last = i + RC_ULEN - 1
        i += RC_ULEN
    }
    return substr(s, 1, last)
}

function rc_strip(s,   n, i, first, last) {
    n = length(s)
    i = 1
    first = 0
    last = 0
    while (i <= n) {
        rc_decode_utf8_at(s, i)
        if (!rc_is_py_ws(RC_UCP)) {
            if (first == 0) first = i
            last = i + RC_ULEN - 1
        }
        i += RC_ULEN
    }
    if (first == 0) return ""
    return substr(s, first, last - first + 1)
}

function rc_collapse(s,   n, i, out, have, sep) {
    n = length(s)
    i = 1
    out = ""
    have = 0
    sep = 0
    while (i <= n) {
        rc_decode_utf8_at(s, i)
        if (rc_is_py_ws(RC_UCP)) {
            if (have) sep = 1
            i += RC_ULEN
            continue
        }
        if (sep) {
            out = out " "
            sep = 0
        }
        out = out substr(s, i, RC_ULEN)
        have = 1
        i += RC_ULEN
    }
    return out
}

function rc_at_mention_neutralize(s,   n, i, out, ch, j, c1, c2, k) {
    n = length(s)
    i = 1
    out = ""
    while (i <= n) {
        ch = substr(s, i, 1)
        if (ch != "<") {
            out = out ch
            i++
            continue
        }
        j = i + 1
        if (j <= n && substr(s, j, 1) == "/") j++
        if (j < n) {
            c1 = tolower(substr(s, j, 1))
            c2 = tolower(substr(s, j + 1, 1))
            if (c1 == "a" && c2 == "t") {
                k = j + 2
                if (k > n) {
                    out = out "< "
                    i++
                    continue
                }
                rc_decode_utf8_at(s, k)
                if (rc_is_word_cp(RC_UCP)) {
                    out = out ch
                    i++
                    continue
                }
                out = out "< "
                i++
                continue
            }
        }
        out = out ch
        i++
    }
    return out
}

function rc_sanitize(s,   n, i, b, out, ch) {
    n = length(s)
    i = 1
    out = ""
    while (i <= n) {
        ch = substr(s, i, 1)
        b = j_ord(ch)
        if (b == 13) {
            if (i < n && j_ord(substr(s, i + 1, 1)) == 10) i += 2
            else i++
            out = out "\n"
            continue
        }
        if (b == 10) {
            out = out "\n"
            i++
            continue
        }
        if (b <= 8 || b == 11 || b == 12 || (b >= 14 && b <= 31) || b == 127) {
            i++
            continue
        }
        out = out ch
        i++
    }
    out = rc_collapse(out)
    return rc_at_mention_neutralize(out)
}

function rc_truncate(s, limit,   len, prefix) {
    len = rc_codepoint_len(s)
    if (len <= limit) return s
    prefix = rc_prefix_cp(s, limit - 1)
    prefix = rc_rstrip(prefix)
    return prefix "…"
}

function rc_markdown_escape(s,   n, i, ch, out) {
    n = length(s)
    out = ""
    for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        if (ch in MD_MAP) out = out MD_MAP[ch]
        else out = out ch
    }
    return out
}

function rc_py_str_repr(s,   quote, out, n, i, ch, b) {
    quote = "'"
    if (index(s, "'") > 0 && index(s, "\"") == 0) quote = "\""
    out = quote
    n = length(s)
    for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        b = j_ord(ch)
        if (ch == "\\") out = out "\\\\"
        else if (ch == quote) out = out "\\" quote
        else if (b == 9) out = out "\\t"
        else if (b == 10) out = out "\\n"
        else if (b == 13) out = out "\\r"
        else if (b < 32 || b == 127) out = out sprintf("\\x%02x", b)
        else out = out ch
    }
    return out quote
}

function rc_py_repr_node(id,   t, out, i, n, child) {
    if (id == 0) return "None"
    t = J_TYPE[id]
    if (t == "string") return rc_py_str_repr(J_STR[id])
    if (t == "bool") {
        if (J_STR[id] == "true") return "True"
        return "False"
    }
    if (t == "null") return "None"
    if (t == "number") return J_STR[id]
    if (t == "array") {
        out = "["
        n = J_LEN[id] + 0
        for (i = 1; i <= n; i++) {
            if (i > 1) out = out ", "
            child = J_CHILD[id, i]
            out = out rc_py_repr_node(child)
        }
        return out "]"
    }
    if (t == "object") {
        out = "{"
        n = J_LEN[id] + 0
        for (i = 1; i <= n; i++) {
            if (i > 1) out = out ", "
            out = out rc_py_str_repr(J_KEY[id, i]) ": " rc_py_repr_node(J_MAP[id, J_KEY[id, i]])
        }
        return out "}"
    }
    return "None"
}

function rc_require_string_node(node, name, maxlen, allowempty,   raw, cleaned, len) {
    if (node == 0 || J_TYPE[node] != "string") {
        rc_error(name " 必须是字符串")
        return ""
    }
    raw = J_STR[node]
    cleaned = rc_sanitize(raw)
    if (cleaned == "") {
        if (allowempty) return ""
        rc_error(name " 不能为空")
        return ""
    }
    if (maxlen > 0) {
        len = rc_codepoint_len(cleaned)
        if (len > maxlen) {
            rc_error(name " 超过 " maxlen " 字符上限")
            return ""
        }
    }
    return cleaned
}

# ---------- URL validation ----------

function rc_is_feishu_host(host,   lowered, i, suffix, slen, hlen) {
    lowered = tolower(host)
    hlen = length(lowered)
    for (i = 1; i <= 3; i++) {
        suffix = FEISHU_SUFFIX[i]
        slen = length(suffix)
        if (lowered == suffix) return 1
        if (hlen > slen && substr(lowered, hlen - slen, 1) == "." && substr(lowered, hlen - slen + 1) == suffix) return 1
    }
    return 0
}

function rc_url_parse(url,   n, i, ch, pos, ch0, cand, rest, rem, cut, h, q, before, netloc) {
    n = length(url)
    pos = 0
    ch0 = ""
    for (i = 1; i <= n; i++) {
        ch = substr(url, i, 1)
        if (ch == ":" || ch == "/" || ch == "?" || ch == "#") {
            pos = i
            ch0 = ch
            break
        }
    }
    U_SCHEME = ""
    rest = url
    if (pos > 1 && ch0 == ":") {
        cand = substr(url, 1, pos - 1)
        if (cand ~ /^[A-Za-z][A-Za-z0-9+.-]*$/) {
            U_SCHEME = tolower(cand)
            rest = substr(url, pos + 1)
        }
    }
    netloc = ""
    rem = rest
    if (substr(rem, 1, 2) == "//") {
        rem = substr(rem, 3)
        cut = 0
        for (i = 1; i <= length(rem); i++) {
            ch = substr(rem, i, 1)
            if (ch == "/" || ch == "?" || ch == "#") { cut = i; break }
        }
        if (cut > 0) {
            netloc = substr(rem, 1, cut - 1)
            rem = substr(rem, cut)
        } else {
            netloc = rem
            rem = ""
        }
    }
    U_NETLOC = netloc
    h = index(rem, "#")
    if (h > 0) {
        U_FRAG = substr(rem, h + 1)
        before = substr(rem, 1, h - 1)
    } else {
        U_FRAG = ""
        before = rem
    }
    q = index(before, "?")
    if (q > 0) {
        U_QUERY = substr(before, q + 1)
        U_PATH = substr(before, 1, q - 1)
    } else {
        U_QUERY = ""
        U_PATH = before
    }
}

function rc_decoded_equals(raw, target,   n, i, k, tn, ch, b, h1, h2, d1, d2, step) {
    n = length(raw)
    tn = length(target)
    k = 1
    i = 1
    while (i <= n) {
        ch = substr(raw, i, 1)
        step = 1
        if (ch == "+") {
            b = 32
        } else if (ch == "%" && i + 2 <= n) {
            d1 = j_hexval(substr(raw, i + 1, 1))
            d2 = j_hexval(substr(raw, i + 2, 1))
            if (d1 >= 0 && d2 >= 0) {
                b = d1 * 16 + d2
                step = 3
            } else {
                b = j_ord(ch)
            }
        } else {
            b = j_ord(ch)
        }
        if (k > tn) return 0
        if (b != j_ord(substr(target, k, 1))) return 0
        k++
        i += step
    }
    return (k == tn + 1)
}

function rc_record_query_ok(query,   np, i, seg, eq, name, val, t, r, v) {
    if (query == "") return 0
    t = 0
    r = 0
    v = 0
    np = split(query, Q_PARTS, "&")
    for (i = 1; i <= np; i++) {
        seg = Q_PARTS[i]
        eq = index(seg, "=")
        if (eq > 0) {
            name = substr(seg, 1, eq - 1)
            val = substr(seg, eq + 1)
        } else {
            name = seg
            val = ""
        }
        if (val == "") continue
        if (rc_decoded_equals(name, "table")) t++
        else if (rc_decoded_equals(name, "record")) r++
        else if (rc_decoded_equals(name, "view")) v++
    }
    return (t == 1 && r == 1 && v <= 1)
}

function rc_validate_record_url(s, where,   url) {
    url = rc_strip(s)
    if (url == "") return ""
    if (rc_codepoint_len(url) > 500) {
        rc_error(where " 超过 500 字符上限")
        return ""
    }
    if (url !~ RECORD_CHARS_RE) {
        rc_error(where " 含有不允许的字符，必须是规范的飞书记录链接")
        return ""
    }
    rc_url_parse(url)
    if (U_SCHEME != "https" || U_NETLOC == "" || index(U_NETLOC, ":") > 0 || !rc_is_feishu_host(U_NETLOC)) {
        rc_error(where " 必须是 https://<飞书域名>/base/... 的链接")
        return ""
    }
    if (U_PATH !~ RECORD_PATH_RE || U_FRAG != "") {
        rc_error(where " 必须是飞书 Base 记录链接")
        return ""
    }
    if (!rc_record_query_ok(U_QUERY)) {
        rc_error(where " 必须包含唯一的 table 与 record 参数")
        return ""
    }
    return url
}

function rc_validate_system_url(s, where,   url, hostpart, cp, low) {
    url = rc_strip(s)
    if (url == "") return ""
    if (rc_codepoint_len(url) > 500) {
        rc_error(where " 超过 500 字符上限")
        return ""
    }
    if (url !~ SYS_CHARS_RE) {
        rc_error(where " 含有不允许的字符，必须是规范的 http(s) 链接")
        return ""
    }
    rc_url_parse(url)
    hostpart = U_NETLOC
    cp = index(U_NETLOC, ":")
    if (cp > 0) hostpart = substr(U_NETLOC, 1, cp - 1)
    if ((U_SCHEME != "http" && U_SCHEME != "https") || U_NETLOC == "" || index(U_NETLOC, "@") > 0 || hostpart == "") {
        rc_error(where " 必须是 http:// 或 https:// 开头的系统访问地址，且不能包含账号密码")
        return ""
    }
    low = tolower(U_QUERY)
    if (low ~ SENSITIVE_QUERY_RE) {
        rc_error(where " 不能包含令牌、密码或签名参数")
        return ""
    }
    return url
}

# ---------- Secret detection (POSIX awk ERE without \b) ----------

function rc_ascii_word_byte(ch,   b) {
    b = j_ord(ch)
    if (b == 95) return 1
    if (b >= 48 && b <= 57) return 1
    if (b >= 65 && b <= 90) return 1
    if (b >= 97 && b <= 122) return 1
    return 0
}

function rc_prev_is_word(s, pos,   idx, b, n) {
    if (pos <= 1) return 0
    n = length(s)
    idx = pos - 1
    while (idx > 1) {
        b = j_ord(substr(s, idx, 1))
        if (b >= 128 && b <= 191) idx--
        else break
    }
    rc_decode_utf8_at(s, idx)
    return rc_is_word_cp(RC_UCP)
}

function rc_next_is_word(s, pos,   n) {
    n = length(s)
    if (pos > n) return 0
    rc_decode_utf8_at(s, pos)
    return rc_is_word_cp(RC_UCP)
}

function rc_run_len(s, start, classid,   n, i, b, L, ok) {
    n = length(s)
    i = start
    L = 0
    while (i <= n) {
        b = j_ord(substr(s, i, 1))
        ok = 0
        if ((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)) ok = 1
        else if (b == 95 && (classid == 1 || classid == 3)) ok = 1
        else if (b == 45 && (classid == 1 || classid == 4)) ok = 1
        if (!ok) break
        L++
        i++
    }
    return L
}

function rc_boundary_possible(s, start, L, mink,   k, ch, last_w, next_w, posnext, n) {
    n = length(s)
    for (k = mink; k <= L; k++) {
        ch = substr(s, start + k - 1, 1)
        last_w = rc_ascii_word_byte(ch)
        posnext = start + k
        if (k < L) next_w = rc_ascii_word_byte(substr(s, posnext, 1))
        else next_w = rc_next_is_word(s, posnext)
        if (last_w != next_w) return 1
    }
    return 0
}

function rc_has_private(text) {
    return (text ~ /-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----/)
}

function rc_has_api(text,   n, pos, L) {
    n = length(text)
    for (pos = 1; pos + 2 <= n; pos++) {
        if ((substr(text, pos, 3) == "sk-" || substr(text, pos, 3) == "rk-") && !rc_prev_is_word(text, pos)) {
            L = rc_run_len(text, pos + 3, 1)
            if (L >= 16 && rc_boundary_possible(text, pos + 3, L, 16)) return 1
        }
    }
    return 0
}

function rc_has_github(text,   n, pos, p4, L) {
    n = length(text)
    for (pos = 1; pos <= n; pos++) {
        if (rc_prev_is_word(text, pos)) continue
        p4 = substr(text, pos, 4)
        if ((p4 == "ghp_" || p4 == "gho_" || p4 == "ghu_" || p4 == "ghs_" || p4 == "ghr_")) {
            L = rc_run_len(text, pos + 4, 2)
            if (L >= 20 && rc_boundary_possible(text, pos + 4, L, 20)) return 1
        } else if (substr(text, pos, 11) == "github_pat_") {
            L = rc_run_len(text, pos + 11, 3)
            if (L >= 20 && rc_boundary_possible(text, pos + 11, L, 20)) return 1
        }
    }
    return 0
}

function rc_has_slack(text,   n, pos, p5, L) {
    n = length(text)
    for (pos = 1; pos <= n; pos++) {
        if (rc_prev_is_word(text, pos)) continue
        p5 = substr(text, pos, 5)
        if (p5 == "xoxa-" || p5 == "xoxb-" || p5 == "xoxp-" || p5 == "xoxr-" || p5 == "xoxs-") {
            L = rc_run_len(text, pos + 5, 4)
            if (L >= 10 && rc_boundary_possible(text, pos + 5, L, 10)) return 1
        }
    }
    return 0
}

function rc_has_akia(text,   n, pos, j, b, ok) {
    n = length(text)
    for (pos = 1; pos + 19 <= n; pos++) {
        if (substr(text, pos, 4) != "AKIA") continue
        if (rc_prev_is_word(text, pos)) continue
        ok = 1
        for (j = 0; j < 16; j++) {
            b = j_ord(substr(text, pos + 4 + j, 1))
            if (!((b >= 48 && b <= 57) || (b >= 65 && b <= 90))) { ok = 0; break }
        }
        if (ok && rc_boundary_possible(text, pos + 4, 16, 16)) return 1
    }
    return 0
}

function rc_has_jwt(text,   n, pos, s1, s2, s3, L1, L2, L3) {
    n = length(text)
    for (pos = 1; pos + 2 <= n; pos++) {
        if (substr(text, pos, 3) != "eyJ") continue
        if (rc_prev_is_word(text, pos)) continue
        s1 = pos + 3
        L1 = rc_run_len(text, s1, 1)
        if (L1 < 10 || substr(text, s1 + L1, 1) != ".") continue
        s2 = s1 + L1 + 1
        L2 = rc_run_len(text, s2, 1)
        if (L2 < 10 || substr(text, s2 + L2, 1) != ".") continue
        s3 = s2 + L2 + 1
        L3 = rc_run_len(text, s3, 1)
        if (L3 >= 10 && rc_boundary_possible(text, s3, L3, 10)) return 1
    }
    return 0
}

function rc_has_feishu(text,   n, pos, p2, L) {
    n = length(text)
    for (pos = 1; pos + 1 <= n; pos++) {
        if (rc_prev_is_word(text, pos)) continue
        p2 = substr(text, pos, 2)
        if (p2 == "t-" || p2 == "u-") {
            L = rc_run_len(text, pos + 2, 2)
            if (L >= 20 && rc_boundary_possible(text, pos + 2, L, 20)) return 1
        }
    }
    return 0
}

function rc_find_secret(text) {
    if (rc_has_private(text)) return "私钥"
    if (rc_has_api(text)) return "API 密钥"
    if (rc_has_github(text)) return "GitHub 令牌"
    if (rc_has_slack(text)) return "Slack 令牌"
    if (rc_has_akia(text)) return "云访问密钥"
    if (rc_has_jwt(text)) return "JWT"
    if (rc_has_feishu(text)) return "飞书令牌"
    return ""
}

function rc_check_secret(text,   found) {
    found = rc_find_secret(text)
    if (found != "") {
        rc_error("检测到疑似敏感凭据（" found "），已拒绝渲染；请移除敏感内容。")
        return 0
    }
    return 1
}

# ---------- Sorting / set helpers ----------

function rc_count_set(set,   k, n) {
    n = 0
    for (k in set) n++
    return n
}

function rc_sorted_join(set, sep,   k, n, i, j, t, out) {
    for (k in SORT_KEYS) delete SORT_KEYS[k]
    n = 0
    for (k in set) {
        n++
        SORT_KEYS[n] = k
    }
    for (i = 2; i <= n; i++) {
        t = SORT_KEYS[i]
        j = i - 1
        while (j >= 1 && SORT_KEYS[j] > t) {
            SORT_KEYS[j + 1] = SORT_KEYS[j]
            j--
        }
        SORT_KEYS[j + 1] = t
    }
    out = ""
    for (i = 1; i <= n; i++) {
        if (i > 1) out = out sep
        out = out SORT_KEYS[i]
    }
    return out
}

function rc_collect_extras(obj, allowed, outSet,   i, n, objkey) {
    for (objkey in outSet) delete outSet[objkey]
    n = J_LEN[obj] + 0
    for (i = 1; i <= n; i++) {
        objkey = J_KEY[obj, i]
        if (!(objkey in allowed)) outSet[objkey] = 1
    }
}

# ---------- Payload validation ----------

function rc_validate_payload(root,   node, where, i, item, tf, rf, uf, sf, mf, nf, src) {
    if (root == 0 || J_TYPE[root] != "object") {
        rc_error("payload 必须是 JSON 对象")
        return 0
    }
    rc_collect_extras(root, ALLOWED_PAYLOAD, EXTRAS)
    if (rc_count_set(EXTRAS) > 0) {
        rc_error("payload 包含未知字段: " rc_sorted_join(EXTRAS, ", "))
        return 0
    }

    node = j_obj_get(root, "project_name")
    RC_PROJECT = rc_require_string_node(node, "project_name", 80, 0)
    if (RC_ERR != "") return 0

    node = j_obj_get(root, "deploy_time")
    RC_TIME = rc_require_string_node(node, "deploy_time", 40, 0)
    if (RC_ERR != "") return 0

    node = j_obj_get(root, "deploy_info")
    if (node == 0) {
        RC_INFO = ""
    } else {
        RC_INFO = rc_require_string_node(node, "deploy_info", 0, 1)
        if (RC_ERR != "") return 0
    }
    if (rc_codepoint_len(RC_INFO) > 160) RC_INFO = rc_truncate(RC_INFO, 160)
    if (RC_INFO == "") RC_INFO = "未提供"

    node = j_obj_get(root, "system_url")
    if (node != 0 && J_TYPE[node] != "null") {
        if (J_TYPE[node] != "string") {
            rc_error("system_url 必须是字符串")
            return 0
        }
        RC_SYSURL = rc_validate_system_url(J_STR[node], "system_url")
        if (RC_ERR != "") return 0
    } else {
        RC_SYSURL = ""
    }

    node = j_obj_get(root, "scope")
    if (node == 0 || J_TYPE[node] != "string" || (J_STR[node] != "user" && J_STR[node] != "group")) {
        rc_error("scope 必须是 'user' 或 'group'")
        return 0
    }
    RC_SCOPE = J_STR[node]

    node = j_obj_get(root, "allow_private_in_group")
    if (node == 0) {
        RC_ALLOW_PRIVATE = 0
    } else {
        if (J_TYPE[node] != "bool") {
            rc_error("allow_private_in_group 必须是布尔值")
            return 0
        }
        RC_ALLOW_PRIVATE = (J_STR[node] == "true") ? 1 : 0
    }

    node = j_obj_get(root, "completed")
    NC = 0
    if (node != 0) {
        if (J_TYPE[node] != "array") {
            rc_error("completed 必须是数组")
            return 0
        }
        NC = J_LEN[node] + 0
        for (i = 1; i <= NC; i++) {
            item = J_CHILD[node, i]
            where = "completed[" i "]"
            if (J_TYPE[item] != "object") {
                rc_error(where " 必须是对象")
                return 0
            }
            rc_collect_extras(item, ALLOWED_COMPLETED, EXTRAS)
            if (rc_count_set(EXTRAS) > 0) {
                rc_error(where " 包含未知字段: " rc_sorted_join(EXTRAS, ", "))
                return 0
            }
            tf = j_obj_get(item, "title")
            V_C_TITLE[i] = rc_require_string_node(tf, where ".title", 0, 0)
            if (RC_ERR != "") return 0
            rf = j_obj_get(item, "record_id")
            if (rf != 0) {
                V_C_RECID[i] = rc_require_string_node(rf, where ".record_id", 0, 0)
                if (RC_ERR != "") return 0
            } else {
                V_C_RECID[i] = ""
            }
            uf = j_obj_get(item, "record_url")
            if (uf != 0 && J_TYPE[uf] != "null") {
                if (J_TYPE[uf] != "string") {
                    rc_error(where ".record_url 必须是字符串")
                    return 0
                }
                V_C_RECURL[i] = rc_validate_record_url(J_STR[uf], where ".record_url")
                if (RC_ERR != "") return 0
            } else {
                V_C_RECURL[i] = ""
            }
        }
    }

    node = j_obj_get(root, "questions")
    NQ = 0
    if (node != 0) {
        if (J_TYPE[node] != "array") {
            rc_error("questions 必须是数组")
            return 0
        }
        NQ = J_LEN[node] + 0
        for (i = 1; i <= NQ; i++) {
            item = J_CHILD[node, i]
            where = "questions[" i "]"
            if (J_TYPE[item] != "object") {
                rc_error(where " 必须是对象")
                return 0
            }
            rc_collect_extras(item, ALLOWED_QUESTION, EXTRAS)
            if (rc_count_set(EXTRAS) > 0) {
                rc_error(where " 包含未知字段: " rc_sorted_join(EXTRAS, ", "))
                return 0
            }
            tf = j_obj_get(item, "text")
            V_Q_TEXT[i] = rc_require_string_node(tf, where ".text", 0, 0)
            if (RC_ERR != "") return 0
            sf = j_obj_get(item, "source")
            src = ""
            if (sf != 0 && J_TYPE[sf] == "string") src = J_STR[sf]
            if (src != "group" && src != "private") {
                rc_error(where ".source 必须是 'group' 或 'private'")
                return 0
            }
            V_Q_SOURCE[i] = src
            mf = j_obj_get(item, "message_id")
            if (mf != 0) {
                V_Q_MSGID[i] = rc_require_string_node(mf, where ".message_id", 0, 0)
                if (RC_ERR != "") return 0
            } else {
                V_Q_MSGID[i] = ""
            }
            nf = j_obj_get(item, "source_name")
            if (nf != 0 && J_TYPE[nf] != "null") {
                V_Q_SRCNAME[i] = rc_require_string_node(nf, where ".source_name", 0, 1)
                if (RC_ERR != "") return 0
                if (rc_codepoint_len(V_Q_SRCNAME[i]) > 40) V_Q_SRCNAME[i] = rc_truncate(V_Q_SRCNAME[i], 40)
            } else {
                V_Q_SRCNAME[i] = ""
            }
        }
    }

    if (NC == 0 && NQ == 0) {
        rc_error("没有可通知的已完成需求或已处理问题，不渲染空卡片。")
        return 0
    }

    if (RC_SCOPE == "group" && !RC_ALLOW_PRIVATE) {
        for (i = 1; i <= NQ; i++) {
            if (V_Q_SOURCE[i] == "private") {
                rc_error("群聊卡片默认不能包含私聊来源的问题；请先从群聊卡片移除，仅在用户明确确认共享后才设置 allow_private_in_group=true。")
                return 0
            }
        }
    }

    if (!rc_check_secret(RC_PROJECT)) return 0
    if (!rc_check_secret(RC_TIME)) return 0
    if (!rc_check_secret(RC_INFO)) return 0
    if (RC_SYSURL != "" && !rc_check_secret(RC_SYSURL)) return 0
    for (i = 1; i <= NC; i++) {
        if (!rc_check_secret(V_C_TITLE[i])) return 0
    }
    for (i = 1; i <= NQ; i++) {
        if (!rc_check_secret(V_Q_TEXT[i])) return 0
    }
    for (i = 1; i <= NQ; i++) {
        if (V_Q_SRCNAME[i] != "" && !rc_check_secret(V_Q_SRCNAME[i])) return 0
    }
    for (i = 1; i <= NC; i++) {
        if (V_C_RECID[i] != "" && !rc_check_secret(V_C_RECID[i])) return 0
        if (V_C_RECURL[i] != "" && !rc_check_secret(V_C_RECURL[i])) return 0
    }
    for (i = 1; i <= NQ; i++) {
        if (V_Q_MSGID[i] != "" && !rc_check_secret(V_Q_MSGID[i])) return 0
    }
    return 1
}

# ---------- Formatting / template filling ----------

function rc_format_items(   i, take, item, title, url, label, line, lines, tag, srcname, text, ctext, qtext) {
    ctext = ""
    take = (NC < 10) ? NC : 10
    for (i = 1; i <= take; i++) {
        title = rc_markdown_escape(rc_truncate(V_C_TITLE[i], 100))
        url = V_C_RECURL[i]
        if (url != "") label = "[" title "](" url ")"
        else label = title
        line = i ". " label
        if (ctext == "") ctext = line
        else ctext = ctext "\n" line
    }
    if (NC > 10) {
        line = "另有 " (NC - 10) " 项未展示"
        if (ctext == "") ctext = line
        else ctext = ctext "\n" line
    }
    RC_COMPLETED_TEXT = ctext

    qtext = ""
    take = (NQ < 10) ? NQ : 10
    for (i = 1; i <= take; i++) {
        if (V_Q_SOURCE[i] == "group") tag = "群聊"
        else tag = "私聊"
        if (V_Q_SRCNAME[i] != "") tag = tag "·" V_Q_SRCNAME[i]
        text = rc_truncate(V_Q_TEXT[i], 100)
        line = i ". [" tag "] " text
        if (qtext == "") qtext = line
        else qtext = qtext "\n" line
    }
    if (NQ > 10) {
        line = "另有 " (NQ - 10) " 项未展示"
        if (qtext == "") qtext = line
        else qtext = qtext "\n" line
    }
    RC_QUESTIONS_TEXT = qtext
}

function rc_is_value_key(key,   i) {
    for (i = 1; i <= 9; i++) {
        if (key == VALUE_KEY_LIST[i]) return 1
    }
    return 0
}

function rc_value_for(key) {
    if (key == "project_name") return RC_PROJECT
    if (key == "deploy_time") return RC_TIME
    if (key == "deploy_info") return RC_INFO
    if (key == "completed_count") return "" NC
    if (key == "question_count") return "" NQ
    if (key == "completed_items") return RC_COMPLETED_TEXT
    if (key == "questions_items") return RC_QUESTIONS_TEXT
    if (key == "system_link") return RC_SYS_LINK
    if (key == "summary_content") return RC_SUMMARY_CONTENT
    return ""
}

function rc_is_lower_alnum_us(ch,   b) {
    b = j_ord(ch)
    if (b >= 97 && b <= 122) return 1
    if (b >= 48 && b <= 57) return 1
    if (b == 95) return 1
    return 0
}

function rc_scan_placeholders(s, set,   n, i, j, ch, key, klen) {
    n = length(s)
    i = 1
    while (i <= n - 3) {
        if (substr(s, i, 2) == "{{") {
            j = i + 2
            key = ""
            klen = 0
            while (j <= n) {
                ch = substr(s, j, 1)
                if (!rc_is_lower_alnum_us(ch)) break
                key = key ch
                klen++
                j++
            }
            if (klen > 0 && substr(s, j, 2) == "}}") {
                set[key] = 1
                i = j + 2
                continue
            }
        }
        i++
    }
}

function rc_scan_template(node, set,   t, i, n, key, child) {
    if (node == 0) return
    t = J_TYPE[node]
    if (t == "string") {
        rc_scan_placeholders(J_STR[node], set)
        return
    }
    if (t == "array") {
        n = J_LEN[node] + 0
        for (i = 1; i <= n; i++) rc_scan_template(J_CHILD[node, i], set)
        return
    }
    if (t == "object") {
        n = J_LEN[node] + 0
        for (i = 1; i <= n; i++) {
            key = J_KEY[node, i]
            rc_scan_placeholders(key, set)
            child = J_MAP[node, key]
            rc_scan_template(child, set)
        }
    }
}

function rc_fill_string(s, seen,   n, i, j, out, key, klen, ch, last) {
    n = length(s)
    i = 1
    out = ""
    while (i <= n) {
        if (substr(s, i, 2) == "{{") {
            j = i + 2
            key = ""
            klen = 0
            while (j <= n) {
                ch = substr(s, j, 1)
                if (!rc_is_lower_alnum_us(ch)) break
                key = key ch
                klen++
                j++
            }
            if (klen > 0 && substr(s, j, 2) == "}}") {
                if (!rc_is_value_key(key)) {
                    rc_error("模板包含未知占位符: " key)
                    return ""
                }
                seen[key] = 1
                out = out rc_value_for(key)
                i = j + 2
                continue
            }
        }
        out = out substr(s, i, 1)
        i++
    }
    return out
}

function rc_fill_node(id, seen,   t, nid, i, n, key, child, c2, out) {
    t = J_TYPE[id]
    if (t == "object") {
        nid = j_new("object", "")
        n = J_LEN[id] + 0
        for (i = 1; i <= n; i++) {
            key = J_KEY[id, i]
            child = J_MAP[id, key]
            c2 = rc_fill_node(child, seen)
            if (RC_ERR != "") return 0
            j_obj_set(nid, key, c2)
        }
        return nid
    }
    if (t == "array") {
        nid = j_new("array", "")
        n = J_LEN[id] + 0
        for (i = 1; i <= n; i++) {
            child = J_CHILD[id, i]
            c2 = rc_fill_node(child, seen)
            if (RC_ERR != "") return 0
            j_arr_add(nid, c2)
        }
        return nid
    }
    if (t == "string") {
        out = rc_fill_string(J_STR[id], seen)
        if (RC_ERR != "") return 0
        return j_new("string", out)
    }
    return j_new(t, J_STR[id])
}

function rc_hidden_id(eid,   set) {
    return (eid in HIDDEN_IDS)
}

function rc_hide_empty_sections(card, hasCompleted, hasQuestions, hasSystemUrl,   body, els, i, n, el, eidNode, eid, stats, cols, newArr, hiddenAny, newEls, keep, j) {
    body = j_obj_get(card, "body")
    if (body == 0 || J_TYPE[body] != "object") {
        rc_error("卡片 body.elements 无效")
        return 0
    }
    els = j_obj_get(body, "elements")
    if (els == 0 || J_TYPE[els] != "array") {
        rc_error("卡片 body.elements 无效")
        return 0
    }
    n = J_LEN[els] + 0
    stats = 0
    for (i = 1; i <= n; i++) {
        el = J_CHILD[els, i]
        if (el != 0 && J_TYPE[el] == "object") {
            eidNode = j_obj_get(el, "element_id")
            if (eidNode != 0 && J_TYPE[eidNode] == "string" && J_STR[eidNode] == "stats_block") {
                stats = el
                break
            }
        }
    }
    if (stats != 0) {
        cols = j_obj_get(stats, "columns")
        if (cols != 0 && J_TYPE[cols] == "array" && (J_LEN[cols] + 0) == 2) {
            if (!hasCompleted) {
                newArr = j_new("array", "")
                j_arr_add(newArr, J_CHILD[cols, 2])
                j_obj_set(stats, "columns", newArr)
            } else if (!hasQuestions) {
                newArr = j_new("array", "")
                j_arr_add(newArr, J_CHILD[cols, 1])
                j_obj_set(stats, "columns", newArr)
            }
        }
    }
    for (eid in HIDDEN_IDS) delete HIDDEN_IDS[eid]
    hiddenAny = 0
    if (!hasCompleted) {
        HIDDEN_IDS["completed_title"] = 1
        HIDDEN_IDS["completed_items"] = 1
        hiddenAny = 1
    }
    if (!hasQuestions) {
        HIDDEN_IDS["questions_title"] = 1
        HIDDEN_IDS["questions_items"] = 1
        hiddenAny = 1
    }
    if (!hasSystemUrl) {
        HIDDEN_IDS["system_link"] = 1
        hiddenAny = 1
    }
    if (hiddenAny) {
        newEls = j_new("array", "")
        for (i = 1; i <= n; i++) {
            el = J_CHILD[els, i]
            keep = 1
            if (el != 0 && J_TYPE[el] == "object") {
                eidNode = j_obj_get(el, "element_id")
                if (eidNode != 0 && J_TYPE[eidNode] == "string" && (J_STR[eidNode] in HIDDEN_IDS)) keep = 0
            }
            if (keep) j_arr_add(newEls, el)
        }
        j_obj_set(body, "elements", newEls)
    }
    return 1
}

# ---------- Card validation ----------

function rc_valid_element_id(s,   n, i, b) {
    n = length(s)
    if (n < 1 || n > 20) return 0
    b = j_ord(substr(s, 1, 1))
    if (!((b >= 65 && b <= 90) || (b >= 97 && b <= 122))) return 0
    for (i = 2; i <= n; i++) {
        b = j_ord(substr(s, i, 1))
        if ((b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 95) continue
        return 0
    }
    return 1
}

function rc_walk_components(node, seen,   n, i, el, f, eid, child) {
    if (node == 0 || J_TYPE[node] != "array") return 1
    n = J_LEN[node] + 0
    for (i = 1; i <= n; i++) {
        el = J_CHILD[node, i]
        if (el == 0 || J_TYPE[el] != "object") continue
        RC_COUNT++
        f = j_obj_get(el, "element_id")
        if (f != 0 && J_TYPE[f] != "null") {
            if (J_TYPE[f] != "string") {
                rc_error("非法 element_id: " rc_py_repr_node(f))
                return 0
            }
            eid = J_STR[f]
            if (!rc_valid_element_id(eid)) {
                rc_error("非法 element_id: " rc_py_repr_node(f))
                return 0
            }
            if (eid in seen) {
                rc_error("element_id 重复: " eid)
                return 0
            }
            seen[eid] = 1
        }
        child = j_obj_get(el, "elements")
        if (child != 0 && !rc_walk_components(child, seen)) return 0
        child = j_obj_get(el, "columns")
        if (child != 0 && !rc_walk_components(child, seen)) return 0
    }
    return 1
}

function rc_check_braces(node,   t, n, i, child, s, key) {
    if (node == 0) return 1
    t = J_TYPE[node]
    if (t == "string") {
        s = J_STR[node]
        if (index(s, "{{") > 0 || index(s, "}}") > 0) {
            rc_error("卡片仍包含双花括号，可能存在未替换占位符或非法动态内容")
            return 0
        }
        return 1
    }
    if (t == "array") {
        n = J_LEN[node] + 0
        for (i = 1; i <= n; i++) {
            if (!rc_check_braces(J_CHILD[node, i])) return 0
        }
        return 1
    }
    if (t == "object") {
        n = J_LEN[node] + 0
        for (i = 1; i <= n; i++) {
            key = J_KEY[node, i]
            if (!rc_check_braces(J_MAP[node, key])) return 0
        }
    }
    return 1
}

function rc_contains_lark_md(node,   t, n, i, f, key) {
    if (node == 0) return 0
    t = J_TYPE[node]
    if (t == "object") {
        f = j_obj_get(node, "tag")
        if (f != 0 && J_TYPE[f] == "string" && J_STR[f] == "lark_md") return 1
        n = J_LEN[node] + 0
        for (i = 1; i <= n; i++) {
            key = J_KEY[node, i]
            if (rc_contains_lark_md(J_MAP[node, key])) return 1
        }
        return 0
    }
    if (t == "array") {
        n = J_LEN[node] + 0
        for (i = 1; i <= n; i++) {
            if (rc_contains_lark_md(J_CHILD[node, i])) return 1
        }
    }
    return 0
}

function rc_validate_card(card,   schema, header, body, title, content, els, seen, i, compact, bytes, s) {
    if (card == 0 || J_TYPE[card] != "object") {
        rc_error("卡片必须是 JSON 对象")
        return 0
    }
    schema = j_obj_get(card, "schema")
    if (schema == 0 || J_TYPE[schema] != "string" || J_STR[schema] != "2.0") {
        rc_error("卡片 schema 必须是字符串 '2.0'")
        return 0
    }
    header = j_obj_get(card, "header")
    if (header == 0 || J_TYPE[header] != "object") {
        rc_error("卡片缺少 header")
        return 0
    }
    body = j_obj_get(card, "body")
    if (body == 0 || J_TYPE[body] != "object") {
        rc_error("卡片缺少 body")
        return 0
    }
    title = j_obj_get(header, "title")
    if (title == 0 || J_TYPE[title] != "object") {
        rc_error("卡片缺少 header.title.content")
        return 0
    }
    content = j_obj_get(title, "content")
    if (content == 0 || J_TYPE[content] != "string") {
        rc_error("卡片缺少 header.title.content")
        return 0
    }
    if (rc_strip(J_STR[content]) == "") {
        rc_error("卡片标题不能为空")
        return 0
    }
    els = j_obj_get(body, "elements")
    if (els == 0 || J_TYPE[els] != "array" || (J_LEN[els] + 0) == 0) {
        rc_error("卡片 body.elements 不能为空")
        return 0
    }
    for (s in SEEN_IDS) delete SEEN_IDS[s]
    RC_COUNT = 0
    if (!rc_walk_components(els, SEEN_IDS)) return 0
    if (RC_COUNT > 200) {
        rc_error("卡片元素数 " RC_COUNT " 超过上限 200")
        return 0
    }
    if (!rc_check_braces(card)) return 0
    if (rc_contains_lark_md(card)) {
        rc_error("卡片不得使用 lark_md 标签；动态文本只能放入 plain_text 或固定 completed_items / system_link markdown 组件")
        return 0
    }
    compact = j_dump(card, "compact", 0)
    bytes = length(compact)
    if (bytes > 30720) {
        rc_error("卡片大小 " bytes " 字节超过上限 30720")
        return 0
    }
    RC_COMPACT = compact
    RC_ELEMENTS = RC_COUNT
    RC_BYTES = bytes
    return 1
}

# ---------- Render pipeline ----------

function rc_summary_content(projectName, ccount, qcount,   detail) {
    if (ccount > 0) {
        detail = "本次完成 " ccount " 项需求"
        if (qcount > 0) detail = detail "、处理 " qcount " 个问题"
    } else {
        detail = "本次处理 " qcount " 个问题"
    }
    return "部署完成通知：" projectName " " detail
}

function rc_render_validated(template,   card, templateKeys, unknown, missing, seen, i, k, hasCompleted, hasQuestions, hasSystemUrl, summary, key) {
    if (template == 0 || J_TYPE[template] != "object") {
        rc_error("模板必须是 JSON 对象")
        return 0
    }
    rc_format_items()
    RC_SYS_LINK = ""
    if (RC_SYSURL != "") RC_SYS_LINK = "系统访问地址：[打开系统](" RC_SYSURL ")"
    RC_SUMMARY_CONTENT = rc_summary_content(RC_PROJECT, NC, NQ)

    for (k in TEMPLATE_KEYS) delete TEMPLATE_KEYS[k]
    rc_scan_template(template, TEMPLATE_KEYS)
    for (k in UNKNOWN_KEYS) delete UNKNOWN_KEYS[k]
    for (k in TEMPLATE_KEYS) {
        if (!rc_is_value_key(k)) UNKNOWN_KEYS[k] = 1
    }
    if (rc_count_set(UNKNOWN_KEYS) > 0) {
        rc_error("模板包含未知占位符: " rc_sorted_join(UNKNOWN_KEYS, ", "))
        return 0
    }
    for (k in MISSING_KEYS) delete MISSING_KEYS[k]
    for (i = 1; i <= 9; i++) {
        if (!(VALUE_KEY_LIST[i] in TEMPLATE_KEYS)) MISSING_KEYS[VALUE_KEY_LIST[i]] = 1
    }
    if (rc_count_set(MISSING_KEYS) > 0) {
        rc_error("模板缺少占位符: " rc_sorted_join(MISSING_KEYS, ", "))
        return 0
    }
    for (k in SEEN_FILL) delete SEEN_FILL[k]
    card = rc_fill_node(template, SEEN_FILL)
    if (RC_ERR != "") return 0
    for (i = 1; i <= 9; i++) {
        if (!(VALUE_KEY_LIST[i] in SEEN_FILL)) {
            rc_error("模板占位符未被完整替换")
            return 0
        }
    }
    hasCompleted = (NC > 0) ? 1 : 0
    hasQuestions = (NQ > 0) ? 1 : 0
    hasSystemUrl = (RC_SYSURL != "") ? 1 : 0
    if (!rc_hide_empty_sections(card, hasCompleted, hasQuestions, hasSystemUrl)) return 0
    if (!rc_validate_card(card)) return 0
    RC_CARD = card
    RC_HAS_OUTPUT = (ENVIRON["RC_OUTPUT_PATH"] != "") ? 1 : 0
    return 1
}

# ---------- IO / path helpers ----------

function rc_json_ws_only(raw,   n, i, ch) {
    n = length(raw)
    for (i = 1; i <= n; i++) {
        ch = substr(raw, i, 1)
        if (ch != " " && ch != "\t" && ch != "\r" && ch != "\n") return 0
    }
    return 1
}

function rc_json_error(raw, err) {
    if (length(raw) == 0 || rc_json_ws_only(raw)) {
        return "Expecting value: line 1 column 1 (char 0)"
    }
    if (err == "") return "JSON 解析失败"
    return err
}

function rc_read_file(path,   line, out, rc) {
    out = ""
    READ_ERR = 0
    rc = 1
    while (1) {
        rc = (getline line < path)
        if (rc > 0) out = out line "\n"
        else break
    }
    if (rc < 0) READ_ERR = 1
    close(path)
    return out
}

function rc_read_stdin(   line, out) {
    out = ""
    while ((getline line) > 0) out = out line "\n"
    return out
}

function rc_strip_bom(s) {
    if (length(s) >= 3 && j_ord(substr(s, 1, 1)) == 239 && j_ord(substr(s, 2, 1)) == 187 && j_ord(substr(s, 3, 1)) == 191) {
        return substr(s, 4)
    }
    return s
}

function rc_normalize_path_posix(path,   root, rest, n, i, start, slash, comp, out, have) {
    if (path == "") return "."
    root = ""
    if (substr(path, 1, 2) == "//" && substr(path, 1, 3) != "///") {
        root = "//"
        rest = substr(path, 3)
    } else if (substr(path, 1, 1) == "/") {
        root = "/"
        rest = substr(path, 2)
    } else {
        rest = path
    }
    n = length(rest)
    start = 1
    out = ""
    have = 0
    while (start <= n + 1) {
        slash = 0
        for (i = start; i <= n; i++) {
            if (substr(rest, i, 1) == "/") { slash = i; break }
        }
        if (slash > 0) {
            comp = substr(rest, start, slash - start)
            start = slash + 1
        } else {
            comp = substr(rest, start)
            start = n + 2
        }
        if (comp == "" || comp == ".") continue
        if (have) out = out "/" comp
        else { out = comp; have = 1 }
    }
    if (root != "") {
        if (!have) return root
        return root out
    }
    if (!have) return "."
    return out
}

function rc_normalize_path_windows(path,   p, n, i, ch, rest, root, comps, ncomp, slash, start, comp, out, has, drive, rooted, joined) {
    n = length(path)
    p = ""
    for (i = 1; i <= n; i++) {
        ch = substr(path, i, 1)
        if (ch == "/") p = p "\\"
        else p = p ch
    }
    if (p == "") return "."
    n = length(p)
    root = ""
    rest = p
    if (substr(p, 1, 2) == "\\\\") {
        root = "\\\\"
        rest = substr(p, 3)
    } else if (length(p) >= 2 && substr(p, 2, 1) == ":" && (substr(p, 1, 1) ~ /^[A-Za-z]$/)) {
        drive = substr(p, 1, 2)
        rest = substr(p, 3)
    }
    rooted = 0
    if (root == "" && substr(rest, 1, 1) == "\\") {
        rooted = 1
        rest = substr(rest, 2)
    }
    ncomp = 0
    n = length(rest)
    start = 1
    while (start <= n + 1) {
        slash = 0
        for (i = start; i <= n; i++) {
            if (substr(rest, i, 1) == "\\") { slash = i; break }
        }
        if (slash > 0) {
            comp = substr(rest, start, slash - start)
            start = slash + 1
        } else {
            comp = substr(rest, start)
            start = n + 2
        }
        if (comp == "" || comp == ".") continue
        ncomp++
        comps[ncomp] = comp
    }
    joined = ""
    for (i = 1; i <= ncomp; i++) {
        if (i > 1) joined = joined "\\"
        joined = joined comps[i]
    }
    if (root == "\\\\") {
        if (joined == "") return "\\\\"
        return "\\\\" joined
    }
    if (drive != "") {
        if (rooted) {
            if (joined == "") return drive "\\"
            return drive "\\" joined
        }
        return drive joined
    }
    if (rooted) {
        if (joined == "") return "\\"
        return "\\" joined
    }
    if (joined == "") return "."
    return joined
}

function rc_normalize_path(path, platform) {
    if (platform == "windows") return rc_normalize_path_windows(path)
    return rc_normalize_path_posix(path)
}

function rc_os_error_text(kind, pathRaw,   platform, disp, prefix) {
    platform = ENVIRON["RC_PLATFORM"]
    if (kind == "missing") prefix = "[Errno 2] No such file or directory: "
    else if (kind == "dir") {
        if (platform == "windows") prefix = "[Errno 13] Permission denied: "
        else prefix = "[Errno 21] Is a directory: "
    } else if (kind == "perm") prefix = "[Errno 13] Permission denied: "
    else prefix = "[Errno 2] No such file or directory: "
    disp = rc_normalize_path(pathRaw, platform)
    return prefix rc_py_str_repr(disp)
}

function rc_write_file(path, text) {
    printf "%s", text > path
    close(path)
    return 1
}

# ---------- Main entry ----------

function rc_main_render(   inputErr, templateErr, inputStdin, raw, payload, template, tplRaw, tplErr, tmp) {
    rc_init_constants()
    inputErr = ENVIRON["RC_INPUT_ERR"]
    templateErr = ENVIRON["RC_TEMPLATE_ERR"]
    inputStdin = ENVIRON["RC_INPUT_STDIN"]
    RC_INPUT_PATH = ENVIRON["RC_INPUT_PATH"]
    RC_TEMPLATE_PATH = ENVIRON["RC_TEMPLATE_PATH"]

    if (inputErr != "") {
        rc_fatal("无法读取输入: " rc_os_error_text(inputErr, RC_INPUT_PATH))
    }

    raw = rc_read_stdin()
    if (inputStdin == "1") {
        if (length(raw) >= 3 && j_ord(substr(raw, 1, 1)) == 239 && j_ord(substr(raw, 2, 1)) == 187 && j_ord(substr(raw, 3, 1)) == 191) {
            rc_fatal("无法读取输入: Unexpected UTF-8 BOM (decode using utf-8-sig): line 1 column 1 (char 0)")
        }
    } else {
        raw = rc_strip_bom(raw)
    }
    payload = j_parse(raw)
    if (J_ERR != "" || payload == 0) {
        rc_fatal("无法读取输入: " rc_json_error(raw, J_ERR))
    }

    if (templateErr != "") {
        rc_fatal("无法读取输入: " rc_os_error_text(templateErr, RC_TEMPLATE_PATH))
    }
    tplRaw = rc_read_file(RC_TEMPLATE_PATH)
    if (READ_ERR) {
        rc_fatal("无法读取输入: " rc_os_error_text("missing", RC_TEMPLATE_PATH))
    }
    tplRaw = rc_strip_bom(tplRaw)
    template = j_parse(tplRaw)
    if (J_ERR != "" || template == 0) {
        rc_fatal("无法读取输入: " rc_json_error(tplRaw, J_ERR))
    }
    if (J_TYPE[template] != "object") {
        rc_fatal("模板必须是 JSON 对象")
    }

    # Re-parse payload (node store is single-arena), validate and copy to globals.
    payload = j_parse(raw)
    if (J_ERR != "" || payload == 0) {
        rc_fatal("无法读取输入: " rc_json_error(raw, J_ERR))
    }
    if (!rc_validate_payload(payload)) {
        rc_fatal(RC_ERR)
    }

    # Re-parse template for filling/validation nodes.
    template = j_parse(tplRaw)
    if (J_ERR != "" || template == 0) {
        rc_fatal("无法读取输入: " rc_json_error(tplRaw, J_ERR))
    }
    if (!rc_render_validated(template)) {
        rc_fatal(RC_ERR)
    }

    # Write compact card (for hashing) and pretty card with trailing newline.
    rc_write_file(ENVIRON["RC_COMPACT"], RC_COMPACT)
    tmp = j_dump(RC_CARD, "pretty", 0)
    rc_write_file(ENVIRON["RC_PRETTY"], tmp "\n")

    # Write summary base JSON with empty content_hash placeholder when output requested.
    if (ENVIRON["RC_OUTPUT_PATH"] != "") {
        rc_build_summary_base()
        rc_write_file(ENVIRON["RC_SUMMARY"], RC_SUMMARY_JSON)
    }
    RC_EXIT = 0
}

function rc_build_summary_base(   root) {
    root = j_new("object", "")
    j_obj_set(root, "ok", j_new("bool", "true"))
    j_obj_set(root, "project_name", j_new("string", RC_PROJECT))
    j_obj_set(root, "scope", j_new("string", RC_SCOPE))
    j_obj_set(root, "completed_count", j_new("number", "" NC))
    j_obj_set(root, "question_count", j_new("number", "" NQ))
    j_obj_set(root, "elements", j_new("number", "" RC_ELEMENTS))
    j_obj_set(root, "bytes", j_new("number", "" RC_BYTES))
    j_obj_set(root, "content_hash", j_new("string", ""))
    RC_SUMMARY_JSON = j_dump(root, "spaced", 0)
}

function rc_main_summary(   raw, root, hash, outputPath, disp, key, i, n) {
    rc_init_constants()
    RC_INPUT_PATH = ""
    RC_TEMPLATE_PATH = ""
    raw = rc_read_file(ENVIRON["RC_SUMMARY"])
    if (READ_ERR) rc_fatal("无法生成摘要")
    root = j_parse(raw)
    if (J_ERR != "" || root == 0) rc_fatal("无法生成摘要")
    hash = ENVIRON["RC_HASH"]
    j_obj_set(root, "content_hash", j_new("string", hash))
    outputPath = ENVIRON["RC_OUTPUT_PATH"]
    if (outputPath != "") {
        disp = rc_normalize_path(outputPath, ENVIRON["RC_PLATFORM"])
        j_obj_set(root, "output", j_new("string", disp))
    }
    printf "%s\n", j_dump(root, "spaced", 0)
    RC_EXIT = 0
}
