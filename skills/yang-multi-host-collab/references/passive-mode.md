# 被动模式、资源协调与会话身份

Claude Code 插件启用本技能时会通过 `hooks/hooks.json` 自动注入被动多机协同策略；其他工具没有插件 hook 时仍按手动触发使用。被动模式不新建 MCP、不启动常驻服务，也不在 hook 里调用 Orca/Argus（保持快速、只读、永远退出 0）。

## 1. 插件 hooks

| 事件 | 作用 | 行为边界 |
|---|---|---|
| `SessionStart` | 注入常驻多机协同策略（6 条）、脚本入口与技能路径、当前会话/主机标识 | 若 stdin 的 `session_id` 非空且设置了 `CLAUDE_ENV_FILE`，追加 `export YANG_MH_SESSION_ID='<id>'`；不读取/记录对话内容，不调用 Orca/Argus |
| `UserPromptSubmit` | 每轮追加一行提醒：先判断资源占用、本机优先、复用登记窗口、确认闸门不变 | 不回显/不保存用户 prompt，不调用外部命令 |
| `PreToolUse`（matcher `Bash|PowerShell`） | 拦截命令起始位置的重型本地构建/测试命令，返回 `permissionDecision=deny` 并给出 `coordinate` 替代命令 | 先屏蔽引号串、heredoc/here-string、注释与 `ssh` 远端载荷，再按命令位匹配；含 `multi_host`、`--version`/`--help` 或设置 `YANG_MH_BYPASS=1` 时放行；解析失败/非 Windows 时静默放行 |
| `PostToolUse`（仓库已有） | 部署完成通知提醒（`yang-change-notification`） | 与被动多机策略无关 |

- 入口脚本：`scripts/multi_host_hook.sh`（跨平台分发；Windows/Git Bash 调用 `multi_host_hook.ps1`），平台占位为 `multi_host_hook.{cmd,core.sh,mac.sh,linux.sh}`。非 Windows 直接退出 0；所有 hook 路径始终退出 0，异常不影响主会话。
- 关闭方式：`YANG_MULTI_HOST_PASSIVE=off`（也识别 `0` / `false`）关闭全部三个被动 hook。临时绕过单条重型命令拦截：命令前加 `YANG_MH_BYPASS=1`（bash 也识别 `export YANG_MH_BYPASS=1` 或与其他 env 赋值并列，cmd 用 `set YANG_MH_BYPASS=1 && ...`，PowerShell 用 `$env:YANG_MH_BYPASS=1; ...`）或直接把排障命令放进 `multi_host` 调用；不要用关闭策略来绕过 Git 确认闸门。
- PreToolUse 只把出现在命令起始位置（行首或 `;`/`&`/`|`/换行之后）的程序判为重型命令：引号内文本（如 `grep "cargo build"`）、heredoc 正文、注释与 `ssh`/`scp`/`sftp` 的远端载荷不算本地执行；`bash -c "..."`、`sh -c`、`pwsh -Command`、`powershell -Command`、`cmd /c` 的载荷按内部命令继续判定。匹配的“重型命令”包括常见 `cargo test/build/check/clippy/run/bench/install/doc`、包管理器 `run/test/build/install`、`tsc/vite/webpack/esbuild/jest/vitest/playwright/next/nuxt`、`go test/build/vet/run`、`dotnet build/test/run`、`mvn/gradle`、`pytest`、`docker build/compose build/up` 等。只匹配命令形态，不判断仓库是否有对应文件；被拒绝时改用：
  ```text
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" coordinate --repo "<cwd>" --command "<原命令>" --execute
  ```
- hook 只覆盖 Claude Code（插件安装后生效）；Codex / Gemini / Antigravity / 手工 shell 不会自动注入策略，需手动使用 `SKILL.md` 与脚本。

## 2. 被动协同的决策口径

SessionStart 注入的 6 条规则与 `SKILL.md` 一致：

