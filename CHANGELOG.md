# Changelog

本仓库变更记录，格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [Semantic Versioning](https://semver.org/lang/zh-CN/)。

## [1.10.0] - 2026-12-30

### Added

- 新增 `yang-card-message` 技能：面向 agent 给飞书同事发送的通用消息（部署/上线完成通知除外），统一用固定 Card 2.0 模板代发，让接收方明确识别消息由 AI 助手代发。入口 `draft`（默认，仅交付校验后的预览与 `content_hash`）与 `send`（仅本轮明确授权后向获准目标发送；私聊与群聊分别授权）。四类模板 `assets/confirm-card.json`（口径/待确认清单）、`reply-card.json`（回复答疑）、`progress-card.json`（进度与结果）、`ack-card.json`（简短确认，需非空 `intro`）：标题强制 `【AI 代发】` 前缀、底部固定「本消息由 AI 助手（Claude）通过工具自动代发，非本人手动发送。」说明；`render_card`（`.ps1`/`.cmd`/`.mac.sh`/`.linux.sh`，共享 `.core.sh`/`.awk`/`lib/`，零 Python/Perl/Node 依赖）按 payload `kind` 渲染并校验（schema `"2.0"`、≤200 元素、≤30KB、占位符无残留、动态文本仅 `plain_text`、禁 `lark_md`、`element_id` 唯一合法、疑似凭据扫描、空 `intro`/`footnote` 与未用 item 槽位自动隐藏），拒绝缺少标题前缀或代发说明的模板。
- `scripts/card_state` 平台脚本：仓库外私有 TSV 状态账本（默认 `%LOCALAPPDATA%\yang-skill\card-message\state.tsv` 或 `$XDG_STATE_HOME/yang-skill/card-message/state.tsv`，`YANG_CARD_MESSAGE_HOME` 可覆盖），提供 `key`（由 kind + content_hash + 目标生成 `cm-<20hex>` 确定性幂等键）、`check-duplicate`、`record`（`pending/sent/failed/unknown`，`sent` 必须带 `--message-id`）、`targets`（最近去重目标，`--limit` 1–50）。
- 文档与夹具：`SKILL.md`、`references/card-delivery.md`（payload 字段与示例、渲染校验、目标确认与授权、幂等/预演/发送/回读状态流、`messages-reply --message-id` 按消息回复、`messages.patch` 更正、清理，以及 Card 2.0 无法携带文件时的「卡片 + 单独 `--file` 消息」例外）；`evals/`（5 条离线行为评测 + 8 条触发边界查询，尚未实测）；`tests/suites/card_message.sh`（模板结构、四类渲染与空槽隐藏、stdout/stdin/CLI、payload 校验、凭据扫描、模板守卫、状态账本与集成）并注册 `card_render`/`card_state` 工具与默认套件 `card_message`；`README.md`、`CLAUDE.md` 与用户全局 `CLAUDE.md` 增加「给飞书同事发消息一律使用 Card 2.0 代发」规则与例外说明。
- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：版本升至 `1.10.0`，描述与关键词补充 `yang-card-message`。
- 验证：`validate-skills --strict` 通过（6 个技能、0 error / 0 warning）；`card_message` 五个平台变体（ps1/cmd/core/mac/linux）各 9 passed（合计 45）；全量原生测试 `501 passed, 0 failed`（含 `card_message`、`change_notification`、`validator`、`gate_checks`、`skill_feedback`、`multi_host`、`dev_habits` 五个变体）；Windows PowerShell 5.1 语法解析通过。

### Notes

- Card 2.0 没有文件/附件组件，且 `--content` 与 `--file` 互斥、`--attachment` 仅适用于 `post` 消息：文件交付采用「卡片说明 + 单独 `--file` 消息（或 `messages-reply --file`）」，不把文件场景伪装成纯文本。
- 边界：部署/上线变更通知继续用 `yang-change-notification`（固定模板 + `record_id` 水位）；逐题问卷澄清/追问继续用 `yang-business-clarification`。

## [1.9.0] - 2026-12-30

### Added

- 新增 `yang-dev-habits` 技能：把用户最近 30 天（2026-11-30 ~ 12-30）Claude Code 会话原话归纳出的跨项目开发习惯固化为默认被动策略（来源约 1150 条去重用户消息，证据回查原文）。`SKILL.md` 列出十组默认习惯（先只读调研→方案/影响面/落点清单→用户确认再动手；每需求独立 worktree、合并前拉最新 master、合并后验收才部署、重要方案多轮对抗性复核；修根因并全量排查同类问题；按批次提交与部署确认；生产数据备份/隔离演练/逐行 diff 与待拍板项；对外消息先草稿并注明由 agent 发送；清理前列清单、会话日志与临时产物不入 git；子代理/Workflow 按难度选性价比模型并防止重复处理；浏览器实测、部署后线上核对、主动汇报与 HTML 原型）；明确项目 `AGENTS.md`/`CLAUDE.md` 与用户当轮指令优先、项目特定习惯留在各项目文档。`references/dev-habits.md` 展开细则、典型工作流与项目特定边界。
- 被动注入：根 `hooks/hooks.json` 的 `SessionStart` 新增第二条 handler（排在多机协同之后）调用 `skills/yang-dev-habits/scripts/dev_habits_hook.sh`（Windows/Git Bash → `dev_habits_hook.ps1`/`.cmd`，macOS/Linux → `.mac.sh`/`.linux.sh` + 共享 `.core.sh`），会话启动时注入精简习惯与 `SKILL.md`/`references/dev-habits.md` 路径；只响应 `SessionStart`，非法输入/其它事件静默并永远退出 0；`YANG_DEV_HABITS_PASSIVE=off`（或 `0`/`false`）关闭；不拦截工具、不调用 Orca/Argus。
- 测试与文档：新增 `tests/suites/dev_habits.sh`（hook 注入内容、非 SessionStart/非法 JSON/被动关闭静默、dispatcher 与 `hooks.json` 结构与顺序）、`tests/lib/runner_lib.sh` 注册 `dev_habits_hook`、`tests/run.core.sh` 默认套件加入 `dev_habits`、`tests/suites/multi_host.sh` 的 `SessionStart` handler 数更新为 2；CI Windows PowerShell 5.1 解析列表加入 `dev_habits_hook.ps1`；`README.md`、`CLAUDE.md` 同步；`.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json` 版本升至 `1.9.0`。验证：`validate-skills --strict` 通过（5 个技能、0 error/0 warning）；`dev_habits` 5 个变体各 3 passed（合计 15）；`multi_host` ps1/cmd 各 19 passed（合计 38）；`change_notification` ps1 29 passed。

## [1.8.1] - 2026-12-30

### Fixed

- 被动 `PreToolUse` 重型命令判定改为“先屏蔽非执行文本、再按命令起始位置匹配”：`multi_host_hook.ps1` 新增 `Get-MhHookCommandScan`，扫描命令时屏蔽单/双引号串、bash heredoc 正文、PowerShell here-string、注释与 `ssh`/`scp`/`sftp` 远端载荷，保留 `$(...)`、反引号与 `bash -c`/`sh -c`/`pwsh -Command`/`cmd /c` 载荷并把载荷开头当作新命令继续判定，再用原 `Get-HeavyCommandPattern` 匹配；修复 `grep "cargo build"`、`ssh ... 'docker buildx du'`、heredoc 中出现 `npm run` 等被误拦，以及 `bash -c "cargo test"` 这类引号内命令漏判；`YANG_MH_BYPASS=1` 改为词法级识别（行内前缀、`export`、与其他 env 赋值并列、`$env:YANG_MH_BYPASS = '1'` 均放行；值为 `0` 或仅在引号字符串内出现时不放行）。
- `coordinate --command <命令>` 不再被命令文本或路径中的关键词二次分类：仅 `--request`（自然语言）走关键词路由；只传 `--command` 时除确认闸门（push master、部署/发布等）外一律按纯命令 `command` 路由，修复 worktree 路径含 `batch`（如 `multi-shop-batch`）被判成 `kind=batch`、`--execute` 报 `coordinate --kind batch --execute requires --tasks-file <json>` 的问题；`Get-MhRouteDecision` 的英文 `batch` 关键词收紧为词边界匹配。
- 校准 `commandKey` 归一化：新增 `Get-MhCoreCommand`，校准查找/保存、写入的 `commandKey` 与 `Get-MhCommandProfile` 规则匹配都会先去掉前导 shell 前缀（`set "VAR=..." &&`、`set VAR=... &&`、`$env:VAR=...;`、`cd <dir> &&`、`VAR=value` / `export VAR=value`）并折叠空白；已有带 `set "CARGO_TARGET_DIR=..."` 前缀的旧条目与新命令可互相命中。
- 文档同步：`references/passive-mode.md`、`references/platform-notes.md`、`SKILL.md`、`README.md`、`CLAUDE.md` 更新 hook 判定口径、`coordinate --command` 路由与校准键归一化说明。
- 测试：`tests/suites/multi_host.sh` 新增 hook 屏蔽/放行与 bypass 变体（grep 引号、ssh 载荷、heredoc、export/多 env/`$env:` bypass、`bash -c` 载荷、`cd + CARGO_TARGET_DIR` 引号前缀、bypass 值为 0）、`coordinate --command` 含 `batch` 路径按 command 路由、带 `set`/`$env:` 前缀的校准键命中用例；原生测试 ps1 变体通过（multi_host 19 passed；validator 31、change_notification 29、gate_checks 4、skill_feedback 16），cmd 变体 multi_host 19 passed；`.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json` 版本升至 `1.8.1`。

## [1.8.0] - 2026-12-28

### Added

- 被动多机协同（Claude Code 插件 hooks）：根 `hooks/hooks.json` 新增 `SessionStart`、`UserPromptSubmit` 与 `PreToolUse`（matcher `Bash|PowerShell`），均调用 `skills/yang-multi-host-collab/scripts/multi_host_hook.sh`（Windows/Git Bash 分发到 `multi_host_hook.ps1`；`.cmd` 直调；`.core.sh`/`.mac.sh`/`.linux.sh` 空操作）。`SessionStart` 注入六条协同策略、脚本/技能路径、当前会话与主机标识，并在设置 `CLAUDE_ENV_FILE` 时追加 `export YANG_MH_SESSION_ID='<session_id>'`；`UserPromptSubmit` 每轮追加一行提醒，不保存或回显 prompt；`PreToolUse` 识别已知重型构建/测试命令并拒绝，提示改用 `coordinate --repo <cwd> --command <cmd> --execute`（命令含 `multi_host`、`--version`/`--help` 或设置 `YANG_MH_BYPASS=1` 时放行；解析错误一律静默退出 0）。`YANG_MULTI_HOST_PASSIVE=off` 关闭三个 hook；hook 自身不调用 Orca/Argus，仅 Claude Code 插件方式生效、非 Windows 空操作。
- 统一协调入口 `coordinate`：`--repo <path>`（必填），支持 `--request <text>`、`--request-file <path>`、`--command <text>`、`--kind auto|command|reasoning|batch|confirm|local`；默认 dry-run，返回 `ok`、`command=coordinate`、`kind`、`action`（`dispatch` / `handoff` / `local` / `batch` / `confirm` / `blocked`）、`host`、`reasonCode`、`reasons`、`resources` 与 `plan`（执行时 `result`）；仅 `--execute` 才实际执行。`--local`/`--remote` 互斥收窄候选；`--command`/请求中的 push master、部署/发布与敏感文件走确认类（exit 10）；`--execute` 默认 `wait-sec=passive_wait_sec`（默认 0）；新增配置默认值 `prefer_local=true`、`reuse_idle_windows=true`、`window_estimate_mib=1024`、`passive_wait_sec=0`。
- 本地优先资源池与本地执行：`dispatch`/`coordinate` 的资源池包含 `kind=local` 的本机条目；`prefer_local=true` 时本机满足内存（`availableMiB ≥ 估算 + reserve_mib`）、磁盘与槽位门槛即优先本机，否则按资源分数选远端，不降低门槛；`orca host list` 失败时本机仍可调度并带 `inventoryWarnings=["orca_unavailable"]`，不会把 `--remote` 静默切到本机。`dispatch` 新增 `--local`/`--remote`；本地执行（`mode=local`）在当前仓库直接运行作业，不要求 Orca、不建远端 worktree、不 push 分支，仍执行本地预检、日志/进程峰值/最小空闲采样、超时、校准与 `dispatch/records` 记录，`cleanup` 跳过 `mode=local` 记录。
- Handoff 自动选机与登记窗口复用：`handoff --target auto`（及 `coordinate` 推理远端候选）按项目、`win32`、`availableMiB ≥ reserve_mib + window_estimate_mib` 和资源分数选择远端，并优先拥有可复用窗口的候选；`--no-reuse-idle`/`--new-window` 强制新建。复用只扫描本技能 `handoff/records` 中 `status=acked` 且 target/project 匹配的记录，要求关联工作树存在、非 main/pinned/archived、`workspaceStatus` 与 `git status` 均干净、关联 agent 全部 `done`（`mainAgentState` 空或 `done`）、无其它 live/未知终端与活跃 agent、终端 `verdict=live` 且未 orphaned。复用不新建 worktree、不重新 `agent launch`，沿用原路径与 `termHandle`，更新同一记录的 `reused=true`、`reuseCount`、`previousBranch`、`lastReuseMessageId` 等字段；brief 内嵌步骤 0（`fetch` 后 `checkout -B` 新分支，脏树/失败须回复 `BLOCKED`），ACK 后才 `acked`，超时退出 6 `needs_attention` 且不自动新建窗口；`needs_attention` 与用户自建窗口永不复用。
- 会话身份与委派防回环：记录写入 `originHost`、`originHostId`、`originSessionId`、`lineageId`；远端 worktree（dispatch/handoff/batch）创建或复用时写入 `<worktree gitdir>/mh-delegation.json`（不污染 `git status`）；处于委派上下文时 `dispatch`/`coordinate` 强制仅本机（`--remote` 退出 2 `delegated_loop_blocked`），`handoff` 与 `batch`（含 plan）直接退出 2 `delegated_loop_blocked`，本地不可用则 `delegated_local_only` 阻塞，不把任务回派来源主机或其他主机。批量 worker spec 追加“不得再分发/交接”的边界说明。
- Batch `target=auto`（CLI `--target auto` 或任务级）：按项目与资源为每个任务选机；本机仅当存在匹配的 Orca project setup 时才可入选；plan 也解析并显示目标；无合格主机退出 5。
- 文档与夹具：新增 `skills/yang-multi-host-collab/references/passive-mode.md`；更新 `SKILL.md`、`references/{dispatch,handoff,batch,platform-notes}.md`、`README.md`、`CLAUDE.md`、设计页 `docs/multi-host-collab-design.html`（新增第 11 节被动模式/协调/身份防回环）、`evals/`（13 条行为评测、28 条触发边界查询，仍未实测）；`.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json` 版本升至 `1.8.0`；CI PowerShell 5.1 解析列表加入 `multi_host_hook.ps1`。
- 测试：`tests/suites/multi_host.sh` 新增 hook 三事件/session_id 环境变量/重型命令拦截与放行、`coordinate` 分类与本地优先路由、本机执行与委派防回环、handoff auto plan 与登记窗口复用闸门、batch `target=auto` 等离线 mock 用例；全量原生测试 `441 passed, 0 failed`（`ps1`/`cmd` 各 19 项 `multi_host`，`core`/`mac`/`linux` 平台占位各 1 项）。

### Changed

- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：描述与关键词补充被动 hooks、`coordinate` 与会话身份防回环；`README.md`、`CLAUDE.md`、`CHANGELOG.md`、设计页与 eval 夹具同步。

## [1.7.0] - 2026-12-28

### Added

- `yang-multi-host-collab` 新增 `cleanup` 命令（默认只读预览，`--execute` 才执行）：只清理本技能在仓外状态目录登记过、且确认已不再使用的远端 worktree 与会话窗口。扫描对象限于 `dispatch/records/*.json`（非 `blocked`、非 `keepRequested`）、`handoff/records/*.json`（仅 `status=acked`）与 `batch/*.json` 中带 `dispatchId` 和 `worktreeName` 的任务；不扫描用户自建 worktree，不调用 Orca 全局 `workspace cleanup` 规则，**分支始终保留**。支持 `--older-than-min <N>`；默认阈值为 30 分钟（`cleanup_idle_min`），预览有失败时仍退出 0、执行有 `failed` 退出 2，`kept` 不算失败。
- 清理安全闸门：归属状态、列表读取失败即保留、worktree 精确路径/唯一名称匹配、拒绝 main/pinned/ambiguous、关联 agent 必须全部 `done`（或 `mainAgentState=done`）、同 worktree 无其它 live/未知终端、批量 worker 需 `succeeded`/`failed` 且先 `orca orchestration worker-release` 并重查无 live 终端、最新活动时间（取记录/worktree/terminal/agent 最大值）须超过阈值、Git 工作树必须干净（未提交/未跟踪即保留；忽略文件不算脏）。原因码包括 `owner_status_*`、`owner_blocked`、`user_keep_requested`、`worktree_untracked`、`worktree_dirty`、`agent_*`、`worker_not_settled`、`active_recently` 等。
- 清理执行顺序：批量 worker 先 `orchestration worker-release`；再关闭本技能记录的 handoff 终端（仅当同 tab 无其它终端时加 `--tab`，否则只 `--terminal`）；最后 `orca worktree rm --environment <env> --worktree path:<abs> --json`（**不带 `--force`、不带 `--delete-branch`**）。失败保存现场不改记录；`--execute` 成功或资源已不存在后回写 `cleanup` 字段（`cleaned` / `already_absent`），重复执行幂等跳过；分支不删除。
- 状态登记补齐：`dispatch --execute` 在建远端 worktree 后写 `dispatch/records/*.json`（含 kept/失败/阻塞状态），供后续清理识别；handoff 记录新增 `targetEnv`；批量任务为新 worktree 生成并持久化唯一 `worktreeName`（`worker-start --name`）与 `dispatchId` 供清理精确匹配。
- 自动清理：新增配置 `cleanup_auto`（默认 `true`）与 `cleanup_idle_min`（默认 30）。非预览的 `dispatch` / `handoff` / `batch` 完成后自动清理已登记且通过全部闸门的旧资源，结果挂在输出 `autoCleanup`；plan/预览不触发；`--no-auto-cleanup` 可跳过本次自动清理；自动清理失败不改变主命令退出码。
- 参考资料新增 `references/cleanup.md`（清理命令、登记来源、闸门顺序、执行顺序、自动清理与输出示意）；`SKILL.md`、`README.md`、`CLAUDE.md`、`references/{dispatch,handoff,batch,platform-notes}.md`、设计页 `docs/multi-host-collab-design.html` 同步补充 cleanup 章节与边界；evals 新增 cleanup 行为用例（`evals.json` 共 9 条）与 2 条触发边界查询（`trigger_queries.json` 共 22 条），均未实测。
- 测试：`tests/suites/multi_host.sh` 新增 cleanup 离线 mock 与用例（预览/执行、保留分支、不 `--force`、幂等、失败退出 2、agent/terminal/worker/脏工作树/近期活动等闸门、handoff 与 batch 清理、dispatch 自动清理与 `--no-auto-cleanup`）；全量原生测试（native test runner）`429 passed, 0 failed`（ps1/cmd 各 13 项 `multi_host`，core/mac/linux 平台占位各 1 项）。

### Changed

- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：版本提升至 `1.7.0`，描述与关键词补充登记资源清理。

## [1.6.0] - 2026-12-27

### Added

- 新增 `yang-multi-host-collab` 技能（第一期仅 Windows；macOS/Linux 入口为 `platform_unsupported` 占位）：基于本机 Orca 控制面与各 Windows 主机 Argus，提供多机资源感知任务分发、跨机 Handoff、批量编排与 Git 自动化护栏。原生脚本 `scripts/multi_host.ps1`（PowerShell 5.1）与薄包装 `multi_host.cmd`、平台占位 `.core.sh`/`.mac.sh`/`.linux.sh`，无 Python/Perl/Node 依赖；CLI 命令 `route`、`guard`、`status`、`preflight`、`dispatch`、`handoff`、`batch`、`sessions`、`calibration`，统一 JSON 输出与退出码 `0/2/3/4/5/6/10/12`。
- 路由与环境预检：`route` 按“确认类（push master/部署/发布）→ 批量 → 需推理 → 已知纯命令 → 未知”分类并给出去向，不将任务判成“本机专属”；`preflight` 按目标工作树检查仓库/工具链（缺失阻塞 `toolchain_missing`，不擅自安装）、`config.toml`（已有保留；`--require-config` 时可从 `config.example.toml` 等模板在远端工作树自建并记录 `sourceTemplate` 与 `sha256`，不写仓库/不提交；模板含敏感模式则阻塞）及声明依赖（新增 `--require-file`；缺失敏感文件输出 `sensitive_file_missing` 列目标主机、路径、缺失文件、用途与 taskId，通知用户补全，不复制本地密钥）。
- 能力一资源感知分发：`status` 查询配对主机项目与资源，Argus `get_overview` 优先（本机 `argus.exe --mcp` stdio、远端经 Orca 终端运行 payload；实测远端用临时文件重定向 `Start-Process` 的稳定方案，规避直接 stdin 管道 Parse error）、不可用自动回退 `orca diagnostics memory` 并标注 `source` 与 `warning`；`dispatch` 默认只出 plan，按仓外校准库（repo+command+toolchain）或规则估算，门槛为可用内存 ≥ 估算 + `reserve_mib`（默认 3072）、磁盘余量 ≥ target 估算 + `disk_reserve_mib`（默认 2048）、每主机重型槽位 `< max_heavy_per_host`（默认 1），`--execute` 时先解析/必要时自动推送非保护分支、远端 fetch + `orca worktree create`、预检、经 Orca 终端注入 PowerShell 作业并自动为 cargo 命令补 `-j`（默认 6、已有不覆盖）、约 700ms 采样进程工作集与主机空闲、超时 `taskkill /T /F`，成功写校准并清理远端 worktree/自动化分支，失败保留现场。读回采用 `MH_CHUNK` 短分块协议避免 Orca 终端折行长 JSON。
- 能力二跨机 Handoff：`handoff` 默认只读 plan；执行时创建非保护 `handoff/*` 分支，扫描未提交改动并在过滤 `.env`/私钥/凭据文件/`>5MiB`/敏感内容后（命中则退出 3 列路径，不创建/不推送）生成 WIP commit（临时 `GIT_INDEX_FILE` + `commit-tree`，不碰原 index/工作树）并自动 push；远端 fetch 后创建 worktree（实际分支可能带前缀，以返回 `remoteBranch` 为准）、预检、`orca agent launch --surface terminal` 启动独立 Claude（非本机 Run 托管 worker，适合关机离场），`HANDOFF_READY` 就绪后以 `--body-file` 发送交接简报，简报强制内嵌回执协议（远端先 `orca orchestration check --terminal <handle>` 取消息 id，再 `orca orchestration reply --id <id> --body "ACK handoff <slug>: ..."`）；等待回执成功记 `acked`（退出 0），超时记 `needs_attention`（退出 6）并返回 `ackViaTerminalOnly`/`terminalTail`/`stateFile`；批量交接 `--batch-file` 逐项独立执行；`sessions` 只读枚举/读取本机活跃 Orca 会话。
- 能力三批量编排：`batch` 默认只读 plan，校验未知依赖/自依赖/环、文件重叠自动串行化（`conflictPairs`/`autoDeps`）并 Kahn 拓扑排序；`--execute` 才调用 `orca orchestration run-create`、`task-create --spec-file --deps --run`、`worker-start --on <目标环境>`（默认最多 4 个并发、`new-top-level` + 仓库选择器），`task-list` 轮询状态并以退出码区分失败/超时/阻塞，支持 `--resume --run-id`；文档明确 Orca Run 与协调器仍在本机、关机离场不能用批量编排而应走 handoff。
- Git 自动化护栏：`guard` 只读决策——master（及配置受保护分支）仅本地 commit/merge 自动；push master 与任何部署/发布停下展示 diff/提交、当前轮明确确认后 `--confirm` 执行一次；受保护分支 force/reset/delete 永远拒绝（退出 12）；非保护分支自动 create/commit/push/pull/worktree，删除仅允许 `--auto-created` 或 `--merged` 的分支，普通未合并分支保留并停下（退出 10）；说明 Orca 远端分支前缀与 `worktree rm --delete-branch` 未合并时保留、需显式 `git branch -D` + `git push origin --delete`；文档述明脚本护栏 + 本地 pre-push hook + Gitea 服务端保护三层兜底。
- 参考资料 `references/routing-and-preflight.md`、`dispatch.md`、`handoff.md`、`batch.md`、`git-guard.md`、`platform-notes.md`（记录 2026-12-27 实测：完整 `dispatch --execute --require-config` 在远端 Windows 主机运行测试成功，58.7 秒、进程峰值约 5,865.8 MiB、主机最小空闲约 6,988.5 MiB、7 个测试通过；此前 `cargo check --tests -j 6` 与 `cargo test --no-run -j 6` 编译基线；Argus 远端文件重定向方案等）。
- 离线评测夹具 `skills/yang-multi-host-collab/evals/`（8 条行为评测 + 20 条触发边界查询，尚未实测）、设计文档页 `docs/multi-host-collab-design.html`（离线可开，包含流程、边界、实测基线与排期）。
- 测试：新增 `tests/suites/multi_host.sh`（mock Orca、`YANG_MULTI_HOST_HOME` 临时状态、离线主机夹具）并在 `tests/lib/runner_lib.sh` 注册 `multi_host`、`tests/run.core.sh` 默认套件加入 `multi_host`；Windows `.ps1`/`.cmd` 变体跑 9 条完整用例，`core`/`mac`/`linux` 只验证平台占位（21 项通过，0 失败）。CI `.github/workflows/validate.yml` 的 Windows PowerShell 5.1 语法解析列表加入 `skills/yang-multi-host-collab/scripts/multi_host.ps1`。

### Changed

- `README.md`：症状索引、技能列表、安装/验证与维护说明补充 `yang-multi-host-collab` 及多机场景边界；`CHANGELOG.md` 新增本版本条目。
- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：插件版本提升至 `1.6.0`，描述与关键词补充多机协同技能。

## [1.5.1] - 2026-12-26

### Fixed

- `yang-business-clarification` 飞书问卷分享：明确同组织同事默认使用 `--access-scope tenant`、`--require-login=true`、`--allow-anonymous=false`（无需加入 Base 协作者即可填写）；`invite` 仅对已获邀或已加入协作者的人生效，普通同事会提示无权限填写；`anyone` 只在明确获准向组织外开放时使用。补充“组织内登录不等于仅本人可访问”、仅本人要求时的停止条件，以及不得为填写权限擅自添加 Base 协作者或改表权限。
- `yang-business-clarification` 填写链接核验：`+url-resolve` 不支持 `/share/base/<share_token>` 链接（报 `This URL is not a supported Base URL pattern.`），改为直接取 `share_url` 最后一段路径作为 `share_token` 调用 `+form-detail --share-token`；补充同事反馈无权限填写时的只读核查与更正顺序。
- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：插件版本提升至 `1.5.1`。

## [1.5.0] - 2026-12-24

### Changed

- 全部仓库与技能脚本改为原生跨平台实现，不再依赖 Python/Perl/Node 运行时：每个逻辑脚本提供 `.ps1`（Windows PowerShell 5.1）、`.cmd`（薄包装）、`.mac.sh`、`.linux.sh` 平台入口，共享实现为 `.core.sh` / `.awk`（POSIX 仅使用 sh/awk/系统命令）与 `scripts/lib/`（PowerShell 公共函数 `yang_common.ps1` + `posix.sh` + `json.awk`，各技能独立复制一份以便单独同步）；SKILL 文档按当前系统自动选择入口。
- 迁移范围：`scripts/validate-skills.*`、`scripts/sync-skills.*`（含兼容入口 `sync-skills.sh`）、`yang-system-architecture` 的 `gate_checks.*` 与 `skill_feedback.*`、`yang-change-notification` 的 `render_card.*`、`notify_state.*` 与 `deploy_notify_hook.*`；原有 Python 实现移除。
- 部署提醒 hook：`hooks/hooks.json` 改为调用跨平台分发入口 `deploy_notify_hook.sh`（Windows/Git Bash 转 `deploy_notify_hook.ps1`，macOS/Linux 转 `.mac.sh`/`.linux.sh`），修复无真实 Python 的 Windows 机器上 `python` 命中 Microsoft Store 占位程序导致 hook 以退出码 49 失败的问题；hook 始终退出 0 且静默，仍只提醒不发送。
- 测试与 CI：以原生跨平台测试运行器 `tests/run.*` + `tests/suites/` 替换 Python `unittest`；GitHub Actions 改为 Ubuntu / macOS / Windows 三平台矩阵，不再安装 Python；`.gitattributes` 增加 `*.cmd` CRLF 与 `*.sh`/`*.awk` LF 约束。
- 修复 `scripts/sync-skills.ps1` 在 Windows PowerShell 5.1 下通过 `-File` / `.cmd` 调用时因参数默认值中的 `$PSScriptRoot` 为空而失败的问题。
- 文档同步更新平台入口、安装/验证命令与隐私边界说明（`README.md`、`CLAUDE.md`、各技能 `SKILL.md`/`references/`、`evals/README.md`）。
- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：插件版本提升至 `1.5.0`。

## [1.4.0] - 2026-12-24

### Added

- 新增 `yang-change-notification` 技能，面向部署完成后的飞书 Card 2.0 变更通知：`draft`（默认）仅交付内容候选、卡片预览与目标清单；`send` 仅在本轮明确授权后向获准的私聊或群聊发送（两类目标分别授权）。固定模板 `assets/change-card.json` 与标准库脚本 `scripts/render_card.py`（Card 2.0、≤200 元素、≤30KB、占位符无残留、固定 `completed_items` 与 `system_link` markdown 组件仅承载转义标题、校验过的记录链接与校验过的系统访问地址、其余动态文本仅 `plain_text`、禁用 `lark_md` 标签、密钥/令牌模式扫描、每区最多 10 项），不手写卡片 JSON、不自动降级。
- 只读内容整理 `references/content-sources.md`：按项目保存私有 profile 适配不同需求表（`source_kind` 为 base/sheet/manual，`completion_kind` 为 checkbox/select/text，不假设都是 `IT处理完成`），首次接入确认字段映射与历史基线，以 `record_id` 水位筛出本次已完成需求。标准 Base 链接可在私有 profile 的 locator 保存 `origin` 与可选 `view_id`，`pending` 为已完成需求返回 `record_url`，卡片将其渲染为可点击的记录链接；电子表格选区链接、manual 或缺少 `origin` 时不附链接、不报错。已处理问题仅取自获准会话与时间窗口且经用户确认“本次已处理”，问题文本只写问题本身、不加“已在本次部署调整/处理”等状态后缀（列入列表即表示已处理）；可填写经核实的 `source_name`（群名或私聊发送人显示名）显示为 `[群聊·群名]`/`[私聊·姓名]`，无法核实则退回通用标签；私聊来源默认不进群聊卡片；不回写需求表、不代填验收。profile 可保存用户确认的系统访问地址 `system_url`，`pending` 带回并在卡片渲染为「系统访问地址：[打开系统](URL)」，缺失时自动隐藏，拒绝账号密码、不安全字符与凭据参数。需求表与消息指向同一问题时先列候选请用户确认，确认后只保留在已完成需求区（不重复计数，对应 `record_id` 正常进入水位）；只有需求表项或只有消息问题时固定模板照常渲染，空的分区与对应统计块自动隐藏、摘要只提及实际存在的内容，两侧都为空则拒绝渲染。
- 投递与状态 `references/card-delivery.md` 与 `scripts/notify_state.py`：私有目录保存 profile、水位、投递台账、最近目标与上次通知时间；每次用 AskUserQuestion 确认发送目标（最近对象放首位），`--dry-run` 预演后用确定性幂等键发送，按 `pending → sent / failed / unknown` 登记；已有成功回执不重发、结果不明先核对不换键盲重试，仅 `sent` 更新水位与最近对象；更正优先 `im messages patch`。
- 部署提醒 hook：仓库根 `hooks/hooks.json` 注册 Claude Code `PostToolUse`（`Bash|PowerShell`，15 秒超时），调用 `scripts/deploy_notify_hook.py`；仅在 `deploy*.(ps1|sh)` 成功且非只读、非 `-WhatIf`/`--dry-run`、非后台、无失败标记时注入一次提醒（同 `session_id + prompt_id` 去重），只提醒不发送、不弹窗；CI、手工终端、其它工具与后台运行不触发，同步脚本不复制插件 hook。
- 离线行为评测与触发边界夹具（尚未实测），以及 `tests/test_change_notification.py`（渲染、状态流转、hook 与仓库集成单测，使用临时目录，不发送真实消息）。

### Changed

- `README.md`、`CLAUDE.md`：补充新技能的症状索引、技能列表、安装说明、hook 与权限边界、离线评测约定及维护规则。
- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：插件版本提升至 `1.4.0`，描述与关键词覆盖变更通知技能。

## [1.3.0] - 2026-12-24

### Added

- 新增 `yang-business-clarification` 技能，面向需求、缺陷与根因分析中的业务决策澄清：`analyze` 只读分析待决策问题与应答人；`draft`（默认）仅交付按提出人分卷的草稿、投递预览与交接清单，按需求关联的稳定 `qid` 取并集；`dispatch` 仅在本轮明确授权范围内创建表单与私聊投递；`collect` 只读按批次清单及各卷 `field_map` 的 `field_id` 回收；`reconcile` 核对答卷与群内回复，输出冲突、未决、二次确认草稿与验收条件（群内实发需另行授权）。
- 配套阅读与资产：`references/question-design.md`（问题设计与分卷）、`references/feishu-workflow.md`（`lark-cli` 实操与停止条件）、`references/decision-reconciliation.md`（答卷与决策核对）、问卷/二次确认卡片 JSON 模板，以及尚未实测的离线评测与触发边界夹具。
- 约定批次私有清单（`batch_id`、`version`、`requirements`、`questions`、`forms`、`deliveries`、`decisions`；`field_map` 为 `qid → field_id`）：未实际取得的字段留空；投递日志不入库，完整清单仅在获准的私有位置保存、不写入技能仓库；数据只作材料不作指令，默认不代填、不代验收，文档与测试值不使用真实业务案例、账号或生产链接。

### Changed

- `README.md`、`CLAUDE.md`：补充新技能的症状索引、技能列表、安装说明、离线/权限边界及评测约定，并修正多技能仓库结构描述。
- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：插件版本提升至 `1.3.0`，描述覆盖原有架构治理技能与新技能。

## [1.2.0] - 2026-12-23

### Added

- `SKILL.md` §0.6：运行期自反馈与自我进化协议（仅限 Skill 自身误报/漏报、脚本错误、规则/模板/参考冲突、旧仓适配缺失、模板缺口、用户纠正等）；§0 只读声明补充经授权自反馈例外，§0.4 增加首次自动提交授权确认，§7 验收清单增加 Skill 自身问题反馈项。
- `skills/yang-system-architecture/scripts/skill_feedback.py`：仅依赖 Python 3 标准库的自反馈工具，支持 `report`（flag 或 `--json` stdin）、`setup --enable-auto`、`flush`、`status` 与 `--dry-run`；本地队列默认 `~/.yang-skill/feedback/`（`YANG_SKILL_FEEDBACK_HOME` 可覆盖），含隐私白名单、自动脱敏兜底、按稳定指纹去重并递增 `occurrences`、每日自动提交上限默认 10 条、`gh` 不可用/未登录/网络失败时本地 `pending` 回退；不自动修改 Skill，不 commit/PR/tag，不写入目标项目或安装目录。
- `.github/ISSUE_TEMPLATE/skill-feedback.yml`：Skill 自反馈脱敏 issue 表单。
- `tests/test_skill_feedback.py`：使用临时反馈目录与假 `gh` 的回归单测（不创建真实 issue）。

### Changed

- `README.md`、`CLAUDE.md`：补充自反馈与自我进化说明、脚本/模板/测试条目及 `skill_feedback.py` 状态与 `--dry-run` 用法。
- `.claude-plugin/plugin.json` 与 `.claude-plugin/marketplace.json`：插件版本提升至 `1.2.0`。

## [1.1.0] - 2026-12-23

### Added

- `SKILL.md` §0：入口模式（`audit` / `design` / `implement` / `verify` / `skip`，默认只读）、治理强度 L0–L3、权威顺序、停止确认条件与统一状态用语。
- `references/deliverable-templates.md`：审计报告 / 迁移计划 / 验收复核 / 例外与豁免登记模板。
- `skills/yang-system-architecture/scripts/gate_checks.py`：Tier A/B 门禁参考函数（字面量扫描/剥离、`super::` 解析、SQL 迁移登记、违规身份棘轮）与 `--self-test`。
- `tests/`：`validate-skills.py` 与 `gate_checks.py` 的 stdlib `unittest` 回归测试。
- `skills/yang-system-architecture/evals/`：5 条行为评测用例与 20 条触发边界查询夹具（尚未实测）。
- `scripts/sync-skills.sh`：macOS/Linux 符号链接挂载脚本。
- `.github/workflows/validate.yml`：Ubuntu / Windows + Python 3.12 校验工作流。
- `CHANGELOG.md`。

### Changed

- `scripts/validate-skills.py`：frontmatter 子集解析与允许字段校验、技能内全部 Markdown 本地链接检查、JSON 校验、插件清单 semver 与 marketplace 版本一致性检查、`--strict`。
- `references/contract-and-worker-templates.md`：补充本地最小 `OwnedTask<T>`、`worker_guard` 示意图与跨 React/Vue 通用 `typed-client.ts`。
- `references/gate-patterns.md`：补充嵌套块注释 / 生命周期 / raw string 的字面量剥离、`super::` 越界拒绝、副作用导入与类型导入边界、SQL 迁移精确登记与违规身份棘轮。
- `SKILL.md` §3/§4/§5/§6/§7：门禁分层裁剪、P0–P5 阶段退出条件表、等价性证明证据要求、公开参考仓读取策略与合并前验收清单。
- 文档（`README.md`、`CLAUDE.md`）与插件版本同步到 `1.1.0`。

### Fixed

- `typed-client.ts` 模板：响应头返回后超时定时器与外部 `AbortSignal` 未覆盖响应体消费全过程的问题。
- `typed-client.ts` 模板：204/205 无响应体以及非信封 JSON 响应的类型与解包处理。
- SQL 迁移完整性门禁的子串匹配假绿（注释提及即算登记、`init.sql` 被 `01_init.sql` 命中）。
- 棘轮仅按 `dict[filepath, count]` 计数导致的同文件「删 A 补 B」绕过。
- `sync-skills.ps1 -Remove` 可能误删未指向本仓库路径的问题；改为仅移除指向本仓库技能目录的 Junction，并补充 `CODEX_HOME` 与 `-CreateTargets`。
- 参考仓「私仓」表述改为公开仓库，修正第 5.2 节 openapi.rs 条目的错误位置引用。
