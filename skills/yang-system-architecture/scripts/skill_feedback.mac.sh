#!/bin/sh
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
YANG_PLATFORM=mac exec sh "$dir/skill_feedback.core.sh" "$@"