1. 问答、只读查看、小范围轻量编辑留在本机当前会话；编译、测试、安装、重型脚本、批量任务或需要独立窗口的持续推理任务先做资源协调。
2. 资源池 = **本机 + 所有已配对 Windows 主机**；本机也是候选。本机通过门槛且有空闲槽位时优先本机（`prefer_local=true` 默认）；本机不符合再按资源选远端；没有主机合格时报告原因，不降门槛、不静默回本机硬跑。
3. 纯命令用 `coordinate`/`dispatch`（本机/远端由资源决定）；需要独立窗口的推理任务先 `coordinate`/`handoff` 复用本技能登记的空闲窗口，没有才新建；批量任务用 `batch`（`target=auto`）。
4. 现有 Git 护栏与确认闸门不变：push master、部署/发布、敏感文件缺失、受保护分支 force/reset/delete 必须停下等当前轮明确确认；不自动加 `--confirm`；清理只清本技能登记资源并保留分支；不自动复制本地秘密。
5. 用户明确说“交给另一台机器/远端窗口/我要关机”时直接 `handoff` 或 `coordinate --remote`，不受本机优先限制。
6. 每个会话有身份；处在委派任务中（工作树有委派标记或简报标明执行方）不得再把同一任务 dispatch/handoff 到其他主机，尤其不能回派来源主机。

## 3. `coordinate` 命令

`coordinate` 是给被动模式、hook 与手动入口共用的协调入口。默认 dry-run，只有显式 `--execute` 才产生写操作；输出一行 JSON。

```text
<script> coordinate (--request <文本> | --request-file <文件> | --command <命令>) --repo <路径>
  [--kind auto|command|reasoning|batch|confirm|local] [--local | --remote]
  [--project <名称>] [--slug <短名>] [--tasks-file <json>] [--brief-file <文件>]
  [--no-reuse-idle | --new-window] [--execute] [--wait-sec <秒>]
```

- `--repo` 必需且目录存在；`--request`、`--request-file`、`--command` 三选一。只传 `--command` 时默认按纯命令 `command` 路由（命令/路径里的 `batch`、`修复` 等关键词不会把它改判为批量或推理；只有 push master、部署/发布等确认闸门会升级为 `confirm`）；有 `--request` 时用规则分类（与 `route` 同优先级），未知但带 `--command` 时按 command，否则按 local；需要批量时显式传 `--kind batch --tasks-file`。
- `--kind`：`auto`（默认）按请求文本分类；可强制 `command` / `reasoning` / `batch` / `confirm` / `local`（别名 `pure-command`/`needs-reasoning`）。`--local` 与 `--remote` 互斥；`--local` 强制仅本机候选，`--remote` 跳过本机优先并按远端选机（handoff 也需 `--brief-file` 才能 `--execute`）。
- 主要输出字段：`ok`、`command=coordinate`、`dryRun`、`kind`、`action`、`host`、`reasonCode`、`reasons`、`resources`、`commandText`、`plan`（dry-run）或 `result`（`--execute`）；其余透传字段见具体能力参考。
- `action` 取值与去向：

| `action` | 场景 | 说明 |
|---|---|---|
| `dispatch` | 纯命令任务 | 走 `dispatch` 选择；默认按 `prefer_local` 在本机/远端候选中选；带 `--execute` 时本机符合则直接本地执行（`mode=local`），否则远端 |
| `handoff` | 需推理任务且本机不合格或 `--remote` / `--no-reuse-idle` | `--target auto` 选远端，优先可复用登记窗口；需 `--brief-file` 才能执行 |
| `local` | 需推理但本机合格（`prefer_local=true` 或未找到更优远端）/`--kind local` | `--execute` 返回 `{mode:"local",host:"local",executed:false,note:...}`：在当前会话本机执行，不创建远端窗口 |
| `batch` | 批量请求 | 需 `--tasks-file`；否则返回 `tasks_file_required`（退出 0）；`--execute` 缺 tasks-file 退出 2 |
| `confirm` | 部署/发布/push master 等确认类 | 退出码 10，`reasonCode=confirmation_required`；不自动执行，等用户当前轮确认 |
| `blocked` | 没有合格主机/预检阻塞/资源不足 | `reasonCode` 会区分 `no_eligible_remote_host`、`local_unavailable`、`no_eligible_host`、`delegated_local_only`、`preflight_blocked` 等；退出码 5 或 3 |
| `failed` | 执行失败/回执超时等 | 透传底层 `result` 与退出码（如 handoff ACK 超时 6） |

