# shellcheck shell=bash
# Native suite ported from tests/test_skill_feedback.py.
# Offline only: the real GitHub CLI is removed from PATH and tests that submit
# use a local fake `gh` script (plus a .cmd shim for Windows entries).

SF_HOME_DIR=""          # set per test from YANG_SKILL_FEEDBACK_HOME
SF_GH_DIR=""            # fake gh scenario directory
SF_GH_SH_WIN=""         # absolute Git sh path for gh.cmd, if available

sf_hide_gh() {
    _sf_new=""
    _sf_hide_dir="$TEST_TMP/no-gh-bin"
    mkdir -p "$_sf_hide_dir"
    _sf_oldifs=$IFS
    IFS=:
    for _sf_dir in $PATH; do
        [ -n "$_sf_dir" ] || continue
        if [ -x "$_sf_dir/gh" ] || [ -x "$_sf_dir/gh.exe" ] || [ -x "$_sf_dir/gh.cmd" ]; then
            if [ -x "$_sf_dir/awk" ] || [ -x "$_sf_dir/sh" ]; then
                for _sf_tool in sh bash awk mktemp mkdir rmdir rm mv cp cat date sed tr cut head tail sort wc chmod dirname basename uname id pwd env sleep touch grep sha256sum shasum openssl; do
                    if [ -e "$_sf_dir/$_sf_tool" ] && [ ! -e "$_sf_hide_dir/$_sf_tool" ]; then
                        ln -s "$_sf_dir/$_sf_tool" "$_sf_hide_dir/$_sf_tool" 2>/dev/null || true
                    fi
                done
                _sf_dir="$_sf_hide_dir"
            else
                continue
            fi
        fi
        case ":$_sf_new:" in
            *":$_sf_dir:"*) ;;
            *) _sf_new="${_sf_new:+$_sf_new:}$_sf_dir" ;;
        esac
    done
    IFS=$_sf_oldifs
    PATH="$_sf_new"
    export PATH
}

sf_write_config() {
    # sf_write_config <auto_submit bool> <max> [repo] [consent_at]
    _sf_cfg="$YANG_SKILL_FEEDBACK_HOME/config.json"
    mkdir -p "$YANG_SKILL_FEEDBACK_HOME"
    printf '{\n  "repo": "%s",\n  "auto_submit": %s,\n  "consent_at": "%s",\n  "max_issues_per_day": %s\n}\n' \
        "${3:-ImYangJiaJun/yang-skill}" "$1" "${4:-2026-01-01T00:00:00+00:00}" "$2" > "$_sf_cfg"
}

sf_setup_fake_gh() {
    SF_GH_DIR="$TEST_TMP/fake-gh"
    mkdir -p "$SF_GH_DIR"
    cat > "$SF_GH_DIR/gh" <<'FAKE_GH_EOF'
#!/bin/sh
if [ -n "${FAKE_GH_DIR:-}" ]; then
    dir=$(printf '%s' "$FAKE_GH_DIR" | sed 's|\\|/|g')
else
    dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
fi
printf '%s\n' "gh $*" >> "$dir/calls.log"
next_count() {
    _n=0
    [ -f "$dir/$1.count" ] && _n=$(cat "$dir/$1.count")
    _n=$((_n + 1))
    printf '%s\n' "$_n" > "$dir/$1.count"
    printf '%s' "$_n"
}
case "$1 $2" in
    "issue list")
        n=$(next_count list)
        if [ -f "$dir/list_rc_$n" ]; then rc=$(cat "$dir/list_rc_$n")
        elif [ -f "$dir/list_rc" ]; then rc=$(cat "$dir/list_rc")
        else rc=0
        fi
        if [ -f "$dir/list_stderr_$n" ]; then cat "$dir/list_stderr_$n" >&2
        elif [ -f "$dir/list_stderr" ]; then cat "$dir/list_stderr" >&2
        fi
        if [ -f "$dir/list_response_$n" ]; then cat "$dir/list_response_$n"
        elif [ -f "$dir/list_response" ]; then cat "$dir/list_response"
        elif [ "$rc" = "0" ]; then printf '[]'
        fi
        exit "$rc"
        ;;
    "issue create")
        n=$(next_count create)
        cat > "$dir/create_stdin_$n"
        cp "$dir/create_stdin_$n" "$dir/create_stdin" 2>/dev/null || true
        if [ -f "$dir/create_rc_$n" ]; then rc=$(cat "$dir/create_rc_$n")
        elif [ -f "$dir/create_rc" ]; then rc=$(cat "$dir/create_rc")
        else rc=0
        fi
        if [ -f "$dir/create_stderr_$n" ]; then cat "$dir/create_stderr_$n" >&2
        elif [ -f "$dir/create_stderr" ]; then cat "$dir/create_stderr" >&2
        fi
        if [ -f "$dir/create_response_$n" ]; then cat "$dir/create_response_$n"
        elif [ -f "$dir/create_response" ]; then cat "$dir/create_response"
        elif [ "$rc" = "0" ]; then printf '%s\n' "https://github.com/ImYangJiaJun/yang-skill/issues/101"
        fi
        exit "$rc"
        ;;
