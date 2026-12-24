#!/bin/sh
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
YANG_PLATFORM=linux
YANG_VALIDATE_PROG=$(basename -- "$0")
export YANG_PLATFORM YANG_VALIDATE_PROG
exec sh "$DIR/validate-skills.core.sh" "$@"
