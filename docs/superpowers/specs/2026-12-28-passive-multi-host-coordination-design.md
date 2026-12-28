# 多机协同被动生效与资源协调设计

- 日期：2026-12-28
- 范围：`yang-skill` 插件内的 `yang-multi-host-collab` 技能及其 Claude Code 插件 hooks
- 状态：待确认

## 1. 意图与问题

`yang-multi-host-collab` 目前的资源调度、跨机 Handoff、批量编排与清理都必须由用户主动说出相关意图，或模型恰好从技能描述中命中触发条件才会加载。用户要求把它改为**每次会话默认生效**的资源协调层：

- 每次会话、每个请求都自动判断资源占用与执行位置，不需要用户点名“多机 / 分发 / Handoff”；
- 不占资源的操作留在本机；
- 所有主机（**包含本机**）都是资源池的一部分；本机与远端都可以时优先本机，本机忙或资源不足时再分到远端；
- 需要远端 Claude 窗口时，**只复用本技能登记且空闲的窗口**，没有合适的才新建；
- 纯命令与远端窗口的创建/复用自动执行；`master` 推送、部署、敏感文件缺失等原有确认闸门保持不变。

## 2. 已确认口径

来自 2026-12-28 的用户确认：

1. 自动化边界：**纯命令和远端窗口都自动执行**，不再逐次等用户确认；`master` 推送、部署/发布、敏感文件缺失仍停下等当前轮确认。
2. 窗口复用：**只复用本技能登记的窗口**；不得复用用户自建窗口或 Orca `chat` 会话。优先复用，必要时新建。
3. 资源池：**本机也是资源**；不能只检查远端主机。所有操作综合资源协调，不占资源的优先本机；占资源的按资源分配；都可以时优先本机。
4. 方案形式：**方案 A**——Claude Code 插件 hooks 做常驻被动注入 + 扩展现有 `multi_host` 脚本；不新增 MCP、不新增常驻后台进程/服务。
5. 不改变现有规则：`cleanup` 只清本技能登记资源、默认空闲 30 分钟、`cleanup_auto` 默认开启、永远保留分支、不带 `--force`；Git 护栏、敏感文件处理、非保护分支自动化和确认闸门全部延续。

## 3. 目标、非目标与反目标

### 目标

- 在已安装插件并启用插件的 Claude Code 会话中，无需显式触发即可获得多机协同策略。
- 重型命令在本机/远端之间做统一资源选择；本机合格时优先本机，否则远端；本机与远端都不合格时报告原因，不偷偷降低门槛。
- 需要远端 Claude 窗口时优先复用本技能登记的空闲窗口；没有才走原有新建流程。
- 被动策略不调用 Orca/Argus 做阻塞式探测，不把网络/进程启动延迟加到每个 hook 上。
- 保持零 Python/Perl/Node 运行时依赖、跨平台脚本约定（Windows PowerShell 5.1 / cmd；macOS/Linux 入口保持 `platform_unsupported`）。

### 非目标

- 不做常驻后台守护进程/Windows 服务，不在无 Claude Code 会话时主动轮询调度。
- 不改写其他 Agent 工具（Codex/Gemini/Antigravity）的注入机制；它们仍依赖技能描述触发。
- 不自动改用户自建 worktree、Orca `chat` 会话、Orca 全局 `workspace cleanup` 规则。
- 不改 `master` 推送、部署/发布、敏感文件、`force/reset/delete` 的确认或拒绝策略。
- 不自动安装缺失工具链、不自动复制本地密钥、不自动降低内存/磁盘/槽位门槛。

### 反目标（做了也算失败）

- 因 hook 注入导致每个 Bash/PowerShell 调用明显变慢，或 hook 失败阻断正常工具调用。
- 把重命令在模型忽略提示时仍直接在本机执行（违反“所有操作综合资源协调”）。
- 复用/清理了不是本技能创建的窗口、worktree 或分支。
- 每次请求自动把用户 `master` 推送、部署或敏感配置外传。

## 4. 方案对比与选择

### 方案 A（已选）：插件 hooks 注入 + 扩展 `multi_host`

