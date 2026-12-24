# Minimal JSON parser + path query helper for the native test suites.
# Compatible with POSIX awk (BSD awk / gawk) under LC_ALL=C.
#
# Usage:
#   LC_ALL=C awk -v jpath='profile.notified_record_ids[0]' -v jmode='value' \
#       -f json_query.awk FILE
#
# jmode: value (default) | type | length | exists
# Queries may start with @<element_id> to address an object carrying that
# "element_id" field (resolved to its path, e.g. @completed_items.content).
# Exit code: 0 found/ok, 1 parse error, 2 path missing (or not a container for length).

function jq_fail(msg) {
    if (ERR == "") ERR = msg
}

function jq_ws(   c) {
    while (POS <= LEN) {
        c = substr(TXT, POS, 1)
        if (c == " " || c == "\t" || c == "\n" || c == "\r") POS++
        else break
    }
}

function jq_hexval(c) {
    if (c >= "0" && c <= "9") return index("0123456789", c) - 1
    if (c >= "a" && c <= "f") return index("abcdef", c) + 9
    if (c >= "A" && c <= "F") return index("ABCDEF", c) + 9
    return -1
}

function jq_read_hex4(   i, c, d, v) {
    v = 0
    for (i = 0; i < 4; i++) {
        c = substr(TXT, POS, 1)
        d = jq_hexval(c)
        if (d < 0) return -1
        v = v * 16 + d
        POS++
    }
    return v
}

function jq_utf8(cp) {
    if (cp < 0) return ""
    if (cp < 128) return sprintf("%c", cp)
    if (cp < 2048) return sprintf("%c%c", 192 + int(cp / 64), 128 + (cp % 64))
    if (cp < 65536) return sprintf("%c%c%c", 224 + int(cp / 4096), 128 + int(cp / 64) % 64, 128 + (cp % 64))
    if (cp < 1114112) return sprintf("%c%c%c%c", 240 + int(cp / 262144), 128 + int(cp / 4096) % 64, 128 + int(cp / 64) % 64, 128 + (cp % 64))
    return ""
}

function jq_parse_string(   c, esc, cp, low, out, save) {
    # TXT[POS] is the opening quote.
    POS++
    out = ""
    while (POS <= LEN) {
        c = substr(TXT, POS, 1)
        if (c == "\"") {
            POS++
            return out
        }
        if (c == "\\") {
            POS++
            if (POS > LEN) {
                jq_fail("unterminated escape")
                return out
            }
            esc = substr(TXT, POS, 1)
            POS++
            if (esc == "\"") out = out "\""
            else if (esc == "\\") out = out "\\"
            else if (esc == "/") out = out "/"
            else if (esc == "b") out = out sprintf("%c", 8)
            else if (esc == "f") out = out sprintf("%c", 12)
            else if (esc == "n") out = out "\n"
            else if (esc == "r") out = out "\r"
            else if (esc == "t") out = out "\t"
            else if (esc == "u") {
                cp = jq_read_hex4()
                if (cp < 0) {
                    jq_fail("invalid \\u escape")
                    return out
                }
                if (cp >= 55296 && cp <= 56319) {
                    if (substr(TXT, POS, 2) == "\\u") {
                        save = POS
                        POS += 2
                        low = jq_read_hex4()
                        if (low >= 56320 && low <= 57343) {
                            cp = 65536 + (cp - 55296) * 1024 + (low - 56320)
                        } else {
                            POS = save
                        }
                    }
                }
                out = out jq_utf8(cp)
            } else {
                jq_fail("invalid escape \\" esc)
                return out
            }
            continue
        }
        out = out c
        POS++
    }
    jq_fail("unterminated string")
    return out
}

