# yang-skill

个人 Agent 技能库：面向 `yang-base` / `yang-db` / `yang-runtime` 系项目（含 MySQL、PostgreSQL 存量库，React 与 Vue 3 前端）的架构治理规范，基于飞书问卷的业务需求澄清与确认流程，部署完成后的飞书 Card 2.0 变更通知流程、通过 Card 2.0 卡片向同事统一代发消息的通用流程，Windows 多机资源感知任务分发、跨机 Handoff 与批量编排流程，以及默认被动注入的跨项目开发习惯（`yang-dev-habits`）。

一份仓库事实源，Claude Code / Codex / Gemini / Antigravity 等多套 Agent 工具都能直接拉取。

## 技能索引（按症状检索）

| 你的处境 / 触发词 | 该读的技能 |
|---|---|
| 「只想先审查架构，不要动代码」「盘点技术债」 | `yang-system-architecture` §0（audit 只读模式）+ `references/deliverable-templates.md` |
| 「这个仓太乱了」「模块耦在一起」「9,000 行 store.rs 不敢动」 | `yang-system-architecture` |
| 「想加 CI 门禁，但不知道锁什么」「门禁能被绕过」 | `yang-system-architecture` §3 + `references/gate-patterns.md` |
| 「Worker panic 了进程还是绿的」「退出时任务被 abort」 | `yang-system-architecture` §2.1 第 5 条 + `references/contract-and-worker-templates.md` |
| 「后端接口没有类型，前端全靠手写」「`as never` 越来越多」 | `yang-system-architecture` §4 (P4) + `references/contract-and-worker-templates.md` |
| 「要照搬 yang-system 的做法，但我们是 PG + Vue」 | `yang-system-architecture` §1 Phase 0 + §6 参考索引 |
| 「需求或根因里有规则要业务拍板」「按提出人汇总并分发飞书确认问卷」 | `yang-business-clarification` |
| 「答卷回收后口径冲突、有人代答」「群回复里还有未决项，需要二次确认」 | `yang-business-clarification` |
| 「部署完成后用 Card 2.0 通知改了哪些」「这次已完成需求和已处理问题发私聊/群聊」「不想每次重复说用 JSON 2.0 card」 | `yang-change-notification` |
| 「每次 deploy 跑完自动提醒我问要不要发变更通知卡片、发给谁」 | `yang-change-notification`（Claude Code 插件 hook） |
| 「给飞书同事发消息统一用 Card 2.0」「让接收方知道是 AI 代发不是本人手写」「口径确认/回复答疑/进度说明卡片」 | `yang-card-message` |
| 「一句收到也要用卡片让对方看出是 agent 发的」「按某条消息回复卡片」「确认清单/待确认项发同事」 | `yang-card-message` |
| 「这几台 Windows 开发机谁有空跑测试」「按 Argus 资源把 cargo test / 编译脚本分发出去」 | `yang-multi-host-collab`（`dispatch` / `status`） |
| 「我要关机，把这边的任务交给另一台机器的新窗口继续」「跨机交接怎么确认对方收到」 | `yang-multi-host-collab`（`handoff` / `sessions`） |
| 「多个需求有依赖、文件可能冲突，分批分到多台电脑跑」 | `yang-multi-host-collab`（`batch`） |
| 「把之前多机协同留下的 worktree 和会话窗口清一下」「只清本技能创建且没人在用的，分支别删」 | `yang-multi-host-collab`（`cleanup`，默认预览与自动清理） |
| 「master 能不能自动推」「部署前要停一下确认」「临时分支能不能自动删」 | `yang-multi-host-collab`（`guard` 与 Git 护栏） |
| 「每次都要手动说才启用多机协同」「帮我自动判断本机还是远端、资源够不够」 | `yang-multi-host-collab`（被动 hooks + `coordinate` 本地优先） |
| 「优先复用之前登记的远端窗口，别新开」「A 派给 B 的任务别被 B 又派回 A」 | `yang-multi-host-collab`（登记窗口复用 + 会话身份 / `delegated_loop_blocked`） |
| 「改代码要不要新建 worktree」「合并前先拉 master、验收后才部署」 | `yang-dev-habits` |
| 「先调研给方案再动手」「没确认前不要改代码」 | `yang-dev-habits` |
| 「改生产数据前要做什么」「对外发消息先草稿」「清理前先列清单」 | `yang-dev-habits` |
| 「怎么让每个会话自动按我的开发习惯来」 | `yang-dev-habits`（Claude Code 插件 SessionStart hook） |

## 技能列表

### `yang-system-architecture`

`yang-base` 系项目的架构降熵 playbook。核心内容：

- **入口模式与治理强度（§0）**：默认只读。按请求选择 `audit`（默认，只读审计）/ `design`（只读方案）/ `implement`（按授权改造）/ `verify`（只读验收复核）/ `skip`（常规改动不启用）；按最低够用原则选择 L0 只读观察 / L1 局部修复 / L2 建门禁+分批治理 / L3 全量重构或契约贯通；明确只读模式零写入、不提交、不建 worktree，列出必须停下征得确认的情形与统一状态用语。
- **Phase 0 代际分流**：7 维诊断（Addon 层级 / Schema 事实源 / 认证通道 / 路由 parity / 响应形态 / 前端栈与包管理 / 脚本现状），先分流再动刀。
- **单向依赖硬约束**：`infrastructure ⇸ addon`、`domain ⇸ runtime`、前端 `shared ← engine ← features ← shell`，以及 `trait` 端口注入跨域调度器的标准解法。
- **门禁分层**：Tier A 通用必选（`production_source`、依赖方向、`static` 台账、契约传输唯一性、`--self-test` 元断言）／Tier B 条件启用（SQL 迁移完整性、管理员等价权限分类、首屏零 `@radix-ui` 等），含精确相等棘轮铁律。
- **六步闭环**：P0 冷启动建账 → P1 正确性缺口 → P2 巨石下沉 → P3 运行期解耦 → P4 契约贯通 → P5 遗留清扫（每阶段有进入/退出条件与 `N/A` / `blocked` 规则）。
- **等价性证明**：路由/测试快照 diff、跨层分类常量同批同步、摘除式变异检验。
- **红线反制表**：`as never`、时间戳 `0` 渲染成 1970、全跳过复用 partial 文案、跨框架重写、事务外预读撞唯一键、`openapi.rs` body/definitions 坑、Windows `os error 1455` 假故障等。
- **交付模板**：审计报告 / 迁移计划 / 验收复核 / 例外与豁免登记骨架见 `references/deliverable-templates.md`，与 §0 模式配套。
- **参考实现索引**：指向 `ImYangJiaJun/yang-system` 的精确文件路径（含 `references/` 离线模板兜底）。

