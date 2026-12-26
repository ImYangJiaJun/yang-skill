#!/usr/bin/env bash
# yang-multi-host-collab native CLI tests.
# Phase 1 is Windows-only: ps1/cmd variants run the full mocked CLI suite;
# core/mac/linux entries must fail with the explicit platform_unsupported JSON.

mh_write_mock_orca() {
    cat > "$1" <<'MOCKEOF'
$a = @($args)
$j = { param($o) $o | ConvertTo-Json -Depth 10 -Compress }
if ($a.Count -ge 2 -and $a[0] -eq 'host' -and $a[1] -eq 'list') {
    Write-Output '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine","id":"local","selector":"--host local","platform":"win32"},{"kind":"environment","name":"mock-remote","id":"env-mock-1","selector":"--environment mock-remote","platform":"win32"}]}}'
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'project' -and $a[1] -eq 'setups') {
    if ($a -contains '--environment') {
        Write-Output '{"ok":true,"result":{"setups":[{"id":"ps-remote","projectId":"git:mock.example/demo/repo","repoId":"repo-remote","displayName":"demo-repo","path":"C:/mock/remote/repo","kind":"git","setupState":"ready"}]}}'
    } else {
        Write-Output '{"ok":true,"result":{"setups":[{"id":"ps-local","projectId":"git:mock.example/demo/repo","repoId":"repo-local","displayName":"demo-repo","path":"C:/mock/local/repo","kind":"git","setupState":"ready"}]}}'
    }
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'diagnostics' -and $a[1] -eq 'memory') {
    Write-Output '{"ok":true,"result":{"host":{"totalMemory":34359738368,"availableMemory":12884901888,"freeMemory":11811160064,"memoryUsagePercent":62.5,"totalCpu":7.5,"cpuCoreCount":16,"loadAverage1m":0}}}'
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'agent' -and $a[1] -eq 'list') {
    Write-Output '{"ok":true,"result":{"agents":[{"orcaSessionId":"s1","kind":"claude","agent":"claude","state":"idle","title":"Window One","worktreeId":"wt1","workspace":"C:/mock/ws","repo":"demo-repo","hostId":"local","lastAssistantMessage":"first session summary"},{"orcaSessionId":"s2","kind":"claude","agent":"claude","state":"running","title":"Window Two","worktreeId":"wt2","workspace":"C:/mock/ws2","repo":"demo-repo","hostId":"local","lastAssistantMessage":"second session summary"}]}}'
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'agent' -and $a[1] -eq 'read') {
    Write-Output '{"ok":true,"result":{"sessionId":"s1","messages":[{"role":"user","text":"mock transcript"}]}}'
    exit 0
}
if ($a.Count -ge 1 -and $a[0] -eq 'terminal' -and $a[1] -eq 'create') {
    Write-Output '{"ok":false,"error":{"message":"mock terminal create unavailable"}}'
    exit 1
}
$msg = ($a -join ' ')
Write-Output ('{"ok":false,"error":{"message":"mock unsupported: ' + $msg.Replace('"','\"') + '"}}')
exit 1
MOCKEOF
}

# Fresh per-test state, git repo, fixtures, and isolated env.
mh_env() {
    MH_STATE="$TEST_TMP/state"
    MH_REPO="$TEST_TMP/repo"
    MH_PROBE="$TEST_TMP/probe.json"
    MH_LOCAL_PROBE="$TEST_TMP/probe-local.json"
    MH_MOCK="$TEST_TMP/mock_orca.ps1"
    mkdir -p "$MH_STATE" "$MH_REPO/src"
    export YANG_MULTI_HOST_HOME="$(_win_path "$MH_STATE")"
    export YANG_ORCA_CLI="$(_win_path "$MH_MOCK")"
    unset YANG_ARGUS_EXE
    mh_write_mock_orca "$MH_MOCK"
}

mh_init_repo() {
    printf 'alpha\n' > "$MH_REPO/src/a.txt"
    git -C "$MH_REPO" init -q
    git -C "$MH_REPO" config core.autocrlf false
    git -C "$MH_REPO" symbolic-ref HEAD refs/heads/master
    git -C "$MH_REPO" add -A
    git -C "$MH_REPO" -c user.name=MHTest -c user.email=mh@example.test commit -q -m 'init'
}