function jq_parse_value(path, depth,   c, key, val, idx, child, rest, tok) {
    if (ERR != "") return
    if (depth > 200) {
        jq_fail("nesting too deep")
        return
    }
    jq_ws()
    if (POS > LEN) {
        jq_fail("unexpected end of input")
        return
    }
    c = substr(TXT, POS, 1)
    if (c == "{") {
        POS++
        JT[path] = "object"
        jq_ws()
        if (substr(TXT, POS, 1) == "}") {
            POS++
            JC[path] = 0
            return
        }
        idx = 0
        while (1) {
            jq_ws()
            if (substr(TXT, POS, 1) != "\"") {
                jq_fail("expected object key")
                return
            }
            key = jq_parse_string()
            if (ERR != "") return
            jq_ws()
            if (substr(TXT, POS, 1) != ":") {
                jq_fail("expected ':' after object key")
                return
            }
            POS++
            child = (path == "") ? key : path "." key
            jq_parse_value(child, depth + 1)
            if (ERR != "") return
            idx++
            JC[path] = idx
            jq_ws()
            c = substr(TXT, POS, 1)
            if (c == ",") {
                POS++
                continue
            }
            if (c == "}") {
                POS++
                break
            }
            jq_fail("expected ',' or '}' in object")
            return
        }
        if (path != "" && (path ".element_id" in JT) && JT[path ".element_id"] == "string" && JV[path ".element_id"] != "") {
            ELEM[JV[path ".element_id"]] = path
        }
        return
    }
    if (c == "[") {
        POS++
        JT[path] = "array"
        jq_ws()
        if (substr(TXT, POS, 1) == "]") {
            POS++
            JC[path] = 0
            return
        }
        idx = 0
        while (1) {
            jq_parse_value(path "[" idx "]", depth + 1)
            if (ERR != "") return
            idx++
            JC[path] = idx
            jq_ws()
            c = substr(TXT, POS, 1)
            if (c == ",") {
                POS++
                continue
            }
            if (c == "]") {
                POS++
                break
            }
            jq_fail("expected ',' or ']' in array")
            return
        }
        return
    }
    if (c == "\"") {
        val = jq_parse_string()
        if (ERR != "") return
        JT[path] = "string"
        JV[path] = val
        return
    }
    rest = substr(TXT, POS)
    if (substr(rest, 1, 4) == "true") {
        POS += 4
        JT[path] = "bool"
        JV[path] = "true"
        return
    }
    if (substr(rest, 1, 5) == "false") {
        POS += 5
        JT[path] = "bool"
        JV[path] = "false"
        return
    }
    if (substr(rest, 1, 4) == "null") {
        POS += 4
        JT[path] = "null"
        JV[path] = "null"
        return
    }
    if (match(rest, /^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/)) {
        tok = substr(rest, 1, RLENGTH)
        POS += RLENGTH
        JT[path] = "number"
        JV[path] = tok
        return
    }
    jq_fail("unexpected token")
}

function jq_resolve(q,   rest, id, suffix) {
    if (q == "" || substr(q, 1, 1) != "@") return q
    rest = substr(q, 2)
    id = rest
    suffix = ""
    if (match(rest, /[.\[]/)) {
        id = substr(rest, 1, RSTART - 1)
        suffix = substr(rest, RSTART)
    }
    if (id in ELEM) return ELEM[id] suffix
    return "__missing__"
}

BEGIN {
    POS = 1
    LEN = 0
    ERR = ""
    if (jmode == "") jmode = "value"
}

{
    if (NR == 1) TXT = $0
    else TXT = TXT "\n" $0
}

END {
    LEN = length(TXT)
    POS = 1
    if (substr(TXT, 1, 3) == "\357\273\277") POS = 4
    if (POS > LEN) {
        ERR = "empty input"
    } else {
        jq_parse_value("", 0)
        if (ERR == "") {
            jq_ws()
            if (POS <= LEN) ERR = "trailing data"
        }
    }
    if (ERR != "") {
        printf "json_query: %s\n", ERR > "/dev/stderr"
        exit 1
    }
    q = jq_resolve(jpath)
    if (jmode == "exists") {
        if (q in JT) print 1
        else print 0
        exit 0
    }
    if (!(q in JT)) exit 2
    if (jmode == "type") {
        print JT[q]
        exit 0
    }
    if (jmode == "length") {
        if (JT[q] == "array" || JT[q] == "object") {
            print JC[q] + 0
            exit 0
        }
        exit 2
    }
    if (jmode == "all_nonempty") {
        if (JT[q] != "array") {
            print 0
            exit 0
        }
        ok = 1
        for (i = 0; i < JC[q]; i++) {
            child = q "[" i "]"
            if (!(child in JT) || JT[child] != "string" || JV[child] == "") {
                ok = 0
                break
            }
        }
        print ok
        exit 0
    }
    if (JT[q] == "string" || JT[q] == "number" || JT[q] == "bool" || JT[q] == "null") {
        printf "%s", JV[q]
    } else {
        printf "%s", JT[q]
    }
    exit 0
}