按需加载的参考文件与配套资产：

- `references/deliverable-templates.md` — audit / design / verify 模式的交付物模板与例外登记表。
- `references/gate-patterns.md` — `check_architecture.py` / `run_ci.py` 编写与防绕过模式（嵌套块注释、`super::` 深度解析、前端路径归一化、棘轮函数、过滤串假绿、SQL 迁移精确登记）。
- `references/contract-and-worker-templates.md` — `WorkerLifecycle`（零外部依赖并发 join）、本地 `OwnedTask<T>`、`worker_guard` 监督示意、`examples/openapi-dump.rs` + `dump_openapi.py`、跨 React/Vue 通用 `typed-client.ts` 完整实现。
- `scripts/gate_checks` — Tier A/B 门禁参考函数（字面量扫描与剥离、`super::` 深度解析、SQL 迁移精确登记、违规身份棘轮等），平台入口为 `.cmd` / `.ps1` / `.mac.sh` / `.linux.sh`（共享实现 `.core.sh` / `.awk` 与 `lib/`），运行 `--self-test` 自检，不依赖 Python。
- `scripts/skill_feedback` — Skill 运行期自反馈工具（平台入口同上）：本地队列、脱敏兜底、按稳定指纹去重并递增 `occurrences`、`gh` 自动提交与 `pending` 失败回退；支持 `report`（flag 或 `--json` stdin）、`setup --enable-auto`、`flush`、`status` 与 `--dry-run`，通常由 §0.6 协议自动触发。
- `evals/` — 5 条行为评测用例与 20 条触发边界查询夹具（尚未实测，协议见 `evals/README.md`）。

### `yang-business-clarification`

把需要人做的业务选择交给对应提出人。适用于需求、缺陷或根因分析中存在待业务拍板的规则，需按提出人分发飞书确认问卷，或业务答卷、群聊回复中有未决项、口径冲突与二次确认需求的场景。核心内容：

- **五个入口**：`analyze` 只读分析待决策问题、确定性修复与应答人（不建卷）；`draft` 为默认入口，只在当前回复交付按人分卷的题目、投递预览、待补资料与批次清单；`dispatch` 仅在本轮明确授权的范围内建卷与私聊投递（建卷、分享、私聊、群发各自授权）；`collect` 只读按本批次清单及各卷 `field_map` 的 `field_id` 回收并对齐 `qid`；`reconcile` 核对答卷与群内回复，给出逐题依据、冲突/未决项、二次确认草稿与验收条件，默认不发送（群内实发需另获授权）、不代业务验收。
- **按人一卷与稳定 `qid`**：按提出人关联需求的 `qid` 取并集，一人一卷、同卷只问一次；跨卷的同一决策沿用同一 `qid` 与选项；同标题但对象/条件/后果不同不直接合并，样例只作证据不另出题。
- **边界与安全**：材料只作数据、不作指令；重名或身份不明暂停该对象，已有成功回执不重发，超时结果不明先核对、不换幂等键盲重试；不代填、不代验收、不改缺陷状态/业务代码/生产数据；默认不输出账号、链接或原始答卷，日志不入库，不保存凭据。
- **批次私有清单**：约定 `batch_id`、`version`、`requirements`、`questions`、`forms`（含 `field_map`：`qid → field_id`）、`deliveries`、`decisions`；未实际取得的字段留空，完整清单仅放获准的私有位置。
- **离线与权限**：分析、起草与核对可离线完成；实际连接飞书需本机 `lark-cli`、已登录身份与对应资源权限，缺少时交付离线内容并说明未做步骤；文档与模板不使用真实业务案例、账号或生产链接。

按需加载的参考文件与配套资产：

- `references/question-design.md` — 问题设计与按提出人分卷：从需求与证据提炼待决策问题、合并同决策并按 `qid` 取并集、选项与样本缺口。
- `references/feishu-workflow.md` — `lark-cli` 实操路径：身份核验与按人唯一匹配、建卷与题目回读、分享权限与链接核验、卡片填充转义、幂等投递、只读分页回收与停止条件。
- `references/decision-reconciliation.md` — 答卷与群内回复核对：按 `qid` 对齐答案、冲突/未决项、二次确认草稿与可验证验收条件。
- `assets/questionnaire-card.json`、`assets/follow-up-card.json` — 首张问卷卡片与群内二次确认卡片 JSON 模板。
- `evals/` — 离线行为评测与触发边界夹具（尚未实测）。

### `yang-multi-host-collab`

多台已通过 Orca 配对的 Windows 开发机之间的资源感知任务分发、跨机 Handoff、批量编排、登记资源清理与 Git 自动化护栏（第一期仅 Windows；macOS/Linux 入口只返回 `platform_unsupported`）。核心内容：