mh_write_probe() {
    cat > "$1" <<'EOF'
{
  "hosts": [
    {
      "name": "host-low", "kind": "environment", "id": "env-low", "platform": "win32",
      "availableMiB": 5000, "totalMiB": 32768, "usedPercent": 80, "cpuPercent": 10,
      "processCount": 200, "diskFreeMiB": 60000,
      "projects": [{"projectId": "git:mock.example/demo/repo", "repoId": "repo-1", "displayName": "demo-repo", "path": "C:/mock/low/repo"}]
    },
    {
      "name": "host-no-project", "kind": "environment", "id": "env-np", "platform": "win32",
      "availableMiB": 20000, "totalMiB": 32768, "usedPercent": 30, "cpuPercent": 5,
      "processCount": 100, "diskFreeMiB": 60000, "projects": []
    },
    {
      "name": "host-linux", "kind": "environment", "id": "env-linux", "platform": "linux",
      "availableMiB": 20000, "totalMiB": 32768, "usedPercent": 30, "cpuPercent": 5,
      "processCount": 100, "diskFreeMiB": 60000,
      "projects": [{"projectId": "git:mock.example/demo/repo", "repoId": "repo-1", "displayName": "demo-repo", "path": "C:/mock/linux/repo"}]
    },
    {
      "name": "host-good", "kind": "environment", "id": "env-good", "platform": "win32",
      "availableMiB": 12000, "totalMiB": 32768, "usedPercent": 60, "cpuPercent": 0,
      "processCount": 150, "diskFreeMiB": 60000,
      "projects": [{"projectId": "git:mock.example/demo/repo", "repoId": "repo-1", "displayName": "demo-repo", "path": "C:/mock/good/repo"}]
    },
    {
      "name": "host-better", "kind": "environment", "id": "env-better", "platform": "win32",
      "availableMiB": 14000, "totalMiB": 32768, "usedPercent": 50, "cpuPercent": 40,
      "processCount": 150, "diskFreeMiB": 60000,
      "projects": [{"projectId": "git:mock.example/demo/repo", "repoId": "repo-1", "displayName": "demo-repo", "path": "C:/mock/better/repo"}]
    }
  ]
}
EOF
}

mh_write_local_probe() {
    cat > "$1" <<'EOF'
{
  "hosts": [
    {
      "name": "local", "kind": "local", "id": "local", "platform": "win32",
      "availableMiB": 10000, "totalMiB": 32768, "usedPercent": 50, "cpuPercent": 5,
      "processCount": 120, "diskFreeMiB": 60000,
      "projects": [{"projectId": "git:mock.example/demo/repo", "repoId": "repo-1", "displayName": "demo-repo", "path": "C:/mock/local/repo"}]
    }
  ]
}
EOF
}

# ---------------------------------------------------------------------------
# Windows-only stub entries (core / mac / linux on any platform)
# ---------------------------------------------------------------------------

test_mh_platform_stub() {
    run_tool multi_host status
    assert_exit "platform stub exit" 2 "$RUN_EXIT"
    assert_contains "platform stub reason" "$RUN_OUT" "platform_unsupported"
    assert_contains "platform stub ok false" "$RUN_OUT" '"ok":false'
}

# ---------------------------------------------------------------------------
# Windows ps1/cmd full suite
# ---------------------------------------------------------------------------

test_mh_version_help_and_errors() {
    mh_env
    run_tool multi_host --version
    assert_exit "version exit" 0 "$RUN_EXIT"
    assert_contains "version output" "$RUN_OUT" "yang-multi-host-collab 1.0.0"

    run_tool multi_host --help
    assert_exit "help exit" 0 "$RUN_EXIT"
    assert_contains "help usage" "$RUN_OUT" "用法：multi_host.ps1 <command> [options]"
    assert_contains "help commands" "$RUN_OUT" "handoff --target"

    run_tool multi_host bogus-command
    assert_exit "unknown command exit" 2 "$RUN_EXIT"
    assert_json_eq "unknown command json ok" "ok" "false"
    assert_contains "unknown command message" "$RUN_OUT" "unknown command: bogus-command"

    run_tool multi_host route
    assert_exit "route missing request exit" 2 "$RUN_EXIT"
    assert_contains "route missing request message" "$RUN_OUT" "route requires --request"
}