esac
printf 'unexpected gh args: %s\n' "$*" >&2
exit 1
FAKE_GH_EOF
    chmod +x "$SF_GH_DIR/gh"
    if command -v cygpath >/dev/null 2>&1; then
        _sf_shwin=$(cygpath -w "$(command -v sh)")
        printf '@echo off\r\nset "FAKE_GH_DIR=%%~dp0"\r\n"%s" "%%~dp0gh" %%*\r\nexit /b %%ERRORLEVEL%%\r\n' \
            "$_sf_shwin" > "$SF_GH_DIR/gh.cmd"
    fi
    PATH="$SF_GH_DIR:$PATH"
    export PATH
}

sf_fp() {
    # Extract the 64-hex fingerprint from report stdout.
    printf '%s\n' "$1" | sed -n 's/^指纹: //p' | head -1 | tr -d '\r'
}

sf_id_marker() {
    # Extract fingerprint from "<!-- yang-skill-feedback-id: <fp> -->".
    printf '%s\n' "$1" | sed -n 's/.*yang-skill-feedback-id: //p' | head -1 | sed 's/ .*//' | tr -d '\r'
}

sf_count_calls() {
    # sf_count_calls <pattern>; prints line count, never fails.
    if [ -f "$SF_GH_DIR/calls.log" ]; then
        grep -c -- "$1" "$SF_GH_DIR/calls.log" || true
    else
        printf '0\n'
    fi
}

sf_assert_no_secret_in() {
    # sf_assert_no_secret_in <label> <text> <secret>...
    _sfns_label=$1
    _sfns_text=$2
    shift 2
    for _sfns_secret in "$@"; do
        assert_not_contains "$_sfns_label: hides $_sfns_secret" "$_sfns_text" "$_sfns_secret"
    done
}

test_sf_help_and_status_read_only() {
    sf_hide_gh
    run_tool skill_feedback status
    assert_exit "status exit" 0 "$RUN_EXIT"
    assert_contains "status reports feedback_dir label" "$RUN_OUT" "反馈目录"
    assert_contains "status reports disabled" "$RUN_OUT" "未启用"
    assert_contains "status default repo" "$RUN_OUT" "ImYangJiaJun/yang-skill"
    assert_contains "status zero counts" "$RUN_OUT" "pending=0 submitted=0 duplicate=0"
    assert_not_file "status is read-only" "$YANG_SKILL_FEEDBACK_HOME"

    run_tool skill_feedback --help
    assert_exit "help exit" 0 "$RUN_EXIT"
    for _cmd in report setup flush status; do
        assert_contains "help lists $_cmd" "$RUN_OUT" "$_cmd"
    done

    run_tool skill_feedback
    assert_exit "no args exit" 2 "$RUN_EXIT"
    assert_nonempty "no args stderr" "$RUN_ERR"
}

test_sf_setup_enable_auto_and_status() {
    sf_hide_gh
    run_tool skill_feedback setup
    assert_exit "setup requires flag exit" 2 "$RUN_EXIT"
    assert_contains "setup requires flag message" "$RUN_ERR" "--enable-auto"

    run_tool skill_feedback setup --enable-auto
    assert_exit "setup exit" 0 "$RUN_EXIT"
    assert_contains "setup prints config path" "$RUN_OUT" "config.json"
    _cfg="$YANG_SKILL_FEEDBACK_HOME/config.json"
    assert_file "setup creates config" "$_cfg"
    assert_json_eq "config repo" "repo" "ImYangJiaJun/yang-skill" "$_cfg"
    assert_json_eq "config auto_submit" "auto_submit" "true" "$_cfg"
    assert_json_eq "config max per day" "max_issues_per_day" "10" "$_cfg"
    _consent=$(json_get "consent_at" "$_cfg")
    assert_match "config consent_at ISO" "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|\+00:00)$" "$_consent"
    _files=$(find "$YANG_SKILL_FEEDBACK_HOME" -type f | wc -l | tr -d ' ')
    assert_eq "setup writes only config" "1" "$_files"

    sf_write_config false 3
    run_tool skill_feedback setup --enable-auto
    assert_exit "setup preserve exit" 0 "$RUN_EXIT"
    assert_json_eq "setup preserves max" "max_issues_per_day" "3" "$_cfg"
    assert_json_eq "setup re-enables auto" "auto_submit" "true" "$_cfg"

    run_tool skill_feedback status
    assert_exit "status exit" 0 "$RUN_EXIT"
    assert_contains "status feedback dir" "$RUN_OUT" "反馈目录"
    assert_contains "status repo" "$RUN_OUT" "ImYangJiaJun/yang-skill"
    assert_contains "status enabled" "$RUN_OUT" "已启用"
    assert_contains "status zero counts" "$RUN_OUT" "pending=0 submitted=0 duplicate=0"
    assert_contains "status no pending" "$RUN_OUT" "待提交: 无"

    printf '{broken' > "$_cfg"
    run_tool skill_feedback status
    assert_exit "corrupt config status exit" 0 "$RUN_EXIT"
    assert_contains "corrupt config disabled" "$RUN_OUT" "未启用"
    assert_contains "corrupt config default repo" "$RUN_OUT" "ImYangJiaJun/yang-skill"

    sf_write_config true 10 "not-a-valid-repo"
    run_tool skill_feedback status
    assert_exit "invalid repo status exit" 0 "$RUN_EXIT"
    assert_contains "invalid repo disabled" "$RUN_OUT" "未启用"
    assert_contains "invalid repo falls back default" "$RUN_OUT" "ImYangJiaJun/yang-skill"
}

