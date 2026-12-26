#!/bin/sh
# Phase 1 of yang-multi-host-collab is Windows-only. This POSIX core entry is an
# explicit unsupported stub so macOS/Linux callers and CI receive a stable JSON
# error instead of silently doing nothing.

printf '%s\n' '{"ok":false,"command":null,"exitCode":2,"error":{"code":2,"reasonCode":"platform_unsupported","message":"yang-multi-host-collab phase 1 supports Windows only (PowerShell 5.1 / cmd)."}}'
exit 2
