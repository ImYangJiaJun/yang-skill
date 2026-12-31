# Shared runner library for native cross-platform tests.
# Sourced by tests/run.core.sh (bash 3.2+; POSIX sh for tool invocation).
#
# Conventions:
#   assert_eq <label> <expected> <actual>
#   assert_ne <label> <unexpected> <actual>
#   assert_contains <label> <haystack> <needle>
#   assert_not_contains <label> <haystack> <needle>
#   assert_match <label> <ere> <text>
#   assert_not_match <label> <ere> <text>
#   assert_exit <label> <expected> <actual>
#   assert_file <label> <path>
#   assert_not_file <label> <path>
#   assert_nonempty <label> <text>
#   assert_json_eq <label> <path> <expected> [file]
#   assert_json_type <label> <path> <expected_type> [file]
#   assert_json_len <label> <path> <expected> [file]
#   assert_json_exists <label> <path> [file]
#   assert_json_missing <label> <path> [file]
#   assert_json_has <label> <path> [file]
#
# run_tool <name> [args...] runs the current variant of a repo tool with
# optional stdin via RUN_STDIN or RUN_STDIN_FILE, capturing stdout/stderr/exit
# into RUN_OUT, RUN_ERR, RUN_EXIT (and RUN_OUT_FILE / RUN_ERR_FILE / RUN_JSON_FILE).
# Stdin variables are consumed (reset) by each run.

TEST_PASS_TOTAL=0
TEST_FAIL_TOTAL=0
SUITE_SKIP_TOTAL=0
CURRENT_VARIANT=""
RUN_VARIANT_OVERRIDE=""
RUN_BASE_PATH="$PATH"
SUITE_NAME=""
SUITE_WORK=""
SUITE_PASS=0
SUITE_FAIL=0
SUITE_SKIPPED=0
SUITE_SKIP_REASON=""
TEST_CURRENT=""
TEST_FAILED=0
TEST_ASSERTIONS=0
TEST_TMP=""
RUN_OUT=""
RUN_ERR=""
RUN_EXIT=0
RUN_OUT_FILE=""
RUN_ERR_FILE=""
RUN_JSON_FILE=""
RUN_STDIN=""
RUN_STDIN_FILE=""

_json_awk() {
    printf '%s' "$RUN_LIB_DIR/json_query.awk"
}

_short_text() {
    printf '%s' "$1" | LC_ALL=C awk '{
        if (length($0) > 400) printf "%s...", substr($0, 1, 400)
        else printf "%s", $0
    }'
}

_pass_assert() {
    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
}

_fail_assert() {
    TEST_ASSERTIONS=$((TEST_ASSERTIONS + 1))
    TEST_FAILED=1
    printf 'FAIL [%s][%s] %s: %s\n' "${CURRENT_VARIANT:-?}" "${SUITE_NAME:-?}" "${TEST_CURRENT:-?}" "$1" >&2
}

assert_eq() {
    if [ "$2" = "$3" ]; then
        _pass_assert
    else
        _fail_assert "$1: expected [$(_short_text "$2")] got [$(_short_text "$3")]"
    fi
}

assert_ne() {
    if [ "$2" != "$3" ]; then
        _pass_assert
    else
        _fail_assert "$1: did not expect [$(_short_text "$2")]"
    fi
}

assert_contains() {
    case "$2" in
        *"$3"*) _pass_assert ;;
        *) _fail_assert "$1: expected to contain [$(_short_text "$3")] in [$(_short_text "$2")]" ;;
    esac
}

assert_not_contains() {
    case "$2" in
        *"$3"*) _fail_assert "$1: did not expect [$(_short_text "$3")] in [$(_short_text "$2")]" ;;
        *) _pass_assert ;;
    esac
}

assert_match() {
    if printf '%s\n' "$3" | grep -Eq -- "$2"; then
        _pass_assert
    else
        _fail_assert "$1: expected to match /$2/ in [$(_short_text "$3")]"
    fi
}

assert_not_match() {
    if printf '%s\n' "$3" | grep -Eq -- "$2"; then
        _fail_assert "$1: did not expect match /$2/ in [$(_short_text "$3")]"
    else
        _pass_assert
    fi
}

assert_exit() {
    if [ "$2" = "$3" ]; then
        _pass_assert
    else
        _fail_assert "$1: expected exit $2 got $3 (stderr: $(_short_text "${RUN_ERR:-}"))"
    fi
}

assert_file() {
    if [ -f "$2" ]; then
        _pass_assert
    else
        _fail_assert "$1: expected file [$2] to exist"
    fi
}

