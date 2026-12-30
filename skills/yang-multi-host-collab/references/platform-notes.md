# 平台与实测事实

本文记录实现对应的已验证事实，便于排查。命令输出与主机资源都是时间点读数，会随环境变化；不要把示例路径或数值写死为配置。

## 平台范围

- 本期（Phase 1）只支持 Windows 目标机（Orca 的 `platform=win32`）+ Windows PowerShell 5.1 / cmd 入口。macOS / Linux 的 `.mac.sh` / `.linux.sh` 只返回 `platform_unsupported` JSON（退出码 2），不创建任何资源；`multi_host.ps1` / `.cmd` 在 Windows 上运行。
- 远端主机需要：Orca 已与本机配对（`orca host list --json` 可见 `kind=environment` 且系统配对）、项目已在该主机上 setup（`orca project setups --environment <env> --json`）、Git 远端可 fetch。每台 Windows 主机建议安装 Argus（`argus.exe` 支持 `--mcp`）；没有 Argus 时脚本会回退 `orca diagnostics memory` 并标注 warning。
- 本机与远端 Orca 可能存在小版本差（实测见过 1.4.323 与 1.4.322）；依赖的命令均通过 CLI JSON 形态调用，不依赖 GUI；`orca mcp list` 在两台主机都是 `servers: []` 属正常，Argus 不是 Orca 注册的 MCP，而是通过 `argus.exe --mcp` 直接调用。

## Orca CLI 形态

通用：支持 `--json` 的命令返回 `{ok, result, ...}` 或错误；不要解析漂亮打印的屏幕。常用形态（实测/Orca 帮助）：

```text
orca host list --json
  -> result.hosts[]: {kind: local|environment, name, id, platform: win32, selector}
orca environment list --json
  -> result.environments[]: {id, name, hostPlatform, runtimeId, ...}
orca project setups [--environment <env>] --json
  -> result.setups[]: {projectId: "git:<host>/<owner>/<repo>", repoId, displayName, path, kind, setupState: ready}
orca diagnostics memory [--environment <env>] --json
  -> result.host {totalMemory, availableMemory, freeMemory, usedMemory, memoryUsagePercent, cpuCoreCount, loadAverage1m, ...} + result.worktrees
  （一次全进程扫描，适合点时诊断/回退，不要高频心跳轮询；Windows 上 loadAverage1m 常为 0）
orca worktree create --project <projectId> --host runtime:<envId>|local --name <name>
  --base-branch origin/<branch> --no-parent --setup skip --json
  -> result.worktree.{path, branch, head, baseRef}
orca worktree rm --environment <env> --worktree path:<abs> --force --json
  -> result.branchDeleted / branchDeleteOutcome；未合并分支通常保留
orca terminal create [--environment <env>] --worktree path:<abs> --title <title> --command <cmd> --json
  -> result.terminal.handle = term_...
orca terminal read --terminal <handle> [--environment <env>] --limit 500 --json
  -> result.terminal.tail[]（长 JSON 行会按终端宽度折行；用短分块协议读回）
orca terminal close --terminal <handle> [--environment <env>] --json
orca agent launch --agent claude --environment <env> --worktree path:<abs>
  --surface terminal --prompt "<单行 bootstrap>" [--model <m>] [--effort <e>] --json
  -> result.outcome.{kind: terminal, handle: term_...}
orca agent list --json
orca agent read <orcaSessionId> --limit <n> --json
orca orchestration send --on <env> --to <term_handle> --type handoff --subject <s> --body-file <abs path> --json
  -> result.messageId = msg_...；对远端 server 用 --on，不要用 --environment 替代投递
orca orchestration check [--terminal <handle>] [--wait --timeout-ms N] [--peek] --json
  -> result.messages[]；--peek 不标记已读，普通 check 会消费已读
orca orchestration reply --id <msg_id> --body-file <file|-> | --body <text>
orca orchestration run-create --objective <text> --json
orca orchestration task-create --spec-file <path> [--task-title <t>] [--deps <json array>] --run <runId> --json
orca orchestration task-list --run <runId> [--ready] --json
orca orchestration worker-start --task <taskId> --run <runId> --worktree new-top-level --repo <id:repoId|name:displayName>
  --agent claude [--on <env>] [--base-branch <ref>] [--model <m>] [--effort <e>] --json
orca orchestration worker-list [--run <runId>] [--include-remote] --limit 100 --json
orca orchestration worker-show --dispatch <dispatchId> --json
orca orchestration worker-release --dispatch <dispatchId> --json
orca worktree list [--environment <env>] --json
orca terminal list [--environment <env>] [--worktree <selector>] [--limit <N>] --json
orca agent list [--environment <env>] --json
orca terminal close [--environment <env>] --terminal <handle> [--tab] --json
orca worktree rm [--environment <env>] --worktree path:<abs> [--force] [--delete-branch] --json
```

