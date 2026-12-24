#!/bin/sh
# Claude Code hook entry. Hooks run through `sh -c` on macOS/Linux and Git Bash on
# Windows, so this dispatcher picks the native implementation and always exits 0:
# a hook problem must never surface as a failed tool call.

dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd) || exit 0

case "$(uname -s 2>/dev/null)" in
    Darwin)
        sh "$dir/deploy_notify_hook.mac.sh" 2>/dev/null
        ;;
    Linux)
        sh "$dir/deploy_notify_hook.linux.sh" 2>/dev/null
        ;;
    MINGW*|MSYS*|CYGWIN*|Windows_NT)
        ps1="$dir/deploy_notify_hook.ps1"
        if command -v cygpath >/dev/null 2>&1; then
            ps1=$(cygpath -w "$ps1" 2>/dev/null) || ps1="$dir/deploy_notify_hook.ps1"
        fi
        if command -v powershell.exe >/dev/null 2>&1; then
            powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps1" 2>/dev/null
        elif command -v powershell >/dev/null 2>&1; then
            powershell -NoProfile -ExecutionPolicy Bypass -File "$ps1" 2>/dev/null
        fi
        ;;
esac

exit 0