test_mh_route_classifier() {
    mh_env
    run_tool multi_host route --request '请修复这个 bug'
    assert_exit "route reasoning exit" 0 "$RUN_EXIT"
    assert_json_eq "reasoning route" "route" "handoff"
    assert_json_eq "reasoning kind" "kind" "needs-reasoning"
    assert_json_eq "reasoning confirmation" "needsConfirmation" "false"

    run_tool multi_host route --request 'cargo test --locked'
    assert_exit "route command exit" 0 "$RUN_EXIT"
    assert_json_eq "command route" "route" "dispatch"
    assert_json_eq "command kind" "kind" "pure-command"
    assert_json_eq "command extracted" "command" "cargo test --locked"
    assert_json_eq "command ecosystem" "ecosystem" "rust"

    run_tool multi_host route --request '批量分发这些需求：A、B'
    assert_exit "route batch exit" 0 "$RUN_EXIT"
    assert_json_eq "batch route" "route" "batch"
    assert_json_eq "batch reason" "reasonCode" "multiple_tasks_requested"

    run_tool multi_host route --request 'push master 并部署到线上'
    assert_exit "route confirm exit" 0 "$RUN_EXIT"
    assert_json_eq "confirm route" "route" "confirm"
    assert_json_eq "confirm needs confirmation" "needsConfirmation" "true"

    run_tool multi_host route --request '今天天气如何'
    assert_exit "route ask exit" 0 "$RUN_EXIT"
    assert_json_eq "unknown route" "route" "ask"
    assert_json_eq "unknown kind" "kind" "unknown"
}

test_mh_guard_policy() {
    mh_env
    run_tool multi_host guard --action commit --branch master
    assert_exit "master local commit allowed" 0 "$RUN_EXIT"
    assert_json_eq "master commit decision" "decision" "allow"
    assert_json_eq "master commit reason" "reasonCode" "protected_local_only"
    assert_json_eq "master commit protected" "protected" "true"

    run_tool multi_host guard --action push --branch master
    assert_exit "master push needs confirm" 10 "$RUN_EXIT"
    assert_json_eq "master push stop" "decision" "stop"
    assert_json_eq "master push reason" "reasonCode" "confirmation_required"

    run_tool multi_host guard --action push --branch master --confirm
    assert_exit "confirmed master push" 0 "$RUN_EXIT"
    assert_json_eq "confirmed master push decision" "decision" "allow"
    assert_json_eq "confirmed master push reason" "reasonCode" "confirmed_by_user"

    run_tool multi_host guard --action force --branch master
    assert_exit "master force denied" 12 "$RUN_EXIT"
    assert_json_eq "master force decision" "decision" "deny"
    assert_json_eq "master force reason" "reasonCode" "protected_history_forbidden"

    run_tool multi_host guard --action reset --branch master --confirm
    assert_exit "master reset always denied" 12 "$RUN_EXIT"
    assert_json_eq "master reset decision" "decision" "deny"

    run_tool multi_host guard --action deploy
    assert_exit "deploy needs confirm" 10 "$RUN_EXIT"
    assert_json_eq "deploy action" "action" "deploy"

    run_tool multi_host guard --action deploy --confirm
    assert_exit "confirmed deploy" 0 "$RUN_EXIT"

    run_tool multi_host guard --action push --branch feature/demo
    assert_exit "non-protected branch auto" 0 "$RUN_EXIT"
    assert_json_eq "non-protected decision" "decision" "allow"
    assert_json_eq "non-protected reason" "reasonCode" "non_protected_auto"

    run_tool multi_host guard --action delete --branch feature/demo
    assert_exit "ordinary branch delete stops" 10 "$RUN_EXIT"
    assert_json_eq "ordinary delete reason" "reasonCode" "unproven_branch_delete"

    run_tool multi_host guard --action delete --branch feature/demo --auto-created
    assert_exit "auto-created branch delete" 0 "$RUN_EXIT"
    assert_json_eq "auto-created delete reason" "reasonCode" "non_protected_deletable"

    run_tool multi_host guard --action delete --branch feature/demo --merged
    assert_exit "merged branch delete" 0 "$RUN_EXIT"
    assert_json_eq "merged delete decision" "decision" "allow"

    run_tool multi_host guard --action push
    assert_exit "guard missing branch exit" 2 "$RUN_EXIT"
}