- Windows 下不要通过含多行/反引号/引号的 `--prompt` 传正文；`--prompt` 只用于单行 bootstrap，正文一律 `--body-file`。
- 终端命令文本用 `powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand <base64 UTF-16LE>` 传给 Orca terminal create；payload 通过短分块标记回传：每块 48 字符 base64 的 `MH_CHUNK:<chunk>`，最后 `MH_DONE:ok`，由 `Read-MhPayloadFromTail` 重组。不要把长 JSON 直接打印到终端后从 tail 逐行 `ConvertFrom-Json`。
- 本地 Git 操作由脚本直接运行 `git -C <repo> ...`，设置 `GIT_TERMINAL_PROMPT=0`；远端操作经 `Invoke-MhHostPayload`（Orca terminal + payload）执行。曾观察到刚推完新分支后立刻远端 `git fetch` 偶发 exit 1，约 3 秒后成功；因此远端 fetch 有 1s/2s/3s 退避重试。若 Gitea 长时间不可达（curl 28/timeout），重试仍会失败，按错误上报。

## 清理相关（`cleanup`）的 Orca 形态与边界

只读探针（2026-12-27/28，未实际删除任何用户资源）确认：

- `orca worktree list --json` 条目含 `id`、`path`、`branch`、`isMainWorktree`、`isPinned`、`isArchived`、`displayName`、`workspaceStatus`、`lastActivityAt`（epoch 毫秒）等，**没有**独立 `name` 字段。匹配清理对象时：dispatch/handoff 用规范化绝对路径精确匹配；batch 用登记的唯一 `worktreeName` 匹配 `displayName` 或路径末端目录名，多个命中即 `worktree_ambiguous` 保留。当时本机 43 个、远端 7 个 worktree；本机存在用户自建 worktree，名称可能含通用词（不能按名字模糊清理）。
- `orca terminal list --environment <env> --json` 条目含 `handle`、`orphaned`、`worktreePath`、`tabId`、`leafId`、`connected`、`writable`、`lastOutputAt`、`verdict`；`verdict` 见过 `live` / `exited`（另有 `unverifiable` 可能）。清理把 `unverifiable` 或未知一律当 live 保守保留。
- `orca terminal close --terminal <handle> --tab` 只有在同一个 tab 内其它终端都已结束（或不存在）时才关闭整个 tab；否则会以 `terminal_tab_live` 拒绝且不关闭任何终端。因此清理先看同 tab 是否还有其它终端，有则只用 `--terminal <handle>`，不传 `--tab`。清理**从不**调用 `orca terminal close --worktree <selector> --all`（会关闭该工作树下所有终端，不限于本技能记录的）。
- `orca agent list [--environment <env>] --json` 条目含 `orcaSessionId`、`state`、`mainAgentState`、`worktreeId`（形如 `<repoId>::<path>`）、`workspace`、`hostId`、`paneKey`（`<tabId>:<leafId>`）、`terminalHandle`（本机 1.4.323 有；远端 1.4.322 可能没有，但 `paneKey` 能与 terminal 的 `tabId`/`leafId` 对应）。清理只把状态为 `done`（或空）的关联 agent 视作已结束；任何其它状态保留。
- `orca orchestration worker-list --include-remote --limit 100 --json` 返回 remote worker 的简略信息（`dispatchId`、`taskId`、`state`、`host` 等，无终端）；`worker-show --dispatch <id>` 可补状态。清理只接受 `succeeded` / `failed` 为 settled；`worker-release` 是幂等的收尾命令，返回 `retained` / `released` / `release_pending` / `already_released` / `release_unknown`，只有 `release_unknown` 等错误会退出 1；释放后重新拉终端列表确认该 worktree 无 live 终端，再删除 worktree。
- `orca worktree rm --worktree path:<abs>` 不带 `--force` 时先做 Git 检查并停止该工作树的终端/agent，无法证明已退出会拒绝；工作树有未提交/未跟踪改动（忽略文件不算）也会拒绝。清理**只使用**不带 `--force`、不带 `--delete-branch` 的形式；分支始终保留。`orca workspace cleanup rules/preview/run/report` 是存在的全局主机规则能力，会涉及用户自己的 worktree，本技能**不调用**。
- 实际清理执行（`cleanup --execute` 及自动清理）目前由离线 mock 测试覆盖（ps1/cmd 各 19 条用例，含 cleanup、被动 hooks、本地执行/委派、窗口复用、coordinate、batch auto）；尚未在真实 Orca 上执行过一次带删除的清理（只读探针确认宿主字段与行为，未触发删除）。