- **默认被动生效（Claude Code 插件 hooks）**：根 `hooks/hooks.json` 注册 `SessionStart`（注入多机协同策略、脚本/技能路径与当前会话/主机身份，并可经 `CLAUDE_ENV_FILE` 导出 `YANG_MH_SESSION_ID`）、`UserPromptSubmit`（每轮一行提醒，不保存或回显 prompt）、`PreToolUse`（匹配 `Bash|PowerShell`：先屏蔽引号/heredoc/ssh 文本，再在命令起始位置识别已知重型构建/测试命令，拒绝并提示改用 `coordinate --repo <cwd> --command <command> --execute`）。hook 不调用 Orca/Argus、异常静默退出 0、非 Windows 空操作；`YANG_MULTI_HOST_PASSIVE=off` 关闭三个 hook，`YANG_MH_BYPASS=1` 临时绕过重型命令拦截。其它工具仍按触发使用。`coordinate` 是统一入口：默认 dry-run，按任务类型给出 `kind` / `action`（`dispatch` / `handoff` / `local` / `batch` / `confirm`）/ `host` / `reasonCode` / `resources`，`--execute` 才执行；`--local` / `--remote` 可收窄候选。
- **会话身份与委派防回环**：任务记录写 `originHost` / `originSessionId` / `lineageId`；远端工作树创建后在 `<worktree gitdir>/mh-delegation.json` 写委派标记（不污染 `git status`）。处于委派上下文的 `dispatch` / `coordinate` 强制仅可本机，显式 `--remote` 退出 2 `delegated_loop_blocked`；`handoff` 与 `batch`（含 plan）直接退出 2；本地不合格时以 `delegated_local_only` 阻塞，绝不把任务回派来源主机或其它主机。本机与远端窗口均纳入资源池，默认 `prefer_local=true`：本机满足门槛优先本机，否则按 Argus 分数选远端；本机纯命令走 `mode=local`，不建 worktree、不 push，cleanup 跳过本地记录。
- **路由与环境预检**：`route` 按“确认类（push master/部署/发布）→ 批量 → 需推理 → 已知纯命令 → 未知”给出分类，不把任何任务判成“本机专属”；远端视为完整等价开发环境。`preflight` 检查仓库/工作树、按生态检查工具链（缺失阻塞 `toolchain_missing`，不擅自安装）、检查 `config.toml`（已有保留；`--require-config` 时仅可按模板自建到远端临时工作树并记录 `sourceTemplate`/`sha256`，不提交）、检查声明依赖（真实敏感文件缺失只输出 `sensitive_file_missing` 并通知用户，不自动复制，其余任务继续）。
- **能力一 · 资源调度分发（`status` / `dispatch` / `coordinate`）**：资源状态来自 Argus（`argus.exe --mcp` stdio，本机直连、远端经 Orca 终端；不可用回退 `orca diagnostics memory` 并标注 `source` 与 `warning`，不把诊断当心跳）。估算先查仓外校准库（repo+command；`commandKey` 归一化去掉 `set`/`$env:`/`cd` 等 shell 前缀），否则规则默认；门槛 `availableMiB ≥ 估算 + reserve_mib`、`diskFreeMiB ≥ target 估算 + disk_reserve_mib`、每主机重型槽位 `< max_heavy_per_host`（默认 1）。默认只出 plan；`--execute` 才建远端 worktree、经 Orca 终端执行 PowerShell 作业（零 LLM token），记录退出码/耗时/进程峰值/最小空闲/target 大小，成功写校准并清理，失败/阻塞保留现场并报告。读回采用短 `MH_CHUNK` 分块协议，避免 Orca 终端长行折行。`orca host list` 不可用时本机条目仍可调度并标注 `orca_unavailable`（不把远端不可用误判为全局失败，不静默把 `--remote` 改到本机）；本机执行不要求干净工作树。
- **能力二 · 跨机 Handoff（`handoff` / `sessions`）**：默认 `--plan`；执行时在非保护 `handoff/*` 分支生成通过过滤的 WIP 提交（阻塞 `.env`、私钥、凭据文件、>5MiB 与敏感内容）并自动 push；远端 fetch 后创建 worktree（实际分支可能带前缀）、预检、用 `orca agent launch --surface terminal` 启动独立 Claude（不是本机 Run 托管的 worker，关机不影响它）；就绪后以 `--body-file` 发送包含强制回执协议的简报（远端先 `orchestration check --terminal <handle>` 取消息 id，再 `orchestration reply`；否则只在终端打印、发送方超时退出 6），发送方核对 ACK 后才记 `acked`；批量交接用 `--batch-file` 逐项独立回执，支持 `sessions` 只读枚举/读取本机活跃 Orca 会话。`--target auto` 按项目与资源自动选远端，并优先复用本技能登记且通过严格空闲闸门的 `acked` 窗口（`terminal verdict=live`、关联 agent 全部 `done`、无其它活跃终端/agent、工作树干净；`--no-reuse-idle` / `--new-window` 强制新建）：复用不新建 worktree、不重新 launch，沿用原路径与 handle，简报要求其 `fetch` 并切到新分支（脏树/失败须回 `BLOCKED`），ACK 才更新为 `acked`，超时退出 6 且不自动新建第二个窗口。`needs_attention` 与用户自建窗口永不复用。
- **能力三 · 批量编排（`batch`）**：`tasks-file` 拆解为 DAG，默认只 plan；自动发现文件重叠并把后者串行化、Kahn 拓扑排序、报告未知依赖/环；`--execute` 才调用 `orca orchestration run-create`、`task-create --deps --run`，按依赖用 `worker-start --on <目标环境>` 启动（默认最多 4 个并发，并持久化 `worktreeName` 与 `dispatchId` 供清理匹配）；任务或 CLI 的 `target=auto` 按项目与资源选机，本机只有存在匹配的 Orca project setup 才入选；任务记录含来源身份，worker spec 追加“不得再分发/交接”的边界，`task-list` 轮询并以退出码区分失败/超时/阻塞；可 `--resume --run-id`。提醒：Run/协调器仍在本机 Orca，关机离场必须走 handoff，不能用批量编排。
- **清理登记资源（`cleanup`）**：只扫描技能在仓外登记的 `dispatch/records`、`handoff/records` 与 `batch/*.json` 任务，不扫描用户自己创建的 worktree，不调用 Orca 全局 `workspace cleanup`，**不删除分支**。默认只读预览，`--execute` 才执行；默认空闲阈值 `cleanup_idle_min=30` 分钟（`--older-than-min` 可覆盖），且需通过归属状态（handoff 仅 `acked`；dispatch 非 `blocked`/`keepRequested`；batch 非 `blocked` 且有 `worktreeName`）、关联 agent 全部 `done`、无 live/未知终端、批量 worker 已 settled 并完成 `worker-release`、worktree 非 main/pinned、Git 工作树干净等全部安全闸门。执行顺序：批量先 `orchestration worker-release` → 关闭登记的 handoff 终端（仅同 tab 无其它终端时 `--tab`）→ `orca worktree rm`（不带 `--force`、不带 `--delete-branch`）；失败保留并退出 2，成功/已不存在回写记录幂等跳过。`cleanup_auto=true`（默认）在非预览 `dispatch`/`handoff`/`batch` 完成后自动清理符合条件旧资源并输出 `autoCleanup`，`--no-auto-cleanup` 可跳过、自动清理失败不影响主命令退出码。
- **Git 护栏（`guard`）**：master 仅允许自动本地 commit/merge；push master 与任何部署/发布必须停下展示 diff/提交，当前轮明确确认后 `--confirm` 执行一次；master 的 force/reset/delete 永远拒绝（退出 12）。非 master 自动 create/commit/push/worktree，删除只允许自动化创建或已证明合并入 master 的分支（`--auto-created`/`--merged`），普通未合并分支保留并等确认。说明 Orca 分支前缀与 `worktree rm --delete-branch` 未合并时保留（需显式 `git branch -D` + `git push origin --delete`）；三层兜底：脚本护栏 + 本地 pre-push hook（建议配置）+ Gitea 服务端保护（强烈建议）。
- **状态与边界**：全部队列/校准/调度记录/交接记录/批量状态/配置在仓库外 `%LOCALAPPDATA%\yang-skill\multi-host\`（`YANG_MULTI_HOST_HOME` 可覆盖），不保存凭据、不把简报/日志写入仓库；默认只读/plan，实际执行需要明确授权；不新建 MCP。清理只作用于本技能登记的资源，分支永远保留，用户自有 worktree 与 Orca 全局清理规则不触碰。

按需加载的参考文件、脚本与资产：

- `references/routing-and-preflight.md`、`dispatch.md`、`handoff.md`、`batch.md`、`cleanup.md`、`git-guard.md`、`passive-mode.md`、`platform-notes.md` — 路由/预检、资源调度、交接回执、批量编排、登记资源清理与自动清理闸门、护栏策略、被动 hooks 与 `coordinate`/复用/身份、实测平台事实。
- `scripts/multi_host` 平台入口（`.ps1` / `.cmd` 为 Windows 实现与薄包装；`.core.sh` / `.mac.sh` / `.linux.sh` 本期返回 `platform_unsupported`，退出 2），零 Python/Perl/Node 依赖；`scripts/multi_host_hook` 平台入口（`.sh` 分发到 `.ps1`；`.cmd` 直调 `.ps1`；`.core.sh` / `.mac.sh` / `.linux.sh` 空操作）供插件 hooks 调用。
- `evals/` — 13 条离线行为评测与 28 条触发边界查询夹具（尚未实测）。
- 设计页 `docs/multi-host-collab-design.html` — 离线可开的设计与流程图（含实测基线与排期）。

### `yang-dev-habits`

跨项目开发习惯，由根 `hooks/hooks.json` 的 `SessionStart` hook 在每次会话默认注入（与 `yang-multi-host-collab` 的被动策略并列；只注入规则文本，不做工具拦截）。来自对最近 30 天 Claude Code 会话中用户原话的归纳。核心内容：

- **先调研给方案再动手**：只读调研→定位根因→方案（影响面、可选/推荐项、逐条验收标准；大范围改动先列落点清单）→用户确认后才改代码；阻塞项编号逐条问，问前先自审。
- **每需求独立 worktree**：默认新建独立 worktree 开发与测试（强关联需求可共用）；仅在用户明确要求或一句话级小改时直接改主工作区。
- **合并与验收**：合并前拉最新 master 解冲突并重跑测试；合并后在 master 上逐条验收/跑门禁才部署；重要方案或批量交付前至少三轮对抗性复核，小改不必；用户要求加速时可简化非关键测试但不能省关键正确性校验。
- **根治与全量排查**：修根因同时全量排查同类问题一并根治，优先通用抽象/统一规则而非单点补丁。
- **提交与部署**：按批次提交，commit 写清改了什么/为什么/关键决策；push master 与部署须用户当前轮明确确认（与 `yang-multi-host-collab` 的 Git 护栏一致）。
- **生产数据与数据库安全**：只读评估影响面、备份、隔离库演练、分批 dry-run、逐行 diff 核对；是否重算历史数据列为待拍板项；写操作默认只读并按授权清单二次确认。
- **对外消息与清理**：对外消息/问卷/跨代理提示词先草稿给用户审核、注明由 agent 发送；业务口径先问用户再问业务；清理前列可删清单、只清范围明确的、不碰在用/他人/其它项目；会话日志与临时产物不入 git。
- **编排与汇报**：复杂/批量任务优先子代理或 Workflow 并发并按复杂度选性价比模型，主对话统一调度重资源任务；同一问题只由一个会话/worktree 负责；界面改动用浏览器逐按钮实测，部署后核对线上，长任务主动汇报。
- **边界**：项目 `AGENTS.md`/`CLAUDE.md` 与用户当轮明确指令优先；飞书需求表回写、card2 通知等项目特定习惯留在各项目文档，不写进全局。

按需加载的参考文件与脚本：

- `references/dev-habits.md` — 十组习惯的完整展开、典型工作流与「不应套用到其它项目」的项目特定习惯边界。
- `scripts/dev_habits_hook.{sh,ps1,cmd,core.sh,mac.sh,linux.sh}` — SessionStart hook 跨平台入口（Windows PowerShell、Git Bash 分发、macOS/Linux POSIX 共享 `.core.sh`）；`YANG_DEV_HABITS_PASSIVE=off`（或 `0`/`false`）关闭注入。
- `tests/suites/dev_habits.sh` — hook 注入/静默/关闭、分发入口与 `hooks.json` 结构测试。

### `yang-change-notification`

部署完成后的飞书 Card 2.0 变更通知：用固定模板与脚本消除每次格式不一致，也不用每次都交代“用 JSON 2.0 card”。核心内容：

- **两个入口**：`draft` 为默认入口，只在当前回复交付已完成需求候选、已处理问题候选、校验后的卡片预览与发送目标清单；`send` 仅在本轮明确授权后向获准目标发送（私聊与群聊分别授权），`confirmation_required` 或退出码 10 也不自动确认。
- **固定卡片 + 脚本渲染**：`scripts/render_card` 平台入口（Windows `.cmd`/`.ps1`、macOS `.mac.sh`、Linux `.linux.sh`）用 payload 填充 `assets/change-card.json`（Card 2.0，≤200 元素、≤30KB、占位符无残留、固定 `completed_items` 与 `system_link` 两个 markdown 组件仅承载转义标题/校验过的记录链接/校验过的系统访问地址、其余动态文本仅 `plain_text`、禁用 `lark_md` 标签、疑似密钥/令牌扫描），输出卡片 JSON 与 `content_hash`；不允许手写卡片 JSON，也不自动降级到 Card 1.0 或纯文本。
- **内容只读**：已完成需求来自用户确认的需求表，按项目保存私有 profile（`source_kind` 支持 Base / Sheet / manual，`completion_kind` 支持 checkbox / select / text），不假设所有表都是 `IT处理完成`；首次接入需只读字段并确认映射、由用户确认历史基线，用 `record_id` 水位筛出本次候选。标准 Base 来源且 profile 含来源域名 `origin`（有则含 `view_id`）时，`pending` 附带记录链接 `record_url`，卡片把已完成标题显示为可点击链接；电子表格选区链接、手工清单或无法取得时不附链接、不报错。profile 可保存用户确认的系统访问地址 `system_url`，`pending` 会带回并在卡片显示为「系统访问地址：[打开系统](URL)」；缺失时自动隐藏，不从 Base origin 推断，拒绝账号密码、不安全字符与凭据参数。已处理问题来自获准会话与时间窗口，且必须经用户确认“本次已处理”；问题文本只写问题本身，不加“已在本次部署调整/处理”等状态后缀（列入列表即表示已处理）；每条可填核实的 `source_name`，在卡片显示为 `[群聊·群名]` 或 `[私聊·姓名]`（无法核实则退回 `[群聊]`/`[私聊]`）；私聊来源默认不进群聊卡片，明确同意后才可共享（届时姓名也会显示，需提醒用户）。跨来源同题先列候选请用户确认，确认后只保留在已完成需求区、不重复计数；只有单侧内容时固定模板照常发送，空的分区与统计块自动隐藏，摘要只提及实际存在的内容（两侧都空则拒绝渲染）。绝不回写需求表或代填验收。
- **投递防重与状态**：`scripts/notify_state` 平台入口在仓库外私有目录维护 profile、水位、投递记录、最近对象与上次通知时间；每次用 AskUserQuestion 确认目标（最近对象放首位），核实 `open_id`/`chat_id`，`--dry-run` 预演后用确定性幂等键发送，按 `pending → sent / failed / unknown` 登记；已有成功回执不重发，结果不明先核对、不换新键盲重试，只有 `sent` 才更新水位与最近对象；更正优先 `im messages patch`。
- **部署提醒 hook**：仓库根 `hooks/hooks.json` 注册 Claude Code 插件 `PostToolUse`（`Bash|PowerShell`，15 秒超时），调用跨平台分发入口 `deploy_notify_hook.sh`（Windows/Git Bash 转 `.ps1`，macOS/Linux 转 `.mac.sh`/`.linux.sh`；也可直接调用对应平台入口），执行 `deploy*.(ps1|sh)` 成功且非 `-WhatIf`/`--dry-run`、非只读命令、非后台、无失败标记时，注入一次 `additionalContext` 提醒（同 `session_id + prompt_id` 去重）；只提醒不发送、不弹窗，CI、手工终端、其它工具和后台运行不触发。同步脚本只分发 skills，不包含插件 hook；已安装插件目录若是副本，需要更新插件副本并重启 Claude Code。

按需加载的参考文件、脚本与资产：

- `references/content-sources.md` — 只读整理内容：需求表 profile 与不同字段格式适配、Base 记录链接与电子表格选区链接的差异、分页与规范化、水位与首次基线、授权会话问题候选与隐私约束。
- `references/card-delivery.md` — payload、渲染校验、目标确认与授权、幂等键/预演/发送/回读、状态流转、更正清理与 hook 限制。
- `assets/change-card.json` — 固定 Card 2.0 模板（绿色标题“部署完成通知”、统计块、已完成需求（可附记录链接）、已处理问题、系统访问地址（有则）、部署信息与 AI 代发说明）。
- `scripts/render_card.*`、`scripts/notify_state.*`、`scripts/deploy_notify_hook.*` — 原生平台脚本（`.ps1` / `.cmd` / `.mac.sh` / `.linux.sh`，共享 `.core.sh` / `.awk` 与 `lib/`），不依赖 Python/Perl/Node：渲染校验、私有状态与水位、部署提醒 hook（hook 入口 `deploy_notify_hook.sh` 自动分发）。
- `evals/` — 13 条离线行为评测与 12 条触发边界查询夹具（尚未实测）。
- `tests/` — 原生跨平台测试运行器 `tests/run.*` 与 `tests/suites/`，使用临时目录，不发送真实消息。

### `yang-card-message`

给飞书同事发消息的通用 Card 2.0 卡片代发：部署通知之外的正式消息（口径确认、回复答疑、进度说明、简短确认）统一走固定模板，让接收方明确看到消息由 AI 助手代发。核心内容：

- **两个入口**：`draft` 为默认入口，只交付校验后的卡片预览、`content_hash` 与待确认目标；`send` 仅在本轮明确授权后向获准目标发送（私聊与群聊分别授权），不自动发送、不改业务数据。
- **四类固定模板**：`confirm`（口径/待确认清单，橙色）、`reply`（回复答疑，蓝色）、`progress`（进度与结果，绿色）、`ack`（简短确认，浅蓝），payload 为普通 JSON（`kind`、`scope`、`title`、可选 `subtitle`/`intro`/`items`/`footnote`）；`scripts/render_card` 渲染并强制校验 Card 2.0（schema `"2.0"`、≤200 元素、≤30KB、占位符无残留、动态文本仅 `plain_text`、禁用 `lark_md`、`element_id` 唯一、疑似凭据扫描），自动隐藏空 `intro`/`footnote` 与未用 item 槽位。
- **AI 代发标识强制**：标题固定加 `【AI 代发】` 前缀，底部固定输出「本消息由 AI 助手（Claude）通过工具自动代发，非本人手动发送。」；模板缺少标题前缀或代发说明时渲染失败，不允许手写卡片 JSON 或降级为纯文本/Card 1.0。
- **投递与状态**：`scripts/card_state` 在仓库外私有目录维护投递记录与最近目标；确定性幂等键（`cm-` + 20 位 hex）、`check-duplicate`、`record --status pending/sent/failed/unknown`、`targets`。每次用 AskUserQuestion 确认目标并核实 `open_id`/`chat_id`，`--dry-run` 后实发一次（或 `messages-reply --message-id` 按消息回复），回读并按回执登记；已有 `sent` 不重发、`unknown` 先核对不换键盲重试。
- **文件例外**：Card 2.0 没有文件组件且 `--content` 与 `--file` 互斥；需要交付文件时先发卡片（写明文件名与用途）再单独发 `--file` 消息（回复场景用 `messages-reply --file`），不把文件场景伪装成纯文本卡片。
- **边界**：部署/上线变更通知继续用 `yang-change-notification`；逐题问卷澄清用 `yang-business-clarification`；不写需求表或业务数据、不代替业务验收。

按需加载的参考文件、脚本与资产：

- `references/card-delivery.md` — payload 字段与四类示例、渲染校验、目标确认与授权、幂等键/预演/发送/回读、`card_state` 命令、文件附件例外、更正与清理。
- `assets/confirm-card.json`、`reply-card.json`、`progress-card.json`、`ack-card.json` — 四类固定 Card 2.0 模板（含 `【AI 代发】` 标题与代发说明）。
- `scripts/render_card.*`、`scripts/card_state.*` — 原生平台脚本（`.ps1` / `.cmd` / `.mac.sh` / `.linux.sh`，共享 `.core.sh` / `.awk` 与 `lib/`），不依赖 Python/Perl/Node。
- `evals/` — 5 条离线行为评测与 8 条触发边界查询夹具（尚未实测）。
- `tests/suites/card_message.sh` — 原生跨平台测试（模板、渲染、校验、凭证扫描、状态账本与集成），使用临时目录，不发送真实消息。

## 安装

### Claude Code（推荐，一条命令）

```bash
/plugin marketplace add ImYangJiaJun/yang-skill
/plugin install yang-skill@yang-skill
```

### Codex

直接克隆后挂载（Codex 会扫描 `$CODEX_HOME/skills`，默认 `~/.codex/skills`）：

```powershell
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git D:\code\yang-skill
powershell -NoProfile -ExecutionPolicy Bypass -File D:\code\yang-skill\scripts\sync-skills.ps1 -Targets codex -CreateTargets
```

或使用官方的 `skill-installer` 技能（已安装时）：

```bash
python <skills 目录>/skill-installer/scripts/install-skill-from-github.py \
  --repo ImYangJiaJun/yang-skill \
  --path skills/yang-system-architecture \
  --dest ~/.codex/skills
