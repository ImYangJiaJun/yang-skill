#!/bin/sh
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
[ -n "$dir" ] || exit 2
YANG_PLATFORM=linux
export YANG_PLATFORM
exec sh "$dir/card_state.core.sh" "$@"
