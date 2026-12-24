# POSIX awk implementation of notify_state.py (pure POSIX awk, no gawk extensions).
# Run with LC_ALL=C through notify_state.core.sh.

BEGIN {
    NARGS = ARGC - 1
    for (i = 1; i < ARGC; i++) ARGS[i] = ARGV[i]
    ARGC = 1
    BOM = sprintf("%c%c%c", 239, 187, 191)

    split("", PROFILE_ALLOWED)
    PROFILE_ALLOWED["source_kind"] = 1
    PROFILE_ALLOWED["locator"] = 1
    PROFILE_ALLOWED["title_field"] = 1
    PROFILE_ALLOWED["completion_field"] = 1
    PROFILE_ALLOWED["completion_kind"] = 1
    PROFILE_ALLOWED["completion_value"] = 1
    PROFILE_ALLOWED["notes"] = 1
    PROFILE_ALLOWED["system_url"] = 1
    PROFILE_ALLOWED["notified_record_ids"] = 1
    PROFILE_ALLOWED["created_at"] = 1
    PROFILE_ALLOWED["updated_at"] = 1

    ALLOWED_URL_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~:/?#@!$&*+,;=%-"
    ALNUM_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
    ALPHA_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    DIGIT_CHARS = "0123456789"
    SCHEME_EXTRA = "+.-"

    parse_cli()
    dispatch()
    exit 0
}

# ---------------------------------------------------------------------------
# Error / output helpers
# ---------------------------------------------------------------------------

function emit_error(msg,   root) {
    j_init_all()
    root = j_new("object", "")
    j_obj_set(root, "ok", j_new("bool", "false"))
    j_obj_set(root, "error", j_new("string", msg))
    print j_dump(root, "spaced", 0) > "/dev/stderr"
    exit 2
}

function fail_msg(msg) {
    emit_error(msg)
}

function fail_state(msg) {
    emit_error(msg)
}

function fail_input(detail) {
    emit_error("无法读取输入: " detail)
}

function print_result(root) {
    print j_dump(root, "spaced", 0)
    exit 0
}

function n_str(s) { return j_new("string", s) }
function n_num(n) { return j_new("number", sprintf("%d", n)) }
function n_bool(b) { return j_new("bool", b ? "true" : "false") }
function n_null() { return j_new("null", "") }
function n_obj() { return j_new("object", "") }
function n_arr() { return j_new("array", "") }

function arr_from_list(list, n,   arr, i) {
    arr = n_arr()
    for (i = 1; i <= n; i++) j_arr_add(arr, n_str(list[i]))
    return arr
}

# ---------------------------------------------------------------------------
# UTF-8 / string helpers (LC_ALL=C byte semantics)
# ---------------------------------------------------------------------------

function u8_byte(ch) {
    return j_ord(ch)
}

function u8_next(s, pos,   b1, b2, b3, b4, cp, len) {
    len = length(s)
    b1 = u8_byte(substr(s, pos, 1))
    if (b1 < 128) { U8_WIDTH = 1; return b1 }
    if (b1 >= 192 && b1 <= 223 && (pos + 1) <= len) {
        b2 = u8_byte(substr(s, pos + 1, 1))
        if (b2 >= 128 && b2 <= 191) {
            U8_WIDTH = 2
            return (b1 - 192) * 64 + (b2 - 128)
        }
    }
    if (b1 >= 224 && b1 <= 239 && (pos + 2) <= len) {
        b2 = u8_byte(substr(s, pos + 1, 1))
        b3 = u8_byte(substr(s, pos + 2, 1))
        if (b2 >= 128 && b2 <= 191 && b3 >= 128 && b3 <= 191) {
            U8_WIDTH = 3
            return (b1 - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
        }
    }
    if (b1 >= 240 && b1 <= 247 && (pos + 3) <= len) {
        b2 = u8_byte(substr(s, pos + 1, 1))
        b3 = u8_byte(substr(s, pos + 2, 1))
        b4 = u8_byte(substr(s, pos + 3, 1))
        if (b2 >= 128 && b2 <= 191 && b3 >= 128 && b3 <= 191 && b4 >= 128 && b4 <= 191) {
            U8_WIDTH = 4
            cp = (b1 - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128)
            return cp
        }
    }
    U8_WIDTH = 1
    return b1
}

function py_isspace_cp(cp) {
    if (cp >= 9 && cp <= 13) return 1
    if (cp >= 28 && cp <= 32) return 1
    if (cp == 133 || cp == 160 || cp == 5760) return 1
    if (cp >= 8192 && cp <= 8202) return 1
    if (cp == 8232 || cp == 8233 || cp == 8239 || cp == 8287 || cp == 12288) return 1
    return 0
}

function py_trim(s,   len, pos, cp, w, ws, firstStart, lastEnd) {
    len = length(s)
    if (len == 0) return ""
    pos = 1
    firstStart = 0
    lastEnd = 0
    while (pos <= len) {
        cp = u8_next(s, pos)
        w = U8_WIDTH
        ws = py_isspace_cp(cp)
        if (!ws) {
            if (firstStart == 0) firstStart = pos
            lastEnd = pos + w - 1
        }
        pos += w
    }
    if (firstStart == 0) return ""
    return substr(s, firstStart, lastEnd - firstStart + 1)
}

function py_cp_len(s,   len, pos, cp, w, count) {
    len = length(s)
    pos = 1
    count = 0
    while (pos <= len) {
        cp = u8_next(s, pos)
        w = U8_WIDTH
        pos += w
        count++
    }
    return count
}

function lower_ascii(s,   out, i, n, b) {
    out = ""
    n = length(s)
    for (i = 1; i <= n; i++) {
        b = u8_byte(substr(s, i, 1))
        if (b >= 65 && b <= 90) out = out sprintf("%c", b + 32)
        else out = out substr(s, i, 1)
    }
    return out
}

function is_ascii_alnum(ch) {
    if (length(ch) != 1) return 0
    return (index(ALNUM_CHARS, ch) > 0)
}

function is_ascii_alpha(ch) {
    if (length(ch) != 1) return 0
    return (index(ALPHA_CHARS, ch) > 0)
}

function is_ascii_digit(ch) {
    if (length(ch) != 1) return 0
    return (index(DIGIT_CHARS, ch) > 0)
}

function is_json_blank(s,   i, n, ch) {
    n = length(s)
    for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        if (ch != " " && ch != "\t" && ch != "\r" && ch != "\n") return 0
    }
    return 1
}

# ---------------------------------------------------------------------------
# JSON node helpers (on json.awk node ids; id 0 means missing)
# ---------------------------------------------------------------------------

function is_obj(id) { return (id != 0 && J_TYPE[id] == "object") }
function is_arr(id) { return (id != 0 && J_TYPE[id] == "array") }
function is_str(id) { return (id != 0 && J_TYPE[id] == "string") }
function is_bool(id) { return (id != 0 && J_TYPE[id] == "bool") }

function obj_has(id, key) {
    if (id == 0 || J_TYPE[id] != "object") return 0
    return ((id SUBSEP key) in J_MAP)
}

function node_get(id, key) {
    if (id == 0 || J_TYPE[id] != "object") return 0
    if ((id SUBSEP key) in J_MAP) return J_MAP[id, key]
    return 0
}

function node_str_eq(id, key, value) {
    child = node_get(id, key)
    if (child == 0 || J_TYPE[child] != "string") return 0
    return (J_STR[child] == value)
}

function node_is_str_value(id, value) {
    if (id == 0 || J_TYPE[id] != "string") return 0
    return (J_STR[id] == value)
}