assert_not_file() {
    if [ ! -e "$2" ]; then
        _pass_assert
    else
        _fail_assert "$1: expected file [$2] not to exist"
    fi
}

assert_nonempty() {
    if [ -n "$2" ]; then
        _pass_assert
    else
        _fail_assert "$1: expected a non-empty value"
    fi
}

assert_le() {
    # assert_le <label> <max> <actual>
    if [ "$3" -le "$2" ] 2>/dev/null; then
        _pass_assert
    else
        _fail_assert "$1: expected [$3] <= [$2]"
    fi
}

repeat_str() {
    # repeat_str <string> <count>; prints without trailing newline.
    _rs_s=$1
    _rs_n=$2
    _rs_i=0
    _rs_out=""
    while [ "$_rs_i" -lt "$_rs_n" ]; do
        _rs_out="$_rs_out$_rs_s"
        _rs_i=$((_rs_i + 1))
    done
    printf '%s' "$_rs_out"
}

# JSON helpers. json_get prints the decoded scalar/container type; returns
# non-zero if the file is not valid JSON or the path is missing.
json_get() {
    _jg_path=$1
    _jg_file=${2:-${RUN_JSON_FILE:-}}
    if [ -z "$_jg_file" ]; then
        printf 'json_get: no JSON file available\n' >&2
        return 3
    fi
    LC_ALL=C awk -v jpath="$_jg_path" -f "$(_json_awk)" "$_jg_file"
}

json_mode() {
    _jm_mode=$1
    _jm_path=$2
    _jm_file=${3:-${RUN_JSON_FILE:-}}
    if [ -z "$_jm_file" ]; then
        printf 'json_mode: no JSON file available\n' >&2
        return 3
    fi
    LC_ALL=C awk -v jpath="$_jm_path" -v jmode="$_jm_mode" -f "$(_json_awk)" "$_jm_file"
}

_json_label_with_file() {
    printf '%s (%s)' "$1" "${3:-${RUN_JSON_FILE:-no-json}}"
}

assert_json_eq() {
    _aje_label=$1
    _aje_path=$2
    _aje_expected=$3
    _aje_file=${4:-}
    _aje_actual=$(json_get "$_aje_path" "$_aje_file" 2>/dev/null)
    _aje_rc=$?
    if [ "$_aje_rc" -ne 0 ]; then
        _fail_assert "$_aje_label: path [$_aje_path] missing or invalid JSON in $(_json_label_with_file "" "" "$_aje_file")"
    else
        assert_eq "$_aje_label ($_aje_path)" "$_aje_expected" "$_aje_actual"
    fi
}

assert_json_type() {
    _ajt_label=$1
    _ajt_path=$2
    _ajt_expected=$3
    _ajt_file=${4:-}
    _ajt_actual=$(json_mode type "$_ajt_path" "$_ajt_file" 2>/dev/null)
    _ajt_rc=$?
    if [ "$_ajt_rc" -ne 0 ]; then
        _fail_assert "$_ajt_label: path [$_ajt_path] missing or invalid JSON in $(_json_label_with_file "" "" "$_ajt_file")"
    else
        assert_eq "$_ajt_label ($_ajt_path type)" "$_ajt_expected" "$_ajt_actual"
    fi
}

assert_json_len() {
    _ajl_label=$1
    _ajl_path=$2
    _ajl_expected=$3
    _ajl_file=${4:-}
    _ajl_actual=$(json_mode length "$_ajl_path" "$_ajl_file" 2>/dev/null)
    _ajl_rc=$?
    if [ "$_ajl_rc" -ne 0 ]; then
        _fail_assert "$_ajl_label: path [$_ajl_path] has no length or invalid JSON in $(_json_label_with_file "" "" "$_ajl_file")"
    else
        assert_eq "$_ajl_label ($_ajl_path length)" "$_ajl_expected" "$_ajl_actual"
    fi
}

assert_json_all_nonempty() {
    _ajan_label=$1
    _ajan_path=$2
    _ajan_file=${3:-}
    _ajan_actual=$(json_mode all_nonempty "$_ajan_path" "$_ajan_file" 2>/dev/null)
    _ajan_rc=$?
    if [ "$_ajan_rc" -ne 0 ]; then
        _fail_assert "$_ajan_label: path [$_ajan_path] missing or invalid JSON in $(_json_label_with_file "" "" "$_ajan_file")"
    else
        assert_eq "$_ajan_label ($_ajan_path non-empty strings)" "1" "$_ajan_actual"
    fi
}