test_mh_status_probe_and_fallback() {
    mh_env
    mh_write_probe "$MH_PROBE"

    run_tool multi_host status --probe-file "$MH_PROBE"
    assert_exit "status probe exit" 0 "$RUN_EXIT"
    assert_json_len "probe host array length" "hosts" "5"
    assert_json_eq "status local host" "hosts[0].source" "probe-file"
    assert_json_eq "status low host eligible flag" "hosts[0].dispatchEligible" "true"
    assert_json_eq "status no-project eligible flag" "hosts[1].dispatchEligible" "false"
    assert_json_eq "status remote name" "hosts[3].name" "host-good"

    # Live discovery via a mock Orca CLI; Argus is intentionally unavailable so
    # the documented orca diagnostics fallback is exercised on both hosts.
    export YANG_ARGUS_EXE="C:/__mh_no_such_argus__/argus.exe"
    run_tool multi_host status
    assert_exit "status live exit" 0 "$RUN_EXIT"
    assert_json_len "live host count" "hosts" "2"
    assert_json_eq "live local source" "hosts[0].source" "orca-diagnostics"
    assert_json_eq "live local available MiB" "hosts[0].availableMiB" "12288"
    assert_contains "live local warning" "$RUN_OUT" "fallback to orca diagnostics memory"
    assert_json_eq "live remote env" "hosts[1].envName" "mock-remote"
    assert_json_eq "live remote source" "hosts[1].source" "orca-diagnostics"
}

test_mh_preflight_config_and_sensitive_files() {
    mh_env
    mh_write_local_probe "$MH_LOCAL_PROBE"

    # 1) require-config with no template -> blocked, exit 3.
    run_tool multi_host preflight --probe-file "$MH_LOCAL_PROBE" --host local --path "$MH_REPO" --require-config --task-id t-miss --purpose 'test missing config'
    assert_exit "preflight missing config exit" 3 "$RUN_EXIT"
    assert_json_eq "preflight missing config ok" "ok" "false"
    assert_json_eq "preflight missing config kind" "blocked[0].kind" "test_config_missing"
    assert_not_file "no config created" "$MH_REPO/config.toml"

    # 2) safe example template is copied as a test-only config, source + hash recorded.
    printf '[database]\nurl = "postgres://localhost/demo_test"\n' > "$MH_REPO/config.example.toml"
    run_tool multi_host preflight --probe-file "$MH_LOCAL_PROBE" --host local --path "$MH_REPO" --require-config --task-id t-safe --purpose 'test config bootstrap'
    assert_exit "preflight safe template exit" 0 "$RUN_EXIT"
    assert_json_eq "preflight safe ok" "ok" "true"
    assert_json_eq "preflight config status" "testConfig.status" "created"
    assert_json_eq "preflight config source" "testConfig.sourceTemplate" "config.example.toml"
    assert_contains "preflight config sha" "$RUN_OUT" "sha256"
    assert_file "config.toml created" "$MH_REPO/config.toml"
    assert_eq "config equals template" "$(cat "$MH_REPO/config.example.toml")" "$(cat "$MH_REPO/config.toml")"
    _sha=$(json_get "testConfig.sha256")
    assert_match "config sha is sha256 hex" '^[a-f0-9]{64}$' "$_sha"

    # 3) existing config is left untouched.
    printf '# keep me\n' > "$MH_REPO/config.toml"
    run_tool multi_host preflight --probe-file "$MH_LOCAL_PROBE" --host local --path "$MH_REPO" --require-config
    assert_exit "preflight existing config exit" 0 "$RUN_EXIT"
    assert_json_eq "existing config status" "testConfig.status" "present"
    assert_eq "existing config untouched" "# keep me" "$(cat "$MH_REPO/config.toml")"

    # 4) a template that looks sensitive is never copied.
    rm -f "$MH_REPO/config.toml"
    printf 'api_key = "live_abcdefghijklmnopqrstuvwxyz"\n' > "$MH_REPO/config.example.toml"
    run_tool multi_host preflight --probe-file "$MH_LOCAL_PROBE" --host local --path "$MH_REPO" --require-config --task-id t-bad --purpose 'sensitive template'
    assert_exit "preflight unsafe template exit" 3 "$RUN_EXIT"
    assert_json_eq "unsafe template blocked kind" "blocked[0].kind" "test_config_unsafe_template"
    assert_not_file "unsafe template not copied" "$MH_REPO/config.toml"

    # 5) missing sensitive dependency blocks and names the file; unrelated checks succeed.
    run_tool multi_host preflight --probe-file "$MH_LOCAL_PROBE" --host local --path "$MH_REPO" --require-file 'secrets/prod.env' --task-id t-secret --purpose 'integration test'
    assert_exit "preflight sensitive missing exit" 3 "$RUN_EXIT"
    assert_json_eq "sensitive blocked kind" "blocked[0].kind" "sensitive_file_missing"
    assert_json_eq "sensitive blocked file" "blocked[0].missingFiles[0]" "secrets/prod.env"
    assert_json_eq "sensitive blocked task" "blocked[0].taskId" "t-secret"
    mkdir -p "$MH_REPO/secrets"
    printf 'placeholder\n' > "$MH_REPO/secrets/prod.env"
    run_tool multi_host preflight --probe-file "$MH_LOCAL_PROBE" --host local --path "$MH_REPO" --require-file 'secrets/prod.env' --task-id t-secret --purpose 'integration test'
    assert_exit "preflight after user fills file" 0 "$RUN_EXIT"
    assert_json_eq "sensitive recheck ok" "ok" "true"
}