function node_is_nonempty_string_node(id) {
    return (id != 0 && J_TYPE[id] == "string" && J_STR[id] != "")
}

function node_nonempty(id, name,   value) {
    if (id == 0 || J_TYPE[id] != "string") fail_msg(name " 必须是非空字符串")
    value = py_trim(J_STR[id])
    if (value == "") fail_msg(name " 必须是非空字符串")
    return value
}

function node_optional_str(id, name,   value) {
    if (id == 0 || J_TYPE[id] == "null") return ""
    if (J_TYPE[id] != "string") fail_msg(name " 必须是字符串")
    value = py_trim(J_STR[id])
    return value
}

function node_truthy(id) {
    if (id == 0 || J_TYPE[id] == "null") return 0
    if (J_TYPE[id] == "bool") return (J_STR[id] == "true")
    if (J_TYPE[id] == "string") return (J_STR[id] != "")
    if (J_TYPE[id] == "number") return ((J_STR[id] + 0) != 0)
    if (J_TYPE[id] == "array" || J_TYPE[id] == "object") return (J_LEN[id] > 0)
    return 0
}

function sort_strings(arr, n,   i, j, cur) {
    for (i = 2; i <= n; i++) {
        cur = arr[i]
        j = i - 1
        while (j >= 1 && arr[j] > cur) {
            arr[j + 1] = arr[j]
            j--
        }
        arr[j + 1] = cur
    }
}

function arr_contains_str(arr, n, value,   i) {
    for (i = 1; i <= n; i++) {
        if (arr[i] == value) return 1
    }
    return 0
}

# ---------------------------------------------------------------------------
# CSV splitting (_split_csv)
# ---------------------------------------------------------------------------

function add_csv_value(raw, outArr,   cleaned) {
    cleaned = py_trim(raw)
    if (cleaned != "" && !(cleaned in CSV_SEEN)) {
        CSV_SEEN[cleaned] = 1
        CSV_COUNT++
        outArr[CSV_COUNT] = cleaned
    }
}

function split_csv_node(nodeId, outArr,   i, child, raw, partsN, parts) {
    split("", outArr)
    split("", CSV_SEEN)
    CSV_COUNT = 0
    if (nodeId == 0 || J_TYPE[nodeId] == "null") return 0
    if (J_TYPE[nodeId] == "array") {
        for (i = 1; i <= J_LEN[nodeId]; i++) {
            child = J_CHILD[nodeId, i]
            if (J_TYPE[child] != "string") fail_msg("列表项必须是字符串")
            add_csv_value(J_STR[child], outArr)
        }
    } else if (J_TYPE[nodeId] == "string") {
        partsN = split(J_STR[nodeId], parts, ",")
        for (i = 1; i <= partsN; i++) add_csv_value(parts[i], outArr)
    } else if (J_TYPE[nodeId] == "bool") {
        raw = (J_STR[nodeId] == "true") ? "True" : "False"
        partsN = split(raw, parts, ",")
        for (i = 1; i <= partsN; i++) add_csv_value(parts[i], outArr)
    } else if (J_TYPE[nodeId] == "number") {
        raw = J_STR[nodeId]
        partsN = split(raw, parts, ",")
        for (i = 1; i <= partsN; i++) add_csv_value(parts[i], outArr)
    } else if (J_TYPE[nodeId] == "object") {
        raw = j_dump(nodeId, "spaced", 0)
        partsN = split(raw, parts, ",")
        for (i = 1; i <= partsN; i++) add_csv_value(parts[i], outArr)
    } else {
        return 0
    }
    return CSV_COUNT
}

function split_csv_string(text, outArr,   partsN, parts, i) {
    split("", outArr)
    split("", CSV_SEEN)
    CSV_COUNT = 0
    partsN = split(text, parts, ",")
    for (i = 1; i <= partsN; i++) add_csv_value(parts[i], outArr)
    return CSV_COUNT
}

# ---------------------------------------------------------------------------
# Validation: target, URL, profile
# ---------------------------------------------------------------------------

function valid_scheme(prefix,   i, n, ch) {
    n = length(prefix)
    if (n == 0) return 0
    if (!is_ascii_alpha(substr(prefix, 1, 1))) return 0
    for (i = 2; i <= n; i++) {
        ch = substr(prefix, i, 1)
        if (!is_ascii_alnum(ch) && index(SCHEME_EXTRA, ch) == 0) return 0
    }
    return 1
}

function url_chars_allowed(url,   i, n) {
    n = length(url)
    for (i = 1; i <= n; i++) {
        if (index(ALLOWED_URL_CHARS, substr(url, i, 1)) == 0) return 0
    }
    return 1
}

function find_first_of(s, chars,   i, n, ch) {
    n = length(s)
    for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        if (index(chars, ch) > 0) return i
    }
    return 0
}

function sensitive_query(lq,   i, n, t, tn, tokensN, tokens, prev) {
    tokens[1] = "access_token"
    tokens[2] = "token"
    tokens[3] = "password"
    tokens[4] = "passwd"
    tokens[5] = "secret"
    tokens[6] = "signature"
    tokensN = 6
    n = length(lq)
    for (i = 1; i <= n; i++) {
        if (i == 1 || substr(lq, i - 1, 1) == "?" || substr(lq, i - 1, 1) == "&") {
            for (t = 1; t <= tokensN; t++) {
                tn = length(tokens[t])
                if (substr(lq, i, tn) == tokens[t] && substr(lq, i + tn, 1) == "=") return 1
            }
        }
    }
    return 0
}

function validate_system_url(nodeId, name,   url, colon, prefix, scheme, rest, after, delim, netloc, remaining, colonInNetloc, hostPart, beforeHash, hashPos, queryPos, query, lq, badPrefix) {
    if (nodeId == 0 || J_TYPE[nodeId] == "null") return ""
    if (J_TYPE[nodeId] != "string") fail_msg(name " 必须是字符串")
    url = py_trim(J_STR[nodeId])
    if (url == "") return ""
    if (py_cp_len(url) > 500) fail_msg(name " 超过 500 字符上限")
    if (!url_chars_allowed(url)) fail_msg(name " 含有不允许的字符，必须是规范的 http(s) 链接")

    colon = index(url, ":")
    scheme = ""
    rest = url
    if (colon > 1) {
        prefix = substr(url, 1, colon - 1)
        if (valid_scheme(prefix)) {
            scheme = lower_ascii(prefix)
            rest = substr(url, colon + 1)
        }
    }
    badPrefix = name " 必须是 http:// 或 https:// 开头的系统访问地址，且不能包含账号密码"
    if ((scheme != "http" && scheme != "https") || substr(rest, 1, 2) != "//") fail_msg(badPrefix)
    after = substr(rest, 3)
    delim = find_first_of(after, "/?#")
    if (delim > 0) {
        netloc = substr(after, 1, delim - 1)
        remaining = substr(after, delim)
    } else {
        netloc = after
        remaining = ""
    }
    if (netloc == "" || index(netloc, "@") > 0) fail_msg(badPrefix)
    colonInNetloc = index(netloc, ":")
    if (colonInNetloc > 0) hostPart = substr(netloc, 1, colonInNetloc - 1)
    else hostPart = netloc
    if (hostPart == "") fail_msg(badPrefix)

    beforeHash = remaining
    hashPos = index(remaining, "#")
    if (hashPos > 0) beforeHash = substr(remaining, 1, hashPos - 1)
    query = ""
    queryPos = index(beforeHash, "?")
    if (queryPos > 0) query = substr(beforeHash, queryPos + 1)
    lq = lower_ascii(query)
    if (sensitive_query(lq)) fail_msg(name " 不能包含令牌、密码或签名参数")
    return url
}

