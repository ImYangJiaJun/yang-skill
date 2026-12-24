# POSIX awk port of deploy_notify_hook.py (no Python/Perl/Node dependency).
# Run with: LC_ALL=C awk -f lib/json.awk -f deploy_notify_hook.awk
# The shell entry handles the marker directory, SHA-256 and pruning via coreutils;
# this file parses the hook JSON, matches the deploy command, checks the response
# and emits the reminder JSON (Python ensure_ascii-compatible).

BEGIN {
    RO_COUNT = split("cat type get-content gc grep egrep fgrep rg select-string sls head tail less more sed awk echo write-output write-host printf print ls dir get-childitem gci test-path where where.exe which get-command gcm git copy cp copy-item move mv move-item diff compare-object findstr file stat get-item gi resolve-path rvpa get-filehash sha256sum md5sum", RO_TMP, " ")
    for (RO_I = 1; RO_I <= RO_COUNT; RO_I++) READ_ONLY[RO_TMP[RO_I]] = 1
    REMINDER_TEMPLATE = "检测到部署脚本 {script} 执行成功（目录：{cwd}）。请使用 yang-change-notification 技能整理本次部署已完成的需求和已处理的问题：先生成 draft 预览，再用 AskUserQuestion 询问用户是否发送部署完成通知卡片以及发给谁（私聊或群聊；最近使用过的对象可优先列出）。用户未在本轮明确授权前，不要调用发送命令，也不要写需求表。"
    if (phase == "emit") {
        emit_output()
        exit
    }
}

{
    raw = raw $0 "\n"
}

END {
    if (phase == "emit") exit
    if (length(raw) == 0) exit
    if (py_trim(raw) == "") exit
    root = j_parse(raw)
    if (J_ERR != "" || root == 0) exit
    process_hook_input(root)
}

function emit_output(   file, line, text) {
    file = outdir "/output"
    text = ""
    while ((getline line < file) > 0) {
        text = text line
    }
    close(file)
    if (text != "") printf "%s\n", text
}

function is_ascii_ws_byte(b) {
    if (b == 32) return 1
    if (b >= 9 && b <= 13) return 1
    if (b >= 28 && b <= 31) return 1
    return 0
}

function is_py_ws_cp(cp) {
    if (cp == 32) return 1
    if (cp >= 9 && cp <= 13) return 1
    if (cp >= 28 && cp <= 32) return 1
    if (cp == 133 || cp == 160 || cp == 5760) return 1
    if (cp >= 8192 && cp <= 8202) return 1
    if (cp == 8232 || cp == 8233 || cp == 8239 || cp == 8287 || cp == 12288) return 1
    return 0
}

