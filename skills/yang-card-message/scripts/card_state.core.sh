#!/bin/sh
# Shared POSIX entry for macOS/Linux: private delivery ledger for yang-card-message.
# Local bookkeeping only: never calls Feishu and never writes project data.

dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
[ -n "$dir" ] || exit 2
. "$dir/lib/posix.sh" || exit 2
dir=$(yang_script_dir "$0") || exit 2
[ -n "$dir" ] || exit 2

cs_error_exit() {
    printf 'card_state: %s\n' "$1" >&2
    exit 2
}

valid_hex64() {
    case "$1" in
        *[!0-9a-f]*|'') return 1 ;;
    esac
    [ ${#1} -eq 64 ]
}

valid_kind() {
    case "$1" in
        confirm|reply|progress|ack) return 0 ;;
    esac
    return 1
}

valid_target_type() {
    case "$1" in
        user|group) return 0 ;;
    esac
    return 1
}

valid_key_chars() {
    case "$1" in
        ''|*[!A-Za-z0-9._:-]*) return 1 ;;
    esac
    [ ${#1} -le 50 ]
}

sanitize_field() {
    printf '%s' "$1" | tr '\t\r\n' '   '
}

state_home() {
    if [ -n "${YANG_CARD_MESSAGE_HOME:-}" ]; then
        printf '%s' "$YANG_CARD_MESSAGE_HOME"
        return
    fi
    base=${XDG_STATE_HOME:-}
    if [ -z "$base" ]; then
        base="${HOME:-}/.local/state"
    fi
    printf '%s/yang-skill/card-message' "${base%/}"
}

STATE_FILE="$(state_home)/state.tsv"

cmd=${1:-}
[ $# -gt 0 ] && shift

case "$cmd" in
    key|check-duplicate|record|targets) : ;;
    ''|-h|--help)
        printf 'usage: card_state {key|check-duplicate|record|targets} [options]\n'
        exit 0
        ;;
    *)
        cs_error_exit "未知命令: $cmd"
        ;;
esac

# Parse --name value / --name=value options into CS_* environment variables.
while [ $# -gt 0 ]; do
    case "$1" in
        --key|--kind|--content-hash|--target-type|--target-id|--target-label|--status|--message-id|--chat-id|--limit)
            [ $# -ge 2 ] || cs_error_exit "$1 缺少参数值"
            name=${1#--}
            val=$2
            shift 2
            ;;
        --key=*|--kind=*|--content-hash=*|--target-type=*|--target-id=*|--target-label=*|--status=*|--message-id=*|--chat-id=*|--limit=*)
            name=${1%%=*}
            name=${name#--}
            val=${1#*=}
            shift
            ;;
        -h|--help)
            printf 'usage: card_state {key|check-duplicate|record|targets} [options]\n'
            exit 0
            ;;
        *)
            cs_error_exit "未知参数: $1"
            ;;
    esac
    case "$name" in
        key) CS_KEY=$val ;;
        kind) CS_KIND=$val ;;
        content-hash) CS_HASH=$val ;;
        target-type) CS_TT=$val ;;
        target-id) CS_TID=$val ;;
        target-label) CS_TLABEL=$val ;;
        status) CS_STATUS=$val ;;
        message-id) CS_MID=$val ;;
        chat-id) CS_CID=$val ;;
        limit) CS_LIMIT=$val ;;
    esac
done

CS_KEY=${CS_KEY:-}
CS_KIND=${CS_KIND:-}
CS_HASH=${CS_HASH:-}
CS_TT=${CS_TT:-}
CS_TID=${CS_TID:-}
CS_TLABEL=${CS_TLABEL:-}
CS_STATUS=${CS_STATUS:-}
CS_MID=${CS_MID:-}
CS_CID=${CS_CID:-}
CS_LIMIT=${CS_LIMIT:-8}

case "$cmd" in
    key)
        valid_kind "$CS_KIND" || cs_error_exit "kind 必须是 confirm、reply、progress 或 ack"
        valid_hex64 "$CS_HASH" || cs_error_exit "content-hash 必须是 64 位小写十六进制"
        valid_target_type "$CS_TT" || cs_error_exit "target-type 必须是 user 或 group"
        [ -n "$CS_TID" ] || cs_error_exit "target-id 不能为空"
        material=$(printf 'card-message\n%s\n%s\n%s\n%s' "$CS_KIND" "$CS_HASH" "$CS_TT" "$CS_TID")
        digest=$(yang_sha256_text "$material") || cs_error_exit "无法计算幂等键"
        key="cm-$(printf '%s' "$digest" | cut -c1-20)"
        printf '{"ok": true, "key": "%s"}\n' "$key"
        ;;
    check-duplicate)
        valid_key_chars "$CS_KEY" || cs_error_exit "缺少或非法的 --key"
        CS_CMD=check CS_STATE=$STATE_FILE CS_KEY=$CS_KEY \
            LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/card_state.awk"
        ;;
    record)
        valid_key_chars "$CS_KEY" || cs_error_exit "缺少或非法的 --key"
        valid_kind "$CS_KIND" || cs_error_exit "kind 必须是 confirm、reply、progress 或 ack"
        case "$CS_STATUS" in
            pending|sent|failed|unknown) : ;;
            *) cs_error_exit "status 必须是 pending、sent、failed 或 unknown" ;;
        esac
        valid_target_type "$CS_TT" || cs_error_exit "target-type 必须是 user 或 group"
        [ -n "$CS_TID" ] || cs_error_exit "target-id 不能为空"
        valid_hex64 "$CS_HASH" || cs_error_exit "content-hash 必须是 64 位小写十六进制"
        if [ "$CS_STATUS" = "sent" ] && [ -z "$CS_MID" ]; then
            cs_error_exit "status=sent 时必须提供 --message-id"
        fi
        updated=$(yang_utc_now)
        line=$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' \
            "$(sanitize_field "$updated")" "$CS_KEY" "$CS_KIND" "$CS_STATUS" "$CS_TT" \
            "$(sanitize_field "$CS_TID")" "$(sanitize_field "$CS_TLABEL")" "$CS_HASH" \
            "$(sanitize_field "$CS_MID")" "$(sanitize_field "$CS_CID")")
        mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null || cs_error_exit "无法创建状态目录"
        printf '%s\n' "$line" >> "$STATE_FILE" 2>/dev/null || cs_error_exit "无法写入状态文件"
        printf '{"ok": true, "key": "%s", "status": "%s"}\n' "$CS_KEY" "$CS_STATUS"
        ;;
    targets)
        case "$CS_LIMIT" in
            ''|*[!0-9]*) cs_error_exit "limit 必须是 1-50 的整数" ;;
        esac
        if [ "$CS_LIMIT" -lt 1 ] || [ "$CS_LIMIT" -gt 50 ]; then
            cs_error_exit "limit 必须是 1-50 的整数"
        fi
        if [ ! -f "$STATE_FILE" ]; then
            printf '{"ok": true, "targets": []}\n'
            exit 0
        fi
        CS_CMD=targets CS_STATE=$STATE_FILE CS_LIMIT=$CS_LIMIT \
            LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/card_state.awk"
        ;;
esac
exit 0