function safe_id(value,   i, n, ch) {
    if (value == "") return 0
    n = length(value)
    for (i = 1; i <= n; i++) {
        ch = substr(value, i, 1)
        if (!is_ascii_alnum(ch) && ch != "_" && ch != "-") return 0
    }
    return 1
}

function valid_origin_label(label,   n, i, ch) {
    n = length(label)
    if (n == 0) return 0
    ch = substr(label, 1, 1)
    if (!is_ascii_alnum(ch)) return 0
    ch = substr(label, n, 1)
    if (!is_ascii_alnum(ch)) return 0
    for (i = 2; i < n; i++) {
        ch = substr(label, i, 1)
        if (!is_ascii_alnum(ch) && ch != "-") return 0
    }
    return 1
}

function valid_origin(value,   host, labels, labelN, cur, i, n, ch, idx, lowerHost, suffixN, suffixes, s, suf) {
    if (substr(value, 1, 8) != "https://") return 0
    host = substr(value, 9)
    if (host == "") return 0
    split("", labels)
    cur = ""
    labelN = 0
    n = length(host)
    for (i = 1; i <= n; i++) {
        ch = substr(host, i, 1)
        if (ch == ".") {
            labelN++
            labels[labelN] = cur
            cur = ""
        } else {
            cur = cur ch
        }
    }
    labelN++
    labels[labelN] = cur
    if (labelN < 2) return 0
    for (i = 1; i <= labelN; i++) {
        if (!valid_origin_label(labels[i])) return 0
    }
    lowerHost = lower_ascii(host)
    suffixes[1] = "feishu.cn"
    suffixes[2] = "larksuite.com"
    suffixes[3] = "larkoffice.com"
    suffixN = 3
    for (s = 1; s <= suffixN; s++) {
        suf = suffixes[s]
        if (lowerHost == suf) return 1
        if (length(lowerHost) > length(suf) && substr(lowerHost, length(lowerHost) - length(suf)) == "." suf) return 1
    }
    return 0
}

function profile_loc_get(key) {
    if (!(key in CFG_LOC_SEEN)) return ""
    return CFG_LOC_VALS[CFG_LOC_SEEN[key]]
}

function validate_profile_config(root,   i, n, key, extraN, extra, joined, j, src, locRaw, rawKey, trimmedKey, rawValNode, trimmedVal, idx, kindNode, kind, valueNode, tmp) {
    if (!is_obj(root)) fail_msg("profile 必须是 JSON 对象")

    extraN = 0
    for (i = 1; i <= J_LEN[root]; i++) {
        key = J_KEY[root, i]
        if (!(key in PROFILE_ALLOWED)) {
            extraN++
            extra[extraN] = key
        }
    }
    if (extraN > 0) {
        sort_strings(extra, extraN)
        joined = extra[1]
        for (j = 2; j <= extraN; j++) joined = joined ", " extra[j]
        fail_msg("profile 包含未知字段: " joined)
    }

    CFG_SOURCE_KIND = node_nonempty(node_get(root, "source_kind"), "source_kind")

    split("", CFG_LOC_KEYS)
    split("", CFG_LOC_VALS)
    split("", CFG_LOC_SEEN)
    CFG_LOC_N = 0
    locRaw = 0
    if (obj_has(root, "locator")) locRaw = node_get(root, "locator")
    if (locRaw != 0 && J_TYPE[locRaw] == "null") locRaw = 0
    if (locRaw != 0 && J_TYPE[locRaw] != "object") fail_msg("locator 必须是对象")
    if (locRaw != 0) {
        for (i = 1; i <= J_LEN[locRaw]; i++) {
            rawKey = J_KEY[locRaw, i]
            trimmedKey = py_trim(rawKey)
            if (trimmedKey == "") fail_msg("locator 的键必须是非空字符串")
            rawValNode = J_MAP[locRaw, rawKey]
            if (J_TYPE[rawValNode] != "string") fail_msg("locator." rawKey " 必须是字符串")
            trimmedVal = py_trim(J_STR[rawValNode])
            if (trimmedVal != "") {
                if (trimmedKey in CFG_LOC_SEEN) {
                    idx = CFG_LOC_SEEN[trimmedKey]
                    CFG_LOC_VALS[idx] = trimmedVal
                } else {
                    CFG_LOC_N++
                    CFG_LOC_KEYS[CFG_LOC_N] = trimmedKey
                    CFG_LOC_VALS[CFG_LOC_N] = trimmedVal
                    CFG_LOC_SEEN[trimmedKey] = CFG_LOC_N
                }
            }
        }
    }

    if (CFG_SOURCE_KIND == "base") {
        if (!("base_token" in CFG_LOC_SEEN)) fail_msg("source_kind=base 时 locator 必须包含 base_token")
        if (!("table_id" in CFG_LOC_SEEN)) fail_msg("source_kind=base 时 locator 必须包含 table_id")
        if ("origin" in CFG_LOC_SEEN && !valid_origin(profile_loc_get("origin"))) {
            fail_msg("locator.origin 必须是 https://<飞书租户域名>（仅协议与域名，不含路径或查询参数）")
        }
        if ("view_id" in CFG_LOC_SEEN && !safe_id(profile_loc_get("view_id"))) {
            fail_msg("locator.view_id 只能包含字母、数字、下划线和连字符")
        }
    } else if (CFG_SOURCE_KIND == "sheet") {
        if (!("spreadsheet_token" in CFG_LOC_SEEN)) fail_msg("source_kind=sheet 时 locator 必须包含 spreadsheet_token")
        if (!("sheet_id" in CFG_LOC_SEEN)) fail_msg("source_kind=sheet 时 locator 必须包含 sheet_id")
    }

    if (CFG_SOURCE_KIND == "manual") {
        CFG_TITLE_FIELD = node_optional_str(node_get(root, "title_field"), "title_field")
        if (CFG_TITLE_FIELD == "") CFG_TITLE_FIELD = "需求标题"
        CFG_COMPLETION_FIELD = node_optional_str(node_get(root, "completion_field"), "completion_field")
        if (CFG_COMPLETION_FIELD == "") CFG_COMPLETION_FIELD = "完成"
        kindNode = node_get(root, "completion_kind")
        if (node_truthy(kindNode)) {
            if (J_TYPE[kindNode] != "string") fail_msg("completion_kind 必须是 checkbox、select 或 text")
            kind = J_STR[kindNode]
        } else {
            kind = "checkbox"
        }
    } else {
        CFG_TITLE_FIELD = node_nonempty(node_get(root, "title_field"), "title_field")
        CFG_COMPLETION_FIELD = node_nonempty(node_get(root, "completion_field"), "completion_field")
        kindNode = node_get(root, "completion_kind")
        if (kindNode == 0 || J_TYPE[kindNode] != "string") fail_msg("completion_kind 必须是 checkbox、select 或 text")
        kind = J_STR[kindNode]
    }
    if (!(kind == "checkbox" || kind == "select" || kind == "text")) {
        fail_msg("completion_kind 必须是 checkbox、select 或 text")
    }
    CFG_COMPLETION_KIND = kind

    valueNode = 0
    if (obj_has(root, "completion_value")) valueNode = node_get(root, "completion_value")
    if (kind == "checkbox") {
        if (valueNode == 0 || J_TYPE[valueNode] == "null") {
            CFG_COMPLETION_VALUE = "true"
        } else if (J_TYPE[valueNode] != "string") {
            fail_msg("completion_value 必须是字符串")
        } else {
            tmp = py_trim(J_STR[valueNode])
            if (tmp == "") CFG_COMPLETION_VALUE = "true"
            else CFG_COMPLETION_VALUE = lower_ascii(tmp)
        }
    } else {
        CFG_COMPLETION_VALUE = node_nonempty(valueNode, "completion_value")
    }
    CFG_NOTES = node_optional_str(node_get(root, "notes"), "notes")
    CFG_SYSTEM_URL = validate_system_url(node_get(root, "system_url"), "system_url")
}

