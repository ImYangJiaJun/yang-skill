#!/bin/sh
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || {
    printf '%s\n' '{"ok": false, "error": "无法定位脚本目录"}' >&2
    exit 2
}
YANG_PLATFORM=linux exec sh "$dir/notify_state.core.sh" "$@"