- `--wait-sec` 默认：`coordinate --execute` 的 command 分支未显式指定时使用 `passive_wait_sec`（默认 `0`，不阻塞等待资源）；手动 `dispatch --execute` 未指定仍按其原有等待默认（300 秒）。资源不够时输出原因并结束，由上层稍后重试或用户决定。
- `--kind reasoning`：`prefer_local=true`（默认）且本机合格时返回 `action=local`；本机不合格才选远端可复用窗口或新窗口。`--remote` 或显式关闭本机优先时按远端分数与窗口复用选机。本机资格使用 `window_estimate_mib`（默认 1024）作为内存估算并跳过重型槽位（窗口不占命令行重型槽）。
- 配置里可调 `prefer_local`、`reuse_idle_windows`、`window_estimate_mib`、`passive_wait_sec`；其余门槛与 `dispatch` 相同（见 [dispatch.md](dispatch.md)）。

## 4. 本机资源池与本地执行

- `status` 与 `dispatch` 的主机清单现在总是包含 `local` 条目（`kind=local`、`platform=win32`）；`Get-MhLocalHostEntry` 用本机 Argus（`YANG_ARGUS_EXE` / 默认 `argus.exe`）或回退诊断取资源。`orca host list` 失败时仍可返回本机条目并带 `inventoryWarnings=["orca_unavailable"]`，远端不可用不阻断本地执行。
- 选择顺序（`Select-MhDispatchHost`）：按主机条件过滤平台/项目/内存/磁盘/槽位，`prefer_local=true` 时只要本机符合条件就选本机；否则在符合条件主机中优先沿 `preferred` 使用匹配窗口（handoff），再按 `availableMiB - cpuPercent*0.5` 取最高；`--local`/`--remote` 强制限定候选集，二者同传退出 2。
- 纯命令在本机执行时（`Invoke-MhLocalDispatchExecution`）：
  - 不要求 Orca 可用、不要求干净工作树（在本机当前仓库目录直接跑，文件状态由用户自己负责；建议先提交或知悉）；
  - 调用 `Invoke-MhPreflight` 做本地预检（工具链、测试配置、`--require-file`）；成功后通过 `cmd.exe` 运行命令，仍采样进程峰值/主机空闲、超时终止、写日志/结果到 `$YANG_MULTI_HOST_HOME/jobs/`；
  - 记录 `mode=local`、`host=local`、`envName=""`、`worktreePath=<仓库路径>`，`cleanup` 扫描 `dispatch/records` 时跳过 `mode=local` 的记录（不会把用户仓库当远端 worktree 移除）；成功写校准，`cleanup.reason=local_mode`。
- `--local` 仅本机候选；`--remote` 仅远端候选（本机即使空闲也不选）。默认两者都参与，由 `prefer_local` 与资源门槛共同决定。显式 `--remote` 的手动请求绕过本机优先，但仍需通过远端预算门槛。

## 5. 登记窗口复用（handoff / coordinate reasoning）