function decode_utf8_at(s, i,   n, b1, b2, b3, b4, cp) {
    n = length(s)
    b1 = j_ord(substr(s, i, 1))
    if (b1 < 128) { UCP = b1; ULEN = 1; return }
    if (b1 >= 194 && b1 <= 223) {
        if (i + 1 <= n) {
            b2 = j_ord(substr(s, i + 1, 1))
            if (b2 >= 128 && b2 <= 191) {
                UCP = (b1 - 192) * 64 + (b2 - 128)
                ULEN = 2
                return
            }
        }
    } else if (b1 >= 224 && b1 <= 239) {
        if (i + 2 <= n) {
            b2 = j_ord(substr(s, i + 1, 1))
            b3 = j_ord(substr(s, i + 2, 1))
            if (b2 >= 128 && b2 <= 191 && b3 >= 128 && b3 <= 191) {
                cp = (b1 - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
                if (cp >= 2048) { UCP = cp; ULEN = 3; return }
            }
        }
    } else if (b1 >= 240 && b1 <= 244) {
        if (i + 3 <= n) {
            b2 = j_ord(substr(s, i + 1, 1))
            b3 = j_ord(substr(s, i + 2, 1))
            b4 = j_ord(substr(s, i + 3, 1))
            if (b2 >= 128 && b2 <= 191 && b3 >= 128 && b3 <= 191 && b4 >= 128 && b4 <= 191) {
                cp = (b1 - 240) * 262144 + (b2 - 128) * 4096 + (b3 - 128) * 64 + (b4 - 128)
                if (cp >= 65536 && cp <= 1114111) { UCP = cp; ULEN = 4; return }
            }
        }
    }
    UCP = 65533
    ULEN = 1
}

function py_ws_len_at(s, i,   b) {
    b = j_ord(substr(s, i, 1))
    if (b < 128) {
        if (is_ascii_ws_byte(b)) return 1
        return 0
    }
    decode_utf8_at(s, i)
    if (ULEN > 1 && is_py_ws_cp(UCP)) return ULEN
    return 0
}

function py_trim(s,   n, a, b, l, pos) {
    n = length(s)
    a = 1
    while (a <= n) {
        l = py_ws_len_at(s, a)
        if (l == 0) break
        a += l
    }
    if (a > n) return ""
    pos = a
    b = a - 1
    while (pos <= n) {
        l = py_ws_len_at(s, pos)
        if (l > 0) {
            pos += l
        } else {
            decode_utf8_at(s, pos)
            pos += ULEN
            b = pos - 1
        }
    }
    return substr(s, a, b - a + 1)
}

function has_non_ws(s) {
    return (py_trim(s) != "") ? 1 : 0
}

function is_word_cp(cp) {
    if (cp >= 48 && cp <= 57) return 1
    if (cp >= 65 && cp <= 90) return 1
    if (cp >= 97 && cp <= 122) return 1
    if (cp == 95) return 1
    if (cp < 128) return 0
    if (is_py_ws_cp(cp)) return 0
    return 1
}

function boundary_after(s, pos,   n) {
    n = length(s)
    if (pos > n) return 1
    decode_utf8_at(s, pos)
    if (is_word_cp(UCP)) return 0
    return 1
}

function boundary_before(s, pos,   p, b) {
    if (pos <= 1) return 1
    p = pos - 1
    b = j_ord(substr(s, p, 1))
    if (b < 128) {
        if (is_word_cp(b)) return 0
        return 1
    }
    while (p > 1 && b >= 128 && b <= 191) {
        p--
        b = j_ord(substr(s, p, 1))
    }
    decode_utf8_at(s, p)
    if (is_word_cp(UCP)) return 0
    return 1
}

function prev_is_ws(s, pos,   p, b) {
    if (pos <= 1) return 0
    p = pos - 1
    b = j_ord(substr(s, p, 1))
    if (b < 128) return is_ascii_ws_byte(b)
    while (p > 1 && b >= 128 && b <= 191) {
        p--
        b = j_ord(substr(s, p, 1))
    }
    decode_utf8_at(s, p)
    return is_py_ws_cp(UCP)
}

function first_command(seg,   n, i, l, start, tok, ch, tlen) {
    n = length(seg)
    i = 1
    while (i <= n) {
        while (i <= n) {
            l = py_ws_len_at(seg, i)
            if (l == 0) break
            i += l
        }
        if (i > n) return ""
        start = i
        while (i <= n) {
            l = py_ws_len_at(seg, i)
            if (l > 0) break
            decode_utf8_at(seg, i)
            i += ULEN
        }
        tok = substr(seg, start, i - start)
        if (tok == "&" || tok == ".") continue
        while (length(tok) > 0) {
            ch = substr(tok, 1, 1)
            if (ch == "\"" || ch == "'") tok = substr(tok, 2)
            else break
        }
        while (length(tok) > 0) {
            tlen = length(tok)
            ch = substr(tok, tlen, 1)
            if (ch == "\"" || ch == "'") tok = substr(tok, 1, tlen - 1)
            else break
        }
        return tolower(tok)
    }
    return ""
}

function has_dry_run(seg,   low, n, i, tlen) {
    n = length(seg)
    low = tolower(seg)
    for (i = 1; i <= n; i++) {
        tlen = 0
        if (substr(low, i, 7) == "-whatif") tlen = 7
        else if (substr(low, i, 9) == "--dry-run") tlen = 9
        if (tlen == 0) continue
        if (!(i == 1 || prev_is_ws(seg, i))) continue
        if (boundary_after(seg, i + tlen)) return 1
    }
    return 0
}

function is_deploy_prefix_ok(seg, i,   ch, b) {
    if (i == 1) return 1
    ch = substr(seg, i - 1, 1)
    b = j_ord(ch)
    if (b < 128) {
        if (is_ascii_ws_byte(b)) return 1
        if (ch == "/" || ch == "\\" || ch == "\"" || ch == "'" || ch == "&" || ch == "." || ch == "(") return 1
        return 0
    }
    return prev_is_ws(seg, i)
}

function is_deploy_suffix_ok(seg, pos,   n, ch, b) {
    n = length(seg)
    if (pos > n) return 1
    ch = substr(seg, pos, 1)
    b = j_ord(ch)
    if (b < 128) {
        if (is_ascii_ws_byte(b)) return 1
        if (ch == "\\" || ch == "\"" || ch == "'" || ch == ";" || ch == "&" || ch == "|" || ch == ")") return 1
        return 0
    }
    decode_utf8_at(seg, pos)
    return is_py_ws_cp(UCP)
}

function search_deploy(seg,   n, low, i, q, ch, clen) {
    n = length(seg)
    low = tolower(seg)
    for (i = 1; i <= n - 5; i++) {
        if (substr(low, i, 6) != "deploy") continue
        if (!is_deploy_prefix_ok(seg, i)) continue
        q = i + 5
        while (q < n) {
            ch = substr(low, q + 1, 1)
            if (index("abcdefghijklmnopqrstuvwxyz0123456789._-", ch) > 0) q++
            else break
        }
        clen = q - i + 1
        if (clen >= 4 && substr(low, q - 3, 4) == ".ps1") {
            if (is_deploy_suffix_ok(seg, q + 1)) return substr(seg, i, clen)
        } else if (clen >= 3 && substr(low, q - 2, 3) == ".sh") {
            if (is_deploy_suffix_ok(seg, q + 1)) return substr(seg, i, clen)
        }
    }
    return ""
}

function find_deploy_command(command,   n, i, start, segLen, sep, ch, seg, first, script) {
    n = length(command)
    start = 1
    for (i = 1; i <= n; i++) {
        ch = substr(command, i, 1)
        sep = 0
        if (ch == "&" && substr(command, i + 1, 1) == "&") sep = 2
        else if (ch == "|" && substr(command, i + 1, 1) == "|") sep = 2
        else if (ch == ";") sep = 1
        else if (ch == "\r" && substr(command, i + 1, 1) == "\n") sep = 2
        else if (ch == "\n") sep = 1
        if (sep > 0 || i == n) {
            if (sep > 0) segLen = i - start
            else segLen = i - start + 1
            seg = py_trim(substr(command, start, segLen))
            if (seg != "") {
                first = first_command(seg)
                if (!(first in READ_ONLY)) {
                    if (!has_dry_run(seg)) {
                        script = search_deploy(seg)
                        if (script != "") return script
                    }
                }
            }
            if (sep > 0) {
                i += sep - 1
                start = i + 1
            }
        }
    }
    return ""
}

function match_word_alt(s, low, pos, token,   tlen) {
    tlen = length(token)
    if (substr(low, pos, tlen) != token) return 0
    return boundary_after(s, pos + tlen)
}

function good_line(s, low,   n, i, j, ws, l) {
    if (index(s, "无异常") > 0) return 1
    if (index(s, "无失败") > 0) return 1
    if (index(s, "没有失败") > 0) return 1
    n = length(s)
    for (i = 1; i <= n; i++) {
        if (!boundary_before(s, i)) continue
        j = 0
        if (substr(s, i, 1) == "0") j = i + 1
        else if (substr(low, i, 2) == "no") j = i + 2
        else continue
        ws = 0
        while (j <= n) {
            l = py_ws_len_at(s, j)
            if (l == 0) break
            ws = 1
            j += l
        }
        if (!ws) continue
        if (match_word_alt(s, low, j, "error")) return 1
        if (match_word_alt(s, low, j, "errors")) return 1
        if (match_word_alt(s, low, j, "failure")) return 1
        if (match_word_alt(s, low, j, "failures")) return 1
        if (match_word_alt(s, low, j, "failed")) return 1
    }
    return 0
}

function line_failure_1(s, low,   n, i, l) {
    n = length(s)
    i = 1
    while (i <= n) {
        l = py_ws_len_at(s, i)
        if (l == 0) break
        i += l
    }
    if (i > n) return 0
    if (substr(s, i, 1) == "[") i++
    if (match_word_alt(s, low, i, "error")) return 1
    if (match_word_alt(s, low, i, "fatal")) return 1
    if (match_word_alt(s, low, i, "exception")) return 1
    if (match_word_alt(s, low, i, "panic")) return 1
    if (match_word_alt(s, low, i, "traceback")) return 1
    return 0
}

function try_failure_predicate(s, low, i, kw,   klen, n, j, ws, l) {
    klen = length(kw)
    if (substr(low, i, klen) != kw) return 0
    n = length(s)
    j = i + klen
    ws = 0
    while (j <= n) {
        l = py_ws_len_at(s, j)
        if (l == 0) break
        ws = 1
        j += l
    }
    if (!ws) return 0
    if (match_word_alt(s, low, j, "failed")) return 1
    if (match_word_alt(s, low, j, "failure")) return 1
    return 0
}

function line_failure_2(s, low,   n, i) {
    n = length(s)
    for (i = 1; i <= n; i++) {
        if (!boundary_before(s, i)) continue
        if (try_failure_predicate(s, low, i, "deployment")) return 1
        if (try_failure_predicate(s, low, i, "deploy")) return 1
        if (try_failure_predicate(s, low, i, "build")) return 1
        if (try_failure_predicate(s, low, i, "release")) return 1
        if (try_failure_predicate(s, low, i, "rollback")) return 1
    }
    return 0
}

function line_failure_3(s, low,   n, i, j, ws, l) {
    n = length(s)
    for (i = 1; i <= n; i++) {
        if (!boundary_before(s, i)) continue
        if (substr(low, i, 6) != "failed") continue
        j = i + 6
        ws = 0
        while (j <= n) {
            l = py_ws_len_at(s, j)
            if (l == 0) break
            ws = 1
            j += l
        }
        if (!ws) continue
        if (match_word_alt(s, low, j, "to")) return 1
    }
    return 0
}

function line_failure_4(s, low,   n, i, j) {
    n = length(s)
    for (i = 1; i <= n; i++) {
        if (!boundary_before(s, i)) continue
        if (substr(low, i, 8) != "rollback") continue
        j = i + 8
        if (substr(low, j, 2) == "ed" && boundary_after(s, j + 2)) return 1
        if (substr(low, j, 3) == "ing" && boundary_after(s, j + 3)) return 1
        if (boundary_after(s, j)) return 1
    }
    return 0
}

function line_failure(s, low) {
    if (line_failure_1(s, low)) return 1
    if (line_failure_2(s, low)) return 1
    if (line_failure_3(s, low)) return 1
    if (line_failure_4(s, low)) return 1
    if (index(s, "部署失败") > 0) return 1
    if (index(s, "发布失败") > 0) return 1
    if (index(s, "执行失败") > 0) return 1
    if (index(s, "启动失败") > 0) return 1
    if (index(s, "构建失败") > 0) return 1
    if (index(s, "上线失败") > 0) return 1
    if (index(s, "回滚") > 0) return 1
    return 0
}

function split_py_lines(text,   n, i, start, cnt, b1, b2, b3) {
    n = length(text)
    start = 1
    cnt = 0
    i = 1
    while (i <= n) {
        b1 = j_ord(substr(text, i, 1))
        if (b1 == 13) {
            LINES[++cnt] = substr(text, start, i - start)
            if (i < n && j_ord(substr(text, i + 1, 1)) == 10) i += 2
            else i += 1
            start = i
            continue
        }
        if (b1 == 10 || b1 == 11 || b1 == 12 || (b1 >= 28 && b1 <= 30)) {
            LINES[++cnt] = substr(text, start, i - start)
            i += 1
            start = i
            continue
        }
        if (b1 == 194 && i < n && j_ord(substr(text, i + 1, 1)) == 133) {
            LINES[++cnt] = substr(text, start, i - start)
            i += 2
            start = i
            continue
        }
        if (b1 == 226 && i + 2 <= n) {
            b2 = j_ord(substr(text, i + 1, 1))
            b3 = j_ord(substr(text, i + 2, 1))
            if (b2 == 128 && (b3 == 168 || b3 == 169)) {
                LINES[++cnt] = substr(text, start, i - start)
                i += 3
                start = i
                continue
            }
        }
        i++
    }
    if (start <= n) {
        LINES[++cnt] = substr(text, start, n - start + 1)
    }
    LINE_N = cnt
    return cnt
}

function find_failure_marker(text,   count, i, line, low) {
    count = split_py_lines(text)
    for (i = 1; i <= count; i++) {
        line = LINES[i]
        low = tolower(line)
        if (good_line(line, low)) continue
        if (line_failure(line, low)) return 1
    }
    return 0
}

function is_int_token(t) {
    if (index(t, ".") > 0) return 0
    if (index(t, "e") > 0) return 0
    if (index(t, "E") > 0) return 0
    return 1
}

function response_failed(n,   m, t, text, count, val) {
    if (n == 0) return 0
    t = J_TYPE[n]
    if (t == "object") {
        m = j_obj_get(n, "interrupted")
        if (m != 0 && J_TYPE[m] == "bool" && J_STR[m] == "true") return 1
        m = j_obj_get(n, "exit_code")
        if (m != 0) {
            if (J_TYPE[m] == "bool" && J_STR[m] == "true") return 1
            if (J_TYPE[m] == "number") {
                val = J_STR[m]
                if (is_int_token(val) && val != "0" && val != "-0") return 1
            }
        }
        m = j_obj_get(n, "error")
        if (m != 0 && J_TYPE[m] == "string" && has_non_ws(J_STR[m])) return 1
        text = ""
        count = 0
        m = j_obj_get(n, "stdout")
        if (m != 0 && J_TYPE[m] == "string") {
            if (count > 0) text = text "\n"
            text = text J_STR[m]
            count++
        }
        m = j_obj_get(n, "stderr")
        if (m != 0 && J_TYPE[m] == "string") {
            if (count > 0) text = text "\n"
            text = text J_STR[m]
            count++
        }
        m = j_obj_get(n, "output")
        if (m != 0 && J_TYPE[m] == "string") {
            if (count > 0) text = text "\n"
            text = text J_STR[m]
            count++
        }
        m = j_obj_get(n, "content")
        if (m != 0 && J_TYPE[m] == "string") {
            if (count > 0) text = text "\n"
            text = text J_STR[m]
            count++
        }
        if (count > 0 && has_non_ws(text)) return find_failure_marker(text)
        return 0
    }
    if (t == "string") {
        text = J_STR[n]
        if (has_non_ws(text)) return find_failure_marker(text)
        return 0
    }
    return 0
}

function replace_literal(s, from, to,   out, pos, flen) {
    flen = length(from)
    if (flen == 0) return s
    out = ""
    while ((pos = index(s, from)) > 0) {
        out = out substr(s, 1, pos - 1) to
        s = substr(s, pos + flen)
    }
    return out s
}

function escape_json_non_ascii(s,   out, i, n, b, cp, lo, hi) {
    out = ""
    n = length(s)
    i = 1
    while (i <= n) {
        b = j_ord(substr(s, i, 1))
        if (b < 127) {
            out = out substr(s, i, 1)
            i++
        } else if (b == 127) {
            out = out "\\u007f"
            i++
        } else {
            decode_utf8_at(s, i)
            cp = UCP
            if (cp <= 65535) {
                out = out sprintf("\\u%04x", cp)
            } else {
                cp = cp - 65536
                hi = 55296 + int(cp / 1024)
                lo = 56320 + (cp % 1024)
                out = out sprintf("\\u%04x\\u%04x", hi, lo)
            }
            i += ULEN
        }
    }
    return out
}

function build_output_json(context,   obj, inner, s) {
    obj = j_new("object", "")
    inner = j_new("object", "")
    j_obj_set(obj, "hookSpecificOutput", inner)
    j_obj_set(inner, "hookEventName", j_new("string", "PostToolUse"))
    j_obj_set(inner, "additionalContext", j_new("string", context))
    s = j_dump(obj, "spaced", 0)
    return escape_json_non_ascii(s)
}

function process_hook_input(root,   n, toolName, toolInput, bg, cmd, script, sessionId, promptId, toolUseId, cwd, identity, context, json, path) {
    if (J_TYPE[root] != "object") return
    n = j_obj_get(root, "hook_event_name")
    if (n != 0 && J_TYPE[n] != "null") {
        if (J_TYPE[n] != "string" || J_STR[n] != "PostToolUse") return
    }
    n = j_obj_get(root, "tool_name")
    if (n == 0 || J_TYPE[n] != "string") return
    toolName = J_STR[n]
    if (toolName != "Bash" && toolName != "PowerShell") return
    n = j_obj_get(root, "tool_input")
    if (n == 0 || J_TYPE[n] != "object") return
    toolInput = n
    bg = j_obj_get(toolInput, "run_in_background")
    if (bg != 0 && J_TYPE[bg] == "bool" && J_STR[bg] == "true") return
    n = j_obj_get(toolInput, "command")
    if (n == 0 || J_TYPE[n] != "string") return
    cmd = J_STR[n]
    if (py_trim(cmd) == "") return
    script = find_deploy_command(cmd)
    if (script == "") return
    if (response_failed(j_obj_get(root, "tool_response"))) return

    n = j_obj_get(root, "session_id")
    if (n != 0 && J_TYPE[n] == "string") sessionId = J_STR[n]
    else sessionId = ""
    n = j_obj_get(root, "prompt_id")
    if (n != 0 && J_TYPE[n] == "string") promptId = J_STR[n]
    else promptId = ""
    n = j_obj_get(root, "tool_use_id")
    if (n != 0 && J_TYPE[n] == "string") toolUseId = J_STR[n]
    else toolUseId = ""
    n = j_obj_get(root, "cwd")
    if (n != 0 && J_TYPE[n] == "string" && J_STR[n] != "") cwd = J_STR[n]
    else cwd = "未知"

    if (promptId != "") {
        if (sessionId != "") identity = sessionId "|" promptId
        else identity = "nosession|" promptId
    } else if (sessionId != "") {
        identity = sessionId "|no-prompt"
    } else if (toolUseId != "") {
        identity = "nosession|" toolUseId
    } else {
        identity = ""
    }

    context = replace_literal(REMINDER_TEMPLATE, "{script}", script)
    context = replace_literal(context, "{cwd}", cwd)
    json = build_output_json(context)

    path = outdir "/output"
    printf "%s", json > path
    close(path)
    if (identity != "") {
        path = outdir "/identity"
        printf "%s", identity > path
        close(path)
    } else {
        path = outdir "/no_identity"
        printf "%s", "1" > path
        close(path)
    }
    path = outdir "/candidate"
    printf "%s", "1" > path
    close(path)
}