test_mh_dispatch_plan_selection_and_guards() {
    mh_env
    mh_init_repo
    mh_write_probe "$MH_PROBE"

    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'cargo test --locked' --probe-file "$MH_PROBE"
    assert_exit "dispatch plan exit" 0 "$RUN_EXIT"
    assert_json_eq "dispatch dry run" "dryRun" "true"
    assert_json_eq "dispatch task host" "tasks[0].host" "host-better"
    assert_json_eq "dispatch task status" "tasks[0].status" "planned"
    assert_json_eq "dispatch estimate rule" "tasks[0].estimateMiB" "6144"
    assert_json_eq "dispatch estimate source" "tasks[0].estimateSource" "rule"
    assert_json_eq "dispatch required memory" "tasks[0].requiredAvailableMiB" "9216"
    assert_json_eq "dispatch jobs appended" "tasks[0].command" "cargo test --locked -j 6"
    assert_json_eq "dispatch branch" "tasks[0].branch" "master"
    assert_contains "dispatch reason low memory" "$RUN_OUT" "insufficient_memory"
    assert_contains "dispatch reason missing project" "$RUN_OUT" "project_missing"
    assert_contains "dispatch reason platform" "$RUN_OUT" "platform_unsupported"

    # No eligible host: all candidates fail the resource threshold.
    cat > "$TEST_TMP/tasks-big.json" <<'EOF'
{"tasks":[{"id":"big","command":"echo huge","estimateMiB":30000}]}
EOF
    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --tasks-file "$TEST_TMP/tasks-big.json" --probe-file "$MH_PROBE"
    assert_exit "dispatch no-eligible plan exit" 0 "$RUN_EXIT"
    assert_json_eq "no eligible status" "tasks[0].status" "no_eligible_host"
    assert_json_eq "no eligible flag" "tasks[0].eligible" "false"
    assert_json_eq "no eligible status tag" "tasks[0].status" "no_eligible_host"

    # Calibration store replaces the rule estimate for matching repo + command.
    cat > "$MH_STATE/calibration.json" <<'EOF'
{"version":1,"entries":[{"repoKey":"git:mock.example/demo/repo","commandKey":"cargo test --locked -j 6","estimatePeakMiB":4096,"targetMiB":1024,"peakProcMiB":3800,"elapsedSec":42,"host":"host-better","measuredAt":"2026-12-27T00:00:00.0000000+08:00"}]}
EOF
    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'cargo test --locked' --probe-file "$MH_PROBE"
    assert_exit "dispatch calibration plan exit" 0 "$RUN_EXIT"
    assert_json_eq "calibration estimate" "tasks[0].estimateMiB" "4096"
    assert_json_eq "calibration source" "tasks[0].estimateSource" "calibration"
    assert_json_eq "calibration target estimate" "tasks[0].targetEstimateMiB" "1024"
    assert_json_eq "calibration required memory" "tasks[0].requiredAvailableMiB" "7168"

    run_tool multi_host calibration
    assert_exit "calibration summary exit" 0 "$RUN_EXIT"
    assert_contains "calibration path" "$RUN_OUT" "calibration.json"
    assert_contains "calibration entry" "$RUN_OUT" "4096"

    # Invalid inputs.
    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --probe-file "$MH_PROBE"
    assert_exit "dispatch missing command exit" 2 "$RUN_EXIT"
    assert_contains "dispatch missing command message" "$RUN_OUT" "requires --command"

    cat > "$TEST_TMP/tasks-dupe.json" <<'EOF'
{"tasks":[{"id":"same","command":"echo a"},{"id":"same","command":"echo b"}]}
EOF
    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --tasks-file "$TEST_TMP/tasks-dupe.json" --probe-file "$MH_PROBE"
    assert_exit "dispatch duplicate id exit" 2 "$RUN_EXIT"
    assert_contains "dispatch duplicate id message" "$RUN_OUT" "duplicate task id"
}