# ---------------------------------------------------------------------------
# File / JSON input / state persistence
# ---------------------------------------------------------------------------

function strip_utf8_bom(s) {
    if (substr(s, 1, 3) == BOM) return substr(s, 4)
    return s
}

function shell_quote(s,   out, i, n, ch) {
    out = ""
    n = length(s)
    for (i = 1; i <= n; i++) {
        ch = substr(s, i, 1)
        if (ch == "'") out = out "'\\''"
        else out = out ch
    }
    return "'" out "'"
}

function read_stdin_text(   line, rc, text) {
    rc = (getline line)
    if (rc <= 0) return ""
    text = line
    while ((getline line) > 0) text = text "\n" line
    return text
}

function read_file_text_input(path, stripBom,   line, rc, text) {
    rc = (getline line < path)
    if (rc < 0) fail_input("[Errno 2] No such file or directory: '" path "'")
    if (rc == 0) {
        text = ""
    } else {
        text = line
        while ((getline line < path) > 0) text = text "\n" line
    }
    close(path)
    if (stripBom) text = strip_utf8_bom(text)
    return text
}

function parse_json_text(raw,   root) {
    if (is_json_blank(raw)) fail_input("Expecting value: line 1 column 1 (char 0)")
    root = j_parse(raw)
    if (J_ERR != "") fail_input(J_ERR)
    return root
}

function load_json_arg(value,   raw, root) {
    if (value == "-") {
        raw = read_stdin_text()
    } else if (substr(value, 1, 1) == "@") {
        raw = read_file_text_input(substr(value, 2), 1)
    } else {
        raw = value
    }
    root = parse_json_text(raw)
    return root
}

function load_json_file(value,   raw, root) {
    if (value == "-") raw = read_stdin_text()
    else raw = read_file_text_input(value, 1)
    root = parse_json_text(raw)
    return root
}

function new_empty_state(   state) {
    state = n_obj()
    j_obj_set(state, "schema", n_num(1))
    j_obj_set(state, "profiles", n_obj())
    j_obj_set(state, "deliveries", n_arr())
    j_obj_set(state, "last_targets", n_arr())
    j_obj_set(state, "last_notified_at", n_obj())
    return state
}

function load_state(   path, line, rc, text, root, profilesNode, deliveriesNode, targetsNode, notifiedNode) {
    path = ENVIRON["YANG_STATE_PATH"]
    rc = (getline line < path)
    if (rc < 0) {
        STATE = new_empty_state()
        return
    }
    if (rc == 0) {
        text = ""
    } else {
        text = line
        while ((getline line < path) > 0) text = text "\n" line
    }
    close(path)
    if (is_json_blank(text)) {
        fail_state("无法读取状态文件 " path ": Expecting value: line 1 column 1 (char 0)")
    }
    root = j_parse(text)
    if (J_ERR != "") fail_state("无法读取状态文件 " path ": " J_ERR)
    if (!is_obj(root)) fail_state("状态文件格式无效：根节点必须是对象")

    if (!obj_has(root, "schema")) j_obj_set(root, "schema", n_num(1))
    if (!obj_has(root, "profiles")) j_obj_set(root, "profiles", n_obj())
    if (!obj_has(root, "deliveries")) j_obj_set(root, "deliveries", n_arr())
    if (!obj_has(root, "last_targets")) j_obj_set(root, "last_targets", n_arr())
    if (!obj_has(root, "last_notified_at")) j_obj_set(root, "last_notified_at", n_obj())

    profilesNode = node_get(root, "profiles")
    deliveriesNode = node_get(root, "deliveries")
    targetsNode = node_get(root, "last_targets")
    notifiedNode = node_get(root, "last_notified_at")
    if (!is_obj(profilesNode) || !is_arr(deliveriesNode) || !is_arr(targetsNode) || !is_obj(notifiedNode)) {
        fail_state("状态文件结构无效")
    }
    STATE = root
}

function save_state(   dir, tmp, path, cmd) {
    dir = ENVIRON["YANG_STATE_DIR"]
    tmp = ENVIRON["YANG_STATE_TMP"]
    path = ENVIRON["YANG_STATE_PATH"]
    cmd = "mkdir -p -- " shell_quote(dir) " 2>/dev/null"
    if (system(cmd) != 0) fail_input("无法创建状态目录")
    printf "%s\n", j_dump(STATE, "pretty", 0) > tmp
    if (close(tmp) != 0) fail_input("无法写入状态文件")
    cmd = "mv -f -- " shell_quote(tmp) " " shell_quote(path) " 2>/dev/null"
    if (system(cmd) != 0) fail_input("无法写入状态文件")
}

# ---------------------------------------------------------------------------
# CLI parsing
# ---------------------------------------------------------------------------

function valid_command(cmd) {
    return (cmd == "status" || cmd == "profile-get" || cmd == "profile-set" || cmd == "baseline" || cmd == "pending" || cmd == "key" || cmd == "check-duplicate" || cmd == "record" || cmd == "targets")
}

function show_usage(cmd) {
    print "usage: notify_state.py [-h] {status,profile-get,profile-set,baseline,pending,key,check-duplicate,record,targets} ..."
    print ""
    print "管理部署完成通知的私有状态、需求表 profile 与通知水位"
    exit 0
}

function opt_internal(name) {
    if (name == "--project") return "project"
    if (name == "--json") return "json"
    if (name == "--reset-watermark") return "reset_watermark"
    if (name == "--record-ids") return "record_ids"
    if (name == "--records") return "records"
    if (name == "--content-hash") return "content_hash"
    if (name == "--target-type") return "target_type"
    if (name == "--target-id") return "target_id"
    if (name == "--idempotency-key") return "idempotency_key"
    if (name == "--status") return "status"
    if (name == "--message-id") return "message_id"
    if (name == "--chat-id") return "chat_id"
    if (name == "--target-label") return "target_label"
    if (name == "--question-keys") return "question_keys"
    return ""
}

function option_allowed(cmd, name) {
    if (cmd == "status" || cmd == "targets") return 0
    if (cmd == "profile-get") return (name == "--project")
    if (cmd == "profile-set") return (name == "--project" || name == "--json" || name == "--reset-watermark")
    if (cmd == "baseline") return (name == "--project" || name == "--record-ids")
    if (cmd == "pending") return (name == "--project" || name == "--records")
    if (cmd == "key" || cmd == "check-duplicate") {
        return (name == "--project" || name == "--content-hash" || name == "--target-type" || name == "--target-id")
    }
    if (cmd == "record") {
        return (name == "--project" || name == "--content-hash" || name == "--target-type" || name == "--target-id" || name == "--idempotency-key" || name == "--status" || name == "--message-id" || name == "--chat-id" || name == "--target-label" || name == "--record-ids" || name == "--question-keys")
    }
    return 0
}

function option_is_flag(cmd, name) {
    return (cmd == "profile-set" && name == "--reset-watermark")
}

function option_like_value(token) {
    if (substr(token, 1, 1) != "-") return 0
    if (token == "-") return 0
    if (token ~ /^-[0-9]+(\.[0-9]+)?$/) return 0
    return 1
}

