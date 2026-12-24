# Pure POSIX awk implementation of yang-system-architecture skill_feedback.py.
# Run with LC_ALL=C and the shared lib/json.awk parser/serializer.

# --------------------------------------------------------------------------
# static/context initialization
# --------------------------------------------------------------------------
function init_static(   k) {
    CN_STOP_N = 6
    CN_STOP[1] = "，"
    CN_STOP[2] = "。"
    CN_STOP[3] = "；"
    CN_STOP[4] = "："
    CN_STOP[5] = "！"
    CN_STOP[6] = "？"
    ASCII_STOP = "\r\n\"'`<>|*,;()[]{}"
    GENERIC_NAMES["src"] = 1
    GENERIC_NAMES["app"] = 1
    GENERIC_NAMES["repo"] = 1
    GENERIC_NAMES["project"] = 1
    GENERIC_NAMES["workspace"] = 1
    GENERIC_NAMES["skills"] = 1
    GENERIC_NAMES["tests"] = 1
    SENTINEL_CTRL = sprintf("%c", 31)
    PROFILE_KEYS[1] = "backend"
    PROFILE_KEYS[2] = "db"
    PROFILE_KEYS[3] = "frontend"
    PROFILE_KEYS[4] = "package_manager"
    PROFILE_KEYS[5] = "legacy"
    PROFILE_KEYS_N = 5
    SORTED_PROFILE_KEYS[1] = "backend"
    SORTED_PROFILE_KEYS[2] = "db"
    SORTED_PROFILE_KEYS[3] = "frontend"
    SORTED_PROFILE_KEYS[4] = "legacy"
    SORTED_PROFILE_KEYS[5] = "package_manager"
    UTF8_CONT = ""
    for (i = 128; i <= 191; i++) UTF8_CONT = UTF8_CONT sprintf("%c", i)
}

function init_context() {
    CWD_X = ENVIRON["YANG_CWD_ENV"]
    SAME_REPO = (ENVIRON["YANG_SAME_AS_REPO"] == "1")
    GH_AVAILABLE = (ENVIRON["YANG_GH_AVAILABLE"] == "1")
    NOW_TS = ENVIRON["YANG_NOW"]
    WORKDIR = ENVIRON["YANG_WORKDIR"]
    CORE_SH = ENVIRON["YANG_CORE_SH"]
    FEEDBACK_DIR = ENVIRON["YANG_FEEDBACK_DIR"]
    CONFIG_PATH = ENVIRON["YANG_CONFIG_PATH"]
    RECORDS_PATH = ENVIRON["YANG_RECORDS_PATH"]
    LOCK_PATH = ENVIRON["YANG_LOCK_PATH"]
    PLUGIN_JSON = ENVIRON["YANG_PLUGIN_JSON"]
    RECORDS_EXISTS = (ENVIRON["YANG_RECORDS_EXISTS"] == "1")
    YANG_REPORT_JSON = ENVIRON["YANG_REPORT_JSON"]
    YANG_HAS_EXPECTED = ENVIRON["YANG_HAS_EXPECTED"]
    YANG_HAS_ACTUAL = ENVIRON["YANG_HAS_ACTUAL"]
    YANG_HAS_MODE = ENVIRON["YANG_HAS_MODE"]
    YANG_EVIDENCE_COUNT = ENVIRON["YANG_EVIDENCE_COUNT"]
    YANG_PROFILE_COUNT = ENVIRON["YANG_PROFILE_COUNT"]
}

# --------------------------------------------------------------------------
# basic file/text helpers
# --------------------------------------------------------------------------
function slurp_file(path,   old, rc) {
    SLURP = ""
    SLURP_OK = 0
    if (path == "") return 0
    old = RS
    RS = "\037"
    rc = (getline SLURP < path)
    if (rc > 0) {
        SLURP_OK = 1
    } else if (rc == 0) {
        SLURP = ""
        SLURP_OK = 1
    } else {
        SLURP = ""
        SLURP_OK = 0
    }
    close(path)
    RS = old
    return SLURP_OK
}

function write_text(path, text) {
    printf "%s", text > path
    close(path)
}