test_sf_config_requires_repo_and_consent() {
    sf_hide_gh
    _cfg="$YANG_SKILL_FEEDBACK_HOME/config.json"
    mkdir -p "$YANG_SKILL_FEEDBACK_HOME"
    for _case in repo consent_bad consent_null; do
        rm -f "$YANG_SKILL_FEEDBACK_HOME/records.json"
        case "$_case" in
            repo)
                sf_write_config true 10 "other/repo" "2026-01-01T00:00:00+00:00"
                ;;
            consent_bad)
                sf_write_config true 10 "ImYangJiaJun/yang-skill" "not-a-date"
                ;;
            consent_null)
                printf '{\n  "repo": "ImYangJiaJun/yang-skill",\n  "auto_submit": true,\n  "consent_at": null,\n  "max_issues_per_day": 10\n}\n' > "$_cfg"
                ;;
        esac
        run_tool skill_feedback status
        assert_exit "config $_case status exit" 0 "$RUN_EXIT"
        assert_contains "config $_case disabled" "$RUN_OUT" "未启用"
        assert_contains "config $_case default repo" "$RUN_OUT" "ImYangJiaJun/yang-skill"
        assert_not_contains "config $_case hides other repo" "$RUN_OUT" "other/repo"

        run_tool skill_feedback report --category other --summary "tampered config"
        assert_exit "config $_case report exit" 0 "$RUN_EXIT"
        assert_contains "config $_case report pending" "$RUN_OUT" "pending"
        _fp=$(sf_fp "$RUN_OUT")
        assert_eq "config $_case fingerprint length" "64" "${#_fp}"
        assert_json_eq "config $_case record pending" "$_fp.status" "pending" "$YANG_SKILL_FEEDBACK_HOME/records.json"
    done
}

test_sf_invalid_inputs_exit_2() {
    sf_hide_gh
    _fail=0
    _case_names="bad_category bad_mode bad_profile bad_evidence_abs bad_evidence_parent json_extra json_profile json_mode json_invalid setup_no_flag"
    for _case in $_case_names; do
        RUN_STDIN=""
        case "$_case" in
            bad_category)
                run_tool skill_feedback report --category bad_category --summary x
                ;;
            bad_mode)
                run_tool skill_feedback report --category other --summary x --mode bad
                ;;
            bad_profile)
                run_tool skill_feedback report --category other --summary x --target-profile unknown=value
                ;;
            bad_evidence_abs)
                run_tool skill_feedback report --category other --summary x --evidence 'C:\Users\alice\x.md'
                ;;
            bad_evidence_parent)
                run_tool skill_feedback report --category other --summary x --evidence "../escape.md"
                ;;
            json_extra)
                RUN_STDIN='{"category":"other","summary":"x","extra":1}'
                run_tool skill_feedback report --json
                ;;
            json_profile)
                RUN_STDIN='{"category":"other","summary":"x","target_profile":{"not_allowed":"x"}}'
                run_tool skill_feedback report --json
                ;;
            json_mode)
                RUN_STDIN='{"category":"other","summary":"x","mode":"bogus"}'
                run_tool skill_feedback report --json
                ;;
            json_invalid)
                RUN_STDIN='not-json'
                run_tool skill_feedback report --json
                ;;
            setup_no_flag)
                run_tool skill_feedback setup
                ;;
        esac
        RUN_STDIN=""
        if [ "$RUN_EXIT" != "2" ]; then
            _fail_assert "invalid $_case exit 2 (got $RUN_EXIT)"
        else
            _pass_assert
        fi
        assert_nonempty "invalid $_case stderr" "$RUN_ERR"
        assert_not_contains "invalid $_case no traceback" "$RUN_ERR" "Traceback"
        assert_not_contains "invalid $_case no alice" "$RUN_ERR" "alice"
    done
    unset _case_names
}

