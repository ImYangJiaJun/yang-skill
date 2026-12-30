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

mh_win_slash() {
    _win_path "$1" | sed 's#\\#/#g'
}

mh_git_dir() {
    mkdir -p "$1"
    git -C "$1" init -q
    git -C "$1" config core.autocrlf false
    git -C "$1" -c user.name=MHTest -c user.email=mh@example.test commit -q --allow-empty -m init
}

mh_write_cleanup_mock() {
    cat > "$1" <<'MOCKEOF'
$a = @($args)
$fix = Join-Path (Split-Path $env:YANG_MULTI_HOST_HOME -Parent) 'fix'
if (-not (Test-Path -LiteralPath $fix)) { New-Item -ItemType Directory -Path $fix -Force | Out-Null }
$log = Join-Path $fix 'calls.log'
Add-Content -LiteralPath $log -Value ($a -join ' ')
function Read-Fixture([string]$name, [string]$defaultText) {
    $p = Join-Path $fix $name
    if (Test-Path -LiteralPath $p) { return [IO.File]::ReadAllText($p) }
    return $defaultText
}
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
if ($a.Count -ge 2 -and $a[0] -eq 'worktree' -and $a[1] -eq 'list') {
    $items = Read-Fixture 'worktrees.json' '[]'
    Write-Output ('{"ok":true,"result":{"worktrees":' + $items + '}}')
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'terminal' -and $a[1] -eq 'list') {
    $items = Read-Fixture 'terminals.json' '[]'
    Write-Output ('{"ok":true,"result":{"terminals":' + $items + '}}')
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'agent' -and $a[1] -eq 'list') {
    $items = Read-Fixture 'agents.json' '[]'
    Write-Output ('{"ok":true,"result":{"agents":' + $items + '}}')
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'terminal' -and $a[1] -eq 'close') {
    if (Test-Path (Join-Path $fix 'close-fail')) { Write-Output '{"ok":false,"error":{"message":"close failed"}}'; exit 1 }
    Write-Output '{"ok":true,"result":{"closed":true}}'
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'worktree' -and $a[1] -eq 'rm') {
    if (Test-Path (Join-Path $fix 'rm-fail')) { Write-Output '{"ok":false,"error":{"message":"rm failed"}}'; exit 1 }
    Write-Output '{"ok":true,"result":{"removed":true,"branchDeleted":false}}'
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'orchestration' -and $a[1] -eq 'worker-list') {
    $items = Read-Fixture 'workers.json' '[]'
    Write-Output ('{"ok":true,"result":{"workers":' + $items + '}}')
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'orchestration' -and $a[1] -eq 'worker-show') {
    $state = (Read-Fixture 'worker-show-state.txt' 'succeeded').Trim()
    Write-Output ('{"ok":true,"result":{"state":"' + $state + '"}}')
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'orchestration' -and $a[1] -eq 'worker-release') {
    if (Test-Path (Join-Path $fix 'release-fail')) { Write-Output '{"ok":false,"error":{"message":"release failed"}}'; exit 1 }
    Write-Output '{"ok":true,"result":{"outcome":"released","status":"released"}}'
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'terminal' -and $a[1] -eq 'create') {
    Write-Output '{"ok":true,"result":{"terminal":{"handle":"term-payload-1"}}}'
    exit 0
}
if ($a.Count -ge 2 -and $a[0] -eq 'terminal' -and $a[1] -eq 'read') {
    $dirty = Test-Path -LiteralPath (Join-Path $fix 'remote-dirty')
    $statusText = if ($dirty) { '?? dirty.txt' } else { '' }
    $obj = ([ordered]@{ ok = $true; exitCode = 0; dirty = $dirty; statusText = $statusText } | ConvertTo-Json -Compress)
    $b = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($obj))
    $tail = @()
    for ($i = 0; $i -lt $b.Length; $i += 48) { $tail += ('MH_CHUNK:' + $b.Substring($i, [Math]::Min(48, $b.Length - $i))) }
    $tail += 'MH_DONE:ok'
    Write-Output (@{ ok = $true; result = @{ terminal = @{ tail = $tail } } } | ConvertTo-Json -Depth 8 -Compress)
    exit 0
}
Write-Output ('{"ok":false,"error":{"message":"mock unsupported: ' + (($a -join ' ').Replace('"','\"')) + '"}}')
exit 1
MOCKEOF
}

mh_write_dispatch_record() {
    _rec_file=$1
    _rec_task=$2
    _rec_wt=$3
    _rec_status=$4
    _rec_keep=$5
    _rec_ts=$6
    _rec_name=$7
    _rec_wtwin=$(mh_win_slash "$_rec_wt")
    mkdir -p "$(dirname "$_rec_file")"
    cat > "$_rec_file" <<EOF
{"version":1,"taskId":"$_rec_task","command":"echo hi","projectId":"git:mock.example/demo/repo","projectPath":"C:/mock/repo","branch":"master","host":"local","hostId":"local","envName":"","worktreeName":"$_rec_name","worktreePath":"$_rec_wtwin","worktreeBranch":"refs/heads/feature/$_rec_name","status":"$_rec_status","keepRequested":$_rec_keep,"createdAt":"$_rec_ts","updatedAt":"$_rec_ts"}
EOF
}