- Claude Code 插件 `hooks/hooks.json` 新增常驻事件，每次会话自动注入策略；
- `multi_host` 补齐“本机入池且优先、本地执行路径、统一协调入口、已登记空闲窗口复用”；
- 无后台进程、无新 MCP、无运行时依赖；改动可离线测试。
- 代价：仅 Claude Code 生效；需要维护 hooks 脚本与其测试；模型仍需按注入的策略调用命令（重型命令用 PreToolUse 硬门兜底）。

### 方案 B：只改技能描述或全局 `CLAUDE.md` / `AGENTS.md`

- 无需 hooks 与脚本改动；
- 但技能描述只在语义命中时加载，全局指令文件需要手工维护、不能随插件分发，也无法在工具调用前硬拦截本地重命令，不能保证“每次被动生效”。

### 方案 C：常驻后台协调器

- 后台进程持续轮询 Orca/Argus 并主动调窗口/派任务；
- 覆盖无会话场景，但需要新增常驻进程、服务安装、权限、状态持久化与故障处理，超出本次“每次请求被动生效”的需求，且给用户增加常驻资源负担。

选择 A。

## 5. 运行模型

### 5.1 被动注入（Claude Code 插件 hooks）

在仓库根 `hooks/hooks.json` 中新增三个事件，保留现有 `PostToolUse` 部署提醒不变：

| 事件 | 注入/动作 | 说明 |
|---|---|---|
| `SessionStart`（不设 matcher，覆盖 startup/resume/clear/compact/fork） | `additionalContext` 注入完整“常驻多机协同策略”+ 解析出的脚本入口路径 | 每次会话开始、恢复、清屏、压缩后重新注入；纯本地、无 Orca/Argus 调用；`timeout` 10 秒。 |
| `UserPromptSubmit` | `additionalContext` 注入很短的一行提醒（资源协调规则生效；重任务先路由；确认闸门不变） | 无 matcher；每轮请求都触发；不读取或记录 prompt 内容。 |
| `PreToolUse`（matcher `Bash\|PowerShell`） | 检测到未经协调的重型命令时返回 `permissionDecision: "deny"` + 原因；其余情况不输出 | 硬门只拦截已知重型构建/测试命令；不阻断普通 shell、不阻断含 `multi_host` 的协调命令。 |

hook 输出使用 Claude Code 官方形态（由 2026-12-28 文档核对）：

- `SessionStart`: `{ "hookSpecificOutput": { "hookEventName": "SessionStart", "additionalContext": "..." } }`
- `UserPromptSubmit`: `{ "hookSpecificOutput": { "hookEventName": "UserPromptSubmit", "additionalContext": "..." } }`
- `PreToolUse`: `{ "hookSpecificOutput": { "hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": "..." } }`

实现约束：

- 新增强制 hook 入口脚本 `skills/yang-multi-host-collab/scripts/multi_host_hook.{sh,ps1,cmd,core.sh,mac.sh,linux.sh}`（沿用 `deploy_notify_hook` 的跨平台调度形态；具体是 sh/awk 还是 PowerShell 由实现阶段决定，但高频路径不得调用 Orca/Argus，增加延迟目标：常态 < 300ms、最坏 < 1s）。
- hook 脚本必须始终以退出码 0 结束且静默处理异常（除非是有意返回 deny 的 PreToolUse JSON）；stdin 不是合法 JSON 或缺少字段时直接放行。
- 仅在 Windows（技能一期支持平台）启用；非 Windows 宿主直接不输出、放行。
- 用户可用环境变量 `YANG_MULTI_HOST_PASSIVE=off` 临时关闭被动注入（排障/离线）。
- 注入的策略内容必须包含以下规则（措辞可缩短，但语义不能弱化）：
  1. 每轮先判断资源占用：问答、只读查看、小而轻的编辑等不占资源的留本机；需要编译/测试/安装/重型脚本/批量/独立窗口等重任务先资源协调。
  2. 资源池包含本机与所有已配对 Windows 主机；本机也是候选。本机满足门槛且有空闲槽位时优先本机；本机不满足再按资源选远端；都不满足就报告原因，不偷偷降门槛或静默改本机硬跑。
  3. 纯命令走 `dispatch`（自动执行）；需要远端窗口的推理任务先查本技能登记的空闲窗口，复用优先；无合适窗口才走 `handoff` 新建。
  4. 遵守既有 Git 护栏与确认闸门：`master` push、部署/发布、敏感文件缺失、受保护分支强制操作必须停下等用户当前轮确认；清理只清本技能登记资源、保留分支。
  5. 列出当前平台的脚本入口（插件根解析出的绝对路径）与 `SKILL.md` 路径，避免模型找不到命令。