test_sf_profile_comma_and_dry_run() {
    sf_hide_gh
    run_tool skill_feedback report --category false_positive --summary x \
        --target-profile "backend=yang-base,db=postgresql,frontend=vue3,package_manager=npm,legacy=true" --dry-run
    assert_exit "comma profile dry-run exit" 0 "$RUN_EXIT"
    assert_contains "comma profile backend" "$RUN_OUT" '"backend": "yang-base"'
    assert_contains "comma profile legacy" "$RUN_OUT" '"legacy": true'
    assert_not_file "dry-run does not create home" "$YANG_SKILL_FEEDBACK_HOME"

    run_tool skill_feedback report --category other --summary x --target-profile "backend=rust,backend=vue" --dry-run
    assert_exit "duplicate profile exit" 2 "$RUN_EXIT"
    assert_nonempty "duplicate profile stderr" "$RUN_ERR"
    run_tool skill_feedback report --category other --summary x --target-profile "backend=rust," --dry-run
    assert_exit "trailing comma profile exit" 2 "$RUN_EXIT"
    assert_nonempty "trailing comma profile stderr" "$RUN_ERR"
    assert_not_file "invalid dry-run does not create home" "$YANG_SKILL_FEEDBACK_HOME"
}

test_sf_dry_run_sanitizes_and_writes_nothing() {
    sf_hide_gh
    _summary="leak /home/alice/secret.txt and ghp_1234567890abcdefghijklmnopqrstuvwxyz"
    run_tool skill_feedback report --category false_positive --summary "$_summary" \
        --expected 'C:\Users\alice\app.py' --actual "password=hunter2" \
        --evidence "skills/yang-system-architecture/references/gate-patterns.md:54" --dry-run
    assert_exit "sanitize dry-run exit" 0 "$RUN_EXIT"
    assert_contains "dry-run title marker" "$RUN_OUT" "[skill-feedback]"
    assert_match "dry-run id marker" "yang-skill-feedback-id: [0-9a-f]{64} -->" "$RUN_OUT"
    sf_assert_no_secret_in "dry-run sanitizes" "$RUN_OUT" "alice" "secret.txt" "ghp_" 'C:\Users' "hunter2"
    assert_not_file "sanitize dry-run creates nothing" "$YANG_SKILL_FEEDBACK_HOME"
}

test_sf_unauthorized_report_pending_occurrences() {
    sf_hide_gh
    _args_ev="skills/yang-system-architecture/scripts/skill_feedback.py:12"
    run_tool skill_feedback report --category script_error --summary "脚本崩溃" --evidence "$_args_ev"
    assert_exit "pending report 1 exit" 0 "$RUN_EXIT"
    assert_contains "pending report 1 pending" "$RUN_OUT" "pending"
    _fp1=$(sf_fp "$RUN_OUT")
    run_tool skill_feedback report --category script_error --summary "脚本崩溃" --evidence "$_args_ev"
    assert_exit "pending report 2 exit" 0 "$RUN_EXIT"
    assert_contains "pending report 2 pending" "$RUN_OUT" "pending"
    _fp2=$(sf_fp "$RUN_OUT")
    assert_eq "same fingerprint" "$_fp1" "$_fp2"
    assert_eq "fingerprint length" "64" "${#_fp1}"
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    assert_file "records created" "$_records"
    assert_json_eq "record pending" "$_fp1.status" "pending" "$_records"
    assert_json_eq "record occurrences" "$_fp1.occurrences" "2" "$_records"
    _err=$(json_get "$_fp1.last_error" "$_records")
    assert_contains "record guidance" "$_err" "自动提交未启用"
    assert_not_file "config not created" "$YANG_SKILL_FEEDBACK_HOME/config.json"
}

test_sf_flush_unauthorized_and_dry_run() {
    sf_hide_gh
    sf_setup_fake_gh
    run_tool skill_feedback report --category doc_conflict --summary "dry-run pending"
    assert_exit "flush setup report exit" 0 "$RUN_EXIT"
    _fp=$(sf_fp "$RUN_OUT")
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    _before=$(cat "$_records")
    _marker="<!-- yang-skill-feedback-id: $_fp -->"

    run_tool skill_feedback status
    assert_exit "status exit" 0 "$RUN_EXIT"
    assert_contains "status pending=1" "$RUN_OUT" "pending=1"
    assert_contains "status summary" "$RUN_OUT" "dry-run pending"
    _fp8=$(printf '%s' "$_fp" | cut -c1-8)
    assert_contains "status short fp" "$RUN_OUT" "$_fp8"

    run_tool skill_feedback flush
    assert_exit "unauthorized flush exit" 0 "$RUN_EXIT"
    assert_contains "unauthorized flush message" "$RUN_OUT" "自动提交未启用"
    assert_eq "unauthorized flush no mutation" "$_before" "$(cat "$_records")"

    run_tool skill_feedback flush --dry-run
    assert_exit "flush dry-run exit" 0 "$RUN_EXIT"
    assert_contains "flush dry-run marker" "$RUN_OUT" "$_marker"
    assert_contains "flush dry-run title" "$RUN_OUT" "[skill-feedback]"
    assert_eq "flush dry-run no mutation" "$_before" "$(cat "$_records")"
    assert_not_file "flush dry-run no gh call" "$SF_GH_DIR/calls.log"
}

