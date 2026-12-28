# 跨机 Handoff 与回执

## 命令摘要

```powershell
# 预览（只读扫描）：计划分支、脏文件、敏感阻塞
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" handoff `
  --target "<配对远端环境名>" --project "<项目名或 projectId>" --repo "<本地仓库>" `
  --slug demo --brief-file "<本地简报.md>" --plan

# 实际交接（有本地改动时会做 WIP commit 并 push 非保护分支）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" handoff `
  --target "<配对远端环境名>" --project "<项目名或 projectId>" --repo "<本地仓库>" `
  --slug demo --brief-file "<本地简报.md>" --require-config
```

选项：`--target` 为 `orca host list` 中的远端环境名/id，或 `auto`（按项目/Argus 可用内存/窗口复用自动选远端；本地 host 会被拒绝）；`--project` 可以是项目名、displayName 或 projectId，省略时按本地仓库 remote URL / 目录名尝试匹配；`--brief-file` 必须存在且非空（非 plan 模式必需）；`--branch` 可指定本地源分支；`--slug` 用于分支、worktree 与记录名；`--subject`；`--ready-timeout-sec`（默认 90）、`--ack-timeout-sec`（默认 120）；`--require-config` / `--require-file`；`--model` / `--effort` 传给 `orca agent launch`；`--local-handle` 指定本地 Orca 终端 handle（默认取 `$env:ORCA_TERMINAL_HANDLE`）；`--no-reuse-idle` / `--new-window` 禁用登记窗口复用、强制新建；`--batch-file` 批量模式；`--plan` 只读。

## 单任务流程（脚本实际顺序）

1. **准备分支**（`New-MhHandoffBranch`）：默认 `handoff/<slug>-<yyyyMMdd-HHmmss>`；`--branch` 可指定自定义分支，但受保护分支（`master` 等）被拒绝。分支已存在（本地或远端 `origin`）时失败，避免覆盖。
   - 先扫工作树：`git status --porcelain -z --untracked-files=all`。文件名命中 `.env`（除 `.example`/`.sample`/`.template`）、`*.pem/key/p12/pfx/jks/keystore/ppk`、`id_rsa/id_dsa/id_ecdsa/id_ed25519/credentials.json/.netrc/.npmrc/.pypirc`、`.ssh/`、`.aws/credentials`，或文件 > 5 MiB，或文本命中私钥块/AKIA/gh*_/sk-*/敏感赋值（≥12 字符且非占位）→ 返回退出码 3，`blocked[]` 列出路径与原因，**不创建分支、不 push**。
   - 无敏感阻塞但有未提交改动时，使用临时 `GIT_INDEX_FILE` 执行 `read-tree <parent>` → `add -A` → `write-tree` → `commit-tree -F <msgfile>` 创建 `chore(handoff): WIP snapshot <slug>` 提交，再把新分支指向该提交；不改变当前分支、工作树或真实 index。没有未提交改动时分支指向当前 HEAD。
   - 非保护分支自动 `git push origin refs/heads/<branch>:refs/heads/<branch>`；push 失败会本地回滚 ref。受保护分支（若绕过选择）由护栏拒绝。