mh_cleanup_wt_json() {
    # name, path, displayName, lastActivityAt, pinned, branch
    _cw_path=$(mh_win_slash "$2")
    printf '{"id":"repo::%s","path":"%s","displayName":"%s","branch":"refs/heads/%s","isMainWorktree":false,"isPinned":%s,"lastActivityAt":%s,"workspaceStatus":"clean"}' \
        "$_cw_path" "$_cw_path" "$3" "${6:-feature/demo}" "${5:-false}" "${4:-1700000000000}"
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

    # Lookup strips shell preludes (set / $env: / cd) from commandKey, including legacy wrapped entries.
    cat > "$MH_STATE/calibration.json" <<'EOF'
{"version":1,"entries":[{"repoKey":"git:mock.example/demo/repo","commandKey":"set \"CARGO_TARGET_DIR=C:/Users/x/AppData/Local/Temp/t\" && set \"CARGO_PROFILE_TEST_DEBUG=0\" && cargo test --locked -j 6","estimatePeakMiB":5120,"targetMiB":2048,"peakProcMiB":5000,"elapsedSec":42,"host":"host-better","measuredAt":"2026-12-27T00:00:00.0000000+08:00"}]}
EOF
    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'cargo test --locked' --probe-file "$MH_PROBE"
    assert_exit "dispatch calibration prelude exit" 0 "$RUN_EXIT"
    assert_json_eq "calibration prelude estimate" "tasks[0].estimateMiB" "5120"
    assert_json_eq "calibration prelude source" "tasks[0].estimateSource" "calibration"

    cat > "$MH_STATE/calibration.json" <<'EOF'
{"version":1,"entries":[{"repoKey":"git:mock.example/demo/repo","commandKey":"$env:CARGO_TARGET_DIR='C:/x'; cargo test --locked -j 6","estimatePeakMiB":3072,"targetMiB":1024,"peakProcMiB":3000,"elapsedSec":20,"host":"host-better","measuredAt":"2026-12-27T00:00:00.0000000+08:00"}]}
EOF
    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'cargo test --locked' --probe-file "$MH_PROBE"
    assert_exit "dispatch calibration env prelude exit" 0 "$RUN_EXIT"
    assert_json_eq "calibration env prelude estimate" "tasks[0].estimateMiB" "3072"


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

test_mh_cleanup_preview_and_execute() {
    mh_env
    mkdir -p "$TEST_TMP/fix"
    mh_write_cleanup_mock "$MH_MOCK"
    mh_git_dir "$TEST_TMP/wt-dispatch"
    local rec="$MH_STATE/dispatch/records/d1.json"
    mh_write_dispatch_record "$rec" t1 "$TEST_TMP/wt-dispatch" done false '2026-01-01T00:00:00Z' mh-demo
    printf '[\n%s\n]\n' "$(mh_cleanup_wt_json mh-demo "$TEST_TMP/wt-dispatch" mh-demo 1700000000000 false feature/demo)" > "$TEST_TMP/fix/worktrees.json"
    printf '[]\n' > "$TEST_TMP/fix/terminals.json"
    printf '[]\n' > "$TEST_TMP/fix/agents.json"

    run_tool multi_host cleanup
    assert_exit "cleanup preview exit" 0 "$RUN_EXIT"
    assert_json_eq "cleanup preview dry run" "dryRun" "true"
    assert_json_eq "cleanup preview tracked" "tracked" "1"
    assert_json_eq "cleanup preview would clean" "counts.wouldClean" "1"
    assert_json_eq "cleanup preview status" "results[0].status" "would_clean"
    assert_not_contains "preview must not remove" "$(cat "$TEST_TMP/fix/calls.log")" "worktree rm"

    run_tool multi_host cleanup --execute
    assert_exit "cleanup execute exit" 0 "$RUN_EXIT"
    assert_json_eq "cleanup execute dry run" "dryRun" "false"
    assert_json_eq "cleanup execute cleaned count" "counts.cleaned" "1"
    assert_json_eq "cleanup execute result status" "results[0].status" "cleaned"
    assert_json_eq "cleanup record status" "cleanup.status" "cleaned" "$rec"
    assert_json_eq "cleanup branch preserved" "cleanup.branchPreserved" "true" "$rec"
    assert_json_eq "cleanup worktree removed flag" "cleanup.worktreeRemoved" "true" "$rec"
    _calls=$(cat "$TEST_TMP/fix/calls.log")
    assert_contains "cleanup calls worktree rm" "$_calls" "worktree rm --worktree path:"
    assert_not_contains "cleanup never forces" "$_calls" "--force"
    assert_not_contains "cleanup never deletes branch" "$_calls" "--delete-branch"

    # Already-cleaned records are skipped on later runs.
    run_tool multi_host cleanup
    assert_exit "cleanup rerun exit" 0 "$RUN_EXIT"
    assert_json_eq "cleanup rerun tracked zero" "tracked" "0"

    # A failing removal returns exit 2 and leaves the record untracked for a retry.
    mh_env
    mkdir -p "$TEST_TMP/fix"
    mh_write_cleanup_mock "$MH_MOCK"
    mh_git_dir "$TEST_TMP/wt-fail"
    rec="$MH_STATE/dispatch/records/f1.json"
    mh_write_dispatch_record "$rec" f1 "$TEST_TMP/wt-fail" done false '2026-01-01T00:00:00Z' mh-fail
    printf '[\n%s\n]\n' "$(mh_cleanup_wt_json mh-fail "$TEST_TMP/wt-fail" mh-fail 1700000000000 false feature/fail)" > "$TEST_TMP/fix/worktrees.json"
    printf '[]\n' > "$TEST_TMP/fix/terminals.json"
    printf '[]\n' > "$TEST_TMP/fix/agents.json"
    : > "$TEST_TMP/fix/rm-fail"
    run_tool multi_host cleanup --execute
    assert_exit "cleanup failed removal exit" 2 "$RUN_EXIT"
    assert_json_eq "cleanup failed ok" "ok" "false"
    assert_json_eq "cleanup failed count" "counts.failed" "1"
    assert_json_eq "cleanup failed reason" "results[0].reason" "worktree_remove_failed"
    assert_not_contains "failed cleanup record not updated" "$(cat "$rec")" '"cleanup"'
}

test_mh_cleanup_gates() {
    mh_env
    mkdir -p "$TEST_TMP/fix"
    mh_write_cleanup_mock "$MH_MOCK"
    for _n in recent blocked keep dirty pinned live-term live-agent happy user-untracked; do
        mh_git_dir "$TEST_TMP/wt-$_n"
    done
    printf 'dirty\n' > "$TEST_TMP/wt-dirty/dirty.txt"

    local old='2026-01-01T00:00:00Z'
    local future='2099-01-01T00:00:00Z'
    mh_write_dispatch_record "$MH_STATE/dispatch/records/01-recent.json" r1 "$TEST_TMP/wt-recent" done false "$future" mh-recent
    mh_write_dispatch_record "$MH_STATE/dispatch/records/02-blocked.json" r2 "$TEST_TMP/wt-blocked" blocked false "$old" mh-blocked
    mh_write_dispatch_record "$MH_STATE/dispatch/records/03-keep.json" r3 "$TEST_TMP/wt-keep" done true "$old" mh-keep
    mh_write_dispatch_record "$MH_STATE/dispatch/records/04-dirty.json" r4 "$TEST_TMP/wt-dirty" done false "$old" mh-dirty
    mh_write_dispatch_record "$MH_STATE/dispatch/records/05-pinned.json" r5 "$TEST_TMP/wt-pinned" done false "$old" mh-pinned
    mh_write_dispatch_record "$MH_STATE/dispatch/records/06-live-term.json" r6 "$TEST_TMP/wt-live-term" done false "$old" mh-live-term
    mh_write_dispatch_record "$MH_STATE/dispatch/records/07-live-agent.json" r7 "$TEST_TMP/wt-live-agent" done false "$old" mh-live-agent
    mh_write_dispatch_record "$MH_STATE/dispatch/records/08-happy.json" r8 "$TEST_TMP/wt-happy" done false "$old" mh-happy

    cat > "$TEST_TMP/fix/worktrees.json" <<EOF
[
$(mh_cleanup_wt_json mh-recent "$TEST_TMP/wt-recent" mh-recent 4102444800000 false feature/recent),
$(mh_cleanup_wt_json mh-blocked "$TEST_TMP/wt-blocked" mh-blocked 1700000000000 false feature/blocked),
$(mh_cleanup_wt_json mh-keep "$TEST_TMP/wt-keep" mh-keep 1700000000000 false feature/keep),
$(mh_cleanup_wt_json mh-dirty "$TEST_TMP/wt-dirty" mh-dirty 1700000000000 false feature/dirty),
$(mh_cleanup_wt_json mh-pinned "$TEST_TMP/wt-pinned" mh-pinned 1700000000000 true feature/pinned),
$(mh_cleanup_wt_json mh-live-term "$TEST_TMP/wt-live-term" mh-live-term 1700000000000 false feature/live-term),
$(mh_cleanup_wt_json mh-live-agent "$TEST_TMP/wt-live-agent" mh-live-agent 1700000000000 false feature/live-agent),
$(mh_cleanup_wt_json mh-happy "$TEST_TMP/wt-happy" mh-happy 1700000000000 false feature/happy),
$(mh_cleanup_wt_json mh-user "$TEST_TMP/wt-user-untracked" mh-user 1700000000000 false feature/user)
]
EOF
    _wt_live=$(mh_win_slash "$TEST_TMP/wt-live-term")
    printf '[{"handle":"term-live-1","verdict":"live","worktreePath":"%s","tabId":"tab-live","leafId":"leaf-1","lastOutputAt":1700000000000}]\n' "$_wt_live" > "$TEST_TMP/fix/terminals.json"
    _wt_agent=$(mh_win_slash "$TEST_TMP/wt-live-agent")
    printf '[{"orcaSessionId":"sess-live","state":"working","mainAgentState":"working","workspace":"%s","worktreeId":"repo::%s","paneKey":"tab-x:leaf-x","updatedAt":1700000000000}]\n' "$_wt_agent" "$_wt_agent" > "$TEST_TMP/fix/agents.json"

    run_tool multi_host cleanup
    assert_exit "cleanup gates exit" 0 "$RUN_EXIT"
    assert_json_eq "cleanup gates tracked" "tracked" "8"
    assert_json_eq "cleanup gates would clean" "counts.wouldClean" "1"
    assert_json_eq "cleanup gates kept" "counts.kept" "7"
    assert_json_eq "recent kept reason" "results[0].reason" "active_recently"
    assert_json_eq "blocked kept reason" "results[1].reason" "owner_blocked"
    assert_json_eq "keep flag reason" "results[2].reason" "user_keep_requested"
    assert_json_eq "dirty kept reason" "results[3].reason" "worktree_dirty"
    assert_json_eq "pinned kept reason" "results[4].reason" "worktree_pinned"
    assert_json_eq "live terminal kept reason" "results[5].reason" "other_live_terminal"
    assert_json_eq "live agent kept reason" "results[6].reason" "agent_working"
    assert_json_eq "happy eligible" "results[7].status" "would_clean"
    assert_not_contains "untracked orca worktree ignored" "$RUN_OUT" "wt-user-untracked"
    assert_not_contains "gates preview no remove" "$(cat "$TEST_TMP/fix/calls.log")" "worktree rm"
}

test_mh_cleanup_handoff_and_batch() {
    mh_env
    mkdir -p "$TEST_TMP/fix"
    mh_write_cleanup_mock "$MH_MOCK"
    mh_git_dir "$TEST_TMP/wt-handoff"
    mh_git_dir "$TEST_TMP/wt-handoff-wait"
    mh_git_dir "$TEST_TMP/wt-batch"
    mh_git_dir "$TEST_TMP/wt-batch-busy"
    local old='2026-01-01T00:00:00Z'
    _wt_h=$(mh_win_slash "$TEST_TMP/wt-handoff")
    _wt_hw=$(mh_win_slash "$TEST_TMP/wt-handoff-wait")
    mkdir -p "$MH_STATE/handoff/records" "$MH_STATE/batch"
    cat > "$MH_STATE/handoff/records/demo.json" <<EOF
{"slug":"demo","status":"acked","targetHost":"mock-remote","targetId":"env-mock-1","targetEnv":"mock-remote","projectId":"git:mock.example/demo/repo","branch":"refs/heads/handoff/demo","worktreeName":"handoff-demo","worktreePath":"$_wt_h","remoteBranch":"refs/heads/handoff/demo","termHandle":"term-h1","messageId":"msg-h1","ackedAt":"$old","createdAt":"$old","updatedAt":"$old"}
EOF
    cat > "$MH_STATE/handoff/records/demo-wait.json" <<EOF
{"slug":"demo-wait","status":"needs_attention","targetHost":"mock-remote","targetId":"env-mock-1","targetEnv":"mock-remote","projectId":"git:mock.example/demo/repo","branch":"refs/heads/handoff/demo-wait","worktreeName":"handoff-demo-wait","worktreePath":"$_wt_hw","termHandle":"term-h2","messageId":"msg-h2","createdAt":"$old","updatedAt":"$old"}
EOF
    _wt_h0=$(mh_cleanup_wt_json h "$TEST_TMP/wt-handoff" handoff-demo 1700000000000 false handoff/demo)
    _wt_h1=$(mh_cleanup_wt_json hw "$TEST_TMP/wt-handoff-wait" handoff-demo-wait 1700000000000 false handoff/demo-wait)
    _wt_b0=$(mh_cleanup_wt_json b "$TEST_TMP/wt-batch" mh-batch-t1-abc123 1700000000000 false feature/batch-t1)
    _wt_b1=$(mh_cleanup_wt_json b2 "$TEST_TMP/wt-batch-busy" mh-batch-t4-def456 1700000000000 false feature/batch-t4)
    printf '[\n%s,\n%s,\n%s,\n%s\n]\n' "$_wt_h0" "$_wt_h1" "$_wt_b0" "$_wt_b1" > "$TEST_TMP/fix/worktrees.json"
    printf '[{"handle":"term-h1","verdict":"exited","worktreePath":"%s","tabId":"tab-h","leafId":"leaf-1","lastOutputAt":1700000000000},{"handle":"term-h2","verdict":"exited","worktreePath":"%s","tabId":"tab-h","leafId":"leaf-2","lastOutputAt":1700000000000}]\n' "$_wt_h" "$_wt_hw" > "$TEST_TMP/fix/terminals.json"
    printf '[]\n' > "$TEST_TMP/fix/agents.json"
    printf '[{"dispatchId":"disp-1","state":"succeeded"},{"dispatchId":"disp-3","state":"running"}]\n' > "$TEST_TMP/fix/workers.json"

    cat > "$MH_STATE/batch/run123.json" <<EOF
{"runId":"run123","objective":"demo","createdAt":"$old","updatedAt":"$old","tasks":[
{"id":"t1","title":"one","targetHost":"local-fake","targetId":"local","targetEnv":"","dispatchId":"disp-1","worktreeName":"mh-batch-t1-abc123","status":"completed","launchedAt":"$old"},
{"id":"t3","title":"three","targetHost":"local-fake","targetId":"local","targetEnv":"","dispatchId":"disp-2","status":"completed","launchedAt":"$old"},
{"id":"t4","title":"four","targetHost":"local-fake","targetId":"local","targetEnv":"","dispatchId":"disp-3","worktreeName":"mh-batch-t4-def456","status":"completed","launchedAt":"$old"}
]}
EOF

    run_tool multi_host cleanup
    assert_exit "cleanup handoff/batch preview exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff batch preview tracked" "tracked" "5"
    assert_json_eq "handoff batch preview would clean" "counts.wouldClean" "2"
    assert_json_eq "handoff batch preview kept" "counts.kept" "3"
    assert_contains "handoff unacked kept" "$RUN_OUT" "owner_status_needs_attention"
    assert_contains "batch missing worktree name kept" "$RUN_OUT" "worktree_untracked"
    assert_contains "batch unsettled worker kept" "$RUN_OUT" "worker_not_settled"
    assert_not_contains "batch preview no worker release" "$(cat "$TEST_TMP/fix/calls.log")" "worker-release"
    assert_not_contains "preview no terminal close command" "$(cat "$TEST_TMP/fix/calls.log")" "terminal close --environment mock-remote --terminal term-h1"

    run_tool multi_host cleanup --execute
    assert_exit "cleanup handoff/batch execute exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff batch execute cleaned" "counts.cleaned" "2"
    assert_json_eq "handoff record cleanup status" "cleanup.status" "cleaned" "$MH_STATE/handoff/records/demo.json"
    assert_not_contains "unacked handoff untouched" "$(cat "$MH_STATE/handoff/records/demo-wait.json")" '"cleanup"'
    assert_json_eq "batch cleaned task" "tasks[0].cleanup.status" "cleaned" "$MH_STATE/batch/run123.json"
    assert_json_missing "batch untracked task untouched" "tasks[1].cleanup" "$MH_STATE/batch/run123.json"
    assert_json_missing "batch busy task untouched" "tasks[2].cleanup" "$MH_STATE/batch/run123.json"
    _calls=$(cat "$TEST_TMP/fix/calls.log")
    assert_contains "handoff terminal close without tab" "$_calls" "terminal close --environment mock-remote --terminal term-h1 --json"
    assert_not_contains "handoff sibling tab not closed wholesale" "$_calls" "term-h1 --tab"
    assert_contains "batch worker release called" "$_calls" "orchestration worker-release --dispatch disp-1 --json"
    assert_contains "remote worktree rm called" "$_calls" "worktree rm --environment mock-remote --worktree path:"
}

test_mh_cleanup_auto_after_execute() {
    mh_env
    mkdir -p "$TEST_TMP/fix"
    mh_write_cleanup_mock "$MH_MOCK"
    mh_init_repo
    mh_git_dir "$TEST_TMP/wt-auto"
    local rec="$MH_STATE/dispatch/records/auto.json"
    mh_write_dispatch_record "$rec" auto "$TEST_TMP/wt-auto" done false '2026-01-01T00:00:00Z' mh-auto
    printf '[\n%s\n]\n' "$(mh_cleanup_wt_json auto "$TEST_TMP/wt-auto" mh-auto 1700000000000 false feature/auto)" > "$TEST_TMP/fix/worktrees.json"
    printf '[]\n' > "$TEST_TMP/fix/terminals.json"
    printf '[]\n' > "$TEST_TMP/fix/agents.json"
    cat > "$TEST_TMP/tasks-big.json" <<'EOF'
{"tasks":[{"id":"big","command":"echo huge","estimateMiB":30000}]}
EOF
    mh_write_probe "$MH_PROBE"

    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --tasks-file "$TEST_TMP/tasks-big.json" --probe-file "$MH_PROBE" --execute --wait-sec 0 --poll-ms 500
    assert_exit "dispatch no eligible execute exit" 5 "$RUN_EXIT"
    assert_json_eq "dispatch execute not dry run" "dryRun" "false"
    assert_json_eq "auto cleanup ok" "autoCleanup.ok" "true"
    assert_json_eq "auto cleanup cleaned count" "autoCleanup.counts.cleaned" "1"
    assert_json_eq "auto cleanup record flag" "cleanup.auto" "true" "$rec"
    assert_contains "auto cleanup did remove" "$(cat "$TEST_TMP/fix/calls.log")" "worktree rm --worktree path:"

    # --no-auto-cleanup suppresses the post-command sweep.
    mh_write_dispatch_record "$rec" auto "$TEST_TMP/wt-auto" done false '2026-01-01T00:00:00Z' mh-auto
    run_tool multi_host dispatch --repo "$MH_REPO" --project git:mock.example/demo/repo --tasks-file "$TEST_TMP/tasks-big.json" --probe-file "$MH_PROBE" --execute --wait-sec 0 --poll-ms 500 --no-auto-cleanup
    assert_exit "dispatch no auto cleanup exit" 5 "$RUN_EXIT"
    assert_not_contains "auto cleanup block omitted" "$RUN_OUT" "autoCleanup"
    assert_not_contains "record untouched with no auto cleanup" "$(cat "$rec")" '"cleanup"'
}

test_mh_coordinate_routing_local_first() {
    mh_env
    mh_init_repo
    cat > "$TEST_TMP/coord-probe.json" <<'EOF'
{"hosts":[
  {"name":"local","kind":"local","id":"local","platform":"win32","availableMiB":10000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-local","displayName":"demo-repo","path":"C:/mock/local/repo"}]},
  {"name":"host-remote","kind":"environment","id":"env-remote","platform":"win32","availableMiB":14000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-remote","displayName":"demo-repo","path":"C:/mock/remote/repo"}]}
]}
EOF
    cat > "$TEST_TMP/coord-probe-low.json" <<'EOF'
{"hosts":[
  {"name":"local","kind":"local","id":"local","platform":"win32","availableMiB":3000,"totalMiB":32768,"usedPercent":90,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-local","displayName":"demo-repo","path":"C:/mock/local/repo"}]},
  {"name":"host-remote","kind":"environment","id":"env-remote","platform":"win32","availableMiB":14000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-remote","displayName":"demo-repo","path":"C:/mock/remote/repo"}]}
]}
EOF

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '运行 cargo test --locked' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "coordinate command local exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate command kind" "kind" "command"
    assert_json_eq "coordinate command action" "action" "dispatch"
    assert_json_eq "coordinate command local host" "host" "local"
    assert_json_eq "coordinate command local reason" "reasonCode" "local_preferred"
    assert_json_eq "coordinate command normalized" "plan.tasks[0].command" "cargo test --locked -j 6"
    assert_json_len "coordinate resources count" "resources" "2"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '运行 cargo test --locked' --probe-file "$TEST_TMP/coord-probe-low.json"
    assert_exit "coordinate command remote exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate command remote host" "host" "host-remote"
    assert_json_eq "coordinate command remote reason" "reasonCode" "best_available_host"
    assert_json_eq "coordinate command remote mode" "plan.tasks[0].mode" "remote"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '运行 cargo test --locked' --probe-file "$TEST_TMP/coord-probe.json" --remote
    assert_exit "coordinate explicit remote exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate explicit remote host" "host" "host-remote"
    assert_json_eq "coordinate explicit remote reason" "reasonCode" "explicit_remote"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '运行 cargo test --locked' --probe-file "$TEST_TMP/coord-probe-low.json" --local
    assert_exit "coordinate explicit local blocked exit" 5 "$RUN_EXIT"
    assert_json_eq "coordinate explicit local blocked action" "action" "blocked"
    assert_json_eq "coordinate explicit local blocked reason" "reasonCode" "no_eligible_host"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'cargo check --locked' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "coordinate direct command exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate direct command kind" "kind" "command"
    assert_json_eq "coordinate direct command action" "action" "dispatch"
    assert_json_eq "coordinate direct command normalized" "plan.tasks[0].command" "cargo check --locked -j 6"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'cd /tmp/multi-shop-batch && cargo check --locked' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "coordinate batch path command exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate batch path command kind" "kind" "command"
    assert_json_eq "coordinate batch path command action" "action" "dispatch"
    assert_json_eq "coordinate batch path command host" "host" "local"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '帮我修复登录 bug' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "coordinate reasoning local exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate reasoning kind" "kind" "reasoning"
    assert_json_eq "coordinate reasoning local action" "action" "local"
    assert_json_eq "coordinate reasoning local reason" "reasonCode" "local_preferred"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '帮我修复登录 bug' --probe-file "$TEST_TMP/coord-probe-low.json"
    assert_exit "coordinate reasoning handoff exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate reasoning handoff action" "action" "handoff"
    assert_json_eq "coordinate reasoning handoff host" "host" "host-remote"
    assert_json_eq "coordinate reasoning handoff reason" "reasonCode" "best_available_host"
    assert_json_eq "coordinate reasoning requires brief" "requiresBriefFile" "true"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '帮我修复登录 bug' --probe-file "$TEST_TMP/coord-probe-low.json" --local
    assert_exit "coordinate reasoning local blocked exit" 5 "$RUN_EXIT"
    assert_json_eq "coordinate reasoning local blocked reason" "reasonCode" "local_unavailable"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '请部署到生产' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "coordinate confirm exit" 10 "$RUN_EXIT"
    assert_json_eq "coordinate confirm kind" "kind" "confirm"
    assert_json_eq "coordinate confirm action" "action" "confirm"
    assert_json_eq "coordinate confirm reason" "reasonCode" "confirmation_required"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '请批量处理多个任务' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "coordinate batch plan exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate batch kind" "kind" "batch"
    assert_json_eq "coordinate batch action" "action" "batch"
    assert_json_eq "coordinate batch reason" "reasonCode" "tasks_file_required"

    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '你好，随便聊聊' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "coordinate unknown exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate unknown kind" "kind" "local"
    assert_json_eq "coordinate unknown action" "action" "local"
    assert_json_eq "coordinate unknown reason" "reasonCode" "needs_classification"
}

test_mh_local_execute_delegation_guard() {
    mh_env
    mh_init_repo
    cat > "$TEST_TMP/coord-probe.json" <<'EOF'
{"hosts":[
  {"name":"local","kind":"local","id":"local","platform":"win32","availableMiB":10000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-local","displayName":"demo-repo","path":"C:/mock/local/repo"}]},
  {"name":"host-remote","kind":"environment","id":"env-remote","platform":"win32","availableMiB":14000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-remote","displayName":"demo-repo","path":"C:/mock/remote/repo"}]}
]}
EOF
    cat > "$TEST_TMP/coord-probe-low.json" <<'EOF'
{"hosts":[
  {"name":"local","kind":"local","id":"local","platform":"win32","availableMiB":3000,"totalMiB":32768,"usedPercent":90,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-local","displayName":"demo-repo","path":"C:/mock/local/repo"}]},
  {"name":"host-remote","kind":"environment","id":"env-remote","platform":"win32","availableMiB":14000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-remote","displayName":"demo-repo","path":"C:/mock/remote/repo"}]}
]}
EOF
    export YANG_MH_SESSION_ID='sess-coordinate-local'
    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --kind command --command 'echo coordinate-local-ok' --probe-file "$TEST_TMP/coord-probe.json" --execute --no-auto-cleanup
    assert_exit "coordinate local execute exit" 0 "$RUN_EXIT"
    assert_json_eq "coordinate local execute action" "action" "dispatch"
    assert_json_eq "coordinate local execute host" "host" "local"
    assert_json_eq "coordinate local execute status" "result.results[0].status" "done"
    assert_json_eq "coordinate local execute mode" "result.results[0].mode" "local"
    assert_json_eq "coordinate local execute exit code" "result.results[0].exitCode" "0"
    assert_json_eq "coordinate local execute cleanup reason" "result.results[0].cleanup.reason" "local_mode"
    assert_json_eq "coordinate local execute origin session" "result.results[0].origin.originSessionId" "sess-coordinate-local"
    local _rec
    _rec=$(ls "$MH_STATE"/dispatch/records/*.json 2>/dev/null | head -1)
    assert_file "local dispatch record emitted" "$_rec"
    assert_json_eq "local dispatch record mode" "mode" "local" "$_rec"
    assert_json_eq "local dispatch record origin session" "originSessionId" "sess-coordinate-local" "$_rec"

    # Delegated worktree: no remote dispatch, handoff, or batch; local-only reasoning stays local.
    printf '{"version":1,"delegated":true,"originHost":"HOST-A","originHostId":"machine:host-a","originSessionId":"sess-a","lineageId":"lin-abc","taskSlug":"t1"}\n' > "$MH_REPO/.git/mh-delegation.json"
    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --request '帮我修复登录 bug' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "delegated reasoning exit" 0 "$RUN_EXIT"
    assert_json_eq "delegated reasoning action" "action" "local"
    assert_json_eq "delegated reasoning reason" "reasonCode" "delegated_local_only"
    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'echo hi' --probe-file "$TEST_TMP/coord-probe.json"
    assert_exit "delegated command local plan exit" 0 "$RUN_EXIT"
    assert_json_eq "delegated command host" "host" "local"
    assert_json_eq "delegated command action" "action" "dispatch"
    assert_json_eq "delegated command reason" "reasonCode" "delegated_local_only"
    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'echo hi' --probe-file "$TEST_TMP/coord-probe-low.json"
    assert_exit "delegated command low blocked exit" 5 "$RUN_EXIT"
    assert_json_eq "delegated command low action" "action" "blocked"
    assert_json_eq "delegated command low reason" "reasonCode" "delegated_local_only"
    assert_contains "delegated command low reason in reasons" "$RUN_OUT" "delegated_local_only"
    run_tool multi_host coordinate --repo "$MH_REPO" --project git:mock.example/demo/repo --command 'echo hi' --probe-file "$TEST_TMP/coord-probe.json" --remote
    assert_exit "delegated coordinate remote rejected" 2 "$RUN_EXIT"
    assert_contains "delegated coordinate remote message" "$RUN_OUT" "delegated_loop_blocked"

    run_tool multi_host dispatch --repo "$MH_REPO" --command 'echo hi' --probe-file "$TEST_TMP/coord-probe.json" --remote
    assert_exit "delegated dispatch remote rejected" 2 "$RUN_EXIT"
    assert_contains "delegated dispatch remote message" "$RUN_OUT" "delegated_loop_blocked"
    run_tool multi_host handoff --repo "$MH_REPO" --target mock-remote --project git:mock.example/demo/repo --slug delegated-plan --plan
    assert_exit "delegated handoff rejected" 2 "$RUN_EXIT"
    assert_contains "delegated handoff message" "$RUN_OUT" "delegated_loop_blocked"

    cat > "$TEST_TMP/delegated-batch.json" <<'EOF'
{"tasks":[{"id":"t1","title":"One","spec":"do work","target":"mock-remote","project":"git:mock.example/demo/repo"}]}
EOF
    run_tool multi_host batch --tasks-file "$TEST_TMP/delegated-batch.json" --repo "$MH_REPO" --plan
    assert_exit "delegated batch rejected" 2 "$RUN_EXIT"
    assert_contains "delegated batch message" "$RUN_OUT" "delegated_loop_blocked"
    unset YANG_MH_SESSION_ID
}

test_mh_handoff_auto_target_plan() {
    mh_env
    mh_init_repo
    run_tool multi_host handoff --repo "$MH_REPO" --target auto --project git:mock.example/demo/repo --slug auto-demo --plan
    assert_exit "handoff auto plan exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff auto plan target" "target" "mock-remote"
    assert_json_eq "handoff auto plan reuse policy" "reusePolicy" "true"
    assert_json_eq "handoff auto plan would reuse" "wouldReuseWindow" "false"
    assert_contains "handoff auto plan origin host" "$RUN_OUT" "originHost"
    assert_contains "handoff auto plan origin session" "$RUN_OUT" "originSessionId"
    assert_contains "handoff auto plan lineage" "$RUN_OUT" "lineageId"

    run_tool multi_host handoff --repo "$MH_REPO" --target auto --project git:mock.example/demo/repo --slug auto-demo2 --plan --no-reuse-idle
    assert_exit "handoff auto no reuse plan exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff auto no reuse policy" "reusePolicy" "false"
}

test_mh_handoff_reuse_window_detection() {
    mh_env
    mh_init_repo
    mh_write_cleanup_mock "$MH_MOCK"
    mkdir -p "$TEST_TMP/fix" "$MH_STATE/handoff/records"
    cat > "$TEST_TMP/fix/worktrees.json" <<'EOF'
[{"id":"repo::C:/mock/remote/wt","path":"C:/mock/remote/wt","displayName":"wt-reuse","branch":"refs/heads/feature/handoff-prev","isMainWorktree":false,"isPinned":false,"isArchived":false,"workspaceStatus":"clean"}]
EOF
    cat > "$TEST_TMP/fix/terminals.json" <<'EOF'
[{"handle":"term-reuse-1","verdict":"live","orphaned":false,"writable":true,"connected":true,"tabId":"tab1","leafId":"leaf1","worktreeId":"repo::C:/mock/remote/wt","worktreePath":"C:/mock/remote/wt","title":"mock remote claude"}]
EOF
    cat > "$TEST_TMP/fix/agents.json" <<'EOF'
[{"orcaSessionId":"sess-reuse-1","kind":"terminal","agent":"claude","state":"done","mainAgentState":"done","paneKey":"tab1:leaf1","worktreeId":"repo::C:/mock/remote/wt","workspace":"C:/mock/remote/wt"}]
EOF
    cat > "$MH_STATE/handoff/records/rec1.json" <<'EOF'
{"version":1,"slug":"prev-task","status":"acked","targetHost":"mock-remote","targetId":"env-mock-1","targetEnv":"mock-remote","projectId":"git:mock.example/demo/repo","repoPath":"C:/mock/local/repo","branch":"handoff/prev-task","commit":"abc123","worktreeName":"wt-reuse","worktreePath":"C:/mock/remote/wt","remoteBranch":"prefix/handoff/prev-task","termHandle":"term-reuse-1","messageId":"msg-prev","ack":"ACK prev","ackedAt":"2026-12-28T10:00:00Z","createdAt":"2026-12-28T09:00:00Z","updatedAt":"2026-12-28T10:00:00Z","reuseCount":1}
EOF

    run_tool multi_host handoff --repo "$MH_REPO" --target mock-remote --project git:mock.example/demo/repo --slug reuse-demo --plan
    assert_exit "handoff reuse plan exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff reuse detected" "wouldReuseWindow" "true"
    assert_json_eq "handoff reuse skips new agent" "wouldLaunchAgent" "false"
    assert_json_eq "handoff reuse skips new worktree" "wouldCreateWorktree" "false"
    assert_json_eq "handoff reuse handle" "reuseWindow.termHandle" "term-reuse-1"
    assert_json_eq "handoff reuse count" "reuseWindow.reuseCount" "1"

    run_tool multi_host handoff --repo "$MH_REPO" --target mock-remote --project git:mock.example/demo/repo --slug reuse-demo2 --plan --no-reuse-idle
    assert_exit "handoff no-reuse plan exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff no-reuse policy" "reusePolicy" "false"
    assert_json_eq "handoff no-reuse ignored window" "wouldReuseWindow" "false"
    assert_json_eq "handoff no-reuse launches agent" "wouldLaunchAgent" "true"

    # A dirty remote worktree must never be reused even when the agent is idle.
    : > "$TEST_TMP/fix/remote-dirty"
    run_tool multi_host handoff --repo "$MH_REPO" --target mock-remote --project git:mock.example/demo/repo --slug reuse-demo3 --plan
    assert_exit "handoff dirty-wt plan exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff dirty wt not reused" "wouldReuseWindow" "false"
    assert_json_eq "handoff dirty wt launches agent" "wouldLaunchAgent" "true"

    # Another live terminal on the same worktree also blocks reuse.
    rm -f "$TEST_TMP/fix/remote-dirty"
    cat > "$TEST_TMP/fix/terminals.json" <<'EOF'
[{"handle":"term-reuse-1","verdict":"live","orphaned":false,"writable":true,"connected":true,"tabId":"tab1","leafId":"leaf1","worktreeId":"repo::C:/mock/remote/wt","worktreePath":"C:/mock/remote/wt"},{"handle":"term-other","verdict":"live","orphaned":false,"writable":true,"connected":true,"tabId":"tab2","leafId":"leaf2","worktreeId":"repo::C:/mock/remote/wt","worktreePath":"C:/mock/remote/wt"}]
EOF
    run_tool multi_host handoff --repo "$MH_REPO" --target mock-remote --project git:mock.example/demo/repo --slug reuse-demo4 --plan
    assert_exit "handoff other-terminal plan exit" 0 "$RUN_EXIT"
    assert_json_eq "handoff other live terminal not reused" "wouldReuseWindow" "false"
}

test_mh_batch_target_auto() {
    mh_env
    mh_init_repo
    cat > "$TEST_TMP/batch-auto-probe.json" <<'EOF'
{"hosts":[
  {"name":"local","kind":"local","id":"local","platform":"win32","availableMiB":10000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-local","displayName":"demo-repo","path":"C:/mock/local/repo"}]},
  {"name":"host-remote","kind":"environment","id":"env-remote","platform":"win32","availableMiB":14000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-remote","displayName":"demo-repo","path":"C:/mock/remote/repo"}]}
]}
EOF
    cat > "$TEST_TMP/batch-auto-no-local.json" <<'EOF'
{"hosts":[
  {"name":"local","kind":"local","id":"local","platform":"win32","availableMiB":10000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[]},
  {"name":"host-remote","kind":"environment","id":"env-remote","platform":"win32","availableMiB":14000,"totalMiB":32768,"usedPercent":50,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-remote","displayName":"demo-repo","path":"C:/mock/remote/repo"}]}
]}
EOF
    cat > "$TEST_TMP/batch-auto-low.json" <<'EOF'
{"hosts":[
  {"name":"local","kind":"local","id":"local","platform":"win32","availableMiB":3000,"totalMiB":32768,"usedPercent":90,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-local","displayName":"demo-repo","path":"C:/mock/local/repo"}]},
  {"name":"host-remote","kind":"environment","id":"env-remote","platform":"win32","availableMiB":3000,"totalMiB":32768,"usedPercent":90,"cpuPercent":5,"processCount":100,"diskFreeMiB":60000,"projects":[{"projectId":"git:mock.example/demo/repo","repoId":"repo-remote","displayName":"demo-repo","path":"C:/mock/remote/repo"}]}
]}
EOF
    cat > "$TEST_TMP/batch-auto-tasks.json" <<'EOF'
{"tasks":[{"id":"t1","title":"Auto task","spec":"do work","target":"auto","project":"git:mock.example/demo/repo","files":["src/a.txt"]},{"id":"t2","title":"Explicit task","spec":"do more","target":"host-remote","project":"git:mock.example/demo/repo","files":["src/b.txt"]}]}
EOF
    run_tool multi_host batch --tasks-file "$TEST_TMP/batch-auto-tasks.json" --repo "$MH_REPO" --probe-file "$TEST_TMP/batch-auto-probe.json" --plan
    assert_exit "batch auto local plan exit" 0 "$RUN_EXIT"
    assert_json_eq "batch auto local targetHost" "tasks[0].targetHost" "local"
    assert_json_eq "batch auto local selectionReason" "tasks[0].selectionReason" "local"
    assert_json_eq "batch auto requested target preserved" "tasks[0].target" "auto"
    assert_json_eq "batch explicit target preserved" "tasks[1].target" "host-remote"

    cat > "$TEST_TMP/batch-auto-only.json" <<'EOF'
{"tasks":[{"id":"t1","title":"Auto task","spec":"do work","target":"auto","project":"git:mock.example/demo/repo","files":["src/a.txt"]}]}
EOF
    run_tool multi_host batch --tasks-file "$TEST_TMP/batch-auto-only.json" --repo "$MH_REPO" --probe-file "$TEST_TMP/batch-auto-no-local.json" --plan
    assert_exit "batch auto remote fallback plan exit" 0 "$RUN_EXIT"
    assert_json_eq "batch auto remote fallback targetHost" "tasks[0].targetHost" "host-remote"
    assert_json_eq "batch auto remote fallback selectionReason" "tasks[0].selectionReason" "environment"

    run_tool multi_host batch --tasks-file "$TEST_TMP/batch-auto-only.json" --repo "$MH_REPO" --probe-file "$TEST_TMP/batch-auto-low.json" --plan
    assert_exit "batch auto no eligible exit" 5 "$RUN_EXIT"
    assert_contains "batch auto no eligible message" "$RUN_OUT" "no eligible host for target auto"

    # CLI --target auto fills blank per-task target for planning.
    cat > "$TEST_TMP/batch-auto-blank.json" <<'EOF'
{"tasks":[{"id":"t1","title":"Auto task","spec":"do work","project":"git:mock.example/demo/repo","files":["src/a.txt"]}]}
EOF
    run_tool multi_host batch --tasks-file "$TEST_TMP/batch-auto-blank.json" --target auto --project git:mock.example/demo/repo --repo "$MH_REPO" --probe-file "$TEST_TMP/batch-auto-probe.json" --plan
    assert_exit "batch auto cli target exit" 0 "$RUN_EXIT"
    assert_json_eq "batch auto cli targetHost" "tasks[0].targetHost" "local"
}

test_mh_hook_events_and_hooks_json() {
    mh_env
    local _hook_dir="$YANG_TEST_REPO/skills/yang-multi-host-collab/scripts"
    local _session="$TEST_TMP/hook-session.json"
    local _prompt="$TEST_TMP/hook-prompt.json"
    local _deny="$TEST_TMP/hook-pre-deny.json"
    local _envfile="$TEST_TMP/hook-env.sh"
    rm -f "$_envfile"

    cat > "$_session" <<'EOF'
{"hook_event_name":"SessionStart","source":"startup","session_id":"sess-test-123","cwd":"C:/demo"}
EOF
    export CLAUDE_ENV_FILE="$(_win_path "$_envfile")"
    RUN_STDIN_FILE="$_session"
    run_tool multi_host_hook
    unset CLAUDE_ENV_FILE
    assert_exit "session hook exit" 0 "$RUN_EXIT"
    assert_contains "session identity env export" "$(cat "$_envfile" 2>/dev/null)" "export YANG_MH_SESSION_ID='sess-test-123'"
    assert_json_eq "session hook event" "hookSpecificOutput.hookEventName" "SessionStart"
    local _ctx
    _ctx=$(json_get "hookSpecificOutput.additionalContext")
    assert_contains "session policy local" "$_ctx" "本机"
    assert_contains "session policy reuse" "$_ctx" "复用"
    assert_contains "session policy master" "$_ctx" "master"
    assert_contains "session policy confirm" "$_ctx" "确认"
    assert_contains "session policy script path" "$_ctx" "multi_host.ps1"
    assert_contains "session policy skill path" "$_ctx" "SKILL.md"
    assert_contains "session policy session identity" "$_ctx" "sess-test-123"
    assert_contains "session policy delegated rule" "$_ctx" "委派"

    cat > "$_prompt" <<'EOF'
{"hook_event_name":"UserPromptSubmit","prompt":"UNIQUE_PROMPT_SHOULD_NOT_BE_ECHOED","cwd":"C:/demo"}
EOF
    RUN_STDIN_FILE="$_prompt"
    run_tool multi_host_hook
    assert_exit "prompt hook exit" 0 "$RUN_EXIT"
    assert_json_eq "prompt hook event" "hookSpecificOutput.hookEventName" "UserPromptSubmit"
    local _reminder
    _reminder=$(json_get "hookSpecificOutput.additionalContext")
    assert_contains "prompt reminder coordination" "$_reminder" "多机协同"
    assert_contains "prompt reminder gates" "$_reminder" "确认闸门"
    assert_not_contains "prompt content not echoed" "$_reminder" "UNIQUE_PROMPT_SHOULD_NOT_BE_ECHOED"

    cat > "$_deny" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"cargo test --locked"},"cwd":"D:/demo/repo"}
EOF
    RUN_STDIN_FILE="$_deny"
    run_tool multi_host_hook
    assert_exit "pre hook deny exit" 0 "$RUN_EXIT"
    assert_json_eq "pre hook deny event" "hookSpecificOutput.hookEventName" "PreToolUse"
    assert_json_eq "pre hook deny decision" "hookSpecificOutput.permissionDecision" "deny"
    local _reason
    _reason=$(json_get "hookSpecificOutput.permissionDecisionReason")
    assert_contains "deny reason coordinate" "$_reason" "coordinate"
    assert_contains "deny reason repo flag" "$_reason" "--repo"
    assert_contains "deny reason command flag" "$_reason" "--command"
    assert_contains "deny reason execute flag" "$_reason" "--execute"
    assert_contains "deny reason bypass" "$_reason" "YANG_MH_BYPASS=1"
    assert_contains "deny reason script path" "$_reason" "multi_host.ps1"

    local _allow_case _allow_file
    _allow_case=0
    for _allow in \
        '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:/demo/multi_host.ps1 coordinate --repo C:/demo --command cargo-test --execute"},"cwd":"C:/demo"}' \
        '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"cargo test --help"},"cwd":"C:/demo"}' \
        '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"echo hello"},"cwd":"C:/demo"}' \
        '{"hook_event_name":"PreToolUse","tool_name":"PowerShell","tool_input":{"command":"YANG_MH_BYPASS=1 cargo test --locked"},"cwd":"C:/demo"}' \
        '{"hook_event_name":"PreToolUse","tool_name":"PowerShell","tool_input":{"command":"cargo metadata --format-version 1"},"cwd":"C:/demo"}'
    do
        _allow_case=$((_allow_case + 1))
        _allow_file="$TEST_TMP/hook-allow-$_allow_case.json"
        printf '%s\n' "$_allow" > "$_allow_file"
        RUN_STDIN_FILE="$_allow_file"
        run_tool multi_host_hook
        assert_exit "pre hook allow $_allow_case exit" 0 "$RUN_EXIT"
        assert_eq "pre hook allow $_allow_case silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"
    done

    # Masked command-position detection: quoted / heredoc / ssh payloads and env-style bypass are allowed.
    cat > "$TEST_TMP/hook-allow-grep.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"grep -n \"cargo build\" deploy/Dockerfile | head -5"},"cwd":"C:/demo"}
EOF
    cat > "$TEST_TMP/hook-allow-ssh.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ssh -i ~/.ssh/k host 'docker buildx du'"},"cwd":"C:/demo"}
EOF
    cat > "$TEST_TMP/hook-allow-heredoc.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"python - <<'PY'\nprint('npm run build')\nPY"},"cwd":"C:/demo"}
EOF
    cat > "$TEST_TMP/hook-allow-export-bypass.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"export YANG_MH_BYPASS=1; cargo test --locked"},"cwd":"C:/demo"}
EOF
    cat > "$TEST_TMP/hook-allow-env-bypass.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"DATABASE_URL=postgres://postgres:postgres@127.0.0.1:55431/demo YANG_MH_BYPASS=1 cargo test --locked"},"cwd":"C:/demo"}
EOF
    cat > "$TEST_TMP/hook-allow-ps-env-bypass.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"PowerShell","tool_input":{"command":"$env:YANG_MH_BYPASS = '1'\ncargo test --locked"},"cwd":"C:/demo"}
EOF
    local _extra_allow _allow_idx=0
    for _extra_allow in "$TEST_TMP/hook-allow-grep.json" "$TEST_TMP/hook-allow-ssh.json" "$TEST_TMP/hook-allow-heredoc.json" "$TEST_TMP/hook-allow-export-bypass.json" "$TEST_TMP/hook-allow-env-bypass.json" "$TEST_TMP/hook-allow-ps-env-bypass.json"; do
        _allow_idx=$((_allow_idx + 1))
        RUN_STDIN_FILE="$_extra_allow"
        run_tool multi_host_hook
        assert_exit "pre hook masked allow $_allow_idx exit" 0 "$RUN_EXIT"
        assert_eq "pre hook masked allow $_allow_idx silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"
    done

    cat > "$TEST_TMP/hook-deny-batchpath.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"cd /tmp/multi-shop-batch && cargo check --locked"},"cwd":"C:/demo"}
EOF
    cat > "$TEST_TMP/hook-deny-bashc.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"bash -c \"cargo test --locked\""},"cwd":"C:/demo"}
EOF
    cat > "$TEST_TMP/hook-deny-envquoted.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"cd \"C:/repo dir\" && CARGO_TARGET_DIR=\"C:/tmp/t\" cargo check"},"cwd":"C:/demo"}
EOF
    cat > "$TEST_TMP/hook-deny-ps-zero-bypass.json" <<'EOF'
{"hook_event_name":"PreToolUse","tool_name":"PowerShell","tool_input":{"command":"$env:YANG_MH_BYPASS = '0'\ncargo test --locked"},"cwd":"C:/demo"}
EOF
    local _extra_deny _deny_idx=0
    for _extra_deny in "$TEST_TMP/hook-deny-batchpath.json" "$TEST_TMP/hook-deny-bashc.json" "$TEST_TMP/hook-deny-envquoted.json" "$TEST_TMP/hook-deny-ps-zero-bypass.json"; do
        _deny_idx=$((_deny_idx + 1))
        RUN_STDIN_FILE="$_extra_deny"
        run_tool multi_host_hook
        assert_exit "pre hook masked deny $_deny_idx exit" 0 "$RUN_EXIT"
        assert_json_eq "pre hook masked deny $_deny_idx event" "hookSpecificOutput.hookEventName" "PreToolUse"
        assert_json_eq "pre hook masked deny $_deny_idx decision" "hookSpecificOutput.permissionDecision" "deny"
    done

    printf '%s\n' '{not valid json' > "$TEST_TMP/hook-bad.json"
    RUN_STDIN_FILE="$TEST_TMP/hook-bad.json"
    run_tool multi_host_hook
    assert_exit "invalid json exit" 0 "$RUN_EXIT"
    assert_eq "invalid json silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"

    export YANG_MULTI_HOST_PASSIVE=off
    RUN_STDIN_FILE="$_session"
    run_tool multi_host_hook
    assert_exit "passive off session exit" 0 "$RUN_EXIT"
    assert_eq "passive off session silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"
    RUN_STDIN_FILE="$_deny"
    run_tool multi_host_hook
    assert_eq "passive off pre silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"
    RUN_STDIN_FILE="$_prompt"
    run_tool multi_host_hook
    assert_eq "passive off prompt silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"
    unset YANG_MULTI_HOST_PASSIVE

    # Dispatcher path and the non-Windows silent stubs.
    RUN_STDIN_FILE="$_session"
    run_tool_base_variant dispatcher "$_hook_dir/multi_host_hook"
    assert_exit "hook dispatcher exit" 0 "$RUN_EXIT"
    assert_json_eq "hook dispatcher event" "hookSpecificOutput.hookEventName" "SessionStart"

    RUN_STDIN_FILE="$_session"
    run_tool_base_variant mac "$_hook_dir/multi_host_hook"
    assert_exit "hook mac stub exit" 0 "$RUN_EXIT"
    assert_eq "hook mac stub silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"
    RUN_STDIN_FILE="$_session"
    run_tool_base_variant linux "$_hook_dir/multi_host_hook"
    assert_exit "hook linux stub exit" 0 "$RUN_EXIT"
    assert_eq "hook linux stub silent" "" "$(printf '%s' "$RUN_OUT" | tr -d '[:space:]')"

    local _hooks="$YANG_TEST_REPO/hooks/hooks.json"
    assert_json_len "hooks SessionStart handlers" "hooks.SessionStart" "1" "$_hooks"
    assert_json_eq "hooks SessionStart timeout" "hooks.SessionStart[0].hooks[0].timeout" "10" "$_hooks"
    assert_json_missing "hooks SessionStart no matcher" "hooks.SessionStart[0].matcher" "$_hooks"
    assert_json_eq "hooks SessionStart command path" "hooks.SessionStart[0].hooks[0].command" 'sh "${CLAUDE_PLUGIN_ROOT}/skills/yang-multi-host-collab/scripts/multi_host_hook.sh"' "$_hooks"
    assert_json_eq "hooks UserPromptSubmit timeout" "hooks.UserPromptSubmit[0].hooks[0].timeout" "10" "$_hooks"
    assert_json_missing "hooks UserPromptSubmit no matcher" "hooks.UserPromptSubmit[0].matcher" "$_hooks"
    assert_json_eq "hooks PreToolUse matcher" "hooks.PreToolUse[0].matcher" "Bash|PowerShell" "$_hooks"
    assert_json_eq "hooks PreToolUse command path" "hooks.PreToolUse[0].hooks[0].command" 'sh "${CLAUDE_PLUGIN_ROOT}/skills/yang-multi-host-collab/scripts/multi_host_hook.sh"' "$_hooks"
    assert_json_eq "hooks PostToolUse matcher preserved" "hooks.PostToolUse[0].matcher" "Bash|PowerShell" "$_hooks"
    assert_json_eq "hooks PostToolUse timeout preserved" "hooks.PostToolUse[0].hooks[0].timeout" "15" "$_hooks"
    assert_file "hook dispatcher exists" "$_hook_dir/multi_host_hook.sh"
    assert_file "hook ps1 exists" "$_hook_dir/multi_host_hook.ps1"
    assert_file "hook cmd exists" "$_hook_dir/multi_host_hook.cmd"
}

if [ "${CURRENT_VARIANT:-}" = "ps1" ] || [ "${CURRENT_VARIANT:-}" = "cmd" ]; then
    begin_suite multi_host
    run_test hook_events_and_hooks_json test_mh_hook_events_and_hooks_json
    run_test version_help_errors test_mh_version_help_and_errors
    run_test route_classifier test_mh_route_classifier
    run_test coordinate_routing test_mh_coordinate_routing_local_first
    run_test local_execute_delegation test_mh_local_execute_delegation_guard
    run_test handoff_auto_plan test_mh_handoff_auto_target_plan
    run_test handoff_reuse_window test_mh_handoff_reuse_window_detection
    run_test guard_policy test_mh_guard_policy
    run_test status_probe_fallback test_mh_status_probe_and_fallback
    run_test preflight_config_sensitive test_mh_preflight_config_and_sensitive_files
    run_test dispatch_plan_selection test_mh_dispatch_plan_selection_and_guards
    run_test handoff_plan_batch test_mh_handoff_plan_dirty_scan_and_batch
    run_test batch_plan_conflicts test_mh_batch_plan_conflicts_and_cycles
    run_test batch_target_auto test_mh_batch_target_auto
    run_test sessions_listing test_mh_sessions_listing
    run_test cleanup_preview_execute test_mh_cleanup_preview_and_execute
    run_test cleanup_gates test_mh_cleanup_gates
    run_test cleanup_handoff_batch test_mh_cleanup_handoff_and_batch
    run_test cleanup_auto test_mh_cleanup_auto_after_execute
    end_suite
else
    begin_suite multi_host
    run_test platform_stub test_mh_platform_stub
    end_suite
fi
