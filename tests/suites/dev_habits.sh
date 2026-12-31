# yang-dev-habits native CLI tests (SessionStart policy hook + plugin wiring).

test_dh_hook_injects_policy() {
    local _sess="$TEST_TMP/dh-session.json"
    cat > "$_sess" <<'EOF'
{"hook_event_name":"SessionStart","source":"startup","session_id":"sess-dev-1","cwd":"C:/demo"}
EOF
    RUN_STDIN_FILE="$_sess"
    run_tool dev_habits_hook
    assert_exit "dev habits session exit" 0 "$RUN_EXIT"
    assert_json_eq "dev habits event" "hookSpecificOutput.hookEventName" "SessionStart"
    local _ctx
    _ctx=$(json_get "hookSpecificOutput.additionalContext")
    assert_contains "dev habits research rule" "$_ctx" "只读调研"
    assert_contains "dev habits confirm rule" "$_ctx" "等用户确认"
    assert_contains "dev habits worktree rule" "$_ctx" "worktree"
    assert_contains "dev habits merge rule" "$_ctx" "合并前"
    assert_contains "dev habits deploy rule" "$_ctx" "部署"
    assert_contains "dev habits db rule" "$_ctx" "生产/线上数据"
    assert_contains "dev habits outbound rule" "$_ctx" "对外消息"
    assert_contains "dev habits cleanup rule" "$_ctx" "清理"
    assert_contains "dev habits orchestration rule" "$_ctx" "子代理"
    assert_contains "dev habits project precedence" "$_ctx" "AGENTS.md"
    assert_contains "dev habits skill guide path" "$_ctx" "SKILL.md"
    assert_contains "dev habits reference path" "$_ctx" "dev-habits.md"
}

test_dh_hook_silent_cases() {
    local _sess="$TEST_TMP/dh-session.json"
    cat > "$_sess" <<'EOF'
{"hook_event_name":"SessionStart","source":"startup","session_id":"sess-dev-1","cwd":"C:/demo"}
EOF
    printf '%s\n' '{"hook_event_name":"UserPromptSubmit","prompt":"hi"}' > "$TEST_TMP/dh-prompt.json"
    RUN_STDIN_FILE="$TEST_TMP/dh-prompt.json"
    run_tool dev_habits_hook
    assert_exit "dev habits prompt event exit" 0 "$RUN_EXIT"
    assert_eq "dev habits prompt event silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"

    printf '%s\n' '{not valid json' > "$TEST_TMP/dh-bad.json"
    RUN_STDIN_FILE="$TEST_TMP/dh-bad.json"
    run_tool dev_habits_hook
    assert_exit "dev habits invalid json exit" 0 "$RUN_EXIT"
    assert_eq "dev habits invalid json silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"

    export YANG_DEV_HABITS_PASSIVE=off
    RUN_STDIN_FILE="$_sess"
    run_tool dev_habits_hook
    assert_exit "dev habits passive off exit" 0 "$RUN_EXIT"
    assert_eq "dev habits passive off silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"
    unset YANG_DEV_HABITS_PASSIVE
}

test_dh_hook_dispatcher_and_hooks_json() {
    local _sess="$TEST_TMP/dh-session2.json"
    cat > "$_sess" <<'EOF'
{"hook_event_name":"SessionStart","source":"startup","session_id":"sess-dev-2","cwd":"C:/demo"}
EOF
    RUN_STDIN_FILE="$_sess"
    run_tool_base_variant dispatcher "$YANG_TEST_REPO/skills/yang-dev-habits/scripts/dev_habits_hook"
    assert_exit "dev habits dispatcher exit" 0 "$RUN_EXIT"
    assert_json_eq "dev habits dispatcher event" "hookSpecificOutput.hookEventName" "SessionStart"

    local _hooks="$YANG_TEST_REPO/hooks/hooks.json"
    assert_json_len "hooks SessionStart handlers" "hooks.SessionStart" "2" "$_hooks"
    assert_json_eq "hooks SessionStart multi-host command" "hooks.SessionStart[0].hooks[0].command" 'sh "${CLAUDE_PLUGIN_ROOT}/skills/yang-multi-host-collab/scripts/multi_host_hook.sh"' "$_hooks"
    assert_json_eq "hooks SessionStart dev habits command" "hooks.SessionStart[1].hooks[0].command" 'sh "${CLAUDE_PLUGIN_ROOT}/skills/yang-dev-habits/scripts/dev_habits_hook.sh"' "$_hooks"
    assert_json_eq "hooks SessionStart dev habits timeout" "hooks.SessionStart[1].hooks[0].timeout" "10" "$_hooks"
    assert_file "dev habits dispatcher exists" "$YANG_TEST_REPO/skills/yang-dev-habits/scripts/dev_habits_hook.sh"
    assert_file "dev habits ps1 exists" "$YANG_TEST_REPO/skills/yang-dev-habits/scripts/dev_habits_hook.ps1"
    assert_file "dev habits cmd exists" "$YANG_TEST_REPO/skills/yang-dev-habits/scripts/dev_habits_hook.cmd"
    assert_file "dev habits core exists" "$YANG_TEST_REPO/skills/yang-dev-habits/scripts/dev_habits_hook.core.sh"
    assert_file "dev habits mac entry exists" "$YANG_TEST_REPO/skills/yang-dev-habits/scripts/dev_habits_hook.mac.sh"
    assert_file "dev habits linux entry exists" "$YANG_TEST_REPO/skills/yang-dev-habits/scripts/dev_habits_hook.linux.sh"
}

begin_suite dev_habits
run_test hook_injects_policy test_dh_hook_injects_policy
run_test hook_silent_cases test_dh_hook_silent_cases
run_test hook_dispatcher_and_hooks_json test_dh_hook_dispatcher_and_hooks_json
end_suite