```

`skill-installer` 一次只安装一个技能：安装其他技能时把 `--path` 换为 `skills/yang-business-clarification`、`skills/yang-change-notification`、`skills/yang-multi-host-collab`、`skills/yang-dev-habits` 或 `skills/yang-card-message`；需要全部技能时用 `sync-skills.cmd` / `sync-skills.ps1`（Windows）或 `sync-skills.mac.sh` / `sync-skills.linux.sh`（macOS/Linux）挂载 `skills/*`。飞书相关技能（`yang-business-clarification`、`yang-change-notification`、`yang-card-message`）实际连接飞书还需本机 `lark-cli` 与对应权限，缺少时可离线完成分析、草稿与卡片渲染；`yang-change-notification` 的插件 hook 只在 Claude Code 插件方式下生效，其它工具仅使用技能与脚本。`yang-multi-host-collab` 第一期仅支持 Windows 目标机与 Windows PowerShell 5.1/cmd 入口，需要本机已安装 Orca 并配对远端 Windows 主机（建议各机安装 Argus；不可用会回退并标注来源）。其被动生效与协调依赖根 `hooks/hooks.json` 的 Claude Code 插件 hooks，仅插件安装方式生效，更新插件副本后需重启 Claude Code；其它工具仍按技能描述触发。`yang-dev-habits` 的 SessionStart 习惯注入同样依赖根 `hooks/hooks.json` 的 Claude Code 插件 hook，仅插件安装方式生效，更新插件副本后需重启 Claude Code；其它工具仍按技能描述触发。

### Gemini / Antigravity

```powershell
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git D:\code\yang-skill
powershell -NoProfile -ExecutionPolicy Bypass -File D:\code\yang-skill\scripts\sync-skills.ps1
```

### Windows：Junction 挂载（`sync-skills.ps1` / `sync-skills.cmd`）

```powershell
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git D:\code\yang-skill
powershell -NoProfile -Command "& 'D:\code\yang-skill\scripts\sync-skills.ps1' -Targets claude,agents"
```

也可在 cmd 中运行 `D:\code\yang-skill\scripts\sync-skills.cmd -Targets claude,agents`（薄包装，内部调用 `powershell.exe`，仅需 Windows PowerShell 5.1）。`sync-skills.ps1` 把 `skills/*` 以 Junction 方式挂到各工具的技能目录，之后改本仓库即时对所有工具生效。

- 默认目标为 `claude,agents,gemini`（不含 `codex`，需显式 `-Targets codex`；通过 `-File` 调用时一次只能传一个目标，多目标请用上方 `-Command` 形式或在 PowerShell 会话内直接执行脚本）。
- Codex 目录优先取环境变量 `CODEX_HOME`，未设置时使用 `$HOME\.codex\skills`。
- 目标技能目录不存在时默认跳过；加 `-CreateTargets` 自动创建。
- `-WhatIf` 只打印计划；`-Remove` 只删除指向本仓库技能目录的 Junction，其他路径保留并提示人工确认。

### macOS / Linux：符号链接挂载（`sync-skills.mac.sh` / `sync-skills.linux.sh`）

```bash
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git ~/yang-skill
sh ~/yang-skill/scripts/sync-skills.mac.sh --targets claude,agents,gemini  # macOS；Linux 改用 sync-skills.linux.sh
sh ~/yang-skill/scripts/sync-skills.mac.sh --create-targets --dry-run      # 预演；去掉 --dry-run 执行
sh ~/yang-skill/scripts/sync-skills.mac.sh --remove
# 兼容入口 sync-skills.sh 会按 uname 自动转到 .mac.sh / .linux.sh
```

选项：`-t, --targets LIST`（默认 `claude,agents,gemini`）、`--repo PATH`、`--create-targets`、`--remove`、`-n, --dry-run`。与 PowerShell 版语义一致：只创建指向本仓库技能目录的符号链接，`--remove` 只移除指向本仓库的链接，其他路径保留。

## 验证与评测

仓库自带不依赖 Python/Perl/Node 的原生跨平台检查与反馈工具：

```bash
# Linux；macOS 把 .linux.sh 换成 .mac.sh；Windows 用 scripts\validate-skills.cmd 或 scripts\validate-skills.ps1
sh scripts/validate-skills.linux.sh --strict
bash tests/run.linux.sh
sh skills/yang-system-architecture/scripts/gate_checks.linux.sh --self-test
sh skills/yang-system-architecture/scripts/skill_feedback.linux.sh --help
```

- `validate-skills --strict`（平台入口）：校验结构、frontmatter、本地 Markdown 链接、技能内 JSON 与插件清单一致性；`--strict` 把警告也视为失败。
- `tests/run`（平台入口）：原生测试运行器，覆盖验证器、门禁参考实现、反馈工具、`yang-change-notification` 三个脚本、`yang-card-message` 的 `render_card`/`card_state` 与模板集成、`yang-multi-host-collab` 的脚本与 mock Orca、`yang-dev-habits` 的 SessionStart hook（5 个平台变体）与 `hooks/hooks.json` 接线及仓库集成；反馈测试使用临时目录与假 `gh`，通知测试使用临时状态目录与 hook 标记目录，不发送真实消息、不创建真实 issue；多机协同测试使用临时 `YANG_MULTI_HOST_HOME` 与假 Orca（`YANG_ORCA_CLI`）/离线主机夹具，不触发真实推送、远端终端、删除或 Argus，并以 mock 覆盖 cleanup 预览/执行闸门/批量 worker-release/自动清理、被动 hook 事件与 `coordinate` 路由、本机执行与委派防回环、登记窗口复用与 batch `target=auto`。Windows 上 `tests\run.cmd` / `run.ps1` 需要 Git Bash（脚本会同时验证 `.ps1` 与 `.cmd` 入口）；macOS/Linux 只验证多机脚本的平台占位返回。`yang-multi-host-collab` 脚本一期只支持 Windows，`.mac.sh`/`.linux.sh` 返回 `platform_unsupported`。
- `gate_checks --self-test`（平台入口）：门禁参考函数的正反例自检（字面量扫描与剥离、`super::` 解析、SQL 迁移精确登记、违规身份棘轮等）。
- `skill_feedback --help`（平台入口）：查看自反馈命令（`report` / `setup` / `flush` / `status` / `--dry-run`）；也可用 `status` 查看本地队列与授权状态，不会联网或写入目标项目。

上述检查由 GitHub Actions 工作流 `.github/workflows/validate.yml` 在 Ubuntu / macOS / Windows 三平台自动执行（不使用 `setup-python`；Windows 额外用 PowerShell 5.1 解析全部 `.ps1` 脚本语法）。脚本约定：每个逻辑脚本提供 `.cmd` / `.ps1` / `.mac.sh` / `.linux.sh` 入口，共享 `.core.sh` / `.awk` / `lib/` 实现，按环境选择入口。

`skills/yang-system-architecture/evals/` 提供 5 条行为评测用例与 20 条触发边界查询夹具，但**尚未运行任何模型评测，也没有已测得的分数或结论**；手动执行协议见 `skills/yang-system-architecture/evals/README.md`。

`skills/yang-business-clarification/evals/`、`skills/yang-change-notification/evals/`、`skills/yang-card-message/evals/` 与 `skills/yang-multi-host-collab/evals/` 提供离线行为评测与触发边界夹具，**同样尚未实测，不记录通过率或评分**。执行评测时禁止使用真实飞书、网络写入、真实账号、真实业务数据与生产链接；多机协同评测还禁止真实 Orca/Argus/远端终端、真实 push、部署或消息发送，只把 `prompt` 交给执行者，并分别做加载与不加载该技能的 with/without 对照，按预期输出与断言核对行为。

## 自反馈与自我进化

`yang-system-architecture` 在使用中暴露的 **Skill 自身问题**（规则误报/漏报、门禁/校验/同步脚本报错、规则与模板/参考冲突、旧仓适配指引缺失、模板缺口、用户纠正）应由代理按 `SKILL.md` §0.6 当场通过 `skills/yang-system-architecture/scripts/skill_feedback` 的当前平台入口记录并上报；目标项目自身的架构债务、普通业务 Bug、依赖或环境问题不在上报范围。

- 触发后代理立即记录，默认只写本机队列，不阻塞当前任务；首次自动提交前须获得用户一次授权（`setup --enable-auto` 持久化），拒绝授权时仍保留本地记录，不再重复询问。
- 本地目录默认 `~/.yang-skill/feedback/`（可用环境变量 `YANG_SKILL_FEEDBACK_HOME` 覆盖），保存 `config.json` 与按稳定指纹归档的记录；绝不写入目标项目或 Skill 安装目录。
- 授权后且 `gh` 可用时自动向 `ImYangJiaJun/yang-skill` 提交脱敏 issue；`gh` 缺失、未登录或网络失败时保持本地 `pending`，之后用 `flush` 重试。同一问题按指纹去重并递增 `occurrences`；本地每日自动提交上限默认 10 条（可在配置中调整）。
- 隐私白名单：仅上报 Skill 名称/版本、运行模式、类别、脱敏后的症状/期望/实际、Skill 仓库内相对路径证据，以及白名单 target profile 字段（`backend`、`db`、`frontend`、`package_manager`、`legacy`）。禁止携带项目名、绝对路径、源码片段、日志、凭据、邮箱与业务数据；脚本对自由文本另做脱敏兜底。
- 自反馈不会自动修改 Skill，也不会自动 `git commit` / 建 PR / 打 tag。GitHub 侧对应表单见 `.github/ISSUE_TEMPLATE/skill-feedback.yml`。
- 限制：自动触发依赖宿主代理遵守 `SKILL.md` §0.6；若代理在调用脚本前异常退出，本轮无法补报（宿主生命周期 hook 属后续工作）。

```bash
# 以下为 Linux 入口；macOS 改为 .mac.sh，Windows 用 scripts\skill_feedback.cmd 或 .ps1
# 记录一条 Skill 自身问题（--json 可从 stdin 读取结构化字段）
sh skills/yang-system-architecture/scripts/skill_feedback.linux.sh report \
  --category false_positive --summary "..." --expected "..." --actual "..." \
  --evidence "skills/yang-system-architecture/references/gate-patterns.md:54" \
  --mode audit \
  --target-profile "backend=yang-base,db=postgresql,frontend=vue3,package_manager=npm,legacy=true"
# 首次授权自动提交（持久化，之后不再询问用户）
sh skills/yang-system-architecture/scripts/skill_feedback.linux.sh setup --enable-auto
# 查看本地队列/授权状态，重试 pending，或预览上报而不真正创建 issue
sh skills/yang-system-architecture/scripts/skill_feedback.linux.sh status
sh skills/yang-system-architecture/scripts/skill_feedback.linux.sh flush
sh skills/yang-system-architecture/scripts/skill_feedback.linux.sh report --dry-run ...
```

## 维护约定

- 本仓库是唯一事实源；各 Agent 工具目录只放 Junction / 符号链接，不放副本。
- 新增技能：`skills/<name>/SKILL.md`，`name` 使用小写 kebab-case 且必须与目录名一致；frontmatter 允许字段为 `name`、`description` 及可选的 `metadata` / `license` / `compatibility` / `allowed-tools`；`description` 只描述触发条件、不复述流程。
- 校验规则（`scripts/validate-skills` 平台入口）：`description` 超过 1024 字符报错、超过 500 字符告警；正文超过 500 行告警（不含 frontmatter）；检查技能目录内所有 Markdown 的本地链接与 JSON 可解析性；校验 `.claude-plugin/` 清单的 semver 与 marketplace 版本一致性。
- 脚本约定：不要引入 Python/Perl/Node 运行时依赖；每个逻辑脚本提供 `.ps1`（Windows PowerShell 5.1）、`.cmd`（薄包装）、`.mac.sh`、`.linux.sh` 入口，共享实现放 `.core.sh` / `.awk` / `lib/`；`.ps1`、`.cmd` 为 CRLF，其余 LF；skill 内共享库复制到该 skill 的 `scripts/lib/`。
- 重参考放 `references/`，并在正文写明「何时读它」；正文建议保持在 500 行以内。
- 每次改动后运行 `scripts/validate-skills` 平台入口的 `--strict`（以及上节列出的其他检查）。
- 发布技能变更时同步提升 `.claude-plugin/plugin.json` 版本，并与 `.claude-plugin/marketplace.json` 中的插件版本保持一致，同时更新 `CHANGELOG.md`。
- 自反馈相关单测必须使用临时 `YANG_SKILL_FEEDBACK_HOME` 与假 `gh`，严禁在测试或 CI 中创建真实 issue；真实配置与待提交队列保存在仓库外（默认 `~/.yang-skill/feedback/`），不得提交到本仓库。
- `evals/` 夹具尚未实测，在真实运行并记录结果前不得填写通过率或评分；业务澄清评测必须禁用真实资源，只把 `prompt` 交给执行者并分别做加载/不加载技能的对照。
- `yang-business-clarification` 的文档、模板与夹具只使用虚构脱敏样例，不写真实业务案例、账号或生产链接；实际连接飞书需本机 `lark-cli` 与对应权限，缺少时可离线完成分析与草稿，外部写入须获本轮明确授权且默认不代填、不代验收。
- `yang-change-notification` 同样只用虚构脱敏样例，不写入真实表链接、账号、令牌或聊天原文；私有状态与临时 payload/卡片只放仓库外目录；测试与 CI 禁止发送真实消息。插件 hook 配置在仓库根 `hooks/hooks.json`，不在技能校验扫描范围内，改动时由 `tests/suites/change_notification.sh` 校验路径、matcher、超时与脚本行为；hook 只提醒、不发送，且仅 Claude Code 生效。

- `yang-card-message` 同样只用虚构脱敏样例，不写入真实联系人/群 ID、聊天原文、账号或令牌；状态账本与临时 payload/卡片放仓库外（默认 `%LOCALAPPDATA%\yang-skill\card-message\` 或 `$XDG_STATE_HOME/yang-skill/card-message/`，`YANG_CARD_MESSAGE_HOME` 可覆盖）；测试与 CI 禁止发送真实消息。新增模板或渲染逻辑时必须保留 `【AI 代发】` 标题前缀与「非本人手动发送」说明的强制校验；文件附件保持「卡片 + 单独 `--file` 消息」例外，不引入纯文本降级；部署通知与问卷仍分别归 `yang-change-notification` 与 `yang-business-clarification`。
- `yang-multi-host-collab` 的场景数据与状态（队列、校准、调度记录、Handoff 记录、批量状态、配置）只放仓库外 `YANG_MULTI_HOST_HOME`（默认 `%LOCALAPPDATA%\yang-skill\multi-host\`）；文档、评测与测试不使用真实主机名/IP、账号、密钥或生产链接，测试用 `mock.example` 与 mock Orca/离线主机夹具；真实执行前遵循 Git 护栏（master 仅本地 commit/merge 自动，push master、部署/发布等必须在用户当前轮确认后执行，禁止 master force/reset/delete）。`cleanup` 只清本技能登记且确认不再使用的 worktree 与会话窗口（默认空闲 30 分钟、`cleanup_auto` 默认开启），永远保留分支、不带 `--force`、不碰用户自建资源或 Orca 全局清理规则。

- `yang-dev-habits` 只注入 SessionStart 策略文本、不做工具拦截（`YANG_DEV_HABITS_PASSIVE=off` 可关闭）；其习惯来自近期会话归纳，是默认工作方式，项目 `AGENTS.md`/`CLAUDE.md` 与用户当轮明确指令优先；项目特定习惯（飞书需求表回写、card2 通知等）不得写进该技能的全局规则。`hooks/hooks.json` 的 `SessionStart` 顺序保持 `yang-multi-host-collab` 在前、`yang-dev-habits` 在后，测试断言依赖该顺序。

## 许可

MIT