- `reuse_idle_windows=true`（默认）：`handoff` 可用 `--target auto`（或显式目标）优先复用此前由本技能创建的**已登记 handoff 窗口**，避免每轮都新建远端窗口；`--no-reuse-idle` 或 `--new-window` 强制新建。
- `--target auto` 只选远端（`kind=environment`）且 `platform=win32`、项目匹配、`availableMiB >= reserve_mib + window_estimate_mib` 的主机，分数 `availableMiB - cpuPercent*0.5`；有可复用窗口的候选优先于没有的候选；无候选退出 5 `no eligible remote host for handoff`。
- 可复用条件（`Find-MhReusableHandoffWindow`，只扫描 `$YANG_MULTI_HOST_HOME/handoff/records/*.json`，**不碰用户自建窗口**）：
  - 记录 `status=acked`（仅成功的交接），`projectId`/`targetEnv`/`targetHost`/`targetId` 与当前目标匹配；未处于清理完成状态（`cleanup.status` 非 `cleaned`/`already_absent`，`cleanup.worktreeRemoved` 非真）。
  - 记录的 `worktreePath` 与 `termHandle` 非空；目标主机的 `terminal list` 中该 handle 存在且 `verdict=live`、`orphaned=false`、`connected` 非 false、`writable` 非 false；`worktree list` 中工作树存在、非 main、非 pinned、非 archived、`workspaceStatus=clean`；`git status --porcelain --untracked-files=all` 干净。
  - 该 worktreePath 上没有其他 live/未知终端；匹配的 agent（按 `terminalHandle`、`paneKey=<tabId>:<leafId>`、worktreeId/worktreePath 等）至少一个且全部 `state=done`（`mainAgentState` 为空或 `done`）；同一 worktree 无其他 `working`/`blocked`/`waiting`/未知状态的 agent。任一查询失败或字段缺失保守不视为可复用。
- 复用执行：仍先准备新的 `handoff/<slug>-<timestamp>` 非保护分支（WIP/敏感过滤不变），不新建 worktree 也不新启动 Claude；沿用旧 `worktreePath`/`termHandle`，把同一条记录改写为新任务（`reused=true`、`reuseCount+1`、`firstSlug`、`previousBranch`、`reusedAt`、新 `branch`/`remoteBranch`/`commit`/`origin*`），`remoteBranch` 以本次 checkout 后的分支为准；写入委派标记（覆盖为新 lineage/task）；预检通过后用 `orchestration send --on <env> --to <旧termHandle> --type handoff --body-file <brief>` 发送简报；简报的“复用步骤 0”要求远端先 `git fetch` 并切换到新分支（脏树/失败则 reply `BLOCKED` 不动工作树），之后按回执协议 ACK。等待 ACK 成功 `status=acked` 更新 `lastReuse*`；超时 `needs_attention` 退出 6，**不会**自动再新建一个窗口。`sent` 状态的旧窗口不会被 `cleanup` 清掉；每次复用刷新活动时间，空闲阈值重新计时。
- 清理侧：`cleanup` 仍只清 `acked` 记录，且 `sent`/`needs_attention` 永远保留；复用记录只有在后续 acked 且重新空闲超过阈值、全部闸门通过后才会被清。

## 6. 会话身份与委派防循环

**目标**：避免 A 主机把任务派给 B 主机后，B 主机的新会话又通过本技能把同一任务派回 A（或再派到 C），形成跨机 ping-pong/重复执行。

