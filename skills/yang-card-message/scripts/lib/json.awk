# Minimal POSIX awk JSON parser/serializer shared by the POSIX scripts.
# Run awk with LC_ALL=C so lengths and indexing operate on UTF-8 bytes.
#
# Node model (node ids start at 1):
#   J_TYPE[id]            object | array | string | number | bool | null
#   J_STR[id]             decoded string, raw number token, or true/false
#   J_LEN[id]             number of children for object/array
#   J_KEY[id, i]          object key at position i (insertion order)
#   J_CHILD[id, i]        array child id at position i (1-based)
#   J_MAP[id, SUBSEP k]   object child id for key k
#   J_IDX[id, SUBSEP k]   object key insertion position
#
# Parser: root = j_parse(text); J_ERR is non-empty on failure and 0 is returned.
# Builder: id = j_new(type, value); j_obj_set(id, key, child); j_arr_add(id, child).
# Serializer: j_dump(id, mode, level) where mode is compact | spaced | pretty.

function j_init_all(   i) {
    for (i = 1; i <= 256; i++) J_TYPE[i] = ""
    split("", J_TYPE)
    split("", J_STR)
    split("", J_LEN)
    split("", J_KEY)
    split("", J_CHILD)
    split("", J_MAP)
    split("", J_IDX)
    J_N = 0
    J_ERR = ""
    J_INPUT = ""
    J_IPOS = 1
    J_ILEN = 0
}

function j_ord_init(   i, ch) {
    if (J_ORD_READY) return
    for (i = 1; i <= 255; i++) {
        ch = sprintf("%c", i)
        J_ORD[ch] = i
    }
    J_ORD_READY = 1
}

function j_ord(ch) {
    j_ord_init()
    if (ch in J_ORD) return J_ORD[ch]
    return 0
}

function j_new(type, value) {
    J_N++
    J_TYPE[J_N] = type
    J_STR[J_N] = value
    J_LEN[J_N] = 0
    return J_N
}

function j_obj_set(id, key, child,   idx) {
    if ((id SUBSEP key) in J_MAP) {
        idx = J_IDX[id, key]
        J_KEY[id, idx] = key
        J_MAP[id, key] = child
        return
    }
    J_LEN[id]++
    idx = J_LEN[id]
    J_KEY[id, idx] = key
    J_IDX[id, key] = idx
    J_MAP[id, key] = child
}

function j_obj_get(id, key) {
    if (isnull(id)) return 0
    if ((id SUBSEP key) in J_MAP) return J_MAP[id, key]
    return 0
}

function isnull(v) {
    return v == "" || v == 0
}

function j_arr_add(id, child) {
    J_LEN[id]++
    J_CHILD[id, J_LEN[id]] = child
}

function j_err(msg) {
    if (J_ERR == "") J_ERR = msg
}

function j_ws(   ch) {
    while (J_IPOS <= J_ILEN) {
        ch = substr(J_INPUT, J_IPOS, 1)
        if (ch == " " || ch == "\t" || ch == "\n" || ch == "\r") J_IPOS++
        else break
    }
}

function j_utf8(cp,   b1, b2, b3) {
    if (cp < 0) return ""
    if (cp < 128) return sprintf("%c", cp)
    if (cp < 2048) {
        b1 = 192 + int(cp / 64)
        b2 = 128 + (cp % 64)
        return sprintf("%c%c", b1, b2)
    }
    if (cp < 65536) {
        b1 = 224 + int(cp / 4096)
        b2 = 128 + (int(cp / 64) % 64)
        b3 = 128 + (cp % 64)
        return sprintf("%c%c%c", b1, b2, b3)
    }
    return sprintf("%c%c%c%c", 240 + int(cp / 262144), 128 + (int(cp / 4096) % 64), 128 + (int(cp / 64) % 64), 128 + (cp % 64))
}

function j_hexval(ch,   idx) {
    idx = index("0123456789abcdef", tolower(ch))
    return idx > 0 ? idx - 1 : -1
}

function j_read_hex4(   s) {
    s = substr(J_INPUT, J_IPOS, 4)
    if (length(s) != 4) return -1
    return j_hexval(substr(s, 1, 1)) * 4096 + j_hexval(substr(s, 2, 1)) * 256 + j_hexval(substr(s, 3, 1)) * 16 + j_hexval(substr(s, 4, 1))
}

