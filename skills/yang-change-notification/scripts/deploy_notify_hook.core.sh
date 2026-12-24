#!/bin/sh
# Shared POSIX entry for macOS/Linux: Claude Code PostToolUse hook reminder.
# Always exits 0 and stays silent unless a reminder is due.

exec 2>/dev/null

dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || exit 0
[ -n "$dir" ] || exit 0
[ -f "$dir/lib/posix.sh" ] || exit 0
. "$dir/lib/posix.sh" || exit 0
[ -f "$dir/lib/json.awk" ] || exit 0
[ -f "$dir/deploy_notify_hook.awk" ] || exit 0

yang_expand_tilde() {
    case "$1" in
        "~") printf '%s' "${HOME:-}" ;;
        "~/"*) printf '%s/%s' "${HOME:-}" "${1#??}" ;;
        *) printf '%s' "$1" ;;
    esac
}

yang_trim_dir_slash() {
    ts=$1
    while [ -n "$ts" ] && [ "${ts%/}" != "$ts" ]; do
        ts=${ts%/}
    done
    [ -n "$ts" ] || ts=/
    printf '%s' "$ts"
}

yang_resolve_marker_dir() {
    if [ -n "${YANG_CHANGE_NOTIFICATION_HOOK_STATE:-}" ]; then
        yang_trim_dir_slash "$(yang_expand_tilde "$YANG_CHANGE_NOTIFICATION_HOOK_STATE")"
        return 0
    fi
    if [ -n "${CLAUDE_PLUGIN_DATA:-}" ]; then
        pd=$(yang_trim_dir_slash "$CLAUDE_PLUGIN_DATA")
        printf '%s/change-notification-hooks' "$pd"
        return 0
    fi
    if [ -n "${YANG_CHANGE_NOTIFICATION_HOME:-}" ]; then
        shome=$(yang_trim_dir_slash "$(yang_expand_tilde "$YANG_CHANGE_NOTIFICATION_HOME")")
        printf '%s/hook-reminders' "$shome"
        return 0
    fi
    if [ -n "${XDG_STATE_HOME:-}" ]; then
        root=$(yang_trim_dir_slash "$(yang_expand_tilde "$XDG_STATE_HOME")")
    else
        root="$(yang_trim_dir_slash "${HOME:-/}")/.local/state"
    fi
    printf '%s/yang-skill/change-notification/hook-reminders' "$root"
}

yang_file_mtime() {
    [ -n "$1" ] || return 1
    ym=$(stat -c %Y "$1" 2>/dev/null) || ym=''
    if [ -n "$ym" ]; then
        printf '%s\n' "$ym"
        return 0
    fi
    ym=$(stat -f %m "$1" 2>/dev/null) || ym=''
    if [ -n "$ym" ]; then
        printf '%s\n' "$ym"
        return 0
    fi
    return 1
}

yang_prune_markers() {
    pdir=$1
    pnow=$2
    [ -d "$pdir" ] || return 0
    for pfile in "$pdir"/* "$pdir"/.*; do
        [ -e "$pfile" ] || continue
        [ -f "$pfile" ] || continue
        case "${pfile##*/}" in
            .|..) continue ;;
        esac
        pm=$(yang_file_mtime "$pfile") || continue
        [ -n "$pm" ] || continue
        if [ $((pnow - pm)) -gt 604800 ]; then
            rm -f -- "$pfile" 2>/dev/null || :
        fi
    done
    return 0
}

cleanup_tmp=''
cleanup_hook_tmp() {
    if [ -n "$cleanup_tmp" ] && [ -d "$cleanup_tmp" ]; then
        rm -rf -- "$cleanup_tmp" 2>/dev/null || :
    fi
}
trap cleanup_hook_tmp 0 1 2 15

outdir=$(yang_mktemp_dir) || exit 0
[ -n "$outdir" ] || exit 0
cleanup_tmp=$outdir

LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/deploy_notify_hook.awk" -v outdir="$outdir" >/dev/null 2>&1

[ -f "$outdir/candidate" ] || exit 0

due=1
if [ ! -f "$outdir/no_identity" ] && [ -s "$outdir/identity" ]; then
    hash=$(yang_sha256_file "$outdir/identity" 2>/dev/null)
    digest=''
    if [ -n "$hash" ]; then
        digest=$(printf '%s' "$hash" | awk '{ print substr($1, 1, 16) }')
    fi
    if [ -n "$digest" ]; then
        marker_dir=$(yang_resolve_marker_dir)
        if [ -n "$marker_dir" ] && mkdir -p -- "$marker_dir" 2>/dev/null; then
            now=$(date +%s 2>/dev/null) || now=''
            [ -n "$now" ] || now=0
            yang_prune_markers "$marker_dir" "$now"
            marker=$marker_dir/$digest.reminded
            if [ -e "$marker" ]; then
                due=0
            else
                printf '%s' "$now" > "$marker" 2>/dev/null || :
                due=1
            fi
        else
            due=1
        fi
    fi
fi

if [ "$due" -eq 1 ]; then
    LC_ALL=C awk -f "$dir/lib/json.awk" -f "$dir/deploy_notify_hook.awk" -v outdir="$outdir" -v phase=emit </dev/null 2>/dev/null
fi
exit 0
