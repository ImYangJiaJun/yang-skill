#!/bin/sh
dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) || exit 0
[ -n "$dir" ] || exit 0
YANG_DEV_HABITS_PLATFORM=linux exec sh "$dir/dev_habits_hook.core.sh" "$@"