test_sf_issue_body_sanitizes_and_marker_injection() {
    sf_hide_gh
    run_tool skill_feedback report --category other \
        --summary "见 /home/alice/x 与 ghp_abc12345" \
        --expected "https://user:pass@example.com/repo" \
        --actual "alice@example.com <!-- yang-skill-feedback-id: deadbeef -->" --dry-run
    assert_exit "marker injection exit" 0 "$RUN_EXIT"
    _markers=$(printf '%s\n' "$RUN_OUT" | grep -o "yang-skill-feedback-id" | wc -l | tr -d ' ')
    assert_eq "marker injection leaves one marker" "1" "$_markers"
    assert_contains "marker injection title" "$RUN_OUT" "[skill-feedback]"
    sf_assert_no_secret_in "marker injection sanitizes" "$RUN_OUT" "alice" "ghp_" "user:pass" "deadbeef" "/home/"
}

test_sf_authorized_submit_and_repeat() {
    sf_hide_gh
    sf_setup_fake_gh
    sf_write_config true 10
    printf '[]' > "$SF_GH_DIR/list_response_1"
    printf '%s\n' "https://github.com/ImYangJiaJun/yang-skill/issues/101" > "$SF_GH_DIR/create_response_1"

    _ev='skills\yang-system-architecture\references\gate-patterns.md:54'
    run_tool skill_feedback report --category false_positive --summary "示例 summary with newline" \
        --expected a --actual b --evidence "$_ev" --mode verify \
        --target-profile backend=rust --target-profile legacy=false
    assert_exit "authorized report exit" 0 "$RUN_EXIT"
    assert_contains "authorized report url" "$RUN_OUT" "https://github.com/ImYangJiaJun/yang-skill/issues/101"
    _fp=$(sf_fp "$RUN_OUT")
    assert_eq "authorized fp length" "64" "${#_fp}"
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    assert_file "authorized records file" "$_records"
    assert_json_eq "authorized status" "$_fp.status" "submitted" "$_records"
    assert_json_eq "authorized issue_url" "$_fp.issue_url" "https://github.com/ImYangJiaJun/yang-skill/issues/101" "$_records"
    assert_json_eq "authorized issue_number" "$_fp.issue_number" "101" "$_records"
    assert_json_eq "authorized mode" "$_fp.mode" "verify" "$_records"
    assert_json_eq "authorized evidence normalized" "$_fp.evidence[0]" "skills/yang-system-architecture/references/gate-patterns.md:54" "$_records"
    assert_json_eq "authorized profile backend" "$_fp.target_profile.backend" "rust" "$_records"
    assert_json_eq "authorized profile legacy" "$_fp.target_profile.legacy" "false" "$_records"
    _expected_ver=$(json_get "version" "$YANG_TEST_REPO/.claude-plugin/plugin.json")
    assert_json_eq "authorized skill_version" "$_fp.skill_version" "$_expected_ver" "$_records"

    assert_eq "two gh calls" "2" "$(sf_count_calls '^gh issue ')"
    _calls=$(cat "$SF_GH_DIR/calls.log")
    assert_contains "list uses repo" "$_calls" "gh issue list --repo ImYangJiaJun/yang-skill"
    assert_contains "list uses search" "$_calls" "--search"
    assert_contains "list searches in:title" "$_calls" "in:title"
    _fp8=$(printf '%s' "$_fp" | cut -c1-8)
    assert_contains "list searches fingerprint prefix" "$_calls" "$_fp8"
    assert_contains "create uses repo" "$_calls" "gh issue create --repo ImYangJiaJun/yang-skill"
    assert_contains "create uses body-file" "$_calls" "--body-file"
    assert_not_contains "create passes no label" "$_calls" "--label"
    assert_contains "title prefix" "$_calls" "[skill-feedback] 示例 summary with newline"
    assert_contains "title fingerprint suffix" "$_calls" "(${_fp8})"

    _body=$(cat "$SF_GH_DIR/create_stdin_1")
    case "$_body" in
        "<!-- yang-skill-feedback-id: $_fp -->"*) _pass_assert ;;
        *) _fail_assert "body starts with marker line" ;;
    esac
    assert_contains "body section summary" "$_body" "### 症状/摘要"
    assert_contains "body summary" "$_body" "示例 summary with newline"
    assert_contains "body evidence" "$_body" "gate-patterns.md:54"

    _calls_before=$(cat "$SF_GH_DIR/calls.log")
    _record_before=$(cat "$_records")
    run_tool skill_feedback report --category false_positive --summary "示例 summary with newline" \
        --expected a --actual b --evidence "$_ev" --mode verify \
        --target-profile backend=rust --target-profile legacy=false
    assert_exit "repeat report exit" 0 "$RUN_EXIT"
    assert_eq "repeat makes no gh calls" "$_calls_before" "$(cat "$SF_GH_DIR/calls.log")"
    assert_ne "repeat updates record" "$_record_before" "$(cat "$_records")"
    assert_json_eq "repeat status submitted" "$_fp.status" "submitted" "$_records"
    assert_json_eq "repeat occurrences" "$_fp.occurrences" "2" "$_records"
    assert_json_eq "repeat issue_url stable" "$_fp.issue_url" "https://github.com/ImYangJiaJun/yang-skill/issues/101" "$_records"
}

