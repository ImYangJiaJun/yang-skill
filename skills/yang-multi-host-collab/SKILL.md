---
name: yang-multi-host-collab
description: 适用于在多台已通过 Orca 配对的 Windows 开发主机之间按 Argus 资源状态分发编译、测试或脚本任务，在 Claude Code 会话中默认被动启用并按本机优先、登记窗口复用的策略自动协调任务，把当前会话任务交接为远端独立 Claude 窗口并核对回执，把批量需求按依赖与文件冲突编排到多机执行，防止委派会话把任务再次回派其他主机，自动化处理非 master 分支并拦截受保护分支误操作（含部署/发布确认闸门），以及清理本技能创建且确认不再使用的远端 worktree 与会话窗口的场景。
---

# 多机协同与任务分发

用本机 Orca 控制面连接已配对的远端 Windows 主机，用各主机上的 Argus 观测资源，通过一个不依赖 Python/Perl/Node 的原生脚本完成环境预检、资源调度、跨机 Handoff、批量编排与登记资源清理。Claude Code 插件启用后，`SessionStart` / `UserPromptSubmit` / `PreToolUse` hook 会默认注入被动协同策略与会话身份（自动分流、本机优先、登记窗口复用、派发防回环）；其他工具仍按触发方式使用。第一期仅支持 Windows；macOS/Linux 入口只返回 `platform_unsupported`（退出码 2），不要把它当成成功。

## 脚本入口与返回约定

| 环境 | 入口 |
|---|---|
| Windows PowerShell 5.1 | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" <command> [options]` |
| Windows cmd | `"<技能目录>\scripts\multi_host.cmd" <command> [options]` |
| macOS / Linux（本期不支持） | `sh "<技能目录>/scripts/multi_host.mac.sh"` / `.linux.sh` 只返回平台不支持 |

`multi_host.cmd` 是 `multi_host.ps1` 的薄包装；`.core.sh` / `.mac.sh` / `.linux.sh` 是平台占位。下文用 `<script>` 表示当前平台的 PowerShell 入口。

命令输出一行 JSON：成功为 `{ "ok": true, "command": "...", ... }`；失败为 `{ "ok": false, "command": "...", "exitCode": N, "error": { "code", "reasonCode", "message", "detail" } }`。先读 `exitCode` / `ok` 再解释字段，不要只看屏幕摘要。

退出码：`0` 成功；`2` 参数/运行/任务失败；`3` 环境阻塞待用户补全；`4` 批量编排等待超时；`5` 资源不足排队超时；`6` Handoff 回执超时待处理；`10` 需要当前轮明确确认；`12` 受保护分支规则拒绝。

## 先读哪份参考

- [路由与环境预检](references/routing-and-preflight.md)：任务分类优先级、环境依赖与测试配置自建、敏感文件阻塞处理。
- [被动模式、资源协调与会话身份](references/passive-mode.md)：Claude Code 被动 hooks、`coordinate` 入口、本机优先与本地执行、登记窗口复用、委派防回环。
- [资源调度与远端作业](references/dispatch.md)：Argus 门槛、槽位、远端终端作业与校准。
- [跨机 Handoff 与回执](references/handoff.md)：WIP 分支、远端独立 Claude、回执协议、批量 Handoff 与超时排查。
- [批量编排](references/batch.md)：`tasks-file` 字段、文件冲突串行化、Orca Run/Task/Worker 与恢复。
- [清理登记资源](references/cleanup.md)：`cleanup` 预览/执行、只清本技能登记资源、30 分钟空闲阈值、自动清理与保留分支。
- [Git 护栏](references/git-guard.md)：master 策略、自动分支范围、删除限制与三层兜底。
- [平台与实测事实](references/platform-notes.md)：Orca/Argus 命令形态、实测基线、终端换行与编码坑。
- [评测夹具说明](evals/README.md)：尚未实测的行为与触发边界夹具。

## 入口速查

