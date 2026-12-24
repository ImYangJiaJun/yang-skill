#!/bin/sh
dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || exit 0
[ -n "$dir" ] || exit 0
YANG_PLATFORM=linux exec sh "$dir/deploy_notify_hook.core.sh" "$@"