- `PreToolUse` 拦截规则：
  - 复用/镜像现有重型命令识别（`cargo test|build|check|clippy|run`，`npm/pnpm/yarn run|test|ci|install`，`go test|build|vet`，`dotnet build|test`，`mvn`，`gradle`，`pytest`，`docker build`，`tsc/vite/webpack/esbuild` 等），排除 `--version`/`--help`/只读查询类。
  - 若命令文本已经包含 `multi_host`（即调用技能脚本/协调器），放行。
  - 否则返回 deny，原因提示：检测到重型本地命令，请改用 `yang-multi-host-collab` 的 `coordinate` / `dispatch` 做资源协调并执行；若被协调到本机，由协调器在本机执行；不要绕过。
  - hook 不读取当前用户 prompt（PreToolUse 没有此字段），因此用户明确要求“本机跑”时由模型调用 `multi_host` 的本地强制选项；不要依赖原生命令绕过。
- 注入上下文长度远低于 10,000 字符上限；SessionStart 注入是持久上下文，UserPromptSubmit 提醒只含固定短句。

### 5.2 资源池与选址规则

- **资源池 = 本机 + 所有已配对 Windows 主机**；原来的 `status` 逻辑已能列出本地与配对主机，本次要求选址时必须明确把本机纳入并优先。
- 数据来源继续使用 Argus（本机 MCP/stdio、远端经 Orca 终端）与现有回退；资源不足/不可读时的原因要输出给调用方。
- 硬门槛（沿用现有配置与默认值）：
  - 内存：`availableMiB >= 估算峰值 + reserve_mib`（默认 3072）
  - 磁盘：`diskFreeMiB >= 估算 target + disk_reserve_mib`（默认 2048）
  - 槽位：每主机活动重型槽位 `< max_heavy_per_host`（默认 1）
  - 预检：工具链/测试配置/敏感文件检查沿用现有规则（本机也检查本地路径；远端还需项目 setup）。
- **本机优先**：当本机通过全部硬门槛和槽位检查时直接选本机；只有本机不合格（忙、内存/磁盘不足、槽位满、缺工具链、显式要求远端等）才在远端主机中按现有得分选最优。远端之间沿用 `availableMiB - cpuPercent*0.5` 评分。
- **不占资源任务**：不进入选址，直接本机由当前会话处理。
- **资源占用任务**：纯命令（命令型）走命令选址；需要独立窗口/持续推理的任务（窗口型）按窗口估算（新增配置 `window_estimate_mib`，默认 1024）参与选址；批量任务按任务粒度选址/槽位分配。
- **无主机合格**：不降低门槛、不静默强行跑；返回 `no_eligible_host` 与每台主机的原因。命令型可按现有 `--wait-sec` 等待资源释放（被动模式建议默认给短等待或由调用方决定；实现阶段定为可配置 `passive_wait_sec`，默认 0，不阻塞交互）。交互任务直接报告原因让用户决定。
- 本地主机参与选址但不要求 Orca `project setups`；远端仍要求项目 setup 存在。

### 5.3 本地执行路径（纯命令）

当前 `dispatch` 选中任意主机都会先建远端/本地 Orca worktree，并要求分支已推送；如果被动模式选中本机，这会导致本地跑 `cargo test` 还要提交并推送分支（`master` 上还会触发确认闸门），违背“本机优先、无额外负担”。

设计：

- `dispatch` 选中 `local` 时走**本地作业路径**：
  - 不建 Orca worktree、不切分支、不 push、不要求 master 确认；
  - 在当前本地仓库路径（命令执行的 `--repo`，可为当前脏工作树）执行命令；保留 `-j` 自动追加（已存在不覆盖）、超时、进程峰值/最小空闲采样、stdout/stderr 摘要与退出码回传；
  - 预检在本机路径执行（仓库/工具链/测试配置/声明文件规则与远端一致）；
  - 记录写入 `$YANG_MULTI_HOST_HOME/dispatch/records/`，标记 `host=local` / `mode=local`，不生成 worktree；`cleanup` 跳过这类本地记录；
  - 成功仍写校准库（repo+command+toolchain）；占用本机重型槽位直到结束；失败输出原因，不自动清理用户仓库任何内容；
  - 本地运行产生的构建产物与普通本地执行一致，不额外清理。