test_mh_handoff_plan_dirty_scan_and_batch() {
    mh_env
    mh_init_repo

    run_tool multi_host handoff --target mock-remote --project git:mock.example/demo/repo --repo "$MH_REPO" --slug demo --plan
    assert_exit "handoff plan exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff plan dryRun" "dryRun" "true"
    assert_json_eq "handoff plan target" "target" "mock-remote"
    assert_json_eq "handoff plan project id" "projectId" "git:mock.example/demo/repo"
    assert_json_eq "handoff plan local branch" "localBranch" "master"
    assert_json_eq "handoff plan dirty" "dirty" "false"
    assert_json_eq "handoff plan would launch" "wouldLaunchAgent" "true"
    assert_contains "handoff planned branch prefix" "$RUN_OUT" "handoff/demo-"

    # Dirty .env is flagged and never silently included.
    printf 'SENDFILE_TOKEN=live_abcdefghijklmnopqrstuvwxyz\n' > "$MH_REPO/.env"
    run_tool multi_host handoff --target mock-remote --project git:mock.example/demo/repo --repo "$MH_REPO" --slug demo --plan
    assert_exit "handoff dirty plan exit" 0 "$RUN_EXIT"
    assert_json_eq "dirty flagged" "dirty" "true"
    assert_json_eq "blocked path" "blocked[0].path" ".env"
    assert_json_eq "blocked reason" "blocked[0].reason" "secret_filename_env"

    # Non-paired/unknown target and missing brief file fail loudly.
    run_tool multi_host handoff --target local --project git:mock.example/demo/repo --repo "$MH_REPO" --slug demo --plan
    assert_exit "handoff local target rejected" 2 "$RUN_EXIT"
    assert_contains "handoff local target message" "$RUN_OUT" "not a paired remote environment"
    run_tool multi_host handoff --target mock-remote --project git:mock.example/demo/repo --repo "$MH_REPO" --slug demo
    assert_exit "handoff missing brief exit" 2 "$RUN_EXIT"
    assert_contains "handoff missing brief message" "$RUN_OUT" "requires --brief-file"

    # Batch plans continue item-by-item and summarise results.
    cat > "$TEST_TMP/handoff-batch.json" <<'EOF'
{"items":[{"target":"mock-remote","project":"git:mock.example/demo/repo","slug":"one"},{"target":"mock-remote","project":"git:mock.example/demo/repo","slug":"two"}]}
EOF
    run_tool multi_host handoff --batch-file "$TEST_TMP/handoff-batch.json" --repo "$MH_REPO" --plan
    assert_exit "handoff batch plan exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff batch flag" "batch" "true"
    assert_json_eq "handoff batch count" "count" "2"
    assert_json_eq "handoff batch first ok" "results[0].exitCode" "0"
    assert_json_eq "handoff batch second ok" "results[1].result.dryRun" "true"
}

