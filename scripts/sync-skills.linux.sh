#!/bin/sh
YANG_PLATFORM=linux
export YANG_PLATFORM
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
exec bash "$SCRIPT_DIR/sync-skills.core.sh" "$@"