| 用户要做的事 | 命令（默认只读/预演） | 实际执行 |
|---|---|---|
| 自动判断去向并协调本机/远端/窗口 | `coordinate (--request <文本> / --request-file <文件> / --command <命令>) --repo <路径>` | 加 `--execute`；默认可按 `prefer_local` 选本机或远端、复用登记窗口 |
| 看主机资源、项目与配对状态 | `status`（或加 `--probe-file <json>` 离线检查） | 无写操作；包含本机与远端资源池 |
| 拿不准任务该分发、交接还是问用户 | `route --request "<文本>"` | 无写操作 |
| 预先检查环境/测试配置/依赖文件 | `preflight --host <主机> --project <项目> --require-config` | 缺失时可创建 `config.toml` 测试配置；敏感文件只阻塞 |
| 判断某 Git/部署动作能否自动做 | `guard --action <动作> --branch <分支>` | 无写操作（返回决策与退出码） |
| 把编译/测试/脚本分发到主机 | `dispatch --command "<命令>" --repo <路径> --project <项目>`（默认 plan，`--local`/`--remote` 可限定候选） | 加 `--execute`；本机优先时直接本地执行，否则走远端；成功后自动写校准并清理 |
| 把当前任务交给远端/本机窗口 | `handoff --target <配对环境名或 auto> --project <项目> --brief-file <文件>`（默认 plan） | 去掉 `--plan`；默认复用登记的 acked 空闲窗口，`--no-reuse-idle` 强制新建 |
| 看本机活跃会话、批量交接 | `sessions` / `sessions --session-read <会话id>` | `handoff --batch-file <json>` 逐项执行 |
| 多任务按依赖/冲突编排到多机 | `batch --tasks-file <json> --objective "<目标>"`（默认 plan；任务可 `target=auto`） | 加 `--execute`（可 `--wait` / `--resume --run-id`） |
| 清理本技能创建且不再使用的 worktree/会话窗口 | `cleanup`（默认预览，`--older-than-min` 可调） | 加 `--execute`；非预览的 dispatch/handoff/batch 完成后也会自动清理符合条件资源 |
| 看实测校准值 | `calibration` | 无写操作 |

## 被动模式与会话身份（Claude Code）

- 插件 `hooks/hooks.json` 注册 `SessionStart`（注入 6 条协同策略、脚本/技能路径、当前会话与主机标识，并把 `YANG_MH_SESSION_ID` 追加到 `CLAUDE_ENV_FILE`）、`UserPromptSubmit`（每轮一行提醒，不回显 prompt）与 `PreToolUse`（先屏蔽引号/heredoc/ssh 文本，再拦截命令起始位置的重型本地构建/测试命令，提示改用 `coordinate --repo "<cwd>" --command "<命令>" --execute`；含 `multi_host` 或任意 env 写法的 `YANG_MH_BYPASS=1` 时放行）。hook 仅规则/上下文注入，不调用 Orca/Argus，失败也退出 0；`YANG_MULTI_HOST_PASSIVE=off` 关闭全部被动 hook；其他工具不加载插件 hook。
- 轻量问答/只读/小改留在本机；重任务先 `coordinate`：资源池始终包含本机与全部已配对 Windows 主机，`prefer_local=true` 时本机合格优先本机；纯命令走 `dispatch`（本机记录 `mode=local`，不建远端 worktree、不需要 Orca）；需推理且本机合格返回 `action=local`，否则走 `handoff`（优先复用本技能登记的 acked 空闲窗口，`--no-reuse-idle`/`--new-window` 强制新建）；批量走 `batch`（任务 `target=auto`，本机只有具备 Orca project setup 时才入选）。用户明确要求远端/关机交接时走 `--remote`/`handoff`。
- **会话身份与派发防回环**：来源记录写 `originHost`/`originHostId`/`originSessionId`/`lineageId`；委派出去的远端 worktree 的 git dir 写 `mh-delegation.json`（不在工作树文件中）。处于委派上下文（或交接简报声明为执行方）时禁止再向其他主机派发：`dispatch`/`coordinate` 强制仅本机（`--remote` 退出 2 `delegated_loop_blocked`，无本机资格则 `delegated_local_only` 阻塞）；`handoff`、`batch`（含 plan）与 `coordinate --remote` 直接退出 2 `delegated_loop_blocked`；不会把同一任务派回来源主机。细节见[被动模式、资源协调与会话身份](references/passive-mode.md)。

