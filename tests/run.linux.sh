#!/bin/sh
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
YANG_PLATFORM=linux
export YANG_PLATFORM
exec bash "$dir/run.core.sh" "$@"
