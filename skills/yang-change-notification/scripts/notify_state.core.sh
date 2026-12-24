#!/bin/sh
# Shared POSIX entry for macOS/Linux: deploy change-notification state helper.
# Local bookkeeping only: never calls Feishu and never writes requirements.

dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || {
    printf '%s\n' '{"ok": false, "error": "无法定位脚本目录"}' >&2
    exit 2
}
[ -n "$dir" ] || {
    printf '%s\n' '{"ok": false, "error": "无法定位脚本目录"}' >&2
    exit 2
}
if [ ! -f "$dir/lib/posix.sh" ]; then
    printf '%s\n' '{"ok": false, "error": "缺少共享脚本库"}' >&2
    exit 2
fi
. "$dir/lib/posix.sh"

cleanup_seed=''
cleanup_key_prefix=''
cleanup_state_tmp=''

cleanup_temp() {
    if [ -n "$cleanup_seed" ]; then
        rm -f -- "$cleanup_seed" 2>/dev/null
    fi
    if [ -n "$cleanup_key_prefix" ]; then
        rm -f -- "${cleanup_key_prefix}.p" "${cleanup_key_prefix}.h" "${cleanup_key_prefix}.t" "${cleanup_key_prefix}.i" "${cleanup_key_prefix}.joined" 2>/dev/null
    fi
    if [ -n "$cleanup_state_tmp" ]; then
        rm -f -- "$cleanup_state_tmp" 2>/dev/null
    fi
    return 0
}
trap cleanup_temp 0
trap 'cleanup_temp; exit 2' 1 2 15

platform=$(yang_platform)

py_expanduser() {
    p=$1
    case "$p" in
        "~")
            printf '%s' "${HOME:-}"
            ;;
        "~/"*)
            rest=${p#??}
            if [ -z "${HOME:-}" ]; then
                printf '%s' "$p"
            elif [ "${HOME%/}" != "$HOME" ]; then
                printf '%s%s' "$HOME" "$rest"
            else
                printf '%s/%s' "$HOME" "$rest"
            fi
            ;;
        *)
            printf '%s' "$p"
            ;;
    esac
}

normalize_posix_path() {
    p=$1
    lead=''
    rest=$p
    case "$rest" in
        /*)
            if [ "${rest#//}" != "$rest" ] && [ "${rest#///}" = "$rest" ]; then
                lead='//'
                rest=${rest#//}
            else
                lead='/'
                while [ "${rest#/}" != "$rest" ]; do
                    rest=${rest#/}
                done
            fi
            ;;
    esac
    res=''
    while [ -n "$rest" ]; do
        case "$rest" in
            */*)
                part=${rest%%/*}
                rest=${rest#*/}
                ;;
            *)
                part=$rest
                rest=''
                ;;
        esac
        case "$part" in
            ''|'.')
                continue
                ;;
        esac
        if [ -z "$res" ]; then
            res=$part
        else
            res="$res/$part"
        fi
    done
    if [ -z "$res" ]; then
        if [ -n "$lead" ]; then
            printf '%s' "$lead"
        else
            printf '%s' '.'
        fi
    else
        printf '%s%s' "$lead" "$res"
    fi
}

join_posix_path() {
    b=$1
    l=$2
    case "$b" in
        '')
            printf '%s' "$l"
            ;;
        '/')
            printf '/%s' "$l"
            ;;
        '.')
            printf '%s' "$l"
            ;;
        */)
            printf '%s%s' "$b" "$l"
            ;;
        *)
            printf '%s/%s' "$b" "$l"
            ;;
    esac
}

resolve_state_dir() {
    if [ -n "${YANG_CHANGE_NOTIFICATION_HOME:-}" ]; then
        base=$(py_expanduser "$YANG_CHANGE_NOTIFICATION_HOME")
        normalize_posix_path "$base"
        return 0
    fi
    if [ -n "${XDG_STATE_HOME:-}" ]; then
        root=$(py_expanduser "$XDG_STATE_HOME")
    else
        home_dir=$(py_expanduser "~")
        if [ -z "$home_dir" ]; then
            home_dir='/'
        fi
        root=$(join_posix_path "$home_dir" ".local/state")
    fi
    normalize_posix_path "$(join_posix_path "$root" "yang-skill/change-notification")"
}

state_dir=$(resolve_state_dir)
state_path=$(join_posix_path "$state_dir" "state.json")

seed=$(yang_mktemp_file) || {
    printf '%s\n' '{"ok": false, "error": "无法创建临时文件"}' >&2
    exit 2
}
if [ -z "$seed" ] || [ ! -f "$seed" ]; then
    printf '%s\n' '{"ok": false, "error": "无法创建临时文件"}' >&2
    exit 2
fi
cleanup_seed=$seed
token=${seed##*/}
state_tmp=$(join_posix_path "$state_dir" "state.${token}.tmp")
cleanup_state_tmp=$state_tmp
rm -f -- "$seed" 2>/dev/null
cleanup_seed=''

now=$(yang_utc_now)
export YANG_STATE_DIR="$state_dir"
export YANG_STATE_PATH="$state_path"
export YANG_STATE_TMP="$state_tmp"
export YANG_NOW="$now"
export YANG_PLATFORM="$platform"

if [ "${1:-}" = "key" ]; then
    key_prefix="${seed}.key"
    cleanup_key_prefix=$key_prefix
    export YANG_KEY_PREFIX="$key_prefix"
    export YANG_KEY_PHASE='fields'
    LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/notify_state.awk" -- "$@"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        exit "$rc"
    fi
    joined="${key_prefix}.joined"
    if ! {
        cat "${key_prefix}.p"
        printf '\000'
        cat "${key_prefix}.h"
        printf '\000'
        cat "${key_prefix}.t"
        printf '\000'
        cat "${key_prefix}.i"
    } > "$joined"; then
        printf '%s\n' '{"ok": false, "error": "无法生成幂等键"}' >&2
        exit 2
    fi
    digest=$(yang_sha256_file "$joined" 2>/dev/null)
    if [ -z "$digest" ]; then
        printf '%s\n' '{"ok": false, "error": "无法计算 SHA-256"}' >&2
        exit 2
    fi
    export YANG_KEY_DIGEST="$digest"
    export YANG_KEY_PHASE='out'
    LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/notify_state.awk" -- "$@"
    exit $?
fi

LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/notify_state.awk" -- "$@"
exit $?
