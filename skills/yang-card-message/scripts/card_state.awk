# POSIX awk state queries for yang-card-message (check-duplicate / targets).
# Run with: LC_ALL=C awk -f lib/json.awk -f card_state.awk
# The shell entry supplies command and paths via environment variables.

BEGIN {
    CS_CMD = ENVIRON["CS_CMD"]
    CS_STATE = ENVIRON["CS_STATE"]
    if (CS_CMD == "check") cs_check()
    else if (CS_CMD == "targets") cs_targets()
    exit 0
}

function cs_jstr(s,   out, i, ch, b) {
    out = ""
    for (i = 1; i <= length(s); i++) {
        ch = substr(s, i, 1)
        b = j_ord(ch)
        if (ch == "\\") out = out "\\\\"
        else if (ch == "\"") out = out "\\\""
        else if (b == 9) out = out "\\t"
        else if (b == 10) out = out "\\n"
        else if (b == 13) out = out "\\r"
        else if (b < 32) out = out sprintf("\\u%04x", b)
        else out = out ch
    }
    return "\"" out "\""
}

function cs_field(arr, n, idx) {
    if (idx <= n) return arr[idx]
    return ""
}

function cs_check(   line, f, n, found, i, key) {
    key = ENVIRON["CS_KEY"]
    found = 0
    while ((getline line < CS_STATE) > 0) {
        n = split(line, f, "\t")
        if (n >= 2 && f[2] == key) {
            found = 1
            for (i = 1; i <= 10; i++) R[i] = cs_field(f, n, i)
        }
    }
    close(CS_STATE)
    if (!found) {
        printf "{\"ok\": true, \"exists\": false}\n"
        return
    }
    printf "{\"ok\": true, \"exists\": true, \"key\": %s, \"kind\": %s, \"status\": %s, \"target_type\": %s, \"target_id\": %s, \"target_label\": %s, \"content_hash\": %s, \"message_id\": %s, \"chat_id\": %s, \"updated_at\": %s}\n", \
        cs_jstr(R[2]), cs_jstr(R[3]), cs_jstr(R[4]), cs_jstr(R[5]), cs_jstr(R[6]), cs_jstr(R[7]), cs_jstr(R[8]), cs_jstr(R[9]), cs_jstr(R[10]), cs_jstr(R[1])
}

function cs_targets(   line, f, n, i, limit, count, key, out, tt, tid) {
    limit = ENVIRON["CS_LIMIT"] + 0
    if (limit <= 0) limit = 8
    count = 0
    out = ""
    # Read all rows in order, then scan backwards for most recent distinct targets.
    while ((getline line < CS_STATE) > 0) {
        NLINES++
        LINES[NLINES] = line
    }
    close(CS_STATE)
    for (i = NLINES; i >= 1; i--) {
        n = split(LINES[i], f, "\t")
        if (n < 6) continue
        tt = f[5]
        tid = f[6]
        key = tt SUBSEP tid
        if (key in SEEN) continue
        SEEN[key] = 1
        count++
        if (count > 1) out = out ", "
        out = out "{\"target_type\": " cs_jstr(tt) ", \"target_id\": " cs_jstr(tid) ", \"target_label\": " cs_jstr(cs_field(f, n, 7)) ", \"last_status\": " cs_jstr(f[4]) ", \"last_at\": " cs_jstr(f[1]) "}"
        if (count >= limit) break
    }
    printf "{\"ok\": true, \"targets\": [%s]}\n", out
}