test_mh_batch_plan_conflicts_and_cycles() {
    mh_env
    cat > "$TEST_TMP/batch-tasks.json" <<'EOF'
{"objective":"demo batch","tasks":[
  {"id":"t1","title":"One","spec":"change a","files":["src/a.rs"]},
  {"id":"t2","title":"Two","spec":"change a again","files":["src/a.rs"]},
  {"id":"t3","title":"Three","spec":"change b","deps":["t2"],"files":["src/b.rs"]},
  {"id":"t4","title":"Four","spec":"docs","files":["docs/**/*.md"],"target":"mock-remote","model":"sonnet","effort":"low"}
]}
EOF
    run_tool multi_host batch --tasks-file "$TEST_TMP/batch-tasks.json" --objective "demo batch"
    assert_exit "batch plan exit" 0 "$RUN_EXIT"
    assert_json_eq "batch dry run" "dryRun" "true"
    assert_json_eq "batch objective" "objective" "demo batch"
    assert_json_eq "batch order head" "order[0]" "t1"
    assert_json_eq "batch order independent task" "order[1]" "t4"
    assert_json_eq "batch order conflict-serialized task after blocker" "order[2]" "t2"
    assert_json_eq "batch order dependent task last" "order[3]" "t3"
    assert_json_eq "batch conflict a" "conflictPairs[0].a" "t1"
    assert_json_eq "batch conflict b" "conflictPairs[0].b" "t2"
    assert_json_eq "batch auto dep" "tasks[1].autoDeps[0]" "t1"
    assert_json_eq "batch t2 deps include auto" "tasks[1].dependsOn[0]" "t1"
    assert_json_eq "batch explicit dep carried" "tasks[2].explicitDeps[0]" "t2"
    assert_json_eq "batch task target" "tasks[3].target" "mock-remote"
    assert_json_eq "batch task model" "tasks[3].model" "sonnet"
    assert_json_eq "batch task effort" "tasks[3].effort" "low"
    assert_contains "batch spec preview" "$RUN_OUT" "change a again"

    cat > "$TEST_TMP/batch-cycle.json" <<'EOF'
{"tasks":[{"id":"a","spec":"A","deps":["b"]},{"id":"b","spec":"B","deps":["a"]}]}
EOF
    run_tool multi_host batch --tasks-file "$TEST_TMP/batch-cycle.json"
    assert_exit "batch cycle exit" 2 "$RUN_EXIT"
    assert_contains "batch cycle message" "$RUN_OUT" "cycle"

    cat > "$TEST_TMP/batch-unknown.json" <<'EOF'
{"tasks":[{"id":"a","spec":"A","deps":["missing"]}]}
EOF
    run_tool multi_host batch --tasks-file "$TEST_TMP/batch-unknown.json"
    assert_exit "batch unknown dependency exit" 2 "$RUN_EXIT"
    assert_contains "batch unknown dependency message" "$RUN_OUT" "unknown task missing"

    cat > "$TEST_TMP/batch-badspec.json" <<'EOF'
{"tasks":[{"id":"a","title":"NoSpec"}]}
EOF
    run_tool multi_host batch --tasks-file "$TEST_TMP/batch-badspec.json"
    assert_exit "batch missing spec exit" 2 "$RUN_EXIT"
    assert_contains "batch missing spec message" "$RUN_OUT" "requires spec"
}

test_mh_sessions_listing() {
    mh_env
    run_tool multi_host sessions
    assert_exit "sessions exit" 0 "$RUN_EXIT"
    assert_json_eq "sessions count" "count" "2"
    assert_json_eq "sessions first id" "sessions[0].orcaSessionId" "s1"
    assert_json_eq "sessions first title" "sessions[0].title" "Window One"
    assert_json_eq "sessions preview" "sessions[0].lastAssistantMessagePreview" "first session summary"
    assert_json_eq "sessions second state" "sessions[1].state" "running"

    run_tool multi_host sessions --session-read s1 --limit 3
    assert_exit "sessions read exit" 0 "$RUN_EXIT"
    assert_contains "sessions transcript included" "$RUN_OUT" "mock transcript"
}

if [ "${CURRENT_VARIANT:-}" = "ps1" ] || [ "${CURRENT_VARIANT:-}" = "cmd" ]; then
    begin_suite multi_host
    run_test version_help_errors test_mh_version_help_and_errors
    run_test route_classifier test_mh_route_classifier
    run_test guard_policy test_mh_guard_policy
    run_test status_probe_fallback test_mh_status_probe_and_fallback
    run_test preflight_config_sensitive test_mh_preflight_config_and_sensitive_files
    run_test dispatch_plan_selection test_mh_dispatch_plan_selection_and_guards
    run_test handoff_plan_batch test_mh_handoff_plan_dirty_scan_and_batch
    run_test batch_plan_conflicts test_mh_batch_plan_conflicts_and_cycles
    run_test sessions_listing test_mh_sessions_listing
    end_suite
else
    begin_suite multi_host
    run_test platform_stub test_mh_platform_stub
    end_suite
fi