- 远端执行路径保持现状（非保护分支准备、worktree、预检、Orca 终端作业、成功写校准与清理）。

### 5.4 远端窗口复用（仅本技能登记）

当前 `handoff` 每次都会新建远端 worktree 与 `orca agent launch` 新窗口；被动模式需要“优先复用，必要时新建”。

候选窗口只来自 `$YANG_MULTI_HOST_HOME/handoff/records/*.json` 中本技能创建的记录：

- 复用资格（全部满足才复用）：
  1. 记录属于当前目标项目、目标主机；`status=acked`（上次任务已收到回执）且尚未 `cleanup`（无 `cleaned`/`already_absent`）；
  2. 记录含 `worktreePath`、`termHandle`、`remoteBranch`、`targetEnv`；
  3. 通过 Orca `agent list --environment <env> --json`（或必要的 `terminal list` 按 `paneKey` 映射）找到对应 agent：`state=done` 且 `mainAgentState=done`（或为空）；找不到/状态不明不复用；
  4. 对应终端存在且可写/存活（`terminal list` 判定；保守处理 `unverifiable` 为不可用）；
  5. 对应 worktree 仍存在、非 main/pinned，且工作树干净（Git `status --porcelain --untracked-files=all` 为空；忽略文件不算脏）；
  6. 该 worktree 没有其他 live/未知终端与活跃 agent；它本身没有正在进行的任务。
- 复用时不创建新 worktree、不 `agent launch`：
  1. 仍按现有 handoff 逻辑准备任务分支（`New-MhHandoffBranch`：WIP 快照/敏感扫描/非 master 自动 push）；这一步确保远端窗口可以拿到本次任务的工作快照；
  2. 生成简报文件（同一套结构、回执协议、Git 护栏与敏感规则），加入“复用说明”：远端窗口先在干净工作树中 `git fetch origin` 并切到本次任务分支（或明确引用本次分支的指令），确认干净后才开始工作；无法切分支/工作树不干净时回复 BLOCKED 停下；
  3. 把对应 handoff 记录临时标为 `status=sent`（暂停 cleanup 自动清理），调用 `orca orchestration send --on <targetEnv> --to <termHandle> --type handoff --subject ... --body-file <brief> --json` 发到已有窗口；
  4. 沿用 `Wait-MhHandoffAck` 等待回执；收到 ACK 后恢复 `status=acked`，更新 `ackedAt`、`reusedAt`、`reuseCount`、`lastTaskSlug`、`lastTaskBranch`、简报路径与消息 id；回执超时则标 `needs_attention` 且**不自动新建第二个窗口重复执行**；
  5. 失败/超时记录保持可追溯，不触发 cleanup；用户处理后可再次尝试。
- 不可复用或没有登记窗口时走现有新建流程（新 worktree + 新独立 Claude 窗口）。
- 选择远端主机时，其他条件相同/满足门槛时优先选有符合资格登记窗口的主机（复用优于新建），但**本机优先规则仍先于远端之间比较**：本机合格时留在本机，不为了复用远端窗口而改走远端。
- 显式指定 `--no-reuse-idle`（或 `--new-window`）可强制新建；默认启用复用。
- `cleanup` 现有语义继续：只有 `status=acked`、空闲达到阈值、全部安全闸门通过才清；`sent` 状态不会被清；复用会刷新活动时间，避免刚复用就被清理。

### 5.5 统一协调入口：`coordinate`

为了让“所有操作综合资源协调”有确定性的落点，新增 CLI 子命令 `coordinate`（只读默认，`--execute` 执行），供注入策略和 `PreToolUse` 原因指向：

```text
multi_host coordinate --repo <路径> --request-file <任务说明.md>
  [--kind auto|command|reasoning|confirm|local]
  [--command "<明确命令>"] [--brief-file <handoff 简报>]
  [--wait-sec N] [--slug <slug>] [--require-config] [--require-file <相对路径>]...
  [--execute]
```