function j_parse_string(   out, ch, esc, cp, low, rest) {
    # J_IPOS points at the opening quote.
    J_IPOS++
    out = ""
    while (J_IPOS <= J_ILEN) {
        ch = substr(J_INPUT, J_IPOS, 1)
        if (ch == "\"") {
            J_IPOS++
            return out
        }
        if (ch == "\\") {
            J_IPOS++
            if (J_IPOS > J_ILEN) { j_err("字符串转义不完整"); return "" }
            esc = substr(J_INPUT, J_IPOS, 1)
            J_IPOS++
            if (esc == "\"") out = out "\""
            else if (esc == "\\") out = out "\\"
            else if (esc == "/") out = out "/"
            else if (esc == "b") out = out "\b"
            else if (esc == "f") out = out "\f"
            else if (esc == "n") out = out "\n"
            else if (esc == "r") out = out "\r"
            else if (esc == "t") out = out "\t"
            else if (esc == "u") {
                cp = j_read_hex4()
                if (cp < 0) { j_err("非法 unicode 转义"); return "" }
                J_IPOS += 4
                if (cp >= 55296 && cp <= 56319 && substr(J_INPUT, J_IPOS, 2) == "\\u") {
                    rest = J_IPOS
                    J_IPOS += 2
                    low = j_read_hex4()
                    if (low >= 56320 && low <= 57343) {
                        J_IPOS += 4
                        cp = 65536 + (cp - 55296) * 1024 + (low - 56320)
                    } else {
                        J_IPOS = rest
                    }
                }
                out = out j_utf8(cp)
            } else {
                j_err("未知转义字符")
                return ""
            }
            continue
        }
        if (j_ord(ch) < 32) {
            j_err("字符串包含未转义控制字符")
            return ""
        }
        out = out ch
        J_IPOS++
    }
    j_err("字符串未闭合")
    return ""
}

function j_parse_number(   start, token, ch) {
    start = J_IPOS
    while (J_IPOS <= J_ILEN) {
        ch = substr(J_INPUT, J_IPOS, 1)
        if (index("-+.eE0123456789", ch) > 0) J_IPOS++
        else break
    }
    token = substr(J_INPUT, start, J_IPOS - start)
    if (token !~ /^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$/) {
        j_err("非法数字")
        return 0
    }
    return j_new("number", token)
}

function j_parse_array(   id, child, ch) {
    id = j_new("array", "")
    J_IPOS++  # [
    j_ws()
    if (J_IPOS > J_ILEN) { j_err("数组未闭合"); return 0 }
    if (substr(J_INPUT, J_IPOS, 1) == "]") { J_IPOS++; return id }
    while (1) {
        j_ws()
        if (J_IPOS > J_ILEN) { j_err("数组未闭合"); return 0 }
        child = j_parse_value()
        if (J_ERR != "") return 0
        j_arr_add(id, child)
        j_ws()
        if (J_IPOS > J_ILEN) { j_err("数组未闭合"); return 0 }
        ch = substr(J_INPUT, J_IPOS, 1)
        if (ch == ",") {
            J_IPOS++
            j_ws()
            if (J_IPOS <= J_ILEN && substr(J_INPUT, J_IPOS, 1) == "]") {
                j_err("数组存在多余逗号")
                return 0
            }
            continue
        }
        if (ch == "]") { J_IPOS++; return id }
        j_err("数组缺少逗号或右括号")
        return 0
    }
}

function j_parse_object(   id, key, child, ch) {
    id = j_new("object", "")
    J_IPOS++  # {
    j_ws()
    if (J_IPOS > J_ILEN) { j_err("对象未闭合"); return 0 }
    if (substr(J_INPUT, J_IPOS, 1) == "}") { J_IPOS++; return id }
    while (1) {
        j_ws()
        if (J_IPOS > J_ILEN) { j_err("对象未闭合"); return 0 }
        if (substr(J_INPUT, J_IPOS, 1) != "\"") { j_err("对象键必须是字符串"); return 0 }
        key = j_parse_string()
        if (J_ERR != "") return 0
        j_ws()
        if (J_IPOS > J_ILEN || substr(J_INPUT, J_IPOS, 1) != ":") { j_err("对象缺少冒号"); return 0 }
        J_IPOS++
        j_ws()
        child = j_parse_value()
        if (J_ERR != "") return 0
        j_obj_set(id, key, child)
        j_ws()
        if (J_IPOS > J_ILEN) { j_err("对象未闭合"); return 0 }
        ch = substr(J_INPUT, J_IPOS, 1)
        if (ch == ",") {
            J_IPOS++
            j_ws()
            if (J_IPOS <= J_ILEN && substr(J_INPUT, J_IPOS, 1) == "}") {
                j_err("对象存在多余逗号")
                return 0
            }
            continue
        }
        if (ch == "}") { J_IPOS++; return id }
        j_err("对象缺少逗号或右括号")
        return 0
    }
}