2. **远端工作树**：调用 `New-MhRemoteWorktree`（先远端 `git fetch origin`，失败时按 1/2/3 秒退避重试 4 次；再 `orca worktree create ... --name handoff-<slug>-<HHmmss> --base-branch origin/<branch> --no-parent --setup skip --json`）。返回 `worktreePath` 与远端实际 `remoteBranch`（Orca 可能加仓库前缀，以实际返回为准）。本地执行记录保存在 `$YANG_MULTI_HOST_HOME/handoff/records/`。
3. **环境预检**：与 [routing-and-preflight.md](routing-and-preflight.md) 相同。阻塞时记录 `status=blocked`，退出码 3，返回 `worktreePath`、`blocked`、`stateFile`；工作树保留供用户补全或清理。
4. **启动独立 Claude**：`orca agent launch --agent claude --environment <env> --worktree path:<远端路径> --surface terminal --prompt "<单行 bootstrap>" --json`，bootstrap 包含 `Reply with exactly HANDOFF_READY...` 以及“你是委派执行方，不得再 dispatch/handoff 到其它主机，等待 Orca handoff 消息并遵循回执指令”。必须解析 `outcome.kind=terminal`（或兼容的 `result.handle` / `result.terminal.handle`），记为 `termHandle`。这个远端终端由本机 Orca CLI 启动，不依赖本机 Orca Run/协调器持续监督，因此用户可以关机离开。复用旧窗口时跳过本步与下一步（不新建、不重新握手），改为向旧 `termHandle` 发送复用简报。
5. **就绪握手**：轮询 `orca terminal read --environment <env> --terminal <handle> --limit 500 --json`，看到尾部出现 `HANDOFF_READY` 才发送；超时（默认 90 秒）仍可继续尝试发送，但记录 `readySeen=false`，并在报告里说明未确认就绪。不要用多行 `--prompt` 传递交接正文（Windows 引号/反斜杠会破坏参数），`--prompt` 只放单行 bootstrap。
6. **生成并发送交接简报**：`New-MhHandoffBrief` 把 `--brief-file` 正文包在一个结构化文件里，加上目标主机、项目、仓库路径、分支、远端工作树、`termHandle` 与**强制回执协议**；再把文件写入仓外 `$YANG_MULTI_HOST_HOME/handoff/briefs/<slug>-<timestamp>.md`。发送：
   `orca orchestration send --on <env> --to <termHandle> --type handoff --subject "<subject>" --body-file <briefPath> --json`，取 `messageId`（`msg_...`）。`--body-file` 是唯一推荐通道，避免命令行转义和宿主差异。
7. **远端回执**：简报尾部写明远端第一步必须先执行：
   ```
   orca orchestration check --terminal <termHandle> --json
   ```
   取消息 id（`id` / `messageId`，形如 `msg_...`），然后立即：
   ```
   orca orchestration reply --id <msg_id> --body "ACK handoff <slug>: <一句话复述目标与第一步>"
   ```
   只有通过 `orchestration reply` 发送，发起方才能收到；仅在终端里打印 `ACK ...` 不算回执。
8. **本机等待回执**（`Wait-MhHandoffAck`）：循环调用 `orca orchestration check [--terminal <localHandle>] --wait --timeout-ms 8000 --json`，忽略 `heartbeat`，识别来自远端 handle 或符合 ACK 模式的消息；**注意消费语义**：`--peek` 只看不标记已读，普通 `check` 会消费并标记 handled。脚本/旁观者与主会话不要同时抢同一个邮箱；用户主会话若收到 Orca 提醒，可按提醒先消费查看。`localHandle` 来自 `--local-handle` 或 `$env:ORCA_TERMINAL_HANDLE`。
9. **成功/超时**：
   - 收到 ACK：`status=acked`、退出码 0、记录 `ackedAt`、`ack`、`stateFile`。远端工作树与独立 Claude 窗口先保留，任务在远端继续；本机不要继续改同一分支以免冲突。等窗口结束、空闲达到 `cleanup_idle_min`（默认 30 分钟）并通过全部安全闸门后，`cleanup` 可清掉该 worktree 与窗口（分支保留）；`cleanup_auto` 默认开启。
   - 超时（默认 120 秒）：`status=needs_attention`、退出码 6、记录 `ackTimedOut=true`、`ackViaTerminalOnly`、`terminalTail`（最近屏幕尾部）与 `lastCheckError`。若 `ackViaTerminalOnly=true`，说明远端很可能只在终端打印了 ACK（或仍没按协议 reply）；检查 `terminalTail`，向远端重发交接/回执指令，或人工在远端终端跟进。**收到回执前不要把交接报告成完成**。
   - 任何异常都写入 `status=error` 记录（含 error 详情）并抛错退出 2；未成功创建分支前失败不会留下可清理的远端工作树。