function is_ws_byte(c) {
    return (c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\f" || c == "\013")
}

function collapse_ws(s,   len, i, c, out, in_tok) {
    len = length(s)
    out = ""
    in_tok = 0
    for (i = 1; i <= len; i++) {
        c = substr(s, i, 1)
        if (is_ws_byte(c)) {
            in_tok = 0
        } else {
            if (in_tok) out = out c
            else {
                if (out != "") out = out " "
                out = out c
                in_tok = 1
            }
        }
    }
    return out
}

function strip_ws(s) {
    sub(/^[ \t\n\r\f\013]+/, "", s)
    sub(/[ \t\n\r\f\013]+$/, "", s)
    return s
}

function utf8_len(s,   t, i, len, c) {
    len = length(s)
    t = ""
    for (i = 1; i <= len; i++) {
        c = substr(s, i, 1)
        if (index(UTF8_CONT, c) == 0) t = t c
    }
    return length(t)
}

function utf8_prefix(s, n,   len, i, c, cnt) {
    if (n <= 0) return ""
    len = length(s)
    cnt = 0
    for (i = 1; i <= len; i++) {
        c = substr(s, i, 1)
        if (index(UTF8_CONT, c) == 0) {
            cnt++
            if (cnt > n) return substr(s, 1, i - 1)
        }
    }
    return s
}

function clip(s, limit,   n, cut) {
    if (utf8_len(s) <= limit) return s
    n = limit - 1
    if (n < 1) n = 1
    cut = utf8_prefix(s, n)
    sub(/[ \t\n\r\f\013]+$/, "", cut)
    return cut "…"
}

function sanitize_error(msg) {
    return clip(collapse_ws(sanitize_text(msg)), 500)
}

function fail_input(msg,   clean) {
    clean = sanitize_error(msg)
    printf "%s\n", clean > "/dev/stderr"
    exit 2
}

function fail_generic(msg,   clean) {
    clean = sanitize_error("操作失败: " msg)
    printf "%s\n", clean > "/dev/stderr"
    exit 1
}

function sh_quote(s) {
    gsub(/'/, "'\\''", s)
    return "'" s "'"
}

# --------------------------------------------------------------------------
# sanitization
# --------------------------------------------------------------------------
function stop_len_at(s, pos,   len, c, t3, k) {
    len = length(s)
    if (pos > len) return 0
    c = substr(s, pos, 1)
    if (index(ASCII_STOP, c) > 0) return 1
    t3 = substr(s, pos, 3)
    for (k = 1; k <= CN_STOP_N; k++) {
        if (t3 == CN_STOP[k]) return 3
    }
    return 0
}

function path_end(s, pos,   len) {
    len = length(s)
    while (pos <= len && stop_len_at(s, pos) == 0) pos++
    return pos - 1
}

function replace_ci_literal(s, needle, repl,   nlen, lneedle, slen, i, j, ok, out, copied, c1, c2) {
    if (needle == "") return s
    nlen = length(needle)
    lneedle = tolower(needle)
    slen = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= slen - nlen + 1) {
        ok = 1
        for (j = 1; j <= nlen; j++) {
            c1 = tolower(substr(s, i + j - 1, 1))
            c2 = substr(lneedle, j, 1)
            if (c1 != c2) { ok = 0; break }
        }
        if (ok) {
            out = out substr(s, copied, i - copied) repl
            i += nlen
            copied = i
        } else {
            i++
        }
    }
    return out substr(s, copied)
}

function replace_feedback_marker(s, repl,   len, search, pos, p, q, t, idx, endpos, out, copied) {
    len = length(s)
    out = ""
    copied = 1
    search = 1
    while (search <= len) {
        pos = index(substr(s, search), "<!--")
        if (pos == 0) break
        pos = search + pos - 1
        p = pos + 4
        while (p <= len && is_ws_byte(substr(s, p, 1))) p++
        if (tolower(substr(s, p, 22)) == "yang-skill-feedback-id") {
            p += 22
            while (p <= len && is_ws_byte(substr(s, p, 1))) p++
            if (substr(s, p, 1) == ":") {
                p++
                q = index(substr(s, p), "-->")
                if (q > 0) {
                    endpos = p + q - 1 + 2
                    out = out substr(s, copied, pos - copied) repl
                    copied = endpos + 1
                    search = endpos + 1
                    continue
                }
            }
        }
        search = pos + 1
    }
    return out substr(s, copied)
}

function replace_url_creds(s,   len, i, c, j, k, ch, http_end, found, scheme, out, copied) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        c = substr(s, i, 1)
        if (c ~ /[A-Za-z]/) {
            if (!(i > 1 && substr(s, i - 1, 1) ~ /[A-Za-z0-9_]/)) {
                j = i + 1
                while (j <= len && substr(s, j, 1) ~ /[A-Za-z0-9+.-]/) j++
                if (substr(s, j, 3) == "://") {
                    http_end = j + 2
                    k = j + 3
                    found = 0
                    while (k <= len) {
                        ch = substr(s, k, 1)
                        if (ch == "@") { found = k; break }
                        if (ch == "/" || is_ws_byte(ch)) break
                        k++
                    }
                    if (found > 0 && found > j + 3) {
                        scheme = substr(s, i, http_end - i + 1)
                        out = out substr(s, copied, i - copied) scheme "[REDACTED]@"
                        copied = found + 1
                        i = found + 1
                        continue
                    }
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function replace_file_urls(s,   len, i, prev, k, ch, out, copied, ok) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        if (tolower(substr(s, i, 7)) == "file://") {
            prev = (i > 1) ? substr(s, i - 1, 1) : ""
            if (prev == "" || prev !~ /[A-Za-z0-9_]/) {
                k = i + 7
                ok = 0
                while (k <= len) {
                    ch = substr(s, k, 1)
                    if (is_ws_byte(ch) || ch == "\"" || ch == "'" || ch == "<" || ch == ">") break
                    ok = 1
                    k++
                }
                if (ok) {
                    out = out substr(s, copied, i - copied) "[REDACTED]"
                    copied = k
                    i = k
                    continue
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function replace_tilde_paths(s,   len, i, j, end, out, copied) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        if (substr(s, i, 1) == "~") {
            j = i + 1
            while (j <= len && substr(s, j, 1) ~ /[A-Za-z0-9._-]/) j++
            if (j <= len && (substr(s, j, 1) == "/" || substr(s, j, 1) == "\\")) {
                if (j + 1 <= len && stop_len_at(s, j + 1) == 0) {
                    end = path_end(s, j + 1)
                    out = out substr(s, copied, i - copied) "[REDACTED]"
                    copied = end + 1
                    i = end + 1
                    continue
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function replace_unc_paths(s,   len, i, j, end, out, copied, c) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        if (substr(s, i, 2) == "\\\\") {
            j = i + 2
            while (j <= len) {
                c = substr(s, j, 1)
                if (c ~ /[A-Za-z0-9_.$-]/) j++
                else break
            }
            if (j > i + 2 && j <= len && substr(s, j, 1) == "\\") {
                if (j + 1 <= len && stop_len_at(s, j + 1) == 0) {
                    end = path_end(s, j + 1)
                    out = out substr(s, copied, i - copied) "[REDACTED]"
                    copied = end + 1
                    i = end + 1
                    continue
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function replace_win_paths(s,   len, i, c, prev, end, out, copied) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        c = substr(s, i, 1)
        if (c ~ /[A-Za-z]/ && substr(s, i + 1, 1) == ":" &&
            (substr(s, i + 2, 1) == "/" || substr(s, i + 2, 1) == "\\")) {
            prev = (i > 1) ? substr(s, i - 1, 1) : ""
            if (!(prev != "" && prev ~ /[A-Za-z0-9]/)) {
                if (i + 3 <= len && stop_len_at(s, i + 3) == 0) {
                    end = path_end(s, i + 3)
                    out = out substr(s, copied, i - copied) "[REDACTED]"
                    copied = end + 1
                    i = end + 1
                    continue
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function unix_abs_prefix_len(rem) {
    if (substr(rem, 1, 6) == "/home/") return 6
    if (substr(rem, 1, 7) == "/Users/") return 7
    if (substr(rem, 1, 6) == "/root/") return 6
    if (substr(rem, 1, 5) == "/tmp/") return 5
    if (substr(rem, 1, 5) == "/var/") return 5
    if (substr(rem, 1, 5) == "/opt/") return 5
    if (substr(rem, 1, 5) == "/mnt/") return 5
    if (substr(rem, 1, 9) == "/private/") return 9
    if (substr(rem, 1, 11) == "/workspace/") return 11
    if (substr(rem, 1, 6) == "/data/") return 6
    if (substr(rem, 1, 5) == "/srv/") return 5
    if (substr(rem, 1, 9) == "/Volumes/") return 9
    return 0
}

function replace_unix_abs_paths(s,   len, i, plen, end, out, copied) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        if (substr(s, i, 1) == "/") {
            plen = unix_abs_prefix_len(substr(s, i))
            if (plen > 0) {
                if (i + plen <= len && stop_len_at(s, i + plen) == 0) {
                    end = path_end(s, i + plen)
                    out = out substr(s, copied, i - copied) "[REDACTED]"
                    copied = end + 1
                    i = end + 1
                    continue
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function replace_unix_generic_paths(s,   len, i, prev, end, out, copied) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        if (substr(s, i, 1) == "/") {
            prev = (i > 1) ? substr(s, i - 1, 1) : ""
            if (prev == "" || prev !~ /[A-Za-z0-9_.:/-]/) {
                if (i + 1 <= len && substr(s, i + 1, 1) != "/" && stop_len_at(s, i + 1) == 0) {
                    end = path_end(s, i + 1)
                    out = out substr(s, copied, i - copied) "[REDACTED]"
                    copied = end + 1
                    i = end + 1
                    continue
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function boundary_left_ok(s, start, kind,   prev) {
    if (kind == "none") return 1
    prev = (start > 1) ? substr(s, start - 1, 1) : ""
    if (prev == "") return 1
    if (kind == "not_word") return prev !~ /[A-Za-z0-9_]/
    if (kind == "not_alnum") return prev !~ /[A-Za-z0-9]/
    if (kind == "not_sk") return prev !~ /[A-Za-z0-9_-]/
    if (kind == "email_left") return prev !~ /[A-Za-z0-9._%+-]/
    return 1
}

function boundary_right_ok(s, end, kind,   nxt) {
    if (kind == "none") return 1
    nxt = (end < length(s)) ? substr(s, end + 1, 1) : ""
    if (nxt == "") return 1
    if (kind == "not_word") return nxt !~ /[A-Za-z0-9_]/
    if (kind == "not_alnum") return nxt !~ /[A-Za-z0-9]/
    if (kind == "not_sk") return nxt !~ /[A-Za-z0-9_-]/
    if (kind == "email_right") return nxt !~ /[A-Za-z0-9.-]/
    return 1
}

function replace_bounded_regex(s, pat, lkind, rkind, repl,   len, search, mstart, mend, out, copied) {
    len = length(s)
    search = 1
    out = ""
    copied = 1
    while (search <= len) {
        if (!match(substr(s, search), pat)) break
        mstart = search + RSTART - 1
        mend = mstart + RLENGTH - 1
        if (boundary_left_ok(s, mstart, lkind) && boundary_right_ok(s, mend, rkind)) {
            out = out substr(s, copied, mstart - copied) repl
            copied = mend + 1
            search = mend + 1
        } else {
            search = mstart + 1
        }
    }
    return out substr(s, copied)
}

function replace_bearer(s,   len, i, prev, p, k, j, c, out, copied) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        if (tolower(substr(s, i, 6)) == "bearer") {
            prev = (i > 1) ? substr(s, i - 1, 1) : ""
            if (prev == "" || prev !~ /[A-Za-z0-9_]/) {
                p = i + 6
                k = p
                while (k <= len && is_ws_byte(substr(s, k, 1))) k++
                if (k > p) {
                    j = k
                    while (j <= len && substr(s, j, 1) ~ /[A-Za-z0-9._~+\/=-]/) j++
                    if (j > k) {
                        out = out substr(s, copied, i - copied) "Bearer [REDACTED]"
                        copied = j
                        i = j
                        continue
                    }
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function keyword_at(s, pos, kw,   l) {
    l = length(kw)
    return (tolower(substr(s, pos, l)) == kw)
}

function keyword_len_at(s, pos) {
    if (keyword_at(s, pos, "password")) return 8
    if (keyword_at(s, pos, "passwd")) return 6
    if (keyword_at(s, pos, "pwd")) return 3
    if (keyword_at(s, pos, "secret")) return 6
    if (keyword_at(s, pos, "token")) return 5
    if (keyword_at(s, pos, "api_key")) return 7
    if (keyword_at(s, pos, "api-key")) return 7
    if (keyword_at(s, pos, "apikey")) return 6
    if (keyword_at(s, pos, "access_key")) return 10
    if (keyword_at(s, pos, "access-key")) return 10
    if (keyword_at(s, pos, "accesskey")) return 9
    return 0
}

function replace_assign(s,   len, i, start, p, q, kwlen, after, c, k, end, valstart, found, out, copied, nextc) {
    len = length(s)
    out = ""
    copied = 1
    i = 1
    while (i <= len) {
        start = i
        p = i
        c = substr(s, p, 1)
        if (c == "\"" || c == "'") p++
        kwlen = keyword_len_at(s, p)
        if (kwlen > 0) {
            p += kwlen
            nextc = (p <= len) ? substr(s, p, 1) : ""
            if (!(nextc != "" && nextc ~ /[A-Za-z0-9]/)) {
                if (p <= len && (substr(s, p, 1) == "\"" || substr(s, p, 1) == "'")) p++
                while (p <= len && is_ws_byte(substr(s, p, 1))) p++
                c = substr(s, p, 1)
                if (c == ":" || c == "=") {
                    p++
                    while (p <= len && is_ws_byte(substr(s, p, 1))) p++
                    valstart = p
                    found = 0
                    if (p <= len && (substr(s, p, 1) == "\"" || substr(s, p, 1) == "'")) {
                        q = substr(s, p, 1)
                        k = p + 1
                        while (k <= len && substr(s, k, 1) != q) k++
                        if (k <= len) {
                            end = k
                            found = 1
                        }
                    }
                    if (!found) {
                        k = p
                        while (k <= len) {
                            c = substr(s, k, 1)
                            if (is_ws_byte(c) || c == "," || c == ";" || c == "&") break
                            k++
                        }
                        if (k > p) {
                            end = k - 1
                            found = 1
                        }
                    }
                    if (found) {
                        out = out substr(s, copied, start - copied) substr(s, start, p - start) "[REDACTED]"
                        copied = end + 1
                        i = end + 1
                        continue
                    }
                }
            }
        }
        i++
    }
    return out substr(s, copied)
}

function cwd_basename(abs_str,   btmp, parts, n) {
    btmp = abs_str
    while (btmp != "" && (substr(btmp, length(btmp), 1) == "/" || substr(btmp, length(btmp), 1) == "\\")) {
        btmp = substr(btmp, 1, length(btmp) - 1)
    }
    if (btmp == "") return ""
    gsub(/\\/, "/", btmp)
    n = split(btmp, parts, "/")
    return parts[n]
}

function redact_cwd_text(t,   abs_str, tmp, slashv, base, lower_base) {
    abs_str = CWD_X
    tmp = abs_str
    while (tmp != "" && (substr(tmp, length(tmp), 1) == "/" || substr(tmp, length(tmp), 1) == "\\")) {
        tmp = substr(tmp, 1, length(tmp) - 1)
    }
    if (tmp != "") abs_str = tmp
    else abs_str = CWD_X
    if (abs_str != "" && abs_str != ".") {
        t = replace_ci_literal(t, abs_str, "[REDACTED]")
        slashv = abs_str
        gsub(/\\/, "/", slashv)
        if (slashv != abs_str) t = replace_ci_literal(t, slashv, "[REDACTED]")
    }
    base = cwd_basename(abs_str)
    if (!SAME_REPO && base != "") {
        lower_base = tolower(base)
        if (!(lower_base in GENERIC_NAMES)) {
            t = replace_ci_literal(t, base, "[REDACTED]")
        }
    }
    return t
}

function sanitize_text(s,   t) {
    if (s == "" && length(s) == 0) return ""
    t = s
    gsub(/\r\n/, "\n", t)
    gsub(/\r/, "\n", t)
    t = replace_feedback_marker(t, "[REDACTED]")
    t = replace_url_creds(t)
    t = redact_cwd_text(t)
    t = replace_file_urls(t)
    t = replace_tilde_paths(t)
    t = replace_unc_paths(t)
    t = replace_win_paths(t)
    t = replace_unix_abs_paths(t)
    t = replace_unix_generic_paths(t)
    t = replace_bounded_regex(t, "gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+", "not_word", "not_word", "[REDACTED]")
    t = replace_bounded_regex(t, "(AKIA|ASIA)[0-9A-Z]{8,}", "not_alnum", "not_alnum", "[REDACTED]")
    t = replace_bounded_regex(t, "sk-[A-Za-z0-9_-]{6,}", "not_sk", "not_sk", "[REDACTED]")
    t = replace_bounded_regex(t, "eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+", "not_sk", "not_sk", "[REDACTED]")
    t = replace_bearer(t)
    t = replace_assign(t)
    t = replace_bounded_regex(t, "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "email_left", "email_right", "[REDACTED]")
    return t
}

# --------------------------------------------------------------------------
# config helpers
# --------------------------------------------------------------------------
function is_valid_iso_datetime(s,   t, m, datepart, timepart, y, mo, d, hh, mm, ss, dim) {
    if (s == "") return 0
    # Date only or date + [Tt/space]time with optional fraction and zone.
    if (!match(s, /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]([Tt ][0-9][0-9]:[0-9][0-9](:[0-9][0-9]([.,][0-9]+)?)?([Zz]|[+-][0-9][0-9]:[0-9][0-9](:[0-9][0-9])?)?)?$/)) return 0
    datepart = substr(s, 1, 10)
    y = substr(datepart, 1, 4) + 0
    mo = substr(datepart, 6, 2) + 0
    d = substr(datepart, 9, 2) + 0
    if (mo < 1 || mo > 12) return 0
    dim = 31
    if (mo == 4 || mo == 6 || mo == 9 || mo == 11) dim = 30
    else if (mo == 2) {
        dim = 28
        if ((y % 4 == 0 && y % 100 != 0) || (y % 400 == 0)) dim = 29
    }
    if (d < 1 || d > dim) return 0
    if (length(s) > 10) {
        t = substr(s, 11)
        if (!match(t, /^[Tt ][0-9][0-9]:[0-9][0-9](:[0-9][0-9]([.,][0-9]+)?)?([Zz]|[+-][0-9][0-9]:[0-9][0-9](:[0-9][0-9])?)?$/)) return 0
        # offset is matched by the outer regex; validate time range.
        hh = substr(t, 2, 2) + 0
        mm = substr(t, 5, 2) + 0
        if (hh > 23 || mm > 59) return 0
        if (length(t) >= 8 && substr(t, 6, 1) == ":") {
            ss = substr(t, 8, 2) + 0
            if (ss > 59) return 0
        }
    }
    return 1
}

function trim_leading_zeros_int(token,   neg, t) {
    neg = 0
    if (substr(token, 1, 1) == "-") { neg = 1; token = substr(token, 2) }
    sub(/^0+/, "", token)
    if (token == "") token = "0"
    if (neg && token != "0") token = "-" token
    return token
}

function node_is_json_int(id,   tok) {
    if (id == 0 || J_TYPE[id] != "number") return 0
    tok = J_STR[id]
    return (tok ~ /^-?[0-9]+$/)
}

function load_config(   ok, root, repo_id, consent_id, consent, auto_id, max_id, max_tok) {
    CFG_REPO = "ImYangJiaJun/yang-skill"
    CFG_AUTO = 0
    CFG_CONSENT = ""
    CFG_MAX = "10"
    if (!slurp_file(CONFIG_PATH)) return
    root = j_parse(SLURP)
    if (root == 0 || J_TYPE[root] != "object") return
    repo_id = j_obj_get(root, "repo")
    if (repo_id != 0) {
        if (J_TYPE[repo_id] != "string" || J_STR[repo_id] != CFG_REPO) return
    }
    consent_id = j_obj_get(root, "consent_at")
    if (consent_id != 0 && J_TYPE[consent_id] == "string") {
        consent = strip_ws(J_STR[consent_id])
        if (consent != "" && is_valid_iso_datetime(consent)) {
            CFG_CONSENT = consent
        }
    }
    auto_id = j_obj_get(root, "auto_submit")
    if (auto_id != 0 && J_TYPE[auto_id] == "bool" && J_STR[auto_id] == "true" && CFG_CONSENT != "") {
        CFG_AUTO = 1
    }
    max_id = j_obj_get(root, "max_issues_per_day")
    if (node_is_json_int(max_id)) {
        max_tok = trim_leading_zeros_int(J_STR[max_id])
        if (substr(max_tok, 1, 1) != "-") CFG_MAX = max_tok
        else if (max_tok == "-0") CFG_MAX = "0"
    }
}

function load_skill_version(   ok, root, v_id) {
    SKILL_VERSION = "unknown"
    if (!slurp_file(PLUGIN_JSON)) return
    root = j_parse(SLURP)
    if (root == 0 || J_TYPE[root] != "object") return
    v_id = j_obj_get(root, "version")
    if (v_id != 0 && J_TYPE[v_id] == "string") {
        V = strip_ws(J_STR[v_id])
        if (V != "") SKILL_VERSION = V
    }
}

# --------------------------------------------------------------------------
# generic JSON helpers / value conversion
# --------------------------------------------------------------------------
function node_to_py_str(id,   t) {
    if (id == 0) return ""
    t = J_TYPE[id]
    if (t == "string") return J_STR[id]
    if (t == "bool") return (J_STR[id] == "true") ? "True" : "False"
    if (t == "number") return J_STR[id]
    if (t == "null") return "None"
    if (t == "array" || t == "object") return j_dump(id, "spaced", 0)
    return ""
}

function record_get_py_str(rec, key, defval,   id) {
    id = j_obj_get(rec, key)
    if (id == 0) return defval
    return node_to_py_str(id)
}

function json_sorted_dump(id, mode, level,   t, out, n, i, i2, keys, ktmp, key, sep, ind, ind0) {
    # Sorted-key serializer for body profile text (sort_keys=True).
    if (id == 0) return "null"
    t = J_TYPE[id]
    if (t == "null") return "null"
    if (t == "bool" || t == "number") return J_STR[id]
    if (t == "string") return j_quote(J_STR[id])
    n = J_LEN[id] + 0
    if (t == "array") {
        if (n == 0) return "[]"
        if (mode == "pretty") {
            ind = j_indent(level + 1)
            ind0 = j_indent(level)
            out = "[\n"
            for (i = 1; i <= n; i++) {
                out = out ind json_sorted_dump(J_CHILD[id, i], mode, level + 1)
                if (i < n) out = out ","
                out = out "\n"
            }
            return out ind0 "]"
        }
        sep = (mode == "spaced") ? ", " : ","
        out = "["
        for (i = 1; i <= n; i++) {
            if (i > 1) out = out sep
            out = out json_sorted_dump(J_CHILD[id, i], mode, level)
        }
        return out "]"
    }
    if (t == "object") {
        if (n == 0) return "{}"
        # insertion sort keys alphabetically
        for (i = 1; i <= n; i++) keys[i] = J_KEY[id, i]
        for (i = 2; i <= n; i++) {
            key = keys[i]
            i2 = i - 1
            while (i2 >= 1 && keys[i2] > key) {
                keys[i2 + 1] = keys[i2]
                i2--
            }
            keys[i2 + 1] = key
        }
        if (mode == "pretty") {
            ind = j_indent(level + 1)
            ind0 = j_indent(level)
            out = "{\n"
            for (i = 1; i <= n; i++) {
                out = out ind j_quote(keys[i]) ": " json_sorted_dump(J_MAP[id, keys[i]], mode, level + 1)
                if (i < n) out = out ","
                out = out "\n"
            }
            return out ind0 "}"
        }
        sep = (mode == "spaced") ? ", " : ","
        out = "{"
        for (i = 1; i <= n; i++) {
            if (i > 1) out = out sep
            key = keys[i]
            out = out j_quote(key) ":" ((mode == "spaced") ? " " : "") json_sorted_dump(J_MAP[id, key], mode, level)
        }
        return out "}"
    }
    return "null"
}

# --------------------------------------------------------------------------
# records loading for status
# --------------------------------------------------------------------------
function load_records_status(   root) {
    REC_ERR = ""
    if (!RECORDS_EXISTS) {
        j_init_all()
        return j_new("object", "")
    }
    if (!slurp_file(RECORDS_PATH)) {
        REC_ERR = "records.json 无法读取或解析；为避免覆盖数据已停止。"
        return 0
    }
    root = j_parse(SLURP)
    if (root == 0) {
        REC_ERR = "records.json 无法读取或解析；为避免覆盖数据已停止。"
        return 0
    }
    if (J_TYPE[root] != "object") {
        REC_ERR = "records.json 结构错误；为避免覆盖数据已停止。"
        return 0
    }
    return root
}

function run_status(   root, i, n, key, rec, sid, status, counts_p, counts_s, counts_d,
                     pending_n, pending_key, pending_rec, pending_sum, rid, raw_id, raw, summary,
                     cat_id, cat, occ_id, occ_tok, occ_str, fp_id, fp_src) {
    load_config()
    root = load_records_status()
    counts_p = 0; counts_s = 0; counts_d = 0
    pending_n = 0
    if (REC_ERR == "" && root != 0) {
        n = J_LEN[root] + 0
        for (i = 1; i <= n; i++) {
            key = J_KEY[root, i]
            rec = J_MAP[root, key]
            if (J_TYPE[rec] != "object") continue
            sid = j_obj_get(rec, "status")
            status = "pending"
            if (sid != 0 && J_TYPE[sid] == "string" && (J_STR[sid] == "pending" || J_STR[sid] == "submitted" || J_STR[sid] == "duplicate")) {
                status = J_STR[sid]
            }
            if (status == "pending") counts_p++
            else if (status == "submitted") counts_s++
            else counts_d++
            if (status == "pending") {
                raw_id = j_obj_get(rec, "summary")
                raw = (raw_id != 0 && J_TYPE[raw_id] == "string") ? J_STR[raw_id] : ""
                summary = clip(collapse_ws(sanitize_text(raw)), 80)
                pending_n++
                pending_key[pending_n] = key
                pending_rec[pending_n] = rec
                pending_sum[pending_n] = summary
            }
        }
    }
    printf "反馈目录(feedback_dir): %s\n", FEEDBACK_DIR
    printf "仓库(repo): %s\n", CFG_REPO
    printf "自动提交(auto_submit): %s\n", (CFG_AUTO ? "已启用" : "未启用")
    printf "授权时间(consent_at): %s\n", (CFG_CONSENT != "" ? CFG_CONSENT : "未授权")
    printf "每日上限(max_issues_per_day): %s\n", CFG_MAX
    printf "状态统计: pending=%d submitted=%d duplicate=%d\n", counts_p, counts_s, counts_d
    if (REC_ERR != "") {
        printf "警告: %s\n", sanitize_error(REC_ERR)
    }
    if (pending_n == 0) {
        printf "待提交: 无\n"
        return
    }
    printf "待提交:\n"
    for (i = 1; i <= pending_n; i++) {
        rec = pending_rec[i]
        fp_id = j_obj_get(rec, "fingerprint")
        if (fp_id != 0 && J_TYPE[fp_id] == "string" && J_STR[fp_id] != "") {
            fp_src = J_STR[fp_id]
        } else if (fp_id != 0 && J_TYPE[fp_id] != "string" && node_to_py_str(fp_id) != "") {
            # Python truthiness for non-string values; fall back to string form.
            if (J_TYPE[fp_id] == "bool" && J_STR[fp_id] == "false") fp_src = pending_key[i]
            else if (J_TYPE[fp_id] == "number" && J_STR[fp_id] + 0 == 0) fp_src = pending_key[i]
            else if (J_TYPE[fp_id] == "null") fp_src = pending_key[i]
            else fp_src = node_to_py_str(fp_id)
        } else {
            fp_src = pending_key[i]
        }
        cat_id = j_obj_get(rec, "category")
        if (cat_id == 0) cat = "other"
        else cat = sanitize_text(node_to_py_str(cat_id))
        occ_id = j_obj_get(rec, "occurrences")
        occ_str = "1"
        if (node_is_json_int(occ_id)) {
            occ_str = trim_leading_zeros_int(J_STR[occ_id])
        }
        printf "  - %s [%s] %s (occurrences=%s)\n", utf8_prefix(fp_src, 8), cat, pending_sum[i], occ_str
    }
}

# --------------------------------------------------------------------------
# report / profile / evidence preparation
# --------------------------------------------------------------------------

function valid_category(s) {
    return s == "false_positive" || s == "false_negative" || s == "script_error" ||
           s == "doc_conflict" || s == "legacy_mapping" || s == "template_gap" ||
           s == "user_correction" || s == "other"
}

function valid_mode(s) {
    return s == "audit" || s == "design" || s == "implement" ||
           s == "verify" || s == "skip" || s == "other"
}

function is_profile_key(k) {
    return k == "backend" || k == "db" || k == "frontend" ||
           k == "package_manager" || k == "legacy"
}

function reset_raw_profile() {
    RP_COUNT = 0
}

function raw_profile_index(key,   i) {
    for (i = 1; i <= RP_COUNT; i++) {
        if (RP_KEY[i] == key) return i
    }
    return 0
}

function add_raw_profile(key, typ, val) {
    if (raw_profile_index(key) > 0) fail_input("--target-profile 键重复")
    RP_COUNT++
    RP_KEY[RP_COUNT] = key
    RP_TYPE[RP_COUNT] = typ
    RP_STR[RP_COUNT] = val
}

function reset_coerced_profile(   i) {
    for (i = 1; i <= PROFILE_KEYS_N; i++) {
        P_HAS[PROFILE_KEYS[i]] = 0
        P_VAL[PROFILE_KEYS[i]] = ""
    }
}

function safe_token_ok(s,   n, i, ch) {
    n = length(s)
    if (n < 1 || n > 32) return 0
    ch = substr(s, 1, 1)
    if (!(ch ~ /^[A-Za-z0-9]$/)) return 0
    for (i = 2; i <= n; i++) {
        ch = substr(s, i, 1)
        if (!(ch ~ /^[A-Za-z0-9_.+-]$/)) return 0
    }
    return 1
}

function coerce_raw_profile(   i, key, typ, val) {
    for (i = 1; i <= RP_COUNT; i++) {
        if (!is_profile_key(RP_KEY[i]))
            fail_input("target_profile 包含未知字段；允许: backend, db, frontend, package_manager, legacy")
    }
    reset_coerced_profile()
    for (i = 1; i <= PROFILE_KEYS_N; i++) {
        key = PROFILE_KEYS[i]
        idx = raw_profile_index(key)
        if (idx == 0) continue
        typ = RP_TYPE[idx]
        val = RP_STR[idx]
        if (key == "legacy") {
            if (typ != "bool")
                fail_input("target_profile.legacy 必须是布尔值")
            P_HAS[key] = 1
            P_VAL[key] = val
        } else {
            if (typ != "string")
                fail_input("target_profile." key " 必须是安全短 token")
            if (!safe_token_ok(val))
                fail_input("target_profile." key " 必须是安全短 token")
            P_HAS[key] = 1
            P_VAL[key] = val
        }
    }
}

function copy_json_profile_object(root,   i, k, c, typ, val) {
    for (i = 1; i <= J_LEN[root]; i++) {
        k = J_KEY[root, i]
        if (raw_profile_index(k) > 0) fail_input("--target-profile 键重复")
        c = J_MAP[root, k]
        typ = J_TYPE[c]
        if (typ == "bool") val = J_STR[c]
        else if (typ == "string") val = J_STR[c]
        else val = ""
        if (typ != "string" && typ != "bool") typ = "other"
        RP_COUNT++
        RP_KEY[RP_COUNT] = k
        RP_TYPE[RP_COUNT] = typ
        RP_STR[RP_COUNT] = val
    }
}

function parse_profile_flag_item(s,   t, root, i, k, pos, piece, rem, last, eq, key, val, lv) {
    t = s
    sub(/^[ \t\r\n\f\v]+/, "", t)
    if (substr(t, 1, 1) == "{") {
        root = j_parse(s)
        if (root == 0) fail_input("--target-profile JSON 无法解析")
        if (J_TYPE[root] != "object") fail_input("--target-profile JSON 必须是对象")
        copy_json_profile_object(root)
        return
    }
    rem = s
    while (1) {
        pos = index(rem, ",")
        if (pos > 0) {
            piece = substr(rem, 1, pos - 1)
            rem = substr(rem, pos + 1)
            last = 0
        } else {
            piece = rem
            last = 1
        }
        piece = strip_ws(piece)
        eq = index(piece, "=")
        if (piece == "" || eq == 0)
            fail_input("--target-profile 需要 KEY=VALUE 格式")
        key = strip_ws(substr(piece, 1, eq - 1))
        val = strip_ws(substr(piece, eq + 1))
        if (key == "" || !is_profile_key(key))
            fail_input("target_profile 包含未知字段；允许: backend, db, frontend, package_manager, legacy")
        if (raw_profile_index(key) > 0)
            fail_input("--target-profile 键重复")
        if (key == "legacy") {
            lv = tolower(val)
            if (lv != "true" && lv != "false")
                fail_input("target_profile.legacy 必须是 true/false")
            RP_COUNT++
            RP_KEY[RP_COUNT] = "legacy"
            RP_TYPE[RP_COUNT] = "bool"
            RP_STR[RP_COUNT] = lv
        } else {
            RP_COUNT++
            RP_KEY[RP_COUNT] = key
            RP_TYPE[RP_COUNT] = "string"
            RP_STR[RP_COUNT] = val
        }
        if (last) break
    }
}

function parse_profile_flags(   n, i, path) {
    reset_raw_profile()
    n = YANG_PROFILE_COUNT + 0
    for (i = 1; i <= n; i++) {
        path = WORKDIR "/profile." i
        slurp_file(path)
        parse_profile_flag_item(SLURP)
    }
    coerce_raw_profile()
}

function decimal_canonical(d,   out, i, n, ch, started) {
    out = ""
    started = 0
    n = length(d)
    for (i = 1; i <= n; i++) {
        ch = substr(d, i, 1)
        if (ch != "0") started = 1
        if (started) out = out ch
    }
    if (out == "") out = "0"
    return out
}

function normalize_evidence(raw,   s, base, colon, rest, dash, p1, p2, range_flag,
                            segs, nseg, i, start, seg, j, ch, cseg, line_s, line_e, start_num, end_num, suffix) {
    if (raw == "")
        fail_input("证据路径不能为空")
    if (raw ~ /[ \t\n\r\f\v]/)
        fail_input("证据路径不能包含空白字符")
    s = raw
    gsub(/\\/, "/", s)
    if (substr(s, 1, 1) == "/" || substr(s, 1, 1) == "~" || s ~ /^[A-Za-z]:/)
        fail_input("证据路径必须是 Skill/仓库相对路径")
    base = s
    line_s = ""
    line_e = ""
    range_flag = 0
    colon = index(s, ":")
    if (colon > 0) {
        base = substr(s, 1, colon - 1)
        rest = substr(s, colon + 1)
        dash = index(rest, "-")
        if (dash > 0) {
            p1 = substr(rest, 1, dash - 1)
            p2 = substr(rest, dash + 1)
            if (p1 !~ /^[0-9]+$/ || p2 !~ /^[0-9]+$/)
                fail_input("证据路径格式无效（仅支持 :line 或 :line-line）")
            line_s = p1
            line_e = p2
            range_flag = 1
        } else {
            if (rest !~ /^[0-9]+$/)
                fail_input("证据路径格式无效（仅支持 :line 或 :line-line）")
            line_s = rest
        }
    }
    nseg = 0
    start = 1
    cseg = ""
    while (1) {
        j = index(substr(base, start), "/")
        if (j > 0) {
            seg = substr(base, start, j - 1)
            start = start + j
            last_seg = 0
        } else {
            seg = substr(base, start)
            last_seg = 1
        }
        if (seg == "" || seg == "..")
            fail_input("证据路径不允许空段或 .. 遍历")
        if (seg != ".") {
            for (i = 1; i <= length(seg); i++) {
                ch = substr(seg, i, 1)
                if (ch < " " || index("<>:\"|?*", ch) > 0)
                    fail_input("证据路径包含非法字符")
            }
            nseg++
            segs[nseg] = seg
        }
        if (last_seg) break
    }
    if (nseg == 0)
        fail_input("证据路径不能为空")
    cseg = segs[1]
    for (i = 2; i <= nseg; i++) cseg = cseg "/" segs[i]
    if (line_s != "") {
        start_num = line_s + 0
        if (start_num < 1)
            fail_input("证据行号无效")
        line_s = decimal_canonical(line_s)
        if (range_flag) {
            end_num = line_e + 0
            if (end_num < start_num)
                fail_input("证据行号无效")
            line_e = decimal_canonical(line_e)
            suffix = ":" line_s "-" line_e
        } else {
            suffix = ":" line_s
        }
    } else {
        suffix = ""
    }
    return cseg suffix
}

function slurp_key_from_workdir(name,   path, val) {
    path = WORKDIR "/" name
    slurp_file(path)
    val = SLURP
    return val
}

function validate_and_build_fields(cat, sum, expv, act, mode,   i, raw, norm, val, seen, kept_ev, ev_n) {
    if (!valid_category(cat))
        fail_input("category 无效；可选: false_positive, false_negative, script_error, doc_conflict, legacy_mapping, template_gap, user_correction, other")
    if (strip_ws(sum) == "")
        fail_input("summary 不能为空")
    if (!valid_mode(mode))
        fail_input("mode 无效；可选: audit, design, implement, verify, skip, other")
    F_CAT = cat
    F_SUM = clip(collapse_ws(sanitize_text(sum)), 200)
    F_EXP = clip(strip_ws(sanitize_text(expv)), 1500)
    F_ACT = clip(strip_ws(sanitize_text(act)), 1500)
    F_MODE = mode
    ev_n = 0
    for (i = 1; i <= EV_RAW_N; i++) {
        norm = normalize_evidence(EV_RAW[i])
        val = clip(sanitize_text(norm), 300)
        if (val == "") continue
        if (!(val in EV_SEEN)) {
            EV_SEEN[val] = 1
            ev_n++
            if (ev_n <= 15) F_EV[ev_n] = val
        }
    }
    F_EV_N = ev_n
    if (F_EV_N > 15) F_EV_N = 15
}

function fields_json_string(   s, i, key, first) {
    s = "{\"category\":" j_quote(F_CAT) ",\"summary\":" j_quote(F_SUM) ","
    s = s "\"expected\":" j_quote(F_EXP) ",\"actual\":" j_quote(F_ACT) ",\"evidence\":["
    for (i = 1; i <= F_EV_N; i++) {
        if (i > 1) s = s ","
        s = s j_quote(F_EV[i])
    }
    s = s "],\"mode\":" j_quote(F_MODE) ",\"target_profile\":{"
    first = 1
    for (i = 1; i <= PROFILE_KEYS_N; i++) {
        key = PROFILE_KEYS[i]
        if (!P_HAS[key]) continue
        if (!first) s = s ","
        first = 0
        s = s j_quote(key) ":"
        if (key == "legacy") s = s P_VAL[key]
        else s = s j_quote(P_VAL[key])
    }
    s = s "}}"
    return s
}

function fp_payload_string(   s, i, key, first, sev, j, tmp) {
    sev_n = F_EV_N
    for (i = 1; i <= sev_n; i++) SORT_EV[i] = F_EV[i]
    for (i = 2; i <= sev_n; i++) {
        tmp = SORT_EV[i]
        j = i - 1
        while (j >= 1 && SORT_EV[j] > tmp) {
            SORT_EV[j + 1] = SORT_EV[j]
            j--
        }
        SORT_EV[j + 1] = tmp
    }
    s = "{\"actual\":" j_quote(F_ACT) ",\"category\":" j_quote(F_CAT) ",\"evidence\":["
    for (i = 1; i <= sev_n; i++) {
        if (i > 1) s = s ","
        s = s j_quote(SORT_EV[i])
    }
    s = s "],\"expected\":" j_quote(F_EXP) ",\"mode\":" j_quote(F_MODE) ",\"summary\":" j_quote(F_SUM) ",\"target_profile\":{"
    first = 1
    for (i = 1; i <= PROFILE_KEYS_N; i++) {
        key = SORTED_PROFILE_KEYS[i]
        if (!P_HAS[key]) continue
        if (!first) s = s ","
        first = 0
        s = s j_quote(key) ":"
        if (key == "legacy") s = s P_VAL[key]
        else s = s j_quote(P_VAL[key])
    }
    s = s "}}"
    return s
}

function write_fields_files(   f, p) {
    f = fields_json_string()
    write_text(WORKDIR "/fields.json", f)
    p = fp_payload_string()
    write_text(WORKDIR "/fp.payload", p)
}

function prepare_report_json(   root, i, k, cid, sid, mid, eid, aid, vid, pid, typ,
                               cat, sum, expv, act, mode, ev_n, child, idx, idx2) {
    if (!slurp_file(WORKDIR "/stdin.json"))
        fail_input("stdin 不是有效 JSON")
    root = j_parse(SLURP)
    if (root == 0)
        fail_input("stdin 不是有效 JSON")
    if (J_TYPE[root] != "object")
        fail_input("JSON 顶层必须是对象")
    for (i = 1; i <= J_LEN[root]; i++) {
        k = J_KEY[root, i]
        if (k != "category" && k != "summary" && k != "expected" && k != "actual" &&
            k != "evidence" && k != "mode" && k != "target_profile")
            fail_input("JSON 包含未知字段；允许: actual, category, evidence, expected, mode, summary, target_profile")
    }
    cid = j_obj_get(root, "category")
    sid = j_obj_get(root, "summary")
    if (cid == 0 || sid == 0)
        fail_input("JSON 缺少必填字段: category, summary")
    if (J_TYPE[cid] != "string" || !valid_category(J_STR[cid]))
        fail_input("category 无效；可选: false_positive, false_negative, script_error, doc_conflict, legacy_mapping, template_gap, user_correction, other")
    cat = J_STR[cid]
    if (J_TYPE[sid] != "string" || strip_ws(J_STR[sid]) == "")
        fail_input("summary 不能为空")
    sum = J_STR[sid]
    mid = j_obj_get(root, "mode")
    if (mid == 0 || J_TYPE[mid] == "null") mode = "other"
    else if (J_TYPE[mid] != "string" || !valid_mode(J_STR[mid]))
        fail_input("mode 无效；可选: audit, design, implement, verify, skip, other")
    else mode = J_STR[mid]
    eid = j_obj_get(root, "expected")
    if (eid == 0 || J_TYPE[eid] == "null") expv = ""
    else if (J_TYPE[eid] != "string") fail_input("expected 必须是字符串")
    else expv = J_STR[eid]
    aid = j_obj_get(root, "actual")
    if (aid == 0 || J_TYPE[aid] == "null") act = ""
    else if (J_TYPE[aid] != "string") fail_input("actual 必须是字符串")
    else act = J_STR[aid]
    EV_RAW_N = 0
    vid = j_obj_get(root, "evidence")
    if (vid != 0 && J_TYPE[vid] != "null") {
        if (J_TYPE[vid] != "array") fail_input("evidence 必须是字符串数组")
        ev_n = J_LEN[vid]
        for (i = 1; i <= ev_n; i++) {
            child = J_CHILD[vid, i]
            if (J_TYPE[child] != "string") fail_input("evidence 必须是字符串数组")
            EV_RAW_N++
            EV_RAW[EV_RAW_N] = J_STR[child]
        }
    }
    reset_raw_profile()
    pid = j_obj_get(root, "target_profile")
    if (pid != 0 && J_TYPE[pid] != "null") {
        if (J_TYPE[pid] != "object") fail_input("target_profile 必须是 JSON 对象")
        copy_json_profile_object(pid)
    }
    coerce_raw_profile()
    validate_and_build_fields(cat, sum, expv, act, mode)
    write_fields_files()
}

function prepare_report_flags(   cat, sum, expv, act, mode, i, n) {
    parse_profile_flags()
    cat = slurp_key_from_workdir("arg.category")
    sum = slurp_key_from_workdir("arg.summary")
    if (YANG_HAS_EXPECTED == "1") expv = slurp_key_from_workdir("arg.expected")
    else expv = ""
    if (YANG_HAS_ACTUAL == "1") act = slurp_key_from_workdir("arg.actual")
    else act = ""
    if (YANG_HAS_MODE == "1") mode = slurp_key_from_workdir("arg.mode")
    else mode = "other"
    EV_RAW_N = 0
    n = YANG_EVIDENCE_COUNT + 0
    for (i = 1; i <= n; i++) {
        EV_RAW_N++
        EV_RAW[EV_RAW_N] = slurp_key_from_workdir("evidence." i)
    }
    validate_and_build_fields(cat, sum, expv, act, mode)
    write_fields_files()
}

function load_fields_file(   root, i, n, child, k, pid, c, cat, sum, expv, act, mode, ev, evn, kk) {
    slurp_file(WORKDIR "/fields.json")
    root = j_parse(SLURP)
    if (root == 0 || J_TYPE[root] != "object") fail_generic("内部字段文件损坏")
    cat = J_TYPE[j_obj_get(root, "category")] == "string" ? J_STR[j_obj_get(root, "category")] : ""
    sum = J_TYPE[j_obj_get(root, "summary")] == "string" ? J_STR[j_obj_get(root, "summary")] : ""
    expv = J_TYPE[j_obj_get(root, "expected")] == "string" ? J_STR[j_obj_get(root, "expected")] : ""
    act = J_TYPE[j_obj_get(root, "actual")] == "string" ? J_STR[j_obj_get(root, "actual")] : ""
    mode = J_TYPE[j_obj_get(root, "mode")] == "string" ? J_STR[j_obj_get(root, "mode")] : "other"
    ev = j_obj_get(root, "evidence")
    F_EV_N = 0
    if (ev != 0 && J_TYPE[ev] == "array") {
        evn = J_LEN[ev]
        for (i = 1; i <= evn; i++) {
            child = J_CHILD[ev, i]
            if (J_TYPE[child] == "string") {
                F_EV_N++
                F_EV[F_EV_N] = J_STR[child]
            }
        }
    }
    pid = j_obj_get(root, "target_profile")
    reset_coerced_profile()
    if (pid != 0 && J_TYPE[pid] == "object") {
        for (i = 1; i <= J_LEN[pid]; i++) {
            k = J_KEY[pid, i]
            if (!is_profile_key(k)) continue
            c = J_MAP[pid, k]
            P_HAS[k] = 1
            if (k == "legacy") P_VAL[k] = (J_TYPE[c] == "bool") ? J_STR[c] : "false"
            else P_VAL[k] = (J_TYPE[c] == "string") ? J_STR[c] : ""
        }
    }
    F_CAT = cat
    F_SUM = sum
    F_EXP = expv
    F_ACT = act
    F_MODE = mode
}

# --------------------------------------------------------------------------
# records, issue formatting, gh submission, report modes
# --------------------------------------------------------------------------

function load_records_strict(   root) {
    if (!RECORDS_EXISTS) {
        j_init_all()
        return j_new("object", "")
    }
    if (!slurp_file(RECORDS_PATH))
        fail_input("records.json 无法读取或解析；为避免覆盖数据已停止。")
    root = j_parse(SLURP)
    if (root == 0)
        fail_input("records.json 无法读取或解析；为避免覆盖数据已停止。")
    if (J_TYPE[root] != "object")
        fail_input("records.json 结构错误；为避免覆盖数据已停止。")
    return root
}

function increment_decimal(tok,   i, carry, out, ch, d) {
    i = length(tok)
    carry = 1
    out = ""
    while (i >= 1) {
        ch = substr(tok, i, 1)
        d = (ch + 0) + carry
        carry = 0
        if (d >= 10) {
            d -= 10
            carry = 1
        }
        out = d out
        i--
    }
    if (carry) out = "1" out
    return out
}

function build_evidence_array(   arr, i) {
    arr = j_new("array", "")
    for (i = 1; i <= F_EV_N; i++) j_arr_add(arr, j_new("string", F_EV[i]))
    return arr
}

function build_profile_node(   obj, i, key) {
    obj = j_new("object", "")
    for (i = 1; i <= PROFILE_KEYS_N; i++) {
        key = PROFILE_KEYS[i]
        if (!P_HAS[key]) continue
        if (key == "legacy") j_obj_set(obj, key, j_new("bool", P_VAL[key]))
        else j_obj_set(obj, key, j_new("string", P_VAL[key]))
    }
    return obj
}

function new_record_node(fp, now,   rec) {
    rec = j_new("object", "")
    j_obj_set(rec, "fingerprint", j_new("string", fp))
    j_obj_set(rec, "category", j_new("string", F_CAT))
    j_obj_set(rec, "summary", j_new("string", F_SUM))
    j_obj_set(rec, "expected", j_new("string", F_EXP))
    j_obj_set(rec, "actual", j_new("string", F_ACT))
    j_obj_set(rec, "evidence", build_evidence_array())
    j_obj_set(rec, "mode", j_new("string", F_MODE))
    j_obj_set(rec, "target_profile", build_profile_node())
    j_obj_set(rec, "skill_version", j_new("string", SKILL_VERSION))
    j_obj_set(rec, "occurrences", j_new("number", "1"))
    j_obj_set(rec, "first_seen_at", j_new("string", now))
    j_obj_set(rec, "last_seen_at", j_new("string", now))
    j_obj_set(rec, "status", j_new("string", "pending"))
    j_obj_set(rec, "issue_url", j_new("null", ""))
    j_obj_set(rec, "issue_number", j_new("null", ""))
    j_obj_set(rec, "last_error", j_new("null", ""))
    j_obj_set(rec, "last_attempt_at", j_new("null", ""))
    j_obj_set(rec, "submitted_at", j_new("null", ""))
    return rec
}

function upsert_report_record(root, fp, now,   existing, rec, old_occ_id, new_occ,
                              old_first_id, first_val, old_status_id, status_val) {
    existing = j_obj_get(root, fp)
    if (existing != 0 && J_TYPE[existing] == "object") {
        rec = existing
        old_occ_id = j_obj_get(rec, "occurrences")
        new_occ = "1"
        if (node_is_json_int(old_occ_id)) {
            old_occ_id = trim_leading_zeros_int(J_STR[old_occ_id])
            if (old_occ_id != "0" && substr(old_occ_id, 1, 1) != "-") {
                if (old_occ_id !~ /^-/) new_occ = increment_decimal(old_occ_id)
            }
        }
        old_first_id = j_obj_get(rec, "first_seen_at")
        if (old_first_id != 0 && J_TYPE[old_first_id] == "string") first_val = J_STR[old_first_id]
        else first_val = now
        old_status_id = j_obj_get(rec, "status")
        if (old_status_id != 0 && J_TYPE[old_status_id] == "string" &&
            (J_STR[old_status_id] == "pending" || J_STR[old_status_id] == "submitted" ||
             J_STR[old_status_id] == "duplicate")) {
            status_val = J_STR[old_status_id]
        } else {
            status_val = "pending"
        }
        j_obj_set(rec, "fingerprint", j_new("string", fp))
        j_obj_set(rec, "category", j_new("string", F_CAT))
        j_obj_set(rec, "summary", j_new("string", F_SUM))
        j_obj_set(rec, "expected", j_new("string", F_EXP))
        j_obj_set(rec, "actual", j_new("string", F_ACT))
        j_obj_set(rec, "evidence", build_evidence_array())
        j_obj_set(rec, "mode", j_new("string", F_MODE))
        j_obj_set(rec, "target_profile", build_profile_node())
        j_obj_set(rec, "skill_version", j_new("string", SKILL_VERSION))
        j_obj_set(rec, "occurrences", j_new("number", new_occ))
        j_obj_set(rec, "first_seen_at", j_new("string", first_val))
        j_obj_set(rec, "last_seen_at", j_new("string", now))
        j_obj_set(rec, "status", j_new("string", status_val))
        if (j_obj_get(rec, "issue_url") == 0) j_obj_set(rec, "issue_url", j_new("null", ""))
        if (j_obj_get(rec, "issue_number") == 0) j_obj_set(rec, "issue_number", j_new("null", ""))
        if (j_obj_get(rec, "last_error") == 0) j_obj_set(rec, "last_error", j_new("null", ""))
        if (j_obj_get(rec, "last_attempt_at") == 0) j_obj_set(rec, "last_attempt_at", j_new("null", ""))
        if (j_obj_get(rec, "submitted_at") == 0) j_obj_set(rec, "submitted_at", j_new("null", ""))
        return rec
    }
    rec = new_record_node(fp, now)
    j_obj_set(root, fp, rec)
    return rec
}

function py_str_value(id,   t) {
    if (id == 0) return ""
    t = J_TYPE[id]
    if (t == "string") return J_STR[id]
    if (t == "bool") return (J_STR[id] == "true") ? "True" : "False"
    if (t == "number") return J_STR[id]
    if (t == "null") return "None"
    return node_to_py_str(id)
}

function record_py_str_default(rec, key, defval,   id) {
    id = j_obj_get(rec, key)
    if (id == 0) return defval
    return py_str_value(id)
}

function node_truthy(id,   t) {
    if (id == 0) return 0
    t = J_TYPE[id]
    if (t == "null") return 0
    if (t == "bool") return (J_STR[id] == "true")
    if (t == "number") return (J_STR[id] + 0 != 0)
    if (t == "string") return (J_STR[id] != "")
    if (t == "array" || t == "object") return (J_LEN[id] + 0 > 0)
    return 0
}

function record_truthy_str(rec, key,   id) {
    id = j_obj_get(rec, key)
    if (!node_truthy(id)) return ""
    return py_str_value(id)
}

function record_status_of(rec,   sid) {
    sid = j_obj_get(rec, "status")
    if (sid != 0 && J_TYPE[sid] == "string" &&
        (J_STR[sid] == "pending" || J_STR[sid] == "submitted" || J_STR[sid] == "duplicate"))
        return J_STR[sid]
    return "pending"
}

function record_occurrences_str(rec,   id, tok) {
    id = j_obj_get(rec, "occurrences")
    if (node_is_json_int(id)) {
        tok = trim_leading_zeros_int(J_STR[id])
        if (tok != "0" && substr(tok, 1, 1) != "-") return tok
    }
    return "1"
}

function record_occurrences_status_str(rec,   id, tok) {
    id = j_obj_get(rec, "occurrences")
    if (node_is_json_int(id)) {
        tok = trim_leading_zeros_int(J_STR[id])
        return tok
    }
    return "1"
}

function build_title_body(rec,   fp, summary_raw, summary_clean, title_part,
                          cat, ver, mode, ts, prof_json, prof_text, occ,
                          ev_lines, ev_n, ev_id, ev_count, i, child, item,
                          body, sum_text, exp_text, act_text,
                          cat_id, prof_id, ts_id) {
    fp = record_py_str_default(rec, "fingerprint", "")
    summary_raw = record_py_str_default(rec, "summary", "")
    summary_clean = clip(collapse_ws(sanitize_text(summary_raw)), 200)
    title_part = (summary_clean != "") ? summary_clean : "未提供摘要"
    ATT_TITLE = "[skill-feedback] " title_part " (" utf8_prefix(fp, 8) ")"
    cat = clip(sanitize_text(record_py_str_default(rec, "category", "other")), 60)
    ver = clip(sanitize_text(record_py_str_default(rec, "skill_version", "unknown")), 60)
    mode = clip(sanitize_text(record_py_str_default(rec, "mode", "other")), 30)
    ts_id = j_obj_get(rec, "last_seen_at")
    if (!node_truthy(ts_id)) ts_id = j_obj_get(rec, "first_seen_at")
    if (node_truthy(ts_id)) ts = clip(sanitize_text(py_str_value(ts_id)), 80)
    else ts = ""
    prof_id = j_obj_get(rec, "target_profile")
    if (prof_id == 0 || J_TYPE[prof_id] != "object") prof_json = "{}"
    else prof_json = json_sorted_dump(prof_id, "spaced", 0)
    prof_text = clip(sanitize_text(prof_json), 300)
    occ = record_occurrences_str(rec)
    ev_n = 0
    ev_id = j_obj_get(rec, "evidence")
    if (ev_id != 0 && J_TYPE[ev_id] == "array") {
        ev_count = J_LEN[ev_id] + 0
        if (ev_count > 15) ev_count = 15
        for (i = 1; i <= ev_count; i++) {
            child = J_CHILD[ev_id, i]
            if (J_TYPE[child] == "string") {
                item = clip(sanitize_text(J_STR[child]), 300)
                if (item != "") {
                    ev_n++
                    ev_lines[ev_n] = item
                }
            }
        }
    }
    sum_text = summary_clean
    if (sum_text == "") sum_text = "（未提供）"
    exp_text = clip(strip_ws(sanitize_text(record_py_str_default(rec, "expected", ""))), 1500)
    if (exp_text == "") exp_text = "（未提供）"
    act_text = clip(strip_ws(sanitize_text(record_py_str_default(rec, "actual", ""))), 1500)
    if (act_text == "") act_text = "（未提供）"
    body = "<!-- yang-skill-feedback-id: " fp " -->\n\n"
    body = body "## Skill 自反馈\n\n"
    body = body "- 类别: `" cat "`\n"
    body = body "- Skill 版本: `" ver "`\n"
    body = body "- 运行模式: `" mode "`\n"
    body = body "- 时间(UTC): `" ts "`\n"
    body = body "- 目标画像: `" prof_text "`\n"
    body = body "- 出现次数: `" occ "`\n\n"
    body = body "### 症状/摘要\n" sum_text "\n\n"
    body = body "### 期望\n" exp_text "\n\n"
    body = body "### 实际\n" act_text "\n\n"
    body = body "### 脱敏证据\n"
    if (ev_n == 0) {
        body = body "（无）\n"
    } else {
        for (i = 1; i <= ev_n; i++) body = body "- " ev_lines[i] "\n"
    }
    body = body "\n---\n"
    body = body "> 本 issue 由 yang-skill 自反馈机制生成，字段已自动脱敏；仅用于反馈 Skill 自身问题。\n"
    ATT_BODY = body
}

function run_gh_helper(args_file, stdin_arg, tag,   cmd) {
    GH_OUT = WORKDIR "/" tag ".out"
    GH_ERR = WORKDIR "/" tag ".err"
    GH_RC = WORKDIR "/" tag ".rc"
    cmd = "sh " sh_quote(CORE_SH) " __gh_run " sh_quote(args_file) " " sh_quote(stdin_arg) " " \
          sh_quote(GH_OUT) " " sh_quote(GH_ERR) " " sh_quote(GH_RC) " 20"
    system(cmd)
}

function gh_rc_value(   ok, tok) {
    ok = slurp_file(GH_RC)
    if (!ok) return 125
    tok = strip_ws(SLURP)
    if (tok == "") return 125
    return tok + 0
}

function gh_error_text(prefix,   err_txt, out_txt, src, detail, dummy) {
    slurp_file(GH_ERR)
    err_txt = SLURP
    slurp_file(GH_OUT)
    out_txt = SLURP
    if (err_txt != "") src = err_txt
    else src = out_txt
    detail = sanitize_error(strip_ws(src))
    if (detail != "") return prefix ": " detail
    return prefix
}

function extract_issue_fields(item, repo,   uid, url, nid, num, num_ok, tok,
                              scan, rel, abs, p, q) {
    uid = j_obj_get(item, "url")
    if (uid != 0 && J_TYPE[uid] == "string") url = strip_ws(J_STR[uid])
    else url = ""
    num = ""
    num_ok = 0
    nid = j_obj_get(item, "number")
    if (nid != 0) {
        if (J_TYPE[nid] == "string" && J_STR[nid] != "" && J_STR[nid] ~ /^[0-9]+$/) {
            num = decimal_canonical(J_STR[nid])
            num_ok = 1
        } else if (node_is_json_int(nid)) {
            num = trim_leading_zeros_int(J_STR[nid])
            num_ok = 1
        }
    }
    if (url == "" && num_ok)
        url = "https://github.com/" repo "/issues/" num
    if (url != "" && !num_ok) {
        scan = 1
        while ((rel = index(substr(url, scan), "/issues/")) > 0) {
            abs = scan + rel - 1
            p = abs + 8
            q = p
            while (q <= length(url) && substr(url, q, 1) ~ /^[0-9]$/) q++
            if (q > p) {
                num = decimal_canonical(substr(url, p, q - p))
                num_ok = 1
                break
            }
            scan = abs + 1
        }
    }
    GH_DUP_URL = url
    GH_DUP_URL_NULL = (url == "")
    GH_DUP_NUM = num
    GH_DUP_NUM_NULL = (!num_ok)
}

function gh_list_issues(repo, search, fp,   args, rc, data, root, i, n, item,
                        body_id, marker, rel) {
    GH_ERROR = ""
    GH_DUP_FOUND = 0
    GH_DUP_URL = ""
    GH_DUP_URL_NULL = 1
    GH_DUP_NUM = ""
    GH_DUP_NUM_NULL = 1
    args = "issue\nlist\n--repo\n" repo "\n--state\nall\n"
    if (search != "") args = args "--search\n" search "\n--limit\n50\n"
    else args = args "--limit\n1000\n"
    args = args "--json\nnumber,url,body\n"
    write_text(WORKDIR "/gh_list.args", args)
    run_gh_helper(WORKDIR "/gh_list.args", "-", "gh_list")
    rc = gh_rc_value()
    if (rc != 0) {
        GH_ERROR = gh_error_text("gh issue list 失败")
        return 0
    }
    slurp_file(GH_OUT)
    data = SLURP
    if (data == "") data = "[]"
    root = j_parse(data)
    if (root == 0) {
        GH_ERROR = "gh issue list 输出无法解析为 JSON"
        return 0
    }
    if (J_TYPE[root] != "array") {
        GH_ERROR = "gh issue list 输出格式异常"
        return 0
    }
    marker = "<!-- yang-skill-feedback-id: " fp " -->"
    n = J_LEN[root] + 0
    for (i = 1; i <= n; i++) {
        item = J_CHILD[root, i]
        if (J_TYPE[item] != "object") continue
        body_id = j_obj_get(item, "body")
        if (body_id != 0 && J_TYPE[body_id] == "string" && index(J_STR[body_id], marker) > 0) {
            GH_DUP_FOUND = 1
            extract_issue_fields(item, repo)
            return 1
        }
    }
    return 0
}

function gh_create_issue(repo, title, body,   args, rc, out, pat, matched, p,
                         num) {
    GH_ERROR = ""
    GH_CREATE_URL = ""
    GH_CREATE_NUM = ""
    args = "issue\ncreate\n--repo\n" repo "\n--title\n" title "\n--body-file\n-\n"
    write_text(WORKDIR "/gh_create.args", args)
    write_text(WORKDIR "/gh_create.stdin", body)
    run_gh_helper(WORKDIR "/gh_create.args", WORKDIR "/gh_create.stdin", "gh_create")
    rc = gh_rc_value()
    if (rc != 0) {
        GH_ERROR = gh_error_text("gh issue create 失败")
        return 0
    }
    slurp_file(GH_OUT)
    out = SLURP
    pat = "https?://[^[:space:]<>]+/issues/[0-9]+"
    if (!match(out, pat)) {
        GH_ERROR = "无法从 gh issue create 输出解析 issue URL"
        return 0
    }
    matched = substr(out, RSTART, RLENGTH)
    p = 0
    rel = 1
    while ((rel = index(substr(matched, p + 1), "/issues/")) > 0) {
        p = p + rel + 7
    }
    if (p == 0) {
        GH_ERROR = "无法从 gh issue create 输出解析 issue URL"
        return 0
    }
    num = substr(matched, p + 1)
    if (num !~ /^[0-9]+$/) {
        GH_ERROR = "无法从 gh issue create 输出解析 issue URL"
        return 0
    }
    GH_CREATE_URL = matched
    GH_CREATE_NUM = decimal_canonical(num)
    return 1
}

function submitted_at_date_matches(val, today) {
    if (!is_valid_iso_datetime(val)) return 0
    return substr(val, 1, 10) == today
}

function count_submitted_today(root,   n, i, key, rec, sid, subid, val, today, cnt) {
    today = substr(NOW_TS, 1, 10)
    cnt = 0
    n = J_LEN[root] + 0
    for (i = 1; i <= n; i++) {
        key = J_KEY[root, i]
        rec = J_MAP[root, key]
        if (J_TYPE[rec] != "object") continue
        sid = j_obj_get(rec, "status")
        if (sid == 0 || J_TYPE[sid] != "string" || J_STR[sid] != "submitted") continue
        subid = j_obj_get(rec, "submitted_at")
        if (subid == 0 || J_TYPE[subid] != "string") continue
        val = J_STR[subid]
        if (submitted_at_date_matches(val, today)) cnt++
    }
    return cnt
}

function reset_update_flags() {
    UPD_STATUS_SET = 0; UPD_STATUS = ""
    UPD_URL_SET = 0; UPD_URL_NULL = 1; UPD_URL = ""
    UPD_NUM_SET = 0; UPD_NUM_NULL = 1; UPD_NUM = ""
    UPD_ERR_SET = 0; UPD_ERR_NULL = 1; UPD_ERR = ""
    UPD_ATTEMPT_SET = 0; UPD_ATTEMPT = ""
    UPD_SUBMITTED_SET = 0; UPD_SUBMITTED = ""
}

function attempt_for_record(rec, today_submitted,   status, rfp, search) {
    reset_update_flags()
    status = record_status_of(rec)
    # Only records whose raw status is exactly "pending" are attempted.
    sid = j_obj_get(rec, "status")
    if (sid == 0 || J_TYPE[sid] != "string" || J_STR[sid] != "pending") return
    if (!CFG_AUTO) {
        UPD_ERR_SET = 1
        UPD_ERR_NULL = 0
        UPD_ERR = "自动提交未启用(auto_submit=false)；请运行 setup --enable-auto 授权，或稍后运行 flush 重试。"
        return
    }
    if (!GH_AVAILABLE) {
        UPD_ERR_SET = 1
        UPD_ERR_NULL = 0
        UPD_ERR = "未找到 gh CLI；已保留本地待提交"
        return
    }
    UPD_ATTEMPT_SET = 1
    UPD_ATTEMPT = NOW_TS
    rfp = record_get_py_str(rec, "fingerprint", "")
    if (rfp != "") search = "\"" utf8_prefix(rfp, 8) "\" in:title"
    else search = ""
    gh_list_issues(CFG_REPO, search, rfp)
    if (GH_ERROR != "") {
        UPD_ERR_SET = 1
        UPD_ERR_NULL = 0
        UPD_ERR = sanitize_error(GH_ERROR)
        return
    }
    if (GH_DUP_FOUND) {
        UPD_STATUS_SET = 1
        UPD_STATUS = "duplicate"
        UPD_URL_SET = 1
        UPD_URL_NULL = GH_DUP_URL_NULL
        UPD_URL = GH_DUP_URL
        UPD_NUM_SET = 1
        UPD_NUM_NULL = GH_DUP_NUM_NULL
        UPD_NUM = GH_DUP_NUM
        UPD_ERR_SET = 1
        UPD_ERR_NULL = 1
        UPD_ERR = ""
        return
    }
    if (today_submitted + 0 >= CFG_MAX + 0) {
        UPD_ERR_SET = 1
        UPD_ERR_NULL = 0
        UPD_ERR = "已达到每日提交上限（" CFG_MAX " 条）；已保留本地待提交"
        return
    }
    gh_create_issue(CFG_REPO, ATT_TITLE, ATT_BODY)
    if (GH_ERROR != "") {
        UPD_ERR_SET = 1
        UPD_ERR_NULL = 0
        UPD_ERR = sanitize_error(GH_ERROR)
        return
    }
    UPD_STATUS_SET = 1
    UPD_STATUS = "submitted"
    UPD_URL_SET = 1
    UPD_URL_NULL = 0
    UPD_URL = GH_CREATE_URL
    UPD_NUM_SET = 1
    UPD_NUM_NULL = 0
    UPD_NUM = GH_CREATE_NUM
    UPD_SUBMITTED_SET = 1
    UPD_SUBMITTED = NOW_TS
    UPD_ERR_SET = 1
    UPD_ERR_NULL = 1
    UPD_ERR = ""
}

function apply_attempt_updates(rec) {
    if (UPD_STATUS_SET) j_obj_set(rec, "status", j_new("string", UPD_STATUS))
    if (UPD_URL_SET) {
        if (UPD_URL_NULL) j_obj_set(rec, "issue_url", j_new("null", ""))
        else j_obj_set(rec, "issue_url", j_new("string", UPD_URL))
    }
    if (UPD_NUM_SET) {
        if (UPD_NUM_NULL) j_obj_set(rec, "issue_number", j_new("null", ""))
        else j_obj_set(rec, "issue_number", j_new("number", UPD_NUM))
    }
    if (UPD_ERR_SET) {
        if (UPD_ERR_NULL) j_obj_set(rec, "last_error", j_new("null", ""))
        else j_obj_set(rec, "last_error", j_new("string", UPD_ERR))
    }
    if (UPD_ATTEMPT_SET) j_obj_set(rec, "last_attempt_at", j_new("string", UPD_ATTEMPT))
    if (UPD_SUBMITTED_SET) j_obj_set(rec, "submitted_at", j_new("string", UPD_SUBMITTED))
}

function record_issue_url(rec,   id, t) {
    id = j_obj_get(rec, "issue_url")
    if (id == 0) return ""
    t = J_TYPE[id]
    if (t == "string") return J_STR[id]
    if (t == "null") return ""
    if (t == "bool") return (J_STR[id] == "true") ? "True" : ""
    if (t == "number") return (J_STR[id] + 0 == 0) ? "" : J_STR[id]
    if (J_LEN[id] == 0) return ""
    return node_to_py_str(id)
}

function record_last_error(rec,   id) {
    id = j_obj_get(rec, "last_error")
    if (id == 0) return ""
    if (J_TYPE[id] == "string") return J_STR[id]
    if (J_TYPE[id] == "null") return ""
    if (J_TYPE[id] == "bool") return (J_STR[id] == "true") ? "True" : ""
    if (J_TYPE[id] == "number") return (J_STR[id] + 0 == 0) ? "" : J_STR[id]
    if (J_LEN[id] == 0) return ""
    return node_to_py_str(id)
}

function run_report_dry(   rec) {
    load_fields_file()
    load_skill_version()
    FINGERPRINT = ENVIRON["YANG_FINGERPRINT"]
    j_init_all()
    rec = new_record_node(FINGERPRINT, NOW_TS)
    build_title_body(rec)
    printf "%s\n\n%s", ATT_TITLE, ATT_BODY
}

function run_report_main(   root, rec, today, rec2, status, occ, url, lerr) {
    load_fields_file()
    load_skill_version()
    load_config()
    FINGERPRINT = ENVIRON["YANG_FINGERPRINT"]
    root = load_records_strict()
    rec = upsert_report_record(root, FINGERPRINT, NOW_TS)
    today = count_submitted_today(root)
    RECORDS_STR = j_dump(root, "pretty", 0) "\n"
    build_title_body(rec)
    attempt_for_record(rec, today)
    root = j_parse(RECORDS_STR)
    rec2 = j_obj_get(root, FINGERPRINT)
    if (rec2 != 0 && J_TYPE[rec2] == "object") apply_attempt_updates(rec2)
    RECORDS_STR = j_dump(root, "pretty", 0) "\n"
    write_text(ENVIRON["YANG_RECORDS_TMP"], RECORDS_STR)
    write_text(WORKDIR "/save.flag", "1")
    status = record_status_of(rec2)
    occ = record_occurrences_str(rec2)
    url = record_issue_url(rec2)
    lerr = record_last_error(rec2)
    printf "反馈状态: %s\n", status
    printf "指纹: %s\n", FINGERPRINT
    printf "出现次数: %s\n", occ
    if (url != "") printf "Issue: %s\n", url
    if (status == "pending" && lerr != "")
        printf "说明: %s\n", sanitize_error(lerr)
}

# --------------------------------------------------------------------------
# flush modes
# --------------------------------------------------------------------------

function collect_pending_keys(root,   i, n, key, rec, sid) {
    PK_N = 0
    n = J_LEN[root] + 0
    for (i = 1; i <= n; i++) {
        key = J_KEY[root, i]
        rec = J_MAP[root, key]
        if (J_TYPE[rec] != "object") continue
        sid = j_obj_get(rec, "status")
        if (sid != 0 && J_TYPE[sid] == "string" && J_STR[sid] == "pending") {
            PK_N++
            PK[PK_N] = key
        }
    }
}

function run_flush_dry(   root, i, rec) {
    root = load_records_strict()
    collect_pending_keys(root)
    if (PK_N == 0) {
        printf "没有待提交反馈。\n"
        return
    }
    for (i = 1; i <= PK_N; i++) {
        rec = j_obj_get(root, PK[i])
        build_title_body(rec)
        if (i == 1) printf "%s\n\n%s", ATT_TITLE, ATT_BODY
        else printf "\n%s\n\n%s", ATT_TITLE, ATT_BODY
    }
}

function run_flush_main(   root, i, key, rec, rec2, before, after, today,
                          submitted_n, duplicate_n, remaining_n) {
    load_config()
    root = load_records_strict()
    collect_pending_keys(root)
    if (PK_N == 0) {
        printf "没有待提交反馈。\n"
        return
    }
    if (!CFG_AUTO) {
        printf "自动提交未启用(auto_submit=false)，保留 %d 条 pending。运行 setup --enable-auto 授权。\n", PK_N
        return
    }
    RECORDS_STR = j_dump(root, "pretty", 0) "\n"
    submitted_n = 0
    duplicate_n = 0
    remaining_n = 0
    for (i = 1; i <= PK_N; i++) {
        key = PK[i]
        root = j_parse(RECORDS_STR)
        rec = j_obj_get(root, key)
        if (rec == 0 || J_TYPE[rec] != "object") {
            remaining_n++
            continue
        }
        before = record_status_of(rec)
        today = count_submitted_today(root)
        build_title_body(rec)
        attempt_for_record(rec, today)
        root = j_parse(RECORDS_STR)
        rec2 = j_obj_get(root, key)
        after = before
        if (rec2 != 0 && J_TYPE[rec2] == "object") {
            apply_attempt_updates(rec2)
            after = record_status_of(rec2)
            RECORDS_STR = j_dump(root, "pretty", 0) "\n"
        }
        if (after == "submitted" && before != "submitted") submitted_n++
        else if (after == "duplicate" && before != "duplicate") duplicate_n++
        if (after == "pending") remaining_n++
    }
    write_text(ENVIRON["YANG_RECORDS_TMP"], RECORDS_STR)
    write_text(WORKDIR "/save.flag", "1")
    printf "flush 完成: submitted=%d duplicate=%d pending=%d\n", submitted_n, duplicate_n, remaining_n
}

# --------------------------------------------------------------------------
# BEGIN dispatch
# --------------------------------------------------------------------------
BEGIN {
    init_static()
    init_context()
    if (mode == "print-error") {
        if (slurp_file(ENVIRON["YANG_ERR_FILE"])) {
            printf "%s\n", sanitize_error(SLURP)
        } else {
            printf "\n"
        }
        exit 0
    }
    if (mode == "config-max") {
        load_config()
        printf "%s\n", CFG_MAX
        exit 0
    }
    if (mode == "status") {
        run_status()
        exit 0
    }
    if (mode == "report-prepare") {
        if (ENVIRON["YANG_REPORT_JSON"] == "1") prepare_report_json()
        else prepare_report_flags()
        exit 0
    }
    if (mode == "report-dry") {
        run_report_dry()
        exit 0
    }
    if (mode == "report-main") {
        run_report_main()
        exit 0
    }
    if (mode == "flush-dry") {
        run_flush_dry()
        exit 0
    }
    if (mode == "flush-main") {
        run_flush_main()
        exit 0
    }
    printf "%s\n", "操作失败: 未实现模式" > "/dev/stderr"
    exit 1
}
