#!/usr/bin/env bash
# Native cross-platform test runner (bash 3.2+ / Git Bash; no Python/Perl/Node).
#
# Usage:
#   bash tests/run.core.sh [--variant ps1|cmd|core|mac|linux]... [--suite NAME]...
#
# Defaults:
#   Windows (Git Bash/MINGW): ps1 cmd core mac linux
#   macOS:                    mac core
#   Linux:                    linux core
#
# Suites live in tests/suites/<name>.sh and are sourced once per variant.

_self_path=$(printf '%s' "$0" | tr '\\' '/')
case "$_self_path" in
    */*) _self_dir=${_self_path%/*} ;;
    *) _self_dir=. ;;
esac
TESTS_DIR=$(CDPATH= cd -- "$_self_dir" && pwd -P) || exit 2
REPO_ROOT=$(CDPATH= cd -- "$TESTS_DIR/.." && pwd -P) || exit 2
RUN_LIB_DIR="$TESTS_DIR/lib"
YANG_TEST_REPO=$REPO_ROOT
export YANG_TEST_REPO

if [ ! -f "$RUN_LIB_DIR/runner_lib.sh" ]; then
    printf 'run.core.sh: missing %s\n' "$RUN_LIB_DIR/runner_lib.sh" >&2
    exit 2
fi
. "$RUN_LIB_DIR/runner_lib.sh"

usage() {
    cat <<'EOF'
Usage: bash tests/run.core.sh [OPTIONS]

Options:
  --variant V   Run one variant (ps1, cmd, core, mac, linux); repeatable.
                Defaults depend on the detected platform.
  --suite S     Run one suite from tests/suites/<S>.sh; repeatable.
                Defaults: change_notification validator gate_checks skill_feedback multi_host dev_habits card_message
  -h, --help    Show this help.
EOF
}

PLATFORM=$(detect_platform)
case "$PLATFORM" in
    windows) DEFAULT_VARIANTS="ps1 cmd core mac linux" ;;
    mac) DEFAULT_VARIANTS="mac core" ;;
    linux) DEFAULT_VARIANTS="linux core" ;;
    *) DEFAULT_VARIANTS="core" ;;
esac
DEFAULT_SUITES="change_notification validator gate_checks skill_feedback multi_host dev_habits card_message"

VARIANTS=""
SUITES=""
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --variant)
            [ $# -ge 2 ] || { printf 'run.core.sh: --variant requires a value\n' >&2; exit 2; }
            VARIANTS="$VARIANTS $2"
            shift 2
            ;;
        --variant=*)
            _val=${1#*=}
            [ -n "$_val" ] || { printf 'run.core.sh: --variant requires a non-empty value\n' >&2; exit 2; }
            VARIANTS="$VARIANTS $_val"
            shift
            ;;
        --suite)
            [ $# -ge 2 ] || { printf 'run.core.sh: --suite requires a value\n' >&2; exit 2; }
            SUITES="$SUITES $2"
            shift 2
            ;;
        --suite=*)
            _val=${1#*=}
            [ -n "$_val" ] || { printf 'run.core.sh: --suite requires a non-empty value\n' >&2; exit 2; }
            SUITES="$SUITES $_val"
            shift
            ;;
        *)
            printf 'run.core.sh: unknown argument: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ -z "$VARIANTS" ]; then
    VARIANTS=$DEFAULT_VARIANTS
fi
if [ -z "$SUITES" ]; then
    SUITES=$DEFAULT_SUITES
fi

for _v in $VARIANTS; do
    case "$_v" in
        ps1|cmd|core|mac|linux) : ;;
        *)
            printf 'run.core.sh: unknown variant: %s (expected ps1, cmd, core, mac, linux)\n' "$_v" >&2
            exit 2
            ;;
    esac
done
for _s in $SUITES; do
    _s=${_s%.sh}
    if [ ! -f "$TESTS_DIR/suites/$_s.sh" ]; then
        printf 'run.core.sh: unknown suite: %s\n' "$_s" >&2
        exit 2
    fi
done

_tmp_base=${TMPDIR:-/tmp}
_tmp_base=${_tmp_base%/}
RUN_TMP=$(mktemp -d "$_tmp_base/yang-skill-tests.XXXXXX") || {
    printf 'run.core.sh: failed to create temp dir under %s\n' "$_tmp_base" >&2
    exit 2
}
cleanup() {
    if [ -n "${RUN_TMP:-}" ] && [ -d "$RUN_TMP" ]; then
        rm -rf "$RUN_TMP"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

printf 'native test runner: platform=%s variants=%s\n' "$PLATFORM" "$(printf '%s' "$VARIANTS" | sed 's/^ *//')"

for _v in $VARIANTS; do
    CURRENT_VARIANT=$_v
    printf '\n== variant: %s ==\n' "$_v"
    for _s in $SUITES; do
        _s=${_s%.sh}
        # shellcheck disable=SC1090
        . "$TESTS_DIR/suites/$_s.sh"
    done
done

printf '\nTOTAL: %d passed, %d failed, %d skipped suites\n' \
    "$TEST_PASS_TOTAL" "$TEST_FAIL_TOTAL" "$SUITE_SKIP_TOTAL"
if [ "$TEST_FAIL_TOTAL" -ne 0 ]; then
    exit 1
fi
exit 0