assert_json_exists() {
    _aje_label=$1
    _aje_path=$2
    _aje_file=${3:-}
    _aje_actual=$(json_mode exists "$_aje_path" "$_aje_file" 2>/dev/null)
    _aje_rc=$?
    if [ "$_aje_rc" -ne 0 ]; then
        _fail_assert "$_aje_label: invalid JSON in $(_json_label_with_file "" "" "$_aje_file")"
    else
        assert_eq "$_aje_label ($_aje_path exists)" "1" "$_aje_actual"
    fi
}

assert_json_missing() {
    _ajm_label=$1
    _ajm_path=$2
    _ajm_file=${3:-}
    _ajm_actual=$(json_mode exists "$_ajm_path" "$_ajm_file" 2>/dev/null)
    _ajm_rc=$?
    if [ "$_ajm_rc" -ne 0 ]; then
        _fail_assert "$_ajm_label: invalid JSON in $(_json_label_with_file "" "" "$_ajm_file")"
    else
        assert_eq "$_ajm_label ($_ajm_path missing)" "0" "$_ajm_actual"
    fi
}

assert_json_has() {
    _ajh_label=$1
    _ajh_path=$2
    _ajh_file=${3:-}
    _ajh_actual=$(json_get "$_ajh_path" "$_ajh_file" 2>/dev/null)
    _ajh_rc=$?
    if [ "$_ajh_rc" -ne 0 ]; then
        _fail_assert "$_ajh_label: path [$_ajh_path] missing or invalid JSON in $(_json_label_with_file "" "" "$_ajh_file")"
    else
        assert_nonempty "$_ajh_label ($_ajh_path)" "$_ajh_actual"
    fi
}

detect_platform() {
    case "$(uname -s 2>/dev/null)" in
        MINGW*|MSYS*|CYGWIN*|Windows_NT*) printf 'windows' ;;
        Darwin) printf 'mac' ;;
        Linux) printf 'linux' ;;
        *) printf 'unknown' ;;
    esac
}

_win_path() {
    if command -v cygpath >/dev/null 2>&1; then
        cygpath -w "$1"
    else
        printf '%s' "$1"
    fi
}

