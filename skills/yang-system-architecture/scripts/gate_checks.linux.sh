#!/bin/sh
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
YANG_PLATFORM=linux exec sh "$dir/gate_checks.core.sh" "$@"