记录字段（摘要）：`slug`、`status`（`worktree_created` / `agent_launched` / `sent` / `blocked` / `needs_attention` / `acked` / `error`）、`targetHost`、`targetId`、`targetEnv`、`projectId`、`branch`、`commit`、`wipCommit`、`dirtyFileCount`、`worktreePath`、`remoteBranch`、`termHandle`、`readySeen`、`messageId`、`briefPath`、`preflight`、`ack`、`ackedAt`、`ackTimedOut`、`ackViaTerminalOnly`、`stateFile`、`cleanup`（清理成功后回写）；新增来源与复用字段：`originHost`、`originHostId`、`originSessionId`、`lineageId`、`delegationMarker`、`reused`、`reuseCount`、`firstSlug`、`previousBranch`、`reusedAt`、`lastTaskSlug`、`lastTaskBranch`、`lastReuseMessageId`、`lastReuseBriefPath`、`lastReuseSentAt`、`lastReuseAckedAt`。

## 自动选机与登记窗口复用

- **`--target auto`**：从 `orca host list` 取远端（`kind=environment`）、`platform=win32` 的主机，要求项目匹配且 `availableMiB >= reserve_mib + window_estimate_mib`（`window_estimate_mib` 默认 1024 MiB），分数 `availableMiB - cpuPercent*0.5`；启用复用策略时优先有可复用登记窗口的候选，否则取最高分；无候选退出 5 `no eligible remote host for handoff`。未传 `--target` 或传入本地 host 仍报错。
- **可复用登记窗口**（只扫描 `$YANG_MULTI_HOST_HOME/handoff/records/*.json`）：必须 `status=acked`、`projectId`/`targetEnv`/`targetHost`/`targetId` 匹配、有 `worktreePath` 与 `termHandle`、未处于清理完成状态；远端 `terminal list` 中该 handle `verdict=live`、非 orphaned、connected/writable 非 false；`worktree list` 中该路径存在、非 main/pinned/archived、`workspaceStatus=clean` 且 `git status --porcelain --untracked-files=all` 干净；同 worktree 无其它 live/未知终端；关联 agent 至少一个且全部 `state=done`/`mainAgentState` 空或 done，且没有其它 working/blocked/waiting/未知 agent。任一查询失败或字段缺失保守不复用。
- **复用执行**：仍准备并 push 新的非保护 `handoff/*` 分支（WIP/敏感扫描不变），但不新建 worktree、不重新 `agent launch`/等 READY；沿用旧 `worktreePath`/`termHandle`，覆盖更新同一记录（`reused=true`、`reuseCount+1`、`firstSlug`、`previousBranch`、`reusedAt`、新 `branch`/`remoteBranch`/`commit`/`origin*`），预检后写 `mh-delegation.json`，用 `orca orchestration send --on <env> --to <旧termHandle> --type handoff --body-file <brief>` 发复用简报。简报含“步骤 0”：远端先 `git fetch` 并 `git checkout -B <新分支> origin/<新分支>`（或等价切换）再执行；脏树/切换失败应 reply `BLOCKED` 且不覆盖本地改动。等待 ACK 成功 `acked`；超时 `needs_attention` 退出 6，不自动新建第二个窗口。`sent` 状态不被清理，复用成功刷新活动时间重置空闲计时。
- `--no-reuse-idle` / `--new-window` 或配置 `reuse_idle_windows=false` 强制新建；`--target auto` 仍按资源选主机。
- **来源身份与防回环**：`Get-MhOriginIdentity` 写 `originHost`（主机名）、`originSessionId`（`YANG_MH_SESSION_ID` / `CLAUDE_CODE_SESSION_ID` / `CLAUDE_SESSION_ID`）、`lineageId`；创建/复用 worktree 后写 `<gitdir>/mh-delegation.json`（`delegated=true`、origin 字段、`taskSlug`，不在工作树文件中，不弄脏 git status）。委派上下文内任何 `handoff`（包括 plan）、`dispatch --remote`、`batch`、`coordinate --remote` 都退出 2 `delegated_loop_blocked`（`coordinate reasoning` 在本机不合格时输出 `delegated_local_only`）；详见 [passive-mode.md](passive-mode.md)。