行为：

1. **判定任务类型**：`--command` 或现有 `route` 识别为纯命令 → `kind=command`；确认类（部署/发布/master push）→ `kind=confirm`；推理/改代码/排查 → `kind=reasoning`；未识别 → `kind=local`（或询问）；显式 `--kind` 覆盖。
2. **确认类**：返回 `action=confirm`（提示停下等用户当前轮确认），不执行。
3. **命令型**：按 5.2 选址（本机优先，本机不合格再远端）；`--execute` 时走 `dispatch` 执行（本机走 5.3 本地路径，远端走现有路径）；返回选中主机、是否本机、资源原因、作业结果与是否写入校准。
4. **推理型**：以 `window_estimate_mib` 估算资源，按 5.2 选址：
   - 本机合格 → `action=local`, `host=local`，不启动远端窗口；调用方在当前会话本地完成任务；
   - 本机不合格 → 选远端主机（优先可复用窗口宿主），返回 `action=handoff`, `host=<远端>`, `reuseWindow=<记录/候选>`；`--execute` 且提供 `--brief-file` 时调用 handoff 的复用/新建流程（5.4）；
   - 没有可用主机 → `action=wait`/`no_eligible_host`，报告原因。
5. **轻量任务**：不需要使用窗口或重型资源时不进入协调流程；模型按注入策略直接在本机处理。
6. 输出统一一行 JSON，含 `ok`、`command="coordinate"`、`kind`、`action`、`host`、`reasonCode`、`reasons`、`resources`、`result`（执行时）等字段；退出码沿用现有约定（如确认 10、无主机/等待 5、阻塞 3）。

`dispatch` 本身也补上同样的本机优先选择与本地执行路径，避免绕过 `coordinate` 时行为不一致；`handoff` 增加 `--target auto`（按资源选远端，优先有可复用登记窗口的主机）与复用开关（默认复用；`--no-reuse-idle` 强制新建）。`batch` 的 task `target` 为 `auto` 时同样复用该选址（包含本机）；显式 target 保持原行为。

### 5.6 与现有能力的关系

- `route` 保留（规则分类辅助）；`coordinate` 组合 `route` 与资源选址。
- `dispatch` 保留原接口；默认在候选池中包含本机并优先；显式 `--probe-file` 离线模式行为不变。
- `handoff` 保留原接口与记录格式；仅增加 auto target、复用与记录字段；清理闸门继续生效。
- `batch` 保留原接口；`target=auto` 走同一选址；显式 target 不变。
- `cleanup` 保留原接口与所有安全闸门；复用中的 `sent` 记录不会被清；已清理记录跳过。
- `guard` 与所有退出码不变；被动策略不得自动 `--confirm`。
- `sessions` 可继续列出本机活跃会话；窗口复用的查询由 handoff 内部查询 Orca API，不复用用户会话。

## 6. 数据与配置

- 新增 `config.json` 默认项（仓外 `$YANG_MULTI_HOST_HOME/config.json`，均可被用户覆盖）：
  - `prefer_local = true`：本机满足门槛时优先本机；
  - `reuse_idle_windows = true`：允许复用登记窗口；
  - `window_estimate_mib = 1024`：推理/窗口型任务的保守资源估算；
  - `passive_wait_sec = 0`：被动协调默认不阻塞等待；可设正数按资源释放排队。
- handoff record 复用后新增/更新字段：`reusedAt`、`reuseCount`、`lastTaskSlug`、`lastTaskBranch`、`lastReuseMessageId`、`lastReuseBriefPath`（可选）；原有 `status` 在发送期间为 `sent`，ACK 后 `acked`。
- dispatch record 增加 `mode`（`local`/`remote`）；本地记录不出现在 cleanup 候选中。
- 所有状态继续放仓外；hook 只注入文本，不写状态、不读/不写用户 prompt 内容到磁盘。

## 7. 安全与边界

