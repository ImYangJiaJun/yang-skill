#!/bin/sh
# Claude Code passive multi-host hook dispatcher. Hooks run through sh on every
# platform; Windows uses the PowerShell implementation, while macOS/Linux are
# no-ops in this phase. Always exits 0.

dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd) || exit 0

case "$(uname -s 2>/dev/null)" in
    Darwin)
        sh "$dir/multi_host_hook.mac.sh" 2>/dev/null
        ;;
    Linux)
        sh "$dir/multi_host_hook.linux.sh" 2>/dev/null
        ;;
    MINGW*|MSYS*|CYGWIN*|Windows_NT)
        ps1="$dir/multi_host_hook.ps1"
        if command -v cygpath >/dev/null 2>&1; then
            ps1=$(cygpath -w "$ps1" 2>/dev/null) || ps1="$dir/multi_host_hook.ps1"
        fi
        if command -v powershell.exe >/dev/null 2>&1; then
            powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ps1" 2>/dev/null
        elif command -v powershell >/dev/null 2>&1; then
            powershell -NoProfile -ExecutionPolicy Bypass -File "$ps1" 2>/dev/null
        fi
        ;;
esac

exit 0