function j_parse_value(   ch, id, lit) {
    j_ws()
    if (J_IPOS > J_ILEN) { j_err("JSON 意外结束"); return 0 }
    ch = substr(J_INPUT, J_IPOS, 1)
    if (ch == "{") return j_parse_object()
    if (ch == "[") return j_parse_array()
    if (ch == "\"") {
        lit = j_parse_string()
        if (J_ERR != "") return 0
        return j_new("string", lit)
    }
    if (ch == "-" || (ch >= "0" && ch <= "9")) return j_parse_number()
    if (substr(J_INPUT, J_IPOS, 4) == "true") { J_IPOS += 4; return j_new("bool", "true") }
    if (substr(J_INPUT, J_IPOS, 5) == "false") { J_IPOS += 5; return j_new("bool", "false") }
    if (substr(J_INPUT, J_IPOS, 4) == "null") { J_IPOS += 4; return j_new("null", "") }
    j_err("无法识别的 JSON 值")
    return 0
}

function j_parse(text,   root) {
    j_init_all()
    J_INPUT = text
    J_ILEN = length(text)
    J_IPOS = 1
    root = j_parse_value()
    if (J_ERR != "") return 0
    j_ws()
    if (J_IPOS <= J_ILEN) {
        j_err("JSON 末尾存在多余内容")
        return 0
    }
    return root
}

function j_quote(s,   out, i, ch, code, hex) {
    out = "\""
    for (i = 1; i <= length(s); i++) {
        ch = substr(s, i, 1)
        if (ch == "\"") out = out "\\\""
        else if (ch == "\\") out = out "\\\\"
        else {
            code = j_ord(ch)
            if (code == 8) out = out "\\b"
            else if (code == 9) out = out "\\t"
            else if (code == 10) out = out "\\n"
            else if (code == 12) out = out "\\f"
            else if (code == 13) out = out "\\r"
            else if (code < 32) {
                hex = sprintf("%02x", code)
                out = out "\\u00" hex
            } else out = out ch
        }
    }
    return out "\""
}

function j_indent(level,   i, s) {
    s = ""
    for (i = 0; i < level; i++) s = s "  "
    return s
}

function j_dump(id, mode, level,   t, out, i, n, sep, ind, ind0, key) {
    if (isnull(id)) return "null"
    t = J_TYPE[id]
    if (t == "null") return "null"
    if (t == "bool") return J_STR[id]
    if (t == "number") return J_STR[id]
    if (t == "string") return j_quote(J_STR[id])
    n = J_LEN[id] + 0
    if (t == "array") {
        if (n == 0) return "[]"
        if (mode == "pretty") {
            ind = j_indent(level + 1)
            ind0 = j_indent(level)
            out = "[\n"
            for (i = 1; i <= n; i++) {
                out = out ind j_dump(J_CHILD[id, i], mode, level + 1)
                if (i < n) out = out ","
                out = out "\n"
            }
            return out ind0 "]"
        }
        sep = (mode == "spaced") ? ", " : ","
        out = "["
        for (i = 1; i <= n; i++) {
            if (i > 1) out = out sep
            out = out j_dump(J_CHILD[id, i], mode, level)
        }
        return out "]"
    }
    if (t == "object") {
        if (n == 0) return "{}"
        if (mode == "pretty") {
            ind = j_indent(level + 1)
            ind0 = j_indent(level)
            out = "{\n"
            for (i = 1; i <= n; i++) {
                key = J_KEY[id, i]
                out = out ind j_quote(key) ": " j_dump(J_MAP[id, key], mode, level + 1)
                if (i < n) out = out ","
                out = out "\n"
            }
            return out ind0 "}"
        }
        sep = (mode == "spaced") ? ", " : ","
        out = "{"
        for (i = 1; i <= n; i++) {
            if (i > 1) out = out sep
            key = J_KEY[id, i]
            out = out j_quote(key) ":" ((mode == "spaced") ? " " : "") j_dump(J_MAP[id, key], mode, level)
        }
        return out "}"
    }
    return "null"
}