## 简报（brief）建议内容

简报是交给远端 Claude 的自包含任务上下文（用户不一定要在远端安装本技能），包括：

- 目标、验收标准、约束（哪些不能改、哪些要问用户）；
- 当前分支/提交/工作树状态、相关文件、已完成的验证与未完成项；
- 需要运行的命令与需要的资源/测试配置（例如 `--require-config` 或依赖文件）；
- 远端约束：遵守 Git 护栏（master 仅本地提交/合并，push master/部署需用户确认，禁止 force/reset/delete master），敏感文件缺失先 reply 通知用户、不要伪造/外传密钥，测试配置可自建；
- 回执协议（脚本自动附加，不要删）。

脚本对简报正文做敏感模式扫描；若命中会以退出码 3 拒绝发送。用户自己也不要在简报里写密钥。

## 批量 Handoff

1. `sessions` 调用 `orca agent list --json`，默认返回裁剪后的会话列表（`orcaSessionId`、`kind`、`agent`、`state`、`title`、`worktreeId`、`workspace`、`repo`、`hostId`、`lastAssistantMessagePreview` 等）；`sessions --session-read <orcaSessionId> --limit N` 调用 `orca agent read <id> --limit N --json` 返回 `transcript`（默认 20，最多 100）。只读，不要用 `agent send` 给 terminal agent 发消息（给 terminal agent 使用 `orca orchestration send`）。
2. `--batch-file <json>`：支持顶层数组或 `{ "items": [...] }` / `{ "handoffs": [...] }`；每项可覆盖 `target`、`repo`、`project`、`brief-file`/`briefFile`、`slug`、`branch`、`subject`、`ready-timeout-sec`、`ack-timeout-sec`、`model`、`effort`、`requireConfig`、`requireFiles`。基础命令行选项作为默认值，条目覆盖之。`slug` 未提供且基础也没有时自动 `batch-<index>-<date>`。
3. 每项独立执行与记录；某项失败不会中止其余项；返回 `{batch:true,count,results:[...],exitCode}`，`exitCode` 为第一个失败项的退出码（全部成功为 0）。批量交接后逐个检查 `acked` / `needs_attention`，不要只看顶层 `ok`。

## 已验证的实测边界

- 2026-12-26 在 Windows 配对环境中手工验证过：`orca agent launch --surface terminal` 返回 `term_...`；`orca orchestration send --on <env> --to <term_...> --type handoff --body-file ...` 可送达；若简报没有明确 `orchestration reply` 步骤（即缺少"先 `check` 取消息 id 再 `reply`"的指令），远端只会在终端屏幕回答，发起方 `check --wait` 收不到回执并超时——这就是必须在简报内嵌回执协议的原因。第二次带明确回执步骤的发送可从本机 `check` 收到 ACK。
- 远端新 Claude 窗口也可使用 Argus MCP 读取本机资源（实测 `get_overview` 返回可用内存/CPU）；远端并不依赖本机安装的 yang-skill 技能目录来读取简报中的回执指令。
- 脚本实机端到端（`handoff` 非 plan）在推送 `handoff/*` 分支后曾遇到 Gitea 短暂拒绝远端 `git fetch`（`New-MhRemoteWorktree` 已改为 4 次退避重试）；遇到网络类失败按返回的 `error` 与 `stateFile` 上报，不要谎称已交接。离线测试覆盖了分支规划、脏树阻塞、批量计划与参数校验；未覆盖真实远端消息发送的测试不写通过结论。
- 清除测试产生的交接工作树/窗口优先用 `cleanup`（仅处理已 `acked` 的已登记资源，保留分支，不带 `--force`），见 [cleanup.md](cleanup.md)；分支删除必须遵循 [git-guard.md](git-guard.md)：`orca worktree rm --force --delete-branch` 对未合并分支会保留分支（`branchDeleted=false` / `branchDeleteOutcome=preserved`），需要另外显式确认后删除；不要自动删除用户的普通未合并分支。