- 所有既有确认闸门原样保留：`guard` 10/12、部署/发布、master push、敏感文件缺失、受保护分支 force/reset/delete。
- 被动模式不是降低门槛：本机与远端资源不足时都不得自动强跑；先报告原因（或按 `passive_wait_sec` 等待）。
- 只复用、只清理本技能登记的资源；不碰用户自建 worktree、Orca chat、全局清理规则；分支保留规则不变。
- hook 失败/超时/非 Windows/非法 stdin 时一律安静放行（PreToolUse 不因 hook 崩溃阻断正常工具调用）；PreToolUse 只对明确列出的重型命令 deny。
- 其他工具（Codex/Gemini/Antigravity）不享受被动注入；原有技能触发方式保持；文档明确说明这个边界。
- 插件 hook 需要 Claude Code 重新加载/重启插件；`scripts/sync-skills.*` 只同步技能目录，不复制 root hooks（现有约定）。

## 8. 验证与验收

### 自动化测试

- `tests/suites/multi_host.sh`（mock Orca、临时状态目录）新增：
  - hook 单测：模拟 `SessionStart` / `UserPromptSubmit` / `PreToolUse` stdin JSON，验证输出 JSON 形状、策略文本包含本机优先/只复用登记窗口/确认闸门、脚本路径解析、`PreToolUse` 对 `cargo test` deny、对 `multi_host.ps1`/普通命令/`--version` 放行、非法 JSON 退出 0 且无输出、`YANG_MULTI_HOST_PASSIVE=off` 关闭注入、非 Windows 不注入。
  - `dispatch` 选址：本机合格时选 local；本机资源不足/槽位满/缺工具链时选远端；本机本地作业路径不推送/不建 worktree、写 `mode=local` 记录且 cleanup 跳过；远端路径不回退；`--probe-file` 旧测试不回归。
  - `coordinate`：命令型本地/远端、推理型本地返回 local、本机不足选远端并带上复用候选、确认类返回 confirm/退出 10、无合格主机返回 no_eligible_host。
  - 窗口复用：只从 handoff records 选；拒绝用户/未登记/非 acked/agent 忙/终端不 live/脏 worktree/main/pinned；复用时不调用 `agent launch`/`worktree create`，发送新消息、状态 sent→acked、更新 reuse 字段；回执超时不新建重复窗口；无可复用回退新建；`cleanup` 不清理 sent 记录，复用后活动时间更新。
  - batch `target=auto` 选址（含本机）及显式 target 回归。
- `hooks/hooks.json` 集成测试：保留原 PostToolUse 部署提醒断言，新增三事件存在性、matcher、timeout、命令路径存在且引用 plugin root；所有 hook 脚本在 Git Bash/PowerShell 下可执行且始终退出 0（除故意 deny 的 PreToolUse JSON）。
- 校验：`tests/run.core.sh` 全量通过（Windows ps1/cmd + core/mac/linux 占位）、`validate-skills --strict` 0 errors/0 warnings、`multi_host.ps1` PowerShell 5.1 语法解析、git diff 检查。

### 实机验证（实现阶段）

- 本机真实触发 `dispatch --execute`（如一个轻量临时命令/已有 Rust 仓的 check）验证本机路径确实不 push、不建 worktree，记录与校准正常。
- 安装/重载插件后新开 Claude Code 会话，确认 SessionStart / UserPromptSubmit 注入可见、`PreToolUse` 对 `cargo test` 的拦截与放行生效。
- 复用路径优先用 mock 覆盖；如做真机复用，只操作自己创建的 handoff 窗口，不碰用户已有会话。

### 文档/版本

- 新增 `references/passive-mode.md`（hooks、注入策略、`coordinate`、本机优先、窗口复用、边界与排障），更新 `SKILL.md`、`references/{dispatch,handoff,batch,platform-notes}.md`、`README.md`、`CLAUDE.md`、`evals` 夹具与 `docs/multi-host-collab-design.html`（增补被动模式流程）；版本 `1.7.0`→`1.8.0` 同步 `.claude-plugin/plugin.json` 与 `marketplace.json`，更新 `CHANGELOG.md`。

## 9. 实现取舍与留待计划细化