## 操作要点

### 1. 先分类，不按“环境缺失”把任务判成只能本机

1. 用户意图混合或不清楚时先跑 `route`；它按“确认类（部署/发布/push master）→ 批量 → 需推理 → 已知纯命令 → 未知”的优先级给出 `kind` / `route` / `reasonCode` / `extracted command`。未知时停下询问或先给计划，不默认留在本机。
2. 纯命令任务走 `dispatch`（或被动/自动协调入口 `coordinate`）；需要改代码、排查、设计等推理任务走 `handoff`（本机合格时 `coordinate` 可直接返回 `action=local`）；多个子任务走 `batch`；push master、部署/发布、补齐敏感依赖属于确认/人工操作，停下来等用户。不存在“本机专属任务”：远端是完整等价开发环境，环境缺项按第 2 点处理，而不是把任务硬判成只能本机；但资源协调时本机与远端同池、本机合格优先。
3. `route` 只是规则辅助。真正执行前以 `dispatch` / `handoff` / `batch` 的预检与计划结果为准；计划里出现未知或信息不足时问用户。

### 2. 远端执行前一定过环境预检

- `dispatch` 与 `handoff` 在执行时自动调用环境预检；需要单独核对时用 `preflight --host <主机名或 id> --project <项目>`（或 `--path` / `--worktree`；`--require-file <相对路径>` 可重复）。预检步骤：仓库存在 → 检测生态并检查工具链命令 → 测试配置 → 声明的敏感/必需文件。
- 工具链缺失会阻塞并报告 `blocked[].kind=toolchain_missing`（含主机、路径、生态、缺失命令）；不自动安装工具链，不猜路径，暂停受影响任务。
- 测试配置（当前脚本按 `config.toml`）：远端已有则 `present` 且不覆盖；`--require-config` 且缺失时，只在远端工作树内按仓库模板（`config.example.toml` / `config.toml.example` / `config.sample.toml` 等）自建，记录 `sourceTemplate` 与 `sha256`，不提交、不写入仓库；模板缺失或模板命中敏感模式时阻塞（`test_config_missing` / `test_config_unsafe_template`），不复制本地配置。
- 真实敏感依赖文件（凭据、私钥、生产数据等）绝不自动复制或写入日志：把任务需要的相对路径通过 `--require-file` 告知脚本；缺失时退出码 3，输出 `blocked[].kind=sensitive_file_missing`（目标主机、远端路径、缺失文件、用途、taskId）。向用户说明并在其补全后重跑预检/任务；其他不依赖该文件的任务可继续。
- 用户只说“帮我跑/部署”而没有明确远端主机和权限时，先给 plan 与风险；涉及 push master、部署、发布或运行 `guard` 返回 10/12 时按 Git 护栏处理。`--probe-file` 只用于离线计划/测试，不用于真实执行。

### 3. 能力一：资源感知的任务分发（`dispatch`）

