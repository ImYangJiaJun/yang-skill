#!/bin/sh
# 兼容入口：自动识别 macOS / Linux 并转交对应平台入口。
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
case "$(uname -s 2>/dev/null)" in
    Darwin) exec sh "$SCRIPT_DIR/sync-skills.mac.sh" "$@" ;;
    Linux) exec sh "$SCRIPT_DIR/sync-skills.linux.sh" "$@" ;;
    *) echo "不支持的平台: $(uname -s 2>/dev/null)" >&2; exit 2 ;;
esac