test_sf_remote_dedupe_marks_duplicate() {
    sf_hide_gh
    sf_setup_fake_gh
    sf_write_config true 1

    run_tool skill_feedback report --category doc_conflict --summary "文档冲突" --mode audit --dry-run
    assert_exit "remote dedupe dry-run exit" 0 "$RUN_EXIT"
    _fp=$(sf_id_marker "$RUN_OUT")
    assert_eq "remote dedupe fingerprint length" "64" "${#_fp}"
    printf '[{"number":42,"url":"https://github.com/ImYangJiaJun/yang-skill/issues/42","body":"prefix\\n<!-- yang-skill-feedback-id: %s -->\\nsuffix"}]\n' \
        "$_fp" > "$SF_GH_DIR/list_response_1"
    printf '[]' > "$SF_GH_DIR/list_response_2"
    printf '%s\n' "https://github.com/ImYangJiaJun/yang-skill/issues/77" > "$SF_GH_DIR/create_response_1"

    run_tool skill_feedback report --category doc_conflict --summary "文档冲突" --mode audit
    assert_exit "remote dedupe report exit" 0 "$RUN_EXIT"
    assert_eq "remote dedupe same fingerprint" "$_fp" "$(sf_fp "$RUN_OUT")"
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    assert_json_eq "remote dedupe status" "$_fp.status" "duplicate" "$_records"
    assert_json_eq "remote dedupe issue_url" "$_fp.issue_url" "https://github.com/ImYangJiaJun/yang-skill/issues/42" "$_records"
    assert_json_eq "remote dedupe issue_number" "$_fp.issue_number" "42" "$_records"
    assert_eq "remote dedupe only lists" "1" "$(sf_count_calls '^gh issue list')"
    assert_eq "remote dedupe no create" "0" "$(sf_count_calls '^gh issue create')"

    run_tool skill_feedback report --category other --summary "另一个新问题"
    assert_exit "after duplicate new issue exit" 0 "$RUN_EXIT"
    assert_contains "after duplicate submitted output" "$RUN_OUT" "https://github.com/ImYangJiaJun/yang-skill/issues/77"
    _fp2=$(sf_fp "$RUN_OUT")
    assert_json_eq "after duplicate new record submitted" "$_fp2.status" "submitted" "$_records"
    assert_eq "duplicate excluded from quota list count" "2" "$(sf_count_calls '^gh issue list')"
    assert_eq "duplicate excluded from quota create count" "1" "$(sf_count_calls '^gh issue create')"
}