- Hook 脚本的具体实现语言（sh/awk vs PowerShell）留给实现计划按“低延迟 + 仓库原生约定 + 可测试”决定；设计只约束事件、输出形态、超时与静默失败。
- `coordinate` 的 JSON 字段细节、`dispatch` 本地作业包装器与本地槽位/采样复用方式、handoff 复用前远端切分支的具体指令格式留给实现计划；必须满足本文验收项。
- `PreToolUse` 的命令识别列表应与现有 `Test-MhKnownCommandLine` 的生态列表保持一致/同步，避免两套规则漂移。
- 被动模式默认开启；若实现中发现 PreToolUse 对某些合法本地命令误伤，必须先补充显式放行规则与测试，不能放宽为静默 allow 全部命令。

## 10. 评审问题结论（设计内决策）

独立评审提出的以下问题按下面口径落地，不再留给实现阶段猜测：

1. **Orca 缺失/不健康时的降级**：
   - `coordinate` / `dispatch` 的本地路径必须**不依赖 Orca**即可工作：构造本地主机条目（当前 OS 为 win32、按 `--repo` 路径直接匹配/预检），用本机 Argus（或本机可用回退）读取资源，本地作业直接执行。
   - `orca host list` 失败只把远端标为不可用并在 `reasons` 记 `orca_unavailable`，不得让整个选址崩掉；本地合格时照常选本地。本地 Argus/执行也失败时按无可用主机报告。
   - `PreToolUse` 不调用 Orca/Argus，仍按重型命令规则 deny；deny 原因里给出可直接执行的 `coordinate` 命令示例与“如协调器不可用可临时用 `YANG_MH_BYPASS=1` 前缀或设置 `YANG_MULTI_HOST_PASSIVE=off`”的排障出口。`YANG_MH_BYPASS=1 <command>`（或 PowerShell `$env:YANG_MH_BYPASS='1'; <command>`）由 hook 识别为放行；被动策略本身不鼓励使用。
2. **本机预检写测试配置**：仅当调用方显式传 `--require-config` 时，本地预检允许在用户当前工作树从仓库模板生成缺失的测试配置（如 `config.toml`），不得覆盖已有文件、不得复制本地真实配置/密钥，并记录模板来源与 `sha256` 供复现；默认被动策略不主动加 `--require-config`，由任务按需传入。
3. **`batch target=auto` 选本机**：批量编排仍依赖 Orca worker，`auto` 只在**本机已有 Orca project setup** 时允许把本机列入候选（通过现有本地 `worker-start` 路径）；本机无 setup 时跳过本机、只选远端。与普通 `dispatch`/`coordinate` 本地路径不要求 Orca setup 区分开。
4. **槽位只约束命令作业**：只有 `dispatch`（含本地作业）占用/释放重型槽位；`coordinate` 判定的推理/远端窗口任务不长期持有槽位（没有可靠完成回调，避免死锁）。窗口正在占用的真实 CPU/内存通过 Argus 读数影响后续选址；窗口本身由 `handoff` 记录跟踪并在空闲后走 `cleanup`。
5. **`coordinate` 接口补齐**：
   - 输入三选一：`--request-file <path>` / `--request "<text>"` / `--command "<cmd>"`（`--command` 时不再要求 request 文件）；`--repo` 必需。
   - `--kind` 取 `auto|command|reasoning|batch|confirm|local`；`kind=batch` 时返回 `action=batch` 并说明须用 `batch --tasks-file` 执行（可将 `--tasks-file` 透传给 batch 计划/执行），不假装自动拆解自由文本；`kind=local` 直接返回本机执行建议。
   - 强制本机用 `--local`（跳过远端比较，仍走本地预检/资源记录/作业包装）；强制交远端窗口用 `--remote`（跳过“本机优先”，按 5.2 选远端），可配合 `--no-reuse-idle` 强制新建窗口；默认均自动判断。
   - PreToolUse 的 deny 文案给出不带 request 文件的示例：`powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<脚本绝对路径>" coordinate --repo "<cwd>" --command "<command>" --execute`。
6. **用户明确要求远端/关机交接**：注入策略明确：用户说“交给另一台机器/远端窗口/我要关机”等明确交接意图时，模型直接走 `handoff` 或 `coordinate --remote`，不受“本机优先”拦截；`handoff --target <env>` 的手动语义保持。
7. **`YANG_MULTI_HOST_PASSIVE=off`**：同时关闭 `SessionStart`、`UserPromptSubmit`、`PreToolUse` 三个常驻 hook（全部安静无输出/放行）；排障、离线、重装时行为一致。