- 目标是编译/测试/脚本类纯命令，不需要 LLM 在线；远端通过 Orca 终端执行，零 LLM token。先 `plan` 看候选主机：估算来自仓外校准库（`repoKey + commandKey`；`commandKey` 会先去掉前导 `set`/`$env:`/`cd`/`VAR=` 等 shell 前缀再比对），没有命中才用规则（如 `cargo test` 默认 6144 MiB、`cargo test --no-run` 4608 MiB、`cargo check/clippy` 2048 MiB、`cargo build` 4608 MiB）。门槛：`availableMiB ≥ 估算峰值 + reserve_mib（默认 3072）`，磁盘余量 `≥ target 估算 + disk_reserve_mib（默认 2048）`，且每主机重型槽位 `< max_heavy_per_host（默认 1）`；同分为按 `availableMiB - cpuPercent*0.5` 选最优 Windows 主机。真实 `cargo test` 运行比 `--no-run` 更吃内存，必须用校准记录而非旧编译数字。
- 主机池含本机与所有已配对 Windows 主机（`status` 也会列出本机）；`--local` 仅本机候选，`--remote` 仅远端候选，两者互斥；默认 `prefer_local=true` 时本机只要通过门槛与槽位检查即优先本机，否则再按分数选远端。`orca host list` 不可用时远端缺省为不可用（warning `orca_unavailable`），本机仍可工作。主机与仓库不满足（未配对、项目未安装、非 win32、资源不足、磁盘不足、槽位占用）时输出 `reasons` 与 `status=no_eligible_host`/`planned`，不会静默降级或降低门槛。等资源释放后重跑或加 `--wait-sec`。
- 执行：远端路径先准备非受保护分支（若本地分支领先且是 master 会返回退出码 10 等确认，见 Git 护栏），在远端建临时 worktree（`offload-<task>`，实际远端分支可能带前缀）并在 `$YANG_MULTI_HOST_HOME/dispatch/records/` 登记；预检通过后用 PowerShell 编码命令运行作业，记录完整日志、退出码、耗时、进程峰值、最小空闲、target 大小；成功时写校准（`estimatePeakMiB = ceil(max(进程峰值, 主机空闲下降)/64)*64`，至少 512）并关闭终端、清理 worktree 与自动化创建的远端分支，同时把 `cleanup.removed=true` 写回记录；失败/阻塞保留工作树与日志路径，报告 `worktreePath`、`job`、`preflight`。**本机路径**（选中的是 `kind=local` 主机）：不要求 Orca、不建远端 worktree、不推分支，在当前仓库直接运行（不检查工作树是否干净，由用户自己负责），记录 `mode=local`/`host=local`，`cleanup` 会跳过本地记录（不碰用户仓库）；预检阻塞、超时、日志与校准规则同上。失败保留的登记资源与 `--keep-worktree` 记录随后可由 `cleanup` 在安全闸门通过后清理（`cleanup` 只移除 worktree 与窗口，不删分支）。`--keep-worktree` 可保留成功后现场，`--jobs N` 指定 cargo 并发（默认 6，已存在的 `-j/--jobs` 不覆盖），`--timeout-sec` 默认 1800。
- 报告必须带：选中主机与实际资源、是否命中校准及来源、命令行（含自动追加的 `-j`）、预检步骤、`exitCode`/耗时/峰值/target、清理结果、失败原因与保留的 worktree。退出码 3 是预检阻塞、5 是无可用主机等待超时。

### 4. 能力二：跨机 Handoff（`handoff` / `sessions`）