test_sf_gh_failure_scrubs_error_and_flush_retries() {
    sf_hide_gh
    sf_setup_fake_gh
    sf_write_config true 10
    _secret_path='C:\Users\alice\secret-project\creds.txt'
    printf '%s\n' "failed reading $_secret_path token=ghp_1234567890abcdefghijklmnopqrstuvwxyz email=alice@example.com" \
        > "$SF_GH_DIR/list_stderr_1"
    printf '1' > "$SF_GH_DIR/list_rc_1"

    run_tool skill_feedback report --category script_error --summary "请求失败"
    assert_exit "gh list failure report exit" 0 "$RUN_EXIT"
    _fp=$(sf_fp "$RUN_OUT")
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    assert_json_eq "gh list failure status" "$_fp.status" "pending" "$_records"
    _err=$(json_get "$_fp.last_error" "$_records")
    assert_contains "gh list failure message" "$_err" "gh issue list 失败"
    _stored=$(cat "$_records")
    sf_assert_no_secret_in "gh list failure scrubs last_error" "$_err" "alice" "creds.txt" "ghp_" 'C:\Users' "secret-project"
    sf_assert_no_secret_in "gh list failure scrubs stdout" "$RUN_OUT" "alice" "creds.txt" "ghp_" 'C:\Users' "secret-project"
    sf_assert_no_secret_in "gh list failure scrubs records" "$_stored" "alice" "creds.txt" "ghp_" 'C:\Users' "secret-project"
    assert_eq "gh list failure one call" "1" "$(sf_count_calls '^gh issue list')"

    printf '[]' > "$SF_GH_DIR/list_response_2"
    printf '1' > "$SF_GH_DIR/create_rc_1"
    printf '%s\n' "create failed /home/alice/private token=ghp_abcdefghijklmnopqrstuvwxyz" > "$SF_GH_DIR/create_stderr_1"
    run_tool skill_feedback flush
    assert_exit "gh create failure flush exit" 0 "$RUN_EXIT"
    assert_json_eq "gh create failure status" "$_fp.status" "pending" "$_records"
    _err=$(json_get "$_fp.last_error" "$_records")
    assert_contains "gh create failure message" "$_err" "gh issue create 失败"
    _stored=$(cat "$_records")
    sf_assert_no_secret_in "gh create failure scrubs last_error" "$_err" "alice" "private" "ghp_"
    sf_assert_no_secret_in "gh create failure scrubs records" "$_stored" "alice" "private" "ghp_"
    assert_eq "gh create failure list count" "2" "$(sf_count_calls '^gh issue list')"
    assert_eq "gh create failure create count" "1" "$(sf_count_calls '^gh issue create')"

    printf '[]' > "$SF_GH_DIR/list_response_3"
    printf '%s\n' "https://github.com/ImYangJiaJun/yang-skill/issues/105" > "$SF_GH_DIR/create_response_2"
    run_tool skill_feedback flush
    assert_exit "flush retry success exit" 0 "$RUN_EXIT"
    assert_contains "flush retry prints submitted=1" "$RUN_OUT" "submitted=1"
    assert_json_eq "flush retry status" "$_fp.status" "submitted" "$_records"
    assert_json_eq "flush retry occurrences" "$_fp.occurrences" "1" "$_records"
    assert_json_eq "flush retry issue_url" "$_fp.issue_url" "https://github.com/ImYangJiaJun/yang-skill/issues/105" "$_records"
    assert_eq "flush retry list count" "3" "$(sf_count_calls '^gh issue list')"
    assert_eq "flush retry create count" "2" "$(sf_count_calls '^gh issue create')"
}

test_sf_gh_unavailable_keeps_pending() {
    sf_hide_gh
    sf_write_config true 10
    run_tool skill_feedback report --category other --summary "no gh"
    assert_exit "gh unavailable report exit" 0 "$RUN_EXIT"
    _fp=$(sf_fp "$RUN_OUT")
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    assert_json_eq "gh unavailable status" "$_fp.status" "pending" "$_records"
    _err=$(json_get "$_fp.last_error" "$_records")
    assert_contains "gh unavailable message" "$_err" "gh CLI"
}

test_sf_daily_quota_blocks_second_submission() {
    sf_hide_gh
    sf_setup_fake_gh
    sf_write_config true 1
    printf '[]' > "$SF_GH_DIR/list_response_1"
    printf '[]' > "$SF_GH_DIR/list_response_2"
    printf '[]' > "$SF_GH_DIR/list_response_3"
    printf '%s\n' "https://github.com/ImYangJiaJun/yang-skill/issues/1" > "$SF_GH_DIR/create_response_1"
    printf '%s\n' "https://github.com/ImYangJiaJun/yang-skill/issues/2" > "$SF_GH_DIR/create_response_2"

    run_tool skill_feedback report --category other --summary "first"
    assert_exit "quota first exit" 0 "$RUN_EXIT"
    _fp1=$(sf_fp "$RUN_OUT")
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    assert_json_eq "quota first submitted" "$_fp1.status" "submitted" "$_records"

    run_tool skill_feedback report --category other --summary "second"
    assert_exit "quota second exit" 0 "$RUN_EXIT"
    _fp2=$(sf_fp "$RUN_OUT")
    assert_contains "quota second warns" "$RUN_OUT" "每日提交上限"
    assert_json_eq "quota second pending" "$_fp2.status" "pending" "$_records"
    _err=$(json_get "$_fp2.last_error" "$_records")
    assert_contains "quota second last_error" "$_err" "每日提交上限"
    assert_eq "quota calls list 2" "2" "$(sf_count_calls '^gh issue list')"
    assert_eq "quota calls create 1" "1" "$(sf_count_calls '^gh issue create')"

    sf_write_config true 2
    run_tool skill_feedback flush
    assert_exit "quota raised flush exit" 0 "$RUN_EXIT"
    assert_contains "quota raised flush submitted=1" "$RUN_OUT" "submitted=1"
    assert_json_eq "quota second submitted after flush" "$_fp2.status" "submitted" "$_records"
    assert_json_eq "quota second issue_url" "$_fp2.issue_url" "https://github.com/ImYangJiaJun/yang-skill/issues/2" "$_records"
    assert_eq "quota raised list 3" "3" "$(sf_count_calls '^gh issue list')"
    assert_eq "quota raised create 2" "2" "$(sf_count_calls '^gh issue create')"
}