function require_options(cmd) {
    if (cmd == "profile-get") {
        if (!("project" in OPT_HAS)) fail_msg("缺少必需参数 --project")
    } else if (cmd == "profile-set") {
        if (!("project" in OPT_HAS)) fail_msg("缺少必需参数 --project")
        if (!("json" in OPT_HAS)) fail_msg("缺少必需参数 --json")
    } else if (cmd == "baseline") {
        if (!("project" in OPT_HAS)) fail_msg("缺少必需参数 --project")
        if (!("record_ids" in OPT_HAS)) fail_msg("缺少必需参数 --record-ids")
    } else if (cmd == "pending") {
        if (!("project" in OPT_HAS)) fail_msg("缺少必需参数 --project")
        if (!("records" in OPT_HAS)) fail_msg("缺少必需参数 --records")
    } else if (cmd == "key" || cmd == "check-duplicate") {
        if (!("project" in OPT_HAS)) fail_msg("缺少必需参数 --project")
        if (!("content_hash" in OPT_HAS)) fail_msg("缺少必需参数 --content-hash")
        if (!("target_type" in OPT_HAS)) fail_msg("缺少必需参数 --target-type")
        if (!("target_id" in OPT_HAS)) fail_msg("缺少必需参数 --target-id")
    } else if (cmd == "record") {
        if (!("project" in OPT_HAS)) fail_msg("缺少必需参数 --project")
        if (!("content_hash" in OPT_HAS)) fail_msg("缺少必需参数 --content-hash")
        if (!("target_type" in OPT_HAS)) fail_msg("缺少必需参数 --target-type")
        if (!("target_id" in OPT_HAS)) fail_msg("缺少必需参数 --target-id")
        if (!("idempotency_key" in OPT_HAS)) fail_msg("缺少必需参数 --idempotency-key")
        if (!("status" in OPT_HAS)) fail_msg("缺少必需参数 --status")
    }
}

function parse_cli(   cmd, i, token, eqPos, raw, inlineVal, hasInline, val, nextToken, internal, j, rest) {
    if (NARGS < 1) fail_msg("缺少子命令")
    cmd = ARGS[1]
    if (cmd == "-h" || cmd == "--help") show_usage("")
    if (!valid_command(cmd)) fail_msg("未知子命令: " cmd)
    COMMAND = cmd
    split("", OPT_VAL)
    split("", OPT_HAS)

    i = 2
    while (i <= NARGS) {
        token = ARGS[i]
        if (token == "-h" || token == "--help") show_usage(cmd)
        if (token == "--") {
            if (i < NARGS) {
                rest = ARGS[i + 1]
                for (j = i + 2; j <= NARGS; j++) rest = rest " " ARGS[j]
                fail_msg("无法识别的参数: " rest)
            }
            break
        }
        if (substr(token, 1, 2) == "--") {
            eqPos = index(token, "=")
            if (eqPos > 0) {
                raw = substr(token, 1, eqPos - 1)
                inlineVal = substr(token, eqPos + 1)
                hasInline = 1
            } else {
                raw = token
                inlineVal = ""
                hasInline = 0
            }
            if (!option_allowed(cmd, raw)) fail_msg("未知参数: " raw)
            internal = opt_internal(raw)
            if (option_is_flag(cmd, raw)) {
                if (hasInline) fail_msg("参数 " raw " 不接受取值")
                OPT_HAS[internal] = 1
                OPT_VAL[internal] = "1"
                i++
                continue
            }
            if (hasInline) {
                val = inlineVal
            } else {
                if ((i + 1) > NARGS) fail_msg("参数 " raw " 缺少取值")
                nextToken = ARGS[i + 1]
                if (option_like_value(nextToken)) fail_msg("参数 " raw " 缺少取值")
                val = nextToken
                i++
            }
            OPT_HAS[internal] = 1
            OPT_VAL[internal] = val
            i++
            continue
        }
        if (substr(token, 1, 1) == "-" && token != "-") fail_msg("未知参数: " token)
        fail_msg("无法识别的参数: " token)
    }
    require_options(cmd)
}

function opt_value(name) {
    if (name in OPT_VAL) return OPT_VAL[name]
    return ""
}

function opt_nonempty(name, label,   value) {
    value = py_trim(opt_value(name))
    if (value == "") fail_msg(label " 必须是非空字符串")
    return value
}

function opt_trimmed(name) {
    return py_trim(opt_value(name))
}