_winify_arg() {
    _wia_arg=$1
    case "$_wia_arg" in
        --*=/*)
            _wia_prefix=${_wia_arg%%=*}
            _wia_val=${_wia_arg#*=}
            printf '%s=%s' "$_wia_prefix" "$(_win_path "$_wia_val")"
            ;;
        /*)
            _win_path "$_wia_arg"
            ;;
        *)
            printf '%s' "$_wia_arg"
            ;;
    esac
}

_run_capture() {
    # Requires globals _RUN_STDIN_SRC, RUN_OUT_FILE, RUN_ERR_FILE.
    if [ -n "$_RUN_STDIN_SRC" ]; then
        "$@" < "$_RUN_STDIN_SRC" > "$RUN_OUT_FILE" 2> "$RUN_ERR_FILE"
    else
        "$@" < /dev/null > "$RUN_OUT_FILE" 2> "$RUN_ERR_FILE"
    fi
    RUN_EXIT=$?
    RUN_OUT=$(tr -d '\r' < "$RUN_OUT_FILE")
    RUN_ERR=$(tr -d '\r' < "$RUN_ERR_FILE")
    RUN_JSON_FILE=""
    RUN_JSON_SRC=""
    if LC_ALL=C awk -v jpath='' -v jmode='exists' -f "$(_json_awk)" "$RUN_OUT_FILE" >/dev/null 2>&1; then
        RUN_JSON_FILE=$RUN_OUT_FILE
        RUN_JSON_SRC=stdout
    elif LC_ALL=C awk -v jpath='' -v jmode='exists' -f "$(_json_awk)" "$RUN_ERR_FILE" >/dev/null 2>&1; then
        RUN_JSON_FILE=$RUN_ERR_FILE
        RUN_JSON_SRC=stderr
    fi
    return 0
}

_run_missing() {
    RUN_OUT=""
    RUN_ERR="run_tool: missing $1"
    RUN_EXIT=127
    if [ -n "${RUN_ERR_FILE:-}" ]; then
        printf '%s\n' "$RUN_ERR" > "$RUN_ERR_FILE"
    fi
    if [ -n "${RUN_OUT_FILE:-}" ]; then
        : > "$RUN_OUT_FILE"
    fi
    RUN_JSON_FILE=""
    RUN_JSON_SRC=""
}

# run_tool_base <base_path_without_extension> [args...]
run_tool_base() {
    _rtb_base=$1
    shift

    RUN_OUT=""
    RUN_ERR=""
    RUN_EXIT=0
    _run_base_dir=${TEST_TMP:-$RUN_TMP}
    mkdir -p "$_run_base_dir"
    RUN_OUT_FILE="$_run_base_dir/.run.stdout"
    RUN_ERR_FILE="$_run_base_dir/.run.stderr"
    : > "$RUN_OUT_FILE"
    : > "$RUN_ERR_FILE"
    RUN_JSON_FILE=""
    RUN_JSON_SRC=""

    _RUN_STDIN_SRC=""
    if [ -n "${RUN_STDIN_FILE:-}" ]; then
        _RUN_STDIN_SRC=$RUN_STDIN_FILE
    elif [ -n "${RUN_STDIN:-}" ]; then
        printf '%s' "$RUN_STDIN" > "$_run_base_dir/.run.stdin"
        _RUN_STDIN_SRC="$_run_base_dir/.run.stdin"
    fi
    # Consume stdin state so a later invocation cannot reuse it accidentally.
    RUN_STDIN=""
    RUN_STDIN_FILE=""

    _rtb_variant=${RUN_VARIANT_OVERRIDE:-${CURRENT_VARIANT:-auto}}
    if [ "$_rtb_variant" = "auto" ]; then
        case "$(detect_platform)" in
            windows) _rtb_variant=ps1 ;;
            mac) _rtb_variant=mac ;;
            linux) _rtb_variant=linux ;;
            *) _rtb_variant=core ;;
        esac
    fi

    case "$_rtb_variant" in
        ps1)
            _rtb_script="${_rtb_base}.ps1"
            if [ ! -f "$_rtb_script" ]; then
                _run_missing "$_rtb_script"
                return 127
            fi
            _rtb_win=$(_win_path "$_rtb_script")
            _rtb_args=()
            for _rtb_arg in "$@"; do
                _rtb_args+=("$(_winify_arg "$_rtb_arg")")
            done
            _run_capture powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$_rtb_win" "${_rtb_args[@]}"
            ;;
        cmd)
            _rtb_script="${_rtb_base}.cmd"
            if [ ! -f "$_rtb_script" ]; then
                _run_missing "$_rtb_script"
                return 127
            fi
            _rtb_win=$(_win_path "$_rtb_script")
            _rtb_args=()
            for _rtb_arg in "$@"; do
                _rtb_args+=("$(_winify_arg "$_rtb_arg")")
            done
            _run_capture cmd.exe //c "$_rtb_win" "${_rtb_args[@]}"
            ;;
        core)
            _rtb_script="${_rtb_base}.core.sh"
            if [ ! -f "$_rtb_script" ]; then
                _run_missing "$_rtb_script"
                return 127
            fi
            _run_capture sh "$_rtb_script" "$@"
            ;;
        mac)
            _rtb_script="${_rtb_base}.mac.sh"
            if [ ! -f "$_rtb_script" ]; then
                _run_missing "$_rtb_script"
                return 127
            fi
            _run_capture sh "$_rtb_script" "$@"
            ;;
        linux)
            _rtb_script="${_rtb_base}.linux.sh"
            if [ ! -f "$_rtb_script" ]; then
                _run_missing "$_rtb_script"
                return 127
            fi
            _run_capture sh "$_rtb_script" "$@"
            ;;
        dispatcher)
            _rtb_script="${_rtb_base}.sh"
            if [ ! -f "$_rtb_script" ]; then
                _run_missing "$_rtb_script"
                return 127
            fi
            _run_capture sh "$_rtb_script" "$@"
            ;;
        *)
            _run_missing "variant $_rtb_variant"
            return 127
            ;;
    esac
    return 0
}

# Explicit variant override for a single call (e.g. dispatcher test).
run_tool_base_variant() {
    _rtbv_variant=$1
    shift
    _rtbv_saved=${RUN_VARIANT_OVERRIDE:-}
    RUN_VARIANT_OVERRIDE=$_rtbv_variant
    run_tool_base "$@"
    _rtbv_rc=$?
    RUN_VARIANT_OVERRIDE=$_rtbv_saved
    return $_rtbv_rc
}

# run_tool <tool_name> [args...]
# tool_name: render_card | notify_state | deploy_notify_hook | validate_skills | gate_checks
run_tool() {
    _rt_name=$1
    shift
    case "$_rt_name" in
        render_card)
            run_tool_base "$YANG_TEST_REPO/skills/yang-change-notification/scripts/render_card" "$@"
            ;;
        notify_state)
            run_tool_base "$YANG_TEST_REPO/skills/yang-change-notification/scripts/notify_state" "$@"
            ;;
        deploy_notify_hook)
            run_tool_base "$YANG_TEST_REPO/skills/yang-change-notification/scripts/deploy_notify_hook" "$@"
            ;;
        card_render)
            run_tool_base "$YANG_TEST_REPO/skills/yang-card-message/scripts/render_card" "$@"
            ;;
        card_state)
            run_tool_base "$YANG_TEST_REPO/skills/yang-card-message/scripts/card_state" "$@"
            ;;
        validate_skills|validate-skills)
            run_tool_base "$YANG_TEST_REPO/scripts/validate-skills" "$@"
            ;;
        gate_checks|gate-checks)
            run_tool_base "$YANG_TEST_REPO/skills/yang-system-architecture/scripts/gate_checks" "$@"
            ;;
        skill_feedback|skill-feedback)
            run_tool_base "$YANG_TEST_REPO/skills/yang-system-architecture/scripts/skill_feedback" "$@"
            ;;
        multi_host|multi-host)
            run_tool_base "$YANG_TEST_REPO/skills/yang-multi-host-collab/scripts/multi_host" "$@"
            ;;
        multi_host_hook|multi-host-hook)
            run_tool_base "$YANG_TEST_REPO/skills/yang-multi-host-collab/scripts/multi_host_hook" "$@"
            ;;
        dev_habits_hook|dev-habits-hook)
            run_tool_base "$YANG_TEST_REPO/skills/yang-dev-habits/scripts/dev_habits_hook" "$@"
            ;;
        *)
            _run_missing "unknown tool $_rt_name"
            return 127
            ;;
    esac
}

begin_suite() {
    SUITE_NAME=$1
    SUITE_PASS=0
    SUITE_FAIL=0
    SUITE_SKIPPED=0
    SUITE_SKIP_REASON=""
    SUITE_WORK="$RUN_TMP/${CURRENT_VARIANT:-default}/${SUITE_NAME}"
    mkdir -p "$SUITE_WORK"
}

suite_skip() {
    SUITE_SKIPPED=1
    SUITE_SKIP_REASON=$1
    SUITE_SKIP_TOTAL=$((SUITE_SKIP_TOTAL + 1))
}

end_suite() {
    if [ "$SUITE_SKIPPED" = "1" ]; then
        printf 'SKIP [%s] %s: %s\n' "${CURRENT_VARIANT:-?}" "$SUITE_NAME" "$SUITE_SKIP_REASON"
    else
        printf '%-4s [%s] %s: %d passed, %d failed\n' \
            "$([ "$SUITE_FAIL" -eq 0 ] && printf 'PASS' || printf 'FAIL')" \
            "${CURRENT_VARIANT:-?}" "$SUITE_NAME" "$SUITE_PASS" "$SUITE_FAIL"
    fi
    rm -rf "$SUITE_WORK"
}

run_test() {
    _rt_test_name=$1
    if [ -n "${YANG_TEST_FILTER:-}" ]; then
        case "$_rt_test_name" in
            *"$YANG_TEST_FILTER"*) ;;
            *) return 0 ;;
        esac
    fi
    TEST_CURRENT=$_rt_test_name
    shift
    TEST_FAILED=0
    TEST_ASSERTIONS=0
    TEST_TMP="$SUITE_WORK/$TEST_CURRENT"
    mkdir -p "$TEST_TMP"
    RUN_STDIN=""
    RUN_STDIN_FILE=""
    RUN_OUT=""
    RUN_ERR=""
    RUN_EXIT=0
    RUN_JSON_FILE=""
    RUN_OUT_FILE=""
    RUN_ERR_FILE=""
    YANG_CHANGE_NOTIFICATION_HOME="$TEST_TMP/state"
    YANG_CHANGE_NOTIFICATION_HOOK_STATE="$TEST_TMP/hook-state"
    YANG_SKILL_FEEDBACK_HOME="$TEST_TMP/feedback"
    export YANG_CHANGE_NOTIFICATION_HOME YANG_CHANGE_NOTIFICATION_HOOK_STATE YANG_SKILL_FEEDBACK_HOME
    PATH="$RUN_BASE_PATH"
    export PATH

    "$@"

    if [ "$TEST_FAILED" = "0" ]; then
        SUITE_PASS=$((SUITE_PASS + 1))
        TEST_PASS_TOTAL=$((TEST_PASS_TOTAL + 1))
    else
        SUITE_FAIL=$((SUITE_FAIL + 1))
        TEST_FAIL_TOTAL=$((TEST_FAIL_TOTAL + 1))
    fi
}