## 被动 hooks 与本机会话事实

- 仓库根 `hooks/hooks.json` 现在包含 4 个事件：`SessionStart`、`UserPromptSubmit`、`PreToolUse`（matcher `Bash|PowerShell`，调用 `skills/yang-multi-host-collab/scripts/multi_host_hook.sh`，timeout 10）与既有 `PostToolUse` 部署通知。`multi_host_hook.ps1` 仅 Windows 运行（非 Windows 立即退出 0），hook 内不调用 Orca/Argus。
- `SessionStart` 输入含 `session_id`、`hook_event_name`、`source` 等；输出 `hookSpecificOutput.hookEventName=SessionStart` 与 `additionalContext`（策略 6 条 + 脚本/技能路径 + 当前会话/主机标识）。若 `CLAUDE_ENV_FILE` 非空，hook 追加 `export YANG_MH_SESSION_ID='<session_id>'`（UTF-8 无 BOM）供后续命令；CLI 来源身份按 `YANG_MH_SESSION_ID` → `CLAUDE_CODE_SESSION_ID` → `CLAUDE_SESSION_ID` 取第一个非空。
- `UserPromptSubmit` 只输出一行提醒，不读取/回显 prompt 原文；`PreToolUse` 先屏蔽引号串、heredoc/here-string、注释与 `ssh` 远端载荷（`bash -c`/`pwsh -Command`/`cmd /c` 载荷保留并递归判定），再按命令起始位置匹配重型命令形态，命中则返回 `permissionDecision=deny` 并给出 `coordinate --repo "<cwd>" --command "<command>" --execute` 提示；含 `multi_host`、`--version`/`--help`、`YANG_MH_BYPASS=1`（行内前缀、`export`、与其它 env 赋值并列、`$env:` 写法；值为 `0` 或仅在引号字符串内不算）则放行。`YANG_MULTI_HOST_PASSIVE=off`（或 `0`/`false`）时 hook 直接退出 0 不注入。
- 离线 hook 测试覆盖 SessionStart 上下文与 `CLAUDE_ENV_FILE` 会话标识写入、UserPromptSubmit 不回显 prompt、PreToolUse 对重型命令（含 `bash -c` 载荷）拒绝、对引号/heredoc/ssh 文本与各类 bypass 写法放行、非法 JSON/被动关闭/平台占位与 `hooks/hooks.json` 结构；未在真实 Claude Code 插件会话中实测 hook 注入与重型命令拦截（插件需重新加载）。
- 本机资源池条目（`kind=local`）由 `Get-MhLocalHostEntry` 构造，复用本机 Argus 或 `orca diagnostics memory` 回退；`orca host list` 失败时仍返回本机条目并带 `inventoryWarnings=["orca_unavailable"]`。本地 `dispatch` 记录 `mode=local`、`host=local`，不创建远端 worktree、不要求 Orca；`cleanup` 跳过 `mode=local`。
- 委派防回环：来源身份记录字段与 `<worktree gitdir>/mh-delegation.json` 是离线 mock 测试覆盖；真实双机中未运行新的复用窗口回执/跨机 ping-pong 演练。