- 适用于用户要离开本机、把当前任务交给远端独立 Claude 窗口继续（单任务或批量）。`--target` 可为配对环境名或 `auto`（`auto` 按项目与 `availableMiB >= reserve_mib + window_estimate_mib` 选远端，优先有可复用窗口的候选；无候选退出 5）；`--plan` 只读列出：目标环境、项目、当前分支、计划分支 `handoff/<slug>-<timestamp>`、脏文件与敏感阻塞、`reusePolicy`/`wouldReuseWindow`/`reuseWindow`/`wouldLaunchAgent`/`wouldCreateWorktree`。执行前必须准备本地 `--brief-file <路径>`（任务目标、现状、验收标准、分支/工作树、命令、约束；不要放密钥）。
- **复用登记窗口（默认）**：`reuse_idle_windows=true` 时会扫描本技能自己的 `handoff/records/*.json`，仅在同一项目/主机的 `status=acked` 记录中寻找同时满足以下条件的旧窗口：工作树非 main/pinned/archived、Git 状态干净、无其他 live/未知终端或其他未结束 agent、记录终端 `verdict=live` 且 connected/writable 正常、匹配的 agent 全部 `state=done` 且 `mainAgentState` 为空或 `done`；任一查询/字段不明都视为不可复用。命中后不新建 worktree、不新启 Claude，沿用原 `worktreePath`/`termHandle`，把同一记录改写为新任务（`reused=true`、`reuseCount+1`、`previousBranch`、`lastTask*` 等），预检、写委派标记后发送带“步骤 0 先 fetch/切新分支，脏树或失败 reply BLOCKED”的简报并等待 ACK；超时退出 6 并记 `needs_attention`，不会自动再新建窗口。`--no-reuse-idle` 或 `--new-window` 强制新建；`--target auto` 选机也会优先可复用候选。用户自建窗口与 Orca chat 会话永不复用。
- 执行时先在本地建非受保护的 `handoff/*` 分支；工作树有未提交改动时只把通过过滤的内容做成 WIP commit（排除 ignored、`.env`、私钥、凭据文件、>5 MiB 文件、命中敏感模式的内容；命中即退出码 3）；非 master 自动 push（master/受保护分支会拒绝或要求确认）。远端先 fetch，再创建远端 worktree 并实际分支（可能带前缀，以返回 `remoteBranch` 为准），预检，然后 `orca agent launch --agent claude --environment <env> --worktree path:<远端路径> --surface terminal` 启动独立 Claude（不是本机 Run 托管的 worker；本机关机不影响它）。等待终端出现 `HANDOFF_READY` 后，用 `--body-file` 发送交接（不要用多行 `--prompt`/`--body`），并自动在简报尾部写入回执协议：远端先 `orca orchestration check --terminal <自己的handle> --json` 取消息 id，再 `orca orchestration reply --id <id> --body "ACK handoff <slug>: ..."`；只打印在终端不算回执。
- 发送方等待回执后写入仓外记录（`$YANG_MULTI_HOST_HOME/handoff/records/`）：`status=acked` 退出 0、`status=needs_attention` 退出 6。退出 6 时看 `ackViaTerminalOnly` / `terminalTail` 判断是否远端只在终端打印了 ACK；重发带明确回执步骤的交接或人工介入，收到回执前不得宣称交接完成。远端任务可能需要继续执行，成功后工作树与远端窗口先保留；只有 `status=acked`、空闲达到 `cleanup_idle_min`（默认 30 分钟）且通过全部安全闸门（agent 均已 done、无活跃终端、无未提交改动等）后，才由 `cleanup` 清理 worktree 与远端窗口并保留分支；未回执/待处理记录不会被清。
- 批量 Handoff：先用 `sessions` 看本机活跃 Orca 会话（`--session-read <id> --limit N` 取对话片段，仅只读），为每个会话写自己的简报文件并生成 `--batch-file`（`{ "items": [ { "target", "repo", "project", "brief-file"/"briefFile", "slug", ... } ] }`）；各项独立记录结果与回执，首项失败不阻断后续项，退出码取首个失败码。不要自动给用户未指定的远端窗口群发。
- **来源身份与委派**：创建新 worktree 或复用旧窗口后，远端 worktree 的 git dir 写入 `mh-delegation.json`（含 `originHost`/`originSessionId`/`lineageId`/`taskSlug`，不在工作树内）；交接简报和启动提示词明确对端是委派执行方，不得再 dispatch/handoff 回其他主机（尤其来源主机）。记录新增 `originHost`/`originHostId`/`originSessionId`/`lineageId`、`reused`、`reuseCount`、`previousBranch`、`lastReuse*` 等字段。

### 5. 能力三：批量编排（`batch`）

- 把多个子任务拆成一个带依赖的 DAG，默认只做 plan：读 `tasks-file`，检查未知依赖、自依赖与环，按文件范围检测冲突（`files` 有重叠或一方含 `.`/`*`/`**` 时，若无依赖自动把后者追加依赖以实现串行），用 Kahn 拓扑排序输出 `order`。每条任务可带 `title` / `spec` / `specFile` / `deps` / `files` / `target` / `project` / `model` / `effort` / `agent`；`target=auto`（或命令行 `--target auto` 填空白任务）按资源与项目自动选机，本机仅当本机 Orca project setup 匹配项目时才进入候选，否则选远端；plan 也解析并输出 `targetHost`/`targetId`/`targetEnv`/`selectionReason`/`projectId`，无候选退出 5。委派上下文中 `batch` 直接退出 2 `delegated_loop_blocked`，不创建 Run。
- `--execute` 才创建 Orca `run-create` 与 `task-create --deps`，随后按可达依赖用 `worker-start --on <目标环境>`（默认最多 4 个并发 worker，可 `--max-workers N`）启动 worker；`task-list` 轮询状态，`--wait`（默认）等完成或超时（默认 1800 秒，退出码 4）。每个任务记录来源身份 `originHost`/`originHostId`/`originSessionId`/`lineageId`；worker spec 附加“不得再向其他主机派发/交接/批量/协调”的身份边界说明，并在能找到新建远端 worktree 时写 `mh-delegation.json`（失败记 `delegationMarkerError`）。可用 `--resume --run-id <runId> --tasks-file <json>` 继续；任务元数据与结果存在仓外 `$YANG_MULTI_HOST_HOME/batch/`。模型与 effort 按子任务复杂度分层，不要无差别使用最强模型。
- **关机边界**：Orca 批量编排的 Run 与协调器仍在本机 Orca；本机关机/离线时批量编排无法继续监督。关机离场交给远端继续工作必须走能力二 handoff，不要用 `batch --execute` 或 `worker-start` 充当交接。批量编排不自动合并、不自动 push master、不自动部署；集成验收与确认闸门由用户决定。