test_sf_cli_json_stdin_and_help() {
    sf_hide_gh
    RUN_STDIN='{"category":"legacy_mapping","summary":"旧映射 /home/alice/x","expected":"keep","actual":"leaked ghp_1234567890abcdefghijklmnopqrstuvwxyz","evidence":["skills/yang-system-architecture/references/gate-patterns.md:54"],"mode":"audit","target_profile":{"backend":"rust","db":"postgres","frontend":"vue","package_manager":"pnpm","legacy":true}}'
    run_tool skill_feedback report --json
    RUN_STDIN=""
    assert_exit "json stdin exit" 0 "$RUN_EXIT"
    assert_contains "json stdin pending" "$RUN_OUT" "pending"
    _fp=$(sf_fp "$RUN_OUT")
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    assert_file "json stdin records file" "$_records"
    assert_json_eq "json stdin category" "$_fp.category" "legacy_mapping" "$_records"
    assert_json_eq "json stdin mode" "$_fp.mode" "audit" "$_records"
    assert_json_eq "json stdin backend" "$_fp.target_profile.backend" "rust" "$_records"
    assert_json_eq "json stdin db" "$_fp.target_profile.db" "postgres" "$_records"
    assert_json_eq "json stdin frontend" "$_fp.target_profile.frontend" "vue" "$_records"
    assert_json_eq "json stdin package_manager" "$_fp.target_profile.package_manager" "pnpm" "$_records"
    assert_json_eq "json stdin legacy" "$_fp.target_profile.legacy" "true" "$_records"
    assert_json_eq "json stdin evidence" "$_fp.evidence[0]" "skills/yang-system-architecture/references/gate-patterns.md:54" "$_records"
    _stored=$(cat "$_records")
    sf_assert_no_secret_in "json stdin scrubs records" "$_stored" "alice" "ghp_"
    assert_not_file "json stdin config absent" "$YANG_SKILL_FEEDBACK_HOME/config.json"

    run_tool skill_feedback --help
    assert_exit "json stdin help exit" 0 "$RUN_EXIT"
    for _cmd in report setup flush status; do
        assert_contains "json stdin help lists $_cmd" "$RUN_OUT" "$_cmd"
    done
}

test_sf_records_lock_stale_recovery() {
    sf_hide_gh
    mkdir -p "$YANG_SKILL_FEEDBACK_HOME"
    _lock="$YANG_SKILL_FEEDBACK_HOME/records.lock"
    printf '999999\n' > "$_lock"
    touch -t 202001010000 "$_lock"
    run_tool skill_feedback report --category other --summary "lock recovery"
    assert_exit "stale lock report exit" 0 "$RUN_EXIT"
    assert_not_file "stale lock removed" "$_lock"
    _records="$YANG_SKILL_FEEDBACK_HOME/records.json"
    assert_file "stale lock records created" "$_records"
    _fp=$(sf_fp "$RUN_OUT")
    assert_json_eq "stale lock record pending" "$_fp.status" "pending" "$_records"
}

begin_suite "skill_feedback"
if [ ! -f "$YANG_TEST_REPO/skills/yang-system-architecture/scripts/skill_feedback.core.sh" ] && \
   [ ! -f "$YANG_TEST_REPO/skills/yang-system-architecture/scripts/skill_feedback.ps1" ]; then
    suite_skip "skill_feedback native scripts are not present yet"
    return 0
fi

run_test "help and read-only status" test_sf_help_and_status_read_only
run_test "setup enable-auto and status" test_sf_setup_enable_auto_and_status
run_test "config requires skill repo and consent" test_sf_config_requires_repo_and_consent
run_test "invalid inputs exit 2 without traceback" test_sf_invalid_inputs_exit_2
run_test "comma/repeated target-profile and dry-run" test_sf_profile_comma_and_dry_run
run_test "dry-run sanitizes and writes nothing" test_sf_dry_run_sanitizes_and_writes_nothing
run_test "unauthorized report pending and occurrences" test_sf_unauthorized_report_pending_occurrences
run_test "flush unauthorized/dry-run no mutation or gh" test_sf_flush_unauthorized_and_dry_run
run_test "issue body sanitizes marker injection" test_sf_issue_body_sanitizes_and_marker_injection
run_test "authorized submit and repeat same fingerprint" test_sf_authorized_submit_and_repeat
run_test "remote dedupe marks duplicate without create" test_sf_remote_dedupe_marks_duplicate
run_test "gh failure scrubs errors and flush retries" test_sf_gh_failure_scrubs_error_and_flush_retries
run_test "gh unavailable keeps pending" test_sf_gh_unavailable_keeps_pending
run_test "daily quota and duplicate exclusion" test_sf_daily_quota_blocks_second_submission
run_test "json stdin report and help" test_sf_cli_json_stdin_and_help
run_test "stale records lock recovery" test_sf_records_lock_stale_recovery
end_suite