## Argus 接入

- 实测 Argus 版本 0.9.2；本机通过 `argus.exe --mcp` 的 stdio JSON-RPC 使用。协议：发送 `initialize`（`protocolVersion: "2024-11-05"`, `clientInfo: {name: "yang-multi-host-collab", version: "1.0.0"}`, id=1）→ `notifications/initialized` → `tools/call`（id=2，`name: "get_overview"`, `arguments: {}`）；响应在 JSON-RPC 行里按 id=2 匹配，`result.content[0].text` 是 overview JSON 字符串。不要依赖 `orca mcp list` 里出现 Argus。
- **重要实现细节**：在远端 Orca 终端内的 PowerShell 中，用 ProcessStartInfo 重定向 stdin/out 并 `WriteLine` JSON 时，Argus 曾返回 `{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}`，导致 initialize 超时。稳定做法（已实现在 `Get-MhArgusOverviewViaFiles` / 远端 payload 中）：把三行 JSON-RPC 写入 UTF-8 无 BOM 临时文件，用 `Start-Process argus.exe --mcp -RedirectStandardInput <in> -RedirectStandardOutput <out> -RedirectStandardError <err> -NoNewWindow -PassThru`，等待退出后从输出文件按 id=2 解析；使用临时目录并在 finally 清理。输出可能包含无关通知，必须按 id 匹配，不要对所有输出直接 `ConvertFrom-Json`。
- 字段：`memory.availableMiB`、`memory.totalMiB`、`memory.usedPercent`、`cpu.usagePercent`、`cpu.logicalProcessors`、`processes.count`、`history.from` 等。Argus overview **没有磁盘剩余空间字段**；脚本另用 `Get-PSDrive -Name <盘符>` 计算 `diskFreeMiB`（`Free/1MB`）。
- 远端主机刚安装 Argus 时 `history.from` 是安装时刻（实测为安装当晚），历史序列要先有积累才能用于回溯；初期主机资源看实时 `get_overview`。不要把 `history.from` 当成系统启动时间。
- 回退：Argus 不可用、路径缺失、超时或解析失败时调用 `orca diagnostics memory [--environment <env>] --json`；`status`/`dispatch` 结果 `source=orca-diagnostics` 并带 `warning`。不要把回退值标记为 Argus；这是较重的一次全进程扫描，不适合高频轮询。
- 本机与远端实测快照（2026-12-27 `status`，只读）：本机 16 核 / 22 逻辑处理器，`source=argus` `availableMiB≈10145`、`usedPercent≈68.5`、`cpuPercent≈21.4`、10 个 project setup；远端 Windows 主机（i9-14900K 级）24 核 / 32 逻辑处理器，`source=argus` `availableMiB≈11309`、`usedPercent≈65.2`、`cpuPercent≈5.5`、`diskFreeMiB` 约 1.1e5 量级、7 个 project setup。均随时刻波动，仅用于验证字段与量级。

## 实测的 Cargo 作业基线

（测试用 Rust 服务仓、Windows 远端主机；不是通用固定值）