### 6. Git 自动化护栏（`guard` 与退出码）

- 每次准备提交/合并/推送/删除/强制操作或部署前先跑 `guard --action <动作> --branch <分支> ...`（`guard` 是只读判断）。受保护分支默认为 `master`，可在仓外 `$YANG_MULTI_HOST_HOME/config.json` 用 `protected_branches` 增加。
- `master`：允许自动本地 `commit`/`merge`（`protected_local_only`）；`push` 与任何部署/发布必须停下，向用户展示待推提交与 diff，在当前轮明确确认后才用 `--confirm` 执行；`force`/`reset`/`delete` 永远拒绝（12）；不要自动 `--confirm`。
- 非 master：自动 `create`/`commit`/`push`/`pull`/`worktree`；删除只允许自动化创建的或已证明合并入 master 的分支（`--auto-created` / `--merged`），普通未合并分支返回 10 等用户决定。Orca 会在远端给新分支加仓库前缀；`orca worktree rm --force --delete-branch` 对未合并分支会保留它（`branchDeleted=false`），真正删除需要分别执行远端/本地 `git branch -D` 与 `git push origin --delete`，且只在允许范围内做。
- 三层兜底：脚本内护栏（所有命令先判断）；本地 pre-push hook 拒绝向 `refs/heads/master` 推送；建议在 Gitea 服务端开启 master 分支保护（远端 Claude 可能处于 bypass permissions，仅靠提示词拦不住）。本技能不会自动改服务端或装 hook；提醒用户补齐。

### 7. 状态、校准与配置