- **来源身份**：`Get-MhOriginIdentity` 记录 `originHost`（DNS/COMPUTERNAME）、`originHostId`、`originSessionId`（环境变量 `YANG_MH_SESSION_ID` → `CLAUDE_CODE_SESSION_ID` → `CLAUDE_SESSION_ID` 的第一个非空值；Claude Code 由 SessionStart hook 写入 `CLAUDE_ENV_FILE` 供后续命令继承）、`lineageId`（新 GUID）、`taskSlug`、`capturedAt`。
- **记录字段**：`dispatch` 的远端/本地结果与 `dispatch/records`、`handoff` 记录（含复用）、`batch` 任务与状态文件写入 `originHost`/`originHostId`/`originSessionId`/`lineageId`（具体字段以 `origin*` 形式出现）；`dispatch` 记录同时有 `mode=local|remote`。
- **委派标记**：`handoff`（新建或复用）和远端 `dispatch` 创建/复用 worktree 后，写入 `<worktree git-dir>/mh-delegation.json`（不在工作树文件内，不会污染 `git status`；字段 `delegated=true`、`originHost`、`originHostId`、`originSessionId`、`lineageId`、`taskSlug`、`createdAt`）。`batch` 在找到本次创建的 remote worker worktree 后尽力写同一标记；若宿主/字段无法定位，记录 `delegationMarkerError`，任务 spec 仍附加“不得再派发”身份边界说明。`batch`/`handoff` 的远端会话启动提示词也明确自己是 delegated executor，不得再 dispatch/handoff。
- **脚本护栏**（`Get-MhDelegatedContextForPaths` 检查 `--repo` 或当前 cwd 所在仓库的 `mh-delegation.json`，存在且 `delegated=true` 即视为委派上下文）：
  - `dispatch`：强制 `LocalOnly`；即使提供了 `--remote` 也直接退出 2 `delegated_loop_blocked`；没有本机合格资源时输出 `delegated_local_only` 阻塞，绝不回退远端。
  - `handoff`：直接退出 2 `delegated_loop_blocked`（`--plan` 也阻止）。
  - `batch`：直接退出 2 `delegated_loop_blocked`（计划也阻止）。
  - `coordinate`：委派上下文下 `--remote` 退出 2；`--kind reasoning` 返回 `action=local` / `reasonCode=delegated_local_only`（不再派窗口）；纯命令只走本机 `dispatch`；批量退出 2。
  - 状态目录/会话本身另有来源身份时，记录可追溯但不能替代上述本地标记。
- **边界**：标记基于每个 worktree 的 git dir 与脚本入口；用户手动复制仓库/脱离 worktree、绕过 `multi_host` 直接手工调用 Orca 时仍可能不受脚本约束，需靠注入策略与人工确认；不要把“委派上下文不能派发”理解成禁止在该机合法执行本地任务——本地任务仍可继续。
- **验证**：离线测试覆盖 `dispatch --remote`/`handoff`/`batch`/`coordinate` 的委派阻塞，以及 SessionStart `CLAUDE_ENV_FILE` 会话身份写入（`tests/suites/multi_host.sh` 的 `local_execute_delegation`、`coordinate_routing`、`hook_events_and_hooks_json`）；真实跨机 ping-pong 场景尚未真机演练，按上述标记与策略执行即可。

## 7. 批量 `target=auto`

- 批量执行与 plan 阶段都支持任务 `target=auto`（或全局 `--target auto` 填入空白任务）；`Resolve-MhBatchAutoTarget` 用同一 `Select-MhDispatchHost` 选主机，但候选里的本机仅当 `orca project setups` 在本机存在匹配项目时才保留，否则只选远端；`--kind auto` / `--project` 用于解析项目。每任务结果写 `targetHost`、`targetId`、`targetEnv`、`selectionReason`（`local` / `environment`）、`projectId`。
- 委派上下文中的 `batch` 整体被拒绝（退出 2 `delegated_loop_blocked`），无论显式还是 auto；批量 worker 的 spec 附加身份边界说明，避免 worker 自己再调用本技能横向派发。
- 批量 worker 仍受本机 Orca Run 托管，关机场景仍只能用 `handoff`（见 [batch.md](batch.md)）。

## 8. 验证状态

- 已由 `tests/suites/multi_host.sh` 的离线 mock 用例覆盖：hook 注入/拦截/放行/会话身份；`coordinate` 本机优先与远端回退/确认闸门/推理路径；本地执行与记录 `mode=local`；委派上下文下 `coordinate`/`dispatch`/`handoff`/`batch` 阻塞；`handoff --target auto --plan` 及复用窗口检测；batch `target=auto` 本机/远端选择与无合格主机退出 5；以及既有清理/护栏测试。
- 未在真实双机环境中自动执行新的 handoff 登记窗口复用回执，也未实测重启后的 Claude Code 插件 hooks；不要把这些离线结果当成真机端到端通过的声明。