| 操作 | 结果 | 耗时 | 进程 WorkingSet 峰值 | 起始/最小空闲 | target |
|---|---|---|---|---|---|
| `cargo check --tests --locked -j 6`（旧探针） | exit 0 | 37.5 s | ~1.63 GB | 最小 10.01 GiB | 883 MB |
| `cargo test --no-run --locked -j 6`（旧探针） | exit 0 | 58.1 s | 4.11 GB（3.83 GiB） | 最小 7.03 GiB | 4,396.3 MB |
| `cargo test --locked -j 6`（`dispatch --execute --require-config`） | exit 0；7 个测试通过 | 58.7 s | 5,865.8 MiB | 起始 11,212.1 → 最小 6,988.5 MiB | 3,693.8 MiB |

- `cargo test --no-run` 只是编译测试二进制；真实 `cargo test` 还会运行测试并链接更多内容，峰值可能更高。本脚本的成功校准为 `estimatePeakMiB=5888`（按 `max(peakProcMiB, preFreeMiB-minFreeMiB)` 向上取 64 的倍数）。
- 远端预检自动从 `config.example.toml` 生成 `config.toml`（记录 `sourceTemplate`、`sha256`）后成功运行；验证了"测试配置可自建、不提交"的流程。真实敏感依赖文件仍需用户提供，脚本不会自动搬运。
- 远端 `orca worktree create` 实际分支名带仓库前缀，例如 `refs/heads/<prefix>/offload-<task>`；清理时以返回值为准，不硬编码名字。

## 已验证 / 未验证清单

已实测：

- 本机到远端配对主机的 `orca host list`、`project setups`、`worktree create/rm`、`terminal create/read/close`、`agent launch`、`orchestration send/check/reply`；
- Argus 本机 stdio 概览、远端经由 Orca 终端 stdio（文件重定向方案）、远端新 Claude 窗口中调用 Argus MCP（`get_overview` 返回可用内存/CPU）；
- 远端 PowerShell 终端执行 cargo 编译/测试、读回结果与清理（含一次完整 `dispatch --execute --require-config` 成功与校准入库）；
- 手工 Handoff 回执：必须内嵌明确 `orchestration reply` 步骤，否则只终端打印并 `check --wait` 超时；带步骤时可收到 ACK；
- 离线测试覆盖本脚本的 CLI/route/guard/preflight/dispatch plan/batch plan/handoff plan/sessions/calibration/cleanup 预览与执行闸门/自动清理、被动 hooks（SessionStart/UserPromptSubmit/PreToolUse 与 hooks.json）、`coordinate` 路由、本机执行路径与 `mode=local`、委派上下文防回环、handoff `target=auto` 与登记窗口复用检测、batch `target=auto` 及平台 stub（见 `tests/suites/multi_host.sh`）；
- 清理相关的 Orca 只读探针：`worktree list`、`terminal list`、`agent list`、`worker-list/show` 字段；`cleanup --execute` 的真实删除操作尚未在真机执行（仅 mock 覆盖）。

未自动覆盖 / 边界：

- macOS / Linux 执行（本期不支持；入口为 stub）；本地与远端 Orca 新版本可能改变参数；
- 真实 Claude Code 插件会话中被动 hook 的加载与 PreToolUse 拦截（仅离线执行 hook 脚本与 JSON 结构测试，未在插件重启后的真实会话中验证）；
- 真实双机中 `handoff --target auto` + 登记窗口复用的 ACK 回环、真实远端 `dispatch`/`batch` worker 的委派标记写入（离线 mock 覆盖选择/阻断与标记写入路径，未真机演练新复用流程）；
- 真实批量 `batch --execute` 全体 worker 的端到端（已实现调用与本地 mock 计划，测试未真正启动远端 worker）；
- 真实网络抖动/证书/凭据过期等异常；遇到时以原始错误、`stateFile`、`worktreePath` 上报；
- 真实敏感文件补全流程由用户操作，本脚本只负责阻塞通知，不接触密钥内容；
- Gitea 服务端 master 保护和本地 pre-push hook 需用户自行确认启用，本技能不会自动修改服务器/仓库配置。