- 全部状态在仓外目录：默认 `%LOCALAPPDATA%\yang-skill\multi-host\`（可用 `YANG_MULTI_HOST_HOME` 覆盖），包含 `config.json`（可覆盖 `protected_branches`、`reserve_mib`、`max_heavy_per_host`、`default_jobs`、`disk_reserve_mib`、`default_timeout_sec`、`handoff_ack_timeout_sec`、`handoff_ready_timeout_sec`、`handoff_require_config`、`cleanup_idle_min`、`cleanup_auto`、`prefer_local`、`reuse_idle_windows`、`window_estimate_mib`、`passive_wait_sec` 等；后四项用于被动协调/窗口复用/本机优先）、`calibration.json`、`slots/`、`dispatch/records/`、`handoff/{briefs,records}/`、`batch/`、`jobs/`。不保存凭据、不把交接简报或日志写进技能仓库与目标仓库。会话身份来自 `YANG_MH_SESSION_ID`（Claude Code SessionStart hook 经 `CLAUDE_ENV_FILE` 导出）或 `CLAUDE_CODE_SESSION_ID`/`CLAUDE_SESSION_ID`；显式关闭被动 hook 用 `YANG_MULTI_HOST_PASSIVE=off`，单命令绕过重型拦截用 `YANG_MH_BYPASS=1`。
- `status` 使用 Argus（本机 MCP 直连 / 远端 `argus.exe --mcp` stdio）并回退 `orca diagnostics memory`，字段详情与其他实测事实见[平台与实测事实](references/platform-notes.md)；未装 Argus 的主机会给 warning，不把回退读数当成 Argus。

### 8. 清理本技能登记的 worktree 与会话（`cleanup`）

- `cleanup` 默认只预览；`--execute` 才清理，`--older-than-min <N>` 覆盖空闲阈值（默认 30 分钟，可配 `cleanup_idle_min`）。只扫描仓外登记的 `dispatch/records/`、`handoff/records/` 与 `batch/*.json` 中带 `dispatchId` 的任务；`dispatch` 记录中 `mode=local` 的本地作业直接跳过（用户仓库不是远端 worktree）；不扫描用户自己创建的 Orca worktree、不调用 Orca 全局 `workspace cleanup` 规则、**永远保留分支**（不执行 `git branch -D` / `git push origin --delete` / `--delete-branch`）。
- 必须全部通过安全闸门才清：归属状态（handoff 仅 `acked`；dispatch 不得 `keepRequested`/`blocked`；batch 不得 `blocked` 且有 `worktreeName`）→ 关联 agent 全部 `done` 或无关联 agent → 记录终端与同 worktree 无其它 live/未知终端 → 批量 worker 先 `worker-release` 并重新确认无 live 终端 → worktree 非 main/pinned、按路径或唯一名字匹配 → 最新活动时间（记录、worktree、终端、agent 取最大）已超过阈值 → Git 工作树干净（未提交/未跟踪即保留；忽略文件不算脏）。任一列表查询失败或状态不明都只保留，不冒险。
- 执行顺序：批量 worker 先 `orchestration worker-release`；再关闭本技能记录的 handoff 终端（仅当 tab 内无其它终端才加 `--tab`）；最后 `orca worktree rm` **不带 `--force`、不带 `--delete-branch`**。任一失败记 `failed` 且不更新记录；成功或资源已不存在后回写 `cleanup` 字段（`cleaned` / `already_absent`）并幂等跳过。执行有 `failed` 退出 2，预览总是 0。
- 自动清理：`config.json` 的 `cleanup_auto`（默认 `true`）作用于非预览的 `dispatch`/`handoff`/`batch` 完成之后（plan 不触发），附加输出字段 `autoCleanup`；自动清理失败不改变主命令退出码。任意命令加 `--no-auto-cleanup` 可跳过本次自动清理；显式 `cleanup --execute` 不受影响。字段与原因码见[清理登记资源](references/cleanup.md)。

## 必须停下来

- `guard` 退出 10（尤其 master push、部署/发布、未合并分支删除）或 12（受保护分支 force/reset/delete）：展示待执行内容与提交/diff，等用户当前轮明确确认；禁止自动补 `--confirm`。
- 预检阻塞（退出 3）、敏感内容命中、缺少必需敏感文件：列出主机、路径、缺失项/字段、用途、taskId；不改写/不复制本地秘密，不伪造配置文件；用户补全后再继续。
- Handoff 回执未收到（退出 6）：不得宣称交接完成；检查 `ackViaTerminalOnly`、`terminalTail`、`stateFile`，按回执协议重发或报告。
- 批量/分发等待超时（退出 4/5）、无可用主机、Orca/Argus 不可用且回退失败、分支脏树（`dirty_worktree`）：报告原因与保留的工作树，不静默换另一台主机或把任务降到本机。
- 清理失败（`cleanup --execute` 退出 2）或资源被保留（`kept` 且带 `reasons`）：按原因处理或等待空闲达标后重试；禁止用 `--force`、手删分支或 Orca 全局清理规则绕过闸门，也禁止清理用户自己创建的 worktree/会话窗口。
- 委派上下文返回 `delegated_loop_blocked` 或 `delegated_local_only`（退出 2/5）：当前会话已从别的会话接到任务，禁止再向其他主机 dispatch/handoff/batch/coordinate `--remote`（尤其不能回派来源主机）；只能在本机执行或向来源会话报告阻塞，不要尝试换目录/改环境变量绕过。
- PreToolUse hook 拦截重型本地命令：按提示走 `coordinate --repo "<cwd>" --command "<命令>" --execute`；只有临时排障才用 `YANG_MH_BYPASS=1`，不能用来绕开确认闸门。
- 不要在用户只要求分析/预览时执行 `--execute`、真实 handoff 发送、push、部署或批量 worker；`--plan` / 默认 plan 才是只读交付。`cleanup` 默认预览，隐式自动清理只清已登记且通过全部闸门的旧资源。