function dispatch() {
    if (COMMAND == "status") do_status()
    else if (COMMAND == "profile-get") do_profile_get()
    else if (COMMAND == "profile-set") do_profile_set()
    else if (COMMAND == "baseline") do_baseline()
    else if (COMMAND == "pending") do_pending()
    else if (COMMAND == "key") do_key()
    else if (COMMAND == "check-duplicate") do_check_duplicate()
    else if (COMMAND == "record") do_record()
    else if (COMMAND == "targets") do_targets()
    else fail_msg("未知子命令: " COMMAND)
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

function do_status(   profilesNode, keys, keyN, sorted, outProfiles, idx, project, prof, summary, fields, fieldsN, f, child, watermark, count, result, deliveriesNode) {
    load_state()
    profilesNode = node_get(STATE, "profiles")
    keyN = 0
    for (idx = 1; idx <= J_LEN[profilesNode]; idx++) {
        keyN++
        keys[keyN] = J_KEY[profilesNode, idx]
    }
    sort_strings(keys, keyN)
    outProfiles = n_obj()
    fields[1] = "source_kind"
    fields[2] = "locator"
    fields[3] = "title_field"
    fields[4] = "completion_field"
    fields[5] = "completion_kind"
    fields[6] = "completion_value"
    fields[7] = "notes"
    fields[8] = "system_url"
    fieldsN = 8
    for (idx = 1; idx <= keyN; idx++) {
        project = keys[idx]
        prof = node_get(profilesNode, project)
        if (!is_obj(prof)) continue
        summary = n_obj()
        for (f = 1; f <= fieldsN; f++) {
            if (obj_has(prof, fields[f])) child = node_get(prof, fields[f])
            else child = n_null()
            j_obj_set(summary, fields[f], child)
        }
        watermark = node_get(prof, "notified_record_ids")
        if (is_arr(watermark)) count = J_LEN[watermark]
        else count = 0
        j_obj_set(summary, "notified_count", n_num(count))
        if (obj_has(prof, "updated_at")) j_obj_set(summary, "updated_at", node_get(prof, "updated_at"))
        else j_obj_set(summary, "updated_at", n_null())
        j_obj_set(outProfiles, project, summary)
    }
    deliveriesNode = node_get(STATE, "deliveries")
    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    j_obj_set(result, "state_dir", n_str(ENVIRON["YANG_STATE_DIR"]))
    j_obj_set(result, "profiles", outProfiles)
    j_obj_set(result, "delivery_count", n_num(J_LEN[deliveriesNode]))
    j_obj_set(result, "last_targets", node_get(STATE, "last_targets"))
    j_obj_set(result, "last_notified_at", node_get(STATE, "last_notified_at"))
    print_result(result)
}

function do_profile_get(   project, profilesNode, prof, found, result) {
    project = opt_nonempty("project", "project")
    load_state()
    profilesNode = node_get(STATE, "profiles")
    found = 0
    prof = 0
    if (obj_has(profilesNode, project)) {
        prof = node_get(profilesNode, project)
        if (is_obj(prof)) found = 1
    }
    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    if (!found) {
        j_obj_set(result, "found", n_bool(0))
        j_obj_set(result, "project", n_str(project))
    } else {
        j_obj_set(result, "found", n_bool(1))
        j_obj_set(result, "project", n_str(project))
        j_obj_set(result, "profile", prof)
    }
    print_result(result)
}

function do_profile_set(   project, configRoot, profilesNode, existing, resetFlag, keptLen, now, profNode, locNode, i, wmArr, createdNode, result) {
    project = opt_nonempty("project", "project")
    configRoot = load_json_arg(opt_value("json"))
    validate_profile_config(configRoot)

    load_state()
    profilesNode = node_get(STATE, "profiles")
    existing = 0
    if (obj_has(profilesNode, project)) existing = node_get(profilesNode, project)
    resetFlag = ("reset_watermark" in OPT_HAS) ? 1 : 0
    keptLen = 0
    split("", KEPT_ARR)
    if (is_obj(existing) && !resetFlag) {
        if (obj_has(existing, "notified_record_ids")) keptLen = split_csv_node(node_get(existing, "notified_record_ids"), KEPT_ARR)
        else keptLen = 0
    }
    now = ENVIRON["YANG_NOW"]

    profNode = n_obj()
    j_obj_set(profNode, "source_kind", n_str(CFG_SOURCE_KIND))
    locNode = n_obj()
    for (i = 1; i <= CFG_LOC_N; i++) j_obj_set(locNode, CFG_LOC_KEYS[i], n_str(CFG_LOC_VALS[i]))
    j_obj_set(profNode, "locator", locNode)
    j_obj_set(profNode, "title_field", n_str(CFG_TITLE_FIELD))
    j_obj_set(profNode, "completion_field", n_str(CFG_COMPLETION_FIELD))
    j_obj_set(profNode, "completion_kind", n_str(CFG_COMPLETION_KIND))
    j_obj_set(profNode, "completion_value", n_str(CFG_COMPLETION_VALUE))
    j_obj_set(profNode, "notes", n_str(CFG_NOTES))
    j_obj_set(profNode, "system_url", n_str(CFG_SYSTEM_URL))
    wmArr = arr_from_list(KEPT_ARR, keptLen)
    j_obj_set(profNode, "notified_record_ids", wmArr)
    if (is_obj(existing) && obj_has(existing, "created_at")) createdNode = node_get(existing, "created_at")
    else createdNode = n_str(now)
    j_obj_set(profNode, "created_at", createdNode)
    j_obj_set(profNode, "updated_at", n_str(now))

    j_obj_set(profilesNode, project, profNode)
    save_state()

    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    j_obj_set(result, "project", n_str(project))
    j_obj_set(result, "profile", profNode)
    j_obj_set(result, "watermark_kept", n_num(keptLen))
    j_obj_set(result, "watermark_reset", n_bool(resetFlag ? 1 : 0))
    print_result(result)
}

function do_baseline(   project, profilesNode, prof, curN, reqN, addedN, i, rid, found, result) {
    project = opt_nonempty("project", "project")
    load_state()
    profilesNode = node_get(STATE, "profiles")
    prof = 0
    if (obj_has(profilesNode, project)) prof = node_get(profilesNode, project)
    if (!is_obj(prof)) fail_msg("项目尚无 profile: " project)

    if (obj_has(prof, "notified_record_ids")) curN = split_csv_node(node_get(prof, "notified_record_ids"), CURRENT_ARR)
    else curN = 0

    reqN = split_csv_string(opt_value("record_ids"), REQ_ARR)
    addedN = 0
    split("", ADDED_ARR)
    for (i = 1; i <= reqN; i++) {
        rid = REQ_ARR[i]
        if (!arr_contains_str(CURRENT_ARR, curN, rid)) {
            CURRENT_ARR[++curN] = rid
            ADDED_ARR[++addedN] = rid
        }
    }
    j_obj_set(prof, "notified_record_ids", arr_from_list(CURRENT_ARR, curN))
    j_obj_set(prof, "updated_at", n_str(ENVIRON["YANG_NOW"]))
    save_state()

    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    j_obj_set(result, "project", n_str(project))
    j_obj_set(result, "added", arr_from_list(ADDED_ARR, addedN))
    j_obj_set(result, "notified_count", n_num(curN))
    print_result(result)
}

function extract_pending_profile(prof,   sysNode, wmNode, t, i, ch, skNode, locNode, oNode, bNode, tNode, vNode, hasV, skVal) {
    PEND_SYSTEM_URL = ""
    sysNode = node_get(prof, "system_url")
    if (sysNode != 0 && J_TYPE[sysNode] == "string") PEND_SYSTEM_URL = J_STR[sysNode]

    PEND_WM_KIND = 0
    PEND_WM_N = 0
    PEND_WM_STR = ""
    split("", PEND_WM_TYPES)
    split("", PEND_WM_STRS)
    if (obj_has(prof, "notified_record_ids")) {
        wmNode = node_get(prof, "notified_record_ids")
        t = J_TYPE[wmNode]
        if (t == "array") {
            PEND_WM_KIND = 1
            PEND_WM_N = J_LEN[wmNode]
            for (i = 1; i <= PEND_WM_N; i++) {
                ch = J_CHILD[wmNode, i]
                PEND_WM_TYPES[i] = J_TYPE[ch]
                if (J_TYPE[ch] == "string") PEND_WM_STRS[i] = J_STR[ch]
            }
        } else if (t == "string") {
            PEND_WM_KIND = 2
            PEND_WM_STR = J_STR[wmNode]
        } else if (t == "bool") {
            PEND_WM_KIND = 2
            PEND_WM_STR = (J_STR[wmNode] == "true") ? "True" : "False"
        } else if (t == "number") {
            PEND_WM_KIND = 2
            PEND_WM_STR = J_STR[wmNode]
        } else if (t == "object") {
            PEND_WM_KIND = 2
            PEND_WM_STR = j_dump(wmNode, "spaced", 0)
        } else if (t == "null") {
            PEND_WM_KIND = 0
        }
    }

    PEND_BASE_VALID = 0
    PEND_ORIGIN = ""
    PEND_BASE_TOKEN = ""
    PEND_TABLE_ID = ""
    PEND_VIEW_ID = ""
    skNode = node_get(prof, "source_kind")
    if (skNode == 0 || J_TYPE[skNode] != "string") return
    skVal = J_STR[skNode]
    if (skVal != "base") return
    locNode = node_get(prof, "locator")
    if (!is_obj(locNode)) return
    oNode = node_get(locNode, "origin")
    bNode = node_get(locNode, "base_token")
    tNode = node_get(locNode, "table_id")
    if (!node_is_nonempty_string_node(oNode)) return
    if (!node_is_nonempty_string_node(bNode)) return
    if (!node_is_nonempty_string_node(tNode)) return
    if (!valid_origin(J_STR[oNode])) return
    if (!safe_id(J_STR[bNode]) || !safe_id(J_STR[tNode])) return
    hasV = obj_has(locNode, "view_id")
    if (hasV) {
        vNode = node_get(locNode, "view_id")
        if (J_TYPE[vNode] != "null") {
            if (J_TYPE[vNode] != "string" || !safe_id(J_STR[vNode])) return
            PEND_VIEW_ID = J_STR[vNode]
        }
    }
    PEND_ORIGIN = J_STR[oNode]
    PEND_BASE_TOKEN = J_STR[bNode]
    PEND_TABLE_ID = J_STR[tNode]
    PEND_BASE_VALID = 1
}

function pending_build_notified(   i, cleaned, partsN) {
    split("", NOTIFIED_SET)
    if (PEND_WM_KIND == 0) return
    if (PEND_WM_KIND == 1) {
        for (i = 1; i <= PEND_WM_N; i++) {
            if (PEND_WM_TYPES[i] != "string") fail_msg("列表项必须是字符串")
            cleaned = py_trim(PEND_WM_STRS[i])
            if (cleaned != "") NOTIFIED_SET[cleaned] = 1
        }
    } else {
        partsN = split(PEND_WM_STR, PARTS_ARR, ",")
        for (i = 1; i <= partsN; i++) {
            cleaned = py_trim(PARTS_ARR[i])
            if (cleaned != "") NOTIFIED_SET[cleaned] = 1
        }
    }
}

function do_pending(   project, profilesNode, prof, recordsRoot, recN, i, item, where, recordId, titleNode, title, completedNode, completed, completedCount, alreadyNotified, pendingNode, pendingN, entry, url, result) {
    project = opt_nonempty("project", "project")
    load_state()
    profilesNode = node_get(STATE, "profiles")
    prof = 0
    if (obj_has(profilesNode, project)) prof = node_get(profilesNode, project)
    if (!is_obj(prof)) fail_msg("项目尚无 profile: " project)

    extract_pending_profile(prof)

    recordsRoot = load_json_file(opt_value("records"))
    if (!is_arr(recordsRoot)) fail_msg("records 必须是 JSON 数组")

    pending_build_notified()

    completedCount = 0
    alreadyNotified = 0
    pendingNode = n_arr()
    pendingN = 0
    recN = J_LEN[recordsRoot]
    for (i = 1; i <= recN; i++) {
        item = J_CHILD[recordsRoot, i]
        where = sprintf("records[%d]", i)
        if (!is_obj(item)) fail_msg(where " 必须是对象")
        recordId = node_nonempty(node_get(item, "record_id"), where ".record_id")
        titleNode = node_get(item, "title")
        if (titleNode == 0 || J_TYPE[titleNode] != "string") fail_msg(where ".title 必须是字符串")
        title = J_STR[titleNode]
        completedNode = node_get(item, "completed")
        if (completedNode == 0 || J_TYPE[completedNode] != "bool") fail_msg(where ".completed 必须是布尔值")
        completed = (J_STR[completedNode] == "true")
        if (!completed) continue
        completedCount++
        if (recordId in NOTIFIED_SET) {
            alreadyNotified++
            continue
        }
        entry = n_obj()
        j_obj_set(entry, "record_id", n_str(recordId))
        j_obj_set(entry, "title", n_str(title))
        if (PEND_BASE_VALID && safe_id(recordId)) {
            url = PEND_ORIGIN "/base/" PEND_BASE_TOKEN "?table=" PEND_TABLE_ID
            if (PEND_VIEW_ID != "") url = url "&view=" PEND_VIEW_ID
            url = url "&record=" recordId
            j_obj_set(entry, "record_url", n_str(url))
        }
        j_arr_add(pendingNode, entry)
        pendingN++
    }

    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    j_obj_set(result, "project", n_str(project))
    j_obj_set(result, "system_url", n_str(PEND_SYSTEM_URL))
    j_obj_set(result, "completed_count", n_num(completedCount))
    j_obj_set(result, "already_notified_count", n_num(alreadyNotified))
    j_obj_set(result, "pending_count", n_num(pendingN))
    j_obj_set(result, "pending", pendingNode)
    print_result(result)
}

function validate_key_args(   tt) {
    KEY_PROJECT = opt_nonempty("project", "project")
    KEY_CONTENT_HASH = opt_nonempty("content_hash", "content_hash")
    tt = opt_value("target_type")
    if (!(tt == "user" || tt == "group")) fail_msg("target_type 必须是 'user' 或 'group'")
    KEY_TARGET_TYPE = tt
    KEY_TARGET_ID = opt_nonempty("target_id", "target_id")
}

function do_key(   phase, prefix, p, h, t, i, digest, key, result) {
    validate_key_args()
    phase = ENVIRON["YANG_KEY_PHASE"]
    if (phase == "fields") {
        prefix = ENVIRON["YANG_KEY_PREFIX"]
        p = prefix ".p"
        h = prefix ".h"
        t = prefix ".t"
        i = prefix ".i"
        printf "%s", KEY_PROJECT > p
        close(p)
        printf "%s", KEY_CONTENT_HASH > h
        close(h)
        printf "%s", KEY_TARGET_TYPE > t
        close(t)
        printf "%s", KEY_TARGET_ID > i
        close(i)
        exit 0
    }
    digest = ENVIRON["YANG_KEY_DIGEST"]
    if (digest == "") fail_msg("缺少幂等键摘要")
    key = "dcn-" substr(digest, 1, 20)
    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    j_obj_set(result, "idempotency_key", n_str(key))
    j_obj_set(result, "length", n_num(py_cp_len(key)))
    print_result(result)
}

function delivery_matches(item,   project, contentHash, targetType, targetId) {
    if (!is_obj(item)) return 0
    if (!node_str_eq(item, "project", KEY_PROJECT)) return 0
    if (!node_str_eq(item, "content_hash", KEY_CONTENT_HASH)) return 0
    if (!node_str_eq(item, "target_type", KEY_TARGET_TYPE)) return 0
    if (!node_str_eq(item, "target_id", KEY_TARGET_ID)) return 0
    return 1
}

function delivery_status_failed(item,   statusNode) {
    if (!is_obj(item)) return 0
    statusNode = node_get(item, "status")
    return node_is_str_value(statusNode, "failed")
}

function do_check_duplicate(   deliveriesNode, i, item, delivery, result, statusNode) {
    validate_key_args()
    load_state()
    deliveriesNode = node_get(STATE, "deliveries")
    delivery = 0
    for (i = 1; i <= J_LEN[deliveriesNode]; i++) {
        item = J_CHILD[deliveriesNode, i]
        if (delivery_matches(item) && !delivery_status_failed(item)) delivery = item
    }
    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    j_obj_set(result, "duplicate", n_bool(delivery != 0 ? 1 : 0))
    j_obj_set(result, "blocked", n_bool(delivery != 0 ? 1 : 0))
    if (delivery != 0 && obj_has(delivery, "status")) {
        statusNode = node_get(delivery, "status")
    } else {
        statusNode = n_null()
    }
    j_obj_set(result, "status", statusNode)
    if (delivery != 0) j_obj_set(result, "delivery", delivery)
    else j_obj_set(result, "delivery", n_null())
    print_result(result)
}

function do_record(   status, key, messageId, chatId, targetLabel, recN, qN, deliveriesNode, now, existing, i, item, previousNode, idempotent, wmAddedN, record, allN, allFrom, mergedRecN, mergedQN, prevMsg, profilesNode, prof, curN, rid, j, lastNotifiedNode, targetsNode, oldN, previousLabel, labelNode, remainN, targetNode, newTarget, newList, result, newRecArr, newQArr, addedArr) {
    validate_key_args()
    status = opt_value("status")
    if (!(status == "pending" || status == "sent" || status == "unknown" || status == "failed")) {
        fail_msg("status 必须是 pending、sent、unknown 或 failed")
    }
    key = opt_nonempty("idempotency_key", "idempotency_key")
    if (py_cp_len(key) > 50) fail_msg("idempotency_key 超过 50 字符上限")
    messageId = opt_trimmed("message_id")
    chatId = opt_trimmed("chat_id")
    targetLabel = opt_trimmed("target_label")
    if (status == "sent" && messageId == "") fail_msg("status=sent 时必须提供 message_id")
    recN = split_csv_string(opt_value("record_ids"), REC_LIST)
    qN = split_csv_string(opt_value("question_keys"), Q_LIST)

    load_state()
    now = ENVIRON["YANG_NOW"]
    deliveriesNode = node_get(STATE, "deliveries")
    existing = 0
    for (i = 1; i <= J_LEN[deliveriesNode]; i++) {
        item = J_CHILD[deliveriesNode, i]
        if (delivery_matches(item) && node_str_eq(item, "idempotency_key", key)) {
            existing = item
        }
    }
    idempotent = 0
    wmAddedN = 0
    split("", WM_ADDED)
    record = 0
    allN = 0
    split("", ALL_LIST)

    if (existing != 0) {
        previousNode = node_get(existing, "status")
        if (node_is_str_value(previousNode, "sent")) {
            prevMsg = node_get(existing, "message_id")
            if (status == "sent" && node_is_str_value(prevMsg, messageId) && J_TYPE[prevMsg] == "string") {
                result = n_obj()
                j_obj_set(result, "ok", n_bool(1))
                j_obj_set(result, "idempotent", n_bool(1))
                j_obj_set(result, "delivery", existing)
                j_obj_set(result, "watermark_added", n_arr())
                print_result(result)
            }
            fail_msg("该目标已有成功回执，禁止覆盖或重复记录")
        }
        if (status == "pending" && node_is_str_value(previousNode, "pending")) idempotent = 1

        if (obj_has(existing, "record_ids")) mergedRecN = split_csv_node(node_get(existing, "record_ids"), MERGED_REC)
        else {
            split("", MERGED_REC)
            mergedRecN = 0
        }
        for (i = 1; i <= recN; i++) {
            rid = REC_LIST[i]
            if (!arr_contains_str(MERGED_REC, mergedRecN, rid)) MERGED_REC[++mergedRecN] = rid
        }
        if (obj_has(existing, "question_keys")) mergedQN = split_csv_node(node_get(existing, "question_keys"), MERGED_Q)
        else {
            split("", MERGED_Q)
            mergedQN = 0
        }
        for (i = 1; i <= qN; i++) {
            rid = Q_LIST[i]
            if (!arr_contains_str(MERGED_Q, mergedQN, rid)) MERGED_Q[++mergedQN] = rid
        }
        if (!idempotent) {
            j_obj_set(existing, "status", n_str(status))
            j_obj_set(existing, "updated_at", n_str(now))
            if (messageId != "") j_obj_set(existing, "message_id", n_str(messageId))
            if (chatId != "") j_obj_set(existing, "chat_id", n_str(chatId))
            if (targetLabel != "") j_obj_set(existing, "target_label", n_str(targetLabel))
            j_obj_set(existing, "record_ids", arr_from_list(MERGED_REC, mergedRecN))
            j_obj_set(existing, "question_keys", arr_from_list(MERGED_Q, mergedQN))
            if (status == "sent") j_obj_set(existing, "sent_at", n_str(now))
        }
        record = existing
        allN = mergedRecN
        for (i = 1; i <= allN; i++) ALL_LIST[i] = MERGED_REC[i]
    } else {
        for (i = 1; i <= J_LEN[deliveriesNode]; i++) {
            item = J_CHILD[deliveriesNode, i]
            if (delivery_matches(item) && !delivery_status_failed(item)) {
                fail_msg("该内容与目标已有 pending/unknown/sent 记录；请先核对，不要换幂等键重复登记")
            }
        }
        record = n_obj()
        j_obj_set(record, "project", n_str(KEY_PROJECT))
        j_obj_set(record, "content_hash", n_str(KEY_CONTENT_HASH))
        j_obj_set(record, "target_type", n_str(KEY_TARGET_TYPE))
        j_obj_set(record, "target_id", n_str(KEY_TARGET_ID))
        j_obj_set(record, "target_label", n_str(targetLabel))
        j_obj_set(record, "idempotency_key", n_str(key))
        j_obj_set(record, "status", n_str(status))
        j_obj_set(record, "message_id", n_str(messageId))
        j_obj_set(record, "chat_id", n_str(chatId))
        j_obj_set(record, "record_ids", arr_from_list(REC_LIST, recN))
        j_obj_set(record, "question_keys", arr_from_list(Q_LIST, qN))
        j_obj_set(record, "created_at", n_str(now))
        j_obj_set(record, "updated_at", n_str(now))
        if (status == "sent") j_obj_set(record, "sent_at", n_str(now))
        j_arr_add(deliveriesNode, record)
        allN = recN
        for (i = 1; i <= allN; i++) ALL_LIST[i] = REC_LIST[i]
    }

    if (status == "sent") {
        profilesNode = node_get(STATE, "profiles")
        prof = 0
        if (obj_has(profilesNode, KEY_PROJECT)) prof = node_get(profilesNode, KEY_PROJECT)
        if (allN > 0 && !is_obj(prof)) {
            fail_msg("项目尚无需求表 profile，无法登记已完成需求水位；请先配置 profile")
        }
        if (is_obj(prof)) {
            if (obj_has(prof, "notified_record_ids")) curN = split_csv_node(node_get(prof, "notified_record_ids"), CUR_LIST)
            else {
                split("", CUR_LIST)
                curN = 0
            }
            for (i = 1; i <= allN; i++) {
                rid = ALL_LIST[i]
                if (!arr_contains_str(CUR_LIST, curN, rid)) {
                    CUR_LIST[++curN] = rid
                    WM_ADDED[++wmAddedN] = rid
                }
            }
            j_obj_set(prof, "notified_record_ids", arr_from_list(CUR_LIST, curN))
            j_obj_set(prof, "updated_at", n_str(now))
        }

        lastNotifiedNode = node_get(STATE, "last_notified_at")
        j_obj_set(lastNotifiedNode, KEY_PROJECT, n_str(now))

        targetsNode = node_get(STATE, "last_targets")
        oldN = J_LEN[targetsNode]
        previousLabel = ""
        for (i = 1; i <= oldN; i++) {
            item = J_CHILD[targetsNode, i]
            if (!is_obj(item)) continue
            if (!node_str_eq(item, "target_type", KEY_TARGET_TYPE)) continue
            if (!node_str_eq(item, "target_id", KEY_TARGET_ID)) continue
            labelNode = node_get(item, "target_label")
            if (labelNode != 0 && J_TYPE[labelNode] == "string") previousLabel = J_STR[labelNode]
        }
        remainN = 0
        split("", REMAIN_LIST)
        for (i = 1; i <= oldN; i++) {
            item = J_CHILD[targetsNode, i]
            if (is_obj(item) && node_str_eq(item, "target_type", KEY_TARGET_TYPE) && node_str_eq(item, "target_id", KEY_TARGET_ID)) {
                continue
            }
            REMAIN_LIST[++remainN] = item
        }
        newTarget = n_obj()
        j_obj_set(newTarget, "target_type", n_str(KEY_TARGET_TYPE))
        j_obj_set(newTarget, "target_id", n_str(KEY_TARGET_ID))
        j_obj_set(newTarget, "target_label", n_str(targetLabel != "" ? targetLabel : previousLabel))
        j_obj_set(newTarget, "project", n_str(KEY_PROJECT))
        j_obj_set(newTarget, "used_at", n_str(now))
        newList = n_arr()
        j_arr_add(newList, newTarget)
        for (i = 1; i <= remainN; i++) {
            if (J_LEN[newList] >= 5) break
            j_arr_add(newList, REMAIN_LIST[i])
        }
        j_obj_set(STATE, "last_targets", newList)
    }

    save_state()
    addedArr = arr_from_list(WM_ADDED, wmAddedN)
    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    j_obj_set(result, "idempotent", n_bool(idempotent ? 1 : 0))
    j_obj_set(result, "delivery", record)
    j_obj_set(result, "watermark_added", addedArr)
    print_result(result)
}

function do_targets(   result) {
    load_state()
    result = n_obj()
    j_obj_set(result, "ok", n_bool(1))
    j_obj_set(result, "last_targets", node_get(STATE, "last_targets"))
    print_result(result)
}
