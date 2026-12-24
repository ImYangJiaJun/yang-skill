# yang-skill

个人 Agent 技能库：面向 `yang-base` / `yang-db` / `yang-runtime` 系项目（含 MySQL、PostgreSQL 存量库，React 与 Vue 3 前端）的架构治理规范，以及基于飞书问卷的业务需求澄清与确认流程。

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
- `scripts/gate_checks.py` — Tier A/B 门禁参考函数（字面量扫描与剥离、`super::` 深度解析、SQL 迁移精确登记、违规身份棘轮等），运行 `python skills/yang-system-architecture/scripts/gate_checks.py --self-test` 自检。
- `scripts/skill_feedback.py` — Skill 运行期自反馈工具：本地队列、脱敏兜底、按稳定指纹去重并递增 `occurrences`、`gh` 自动提交与 `pending` 失败回退；支持 `report`（flag 或 `--json` stdin）、`setup --enable-auto`、`flush`、`status` 与 `--dry-run`，通常由 §0.6 协议自动触发。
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
pwsh -File D:\code\yang-skill\scripts\sync-skills.ps1 -Targets codex -CreateTargets
```

或使用官方的 `skill-installer` 技能（已安装时）：

```bash
python <skills 目录>/skill-installer/scripts/install-skill-from-github.py \
  --repo ImYangJiaJun/yang-skill \
  --path skills/yang-system-architecture \
  --dest ~/.codex/skills
```

`skill-installer` 一次只安装一个技能：安装 `yang-business-clarification` 时把 `--path` 换为 `skills/yang-business-clarification`；需要全部技能时用 `sync-skills.ps1` / `sync-skills.sh` 挂载 `skills/*`。该技能实际连接飞书还需本机 `lark-cli` 与对应权限，缺少时可离线完成分析与草稿。

### Gemini / Antigravity

```powershell
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git D:\code\yang-skill
pwsh -File D:\code\yang-skill\scripts\sync-skills.ps1
```

### Windows：Junction 挂载（`sync-skills.ps1`）

```powershell
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git D:\code\yang-skill
pwsh -NoProfile -Command "& 'D:\code\yang-skill\scripts\sync-skills.ps1' -Targets claude,agents"
```

`sync-skills.ps1` 把 `skills/*` 以 Junction 方式挂到各工具的技能目录，之后改本仓库即时对所有工具生效。

- 默认目标为 `claude,agents,gemini`（不含 `codex`，需显式 `-Targets codex`；通过 `pwsh -File` 调用时一次只能传一个目标，多目标请用上方 `-Command` 形式或在 PowerShell 会话内直接执行脚本）。
- Codex 目录优先取环境变量 `CODEX_HOME`，未设置时使用 `$HOME\.codex\skills`。
- 目标技能目录不存在时默认跳过；加 `-CreateTargets` 自动创建。
- `-WhatIf` 只打印计划；`-Remove` 只删除指向本仓库技能目录的 Junction，其他路径保留并提示人工确认。

### macOS / Linux：符号链接挂载（`sync-skills.sh`）

```bash
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git ~/yang-skill
bash ~/yang-skill/scripts/sync-skills.sh                              # 默认 claude,agents,gemini
bash ~/yang-skill/scripts/sync-skills.sh --targets claude,agents,codex # codex 走 ${CODEX_HOME:-$HOME/.codex}/skills
bash ~/yang-skill/scripts/sync-skills.sh --create-targets
bash ~/yang-skill/scripts/sync-skills.sh --dry-run
bash ~/yang-skill/scripts/sync-skills.sh --remove
```

选项：`-t, --targets LIST`（默认 `claude,agents,gemini`）、`--repo PATH`、`--create-targets`、`--remove`、`-n, --dry-run`。与 PowerShell 版语义一致：只创建指向本仓库技能目录的符号链接，`--remove` 只移除指向本仓库的链接，其他路径保留。

## 验证与评测

仓库自带仅依赖 Python 3 标准库的检查与反馈工具（无需第三方依赖）：

```bash
python scripts/validate-skills.py --strict
python -m unittest discover -s tests -v
python skills/yang-system-architecture/scripts/gate_checks.py --self-test
python skills/yang-system-architecture/scripts/skill_feedback.py --help
```

- `validate-skills.py --strict`：校验结构、frontmatter、本地 Markdown 链接、技能内 JSON 与插件清单一致性；`--strict` 把警告也视为失败。
- `unittest`：`validate-skills.py`、`gate_checks.py` 与 `skill_feedback.py`（`tests/test_skill_feedback.py`）的回归单测；反馈测试使用临时目录与假 `gh`，不创建真实 issue。
- `gate_checks.py --self-test`：门禁参考函数的正反例自检（字面量扫描与剥离、`super::` 解析、SQL 迁移精确登记、违规身份棘轮等）。
- `skill_feedback.py --help`：查看自反馈命令（`report` / `setup` / `flush` / `status` / `--dry-run`）；也可用 `skill_feedback.py status` 查看本地队列与授权状态，不会联网或写入目标项目。

上述检查由 GitHub Actions 工作流 `.github/workflows/validate.yml` 在 Ubuntu / Windows + Python 3.12 双平台自动执行（Windows 额外解析 `scripts/sync-skills.ps1` 语法）。

`skills/yang-system-architecture/evals/` 提供 5 条行为评测用例与 20 条触发边界查询夹具，但**尚未运行任何模型评测，也没有已测得的分数或结论**；手动执行协议见 `skills/yang-system-architecture/evals/README.md`。

`skills/yang-business-clarification/evals/` 提供离线行为评测与触发边界夹具，**同样尚未实测，不记录通过率或评分**。执行评测时禁止使用真实飞书、网络写入、真实账号、真实业务数据与生产链接；只把 `prompt` 交给执行者，并分别做加载与不加载该技能的 with/without 对照，按预期输出与断言核对行为。

## 自反馈与自我进化

`yang-system-architecture` 在使用中暴露的 **Skill 自身问题**（规则误报/漏报、门禁/校验/同步脚本报错、规则与模板/参考冲突、旧仓适配指引缺失、模板缺口、用户纠正）应由代理按 `SKILL.md` §0.6 当场通过 `scripts/skill_feedback.py` 记录并上报；目标项目自身的架构债务、普通业务 Bug、依赖或环境问题不在上报范围。

- 触发后代理立即记录，默认只写本机队列，不阻塞当前任务；首次自动提交前须获得用户一次授权（`setup --enable-auto` 持久化），拒绝授权时仍保留本地记录，不再重复询问。
- 本地目录默认 `~/.yang-skill/feedback/`（可用环境变量 `YANG_SKILL_FEEDBACK_HOME` 覆盖），保存 `config.json` 与按稳定指纹归档的记录；绝不写入目标项目或 Skill 安装目录。
- 授权后且 `gh` 可用时自动向 `ImYangJiaJun/yang-skill` 提交脱敏 issue；`gh` 缺失、未登录或网络失败时保持本地 `pending`，之后用 `flush` 重试。同一问题按指纹去重并递增 `occurrences`；本地每日自动提交上限默认 10 条（可在配置中调整）。
- 隐私白名单：仅上报 Skill 名称/版本、运行模式、类别、脱敏后的症状/期望/实际、Skill 仓库内相对路径证据，以及白名单 target profile 字段（`backend`、`db`、`frontend`、`package_manager`、`legacy`）。禁止携带项目名、绝对路径、源码片段、日志、凭据、邮箱与业务数据；脚本对自由文本另做脱敏兜底。
- 自反馈不会自动修改 Skill，也不会自动 `git commit` / 建 PR / 打 tag。GitHub 侧对应表单见 `.github/ISSUE_TEMPLATE/skill-feedback.yml`。
- 限制：自动触发依赖宿主代理遵守 `SKILL.md` §0.6；若代理在调用脚本前异常退出，本轮无法补报（宿主生命周期 hook 属后续工作）。

```bash
# 记录一条 Skill 自身问题（--json 可从 stdin 读取结构化字段）
python skills/yang-system-architecture/scripts/skill_feedback.py report \
  --category false_positive --summary "..." --expected "..." --actual "..." \
  --evidence "skills/yang-system-architecture/references/gate-patterns.md:54" \
  --mode audit \
  --target-profile "backend=yang-base,db=postgresql,frontend=vue3,package_manager=npm,legacy=true"
# 首次授权自动提交（持久化，之后不再询问用户）
python skills/yang-system-architecture/scripts/skill_feedback.py setup --enable-auto
# 查看本地队列/授权状态，重试 pending，或预览上报而不真正创建 issue
python skills/yang-system-architecture/scripts/skill_feedback.py status
python skills/yang-system-architecture/scripts/skill_feedback.py flush
python skills/yang-system-architecture/scripts/skill_feedback.py report --dry-run ...
```

## 维护约定

- 本仓库是唯一事实源；各 Agent 工具目录只放 Junction / 符号链接，不放副本。
- 新增技能：`skills/<name>/SKILL.md`，`name` 使用小写 kebab-case 且必须与目录名一致；frontmatter 允许字段为 `name`、`description` 及可选的 `metadata` / `license` / `compatibility` / `allowed-tools`；`description` 只描述触发条件、不复述流程。
- 校验规则（`scripts/validate-skills.py`）：`description` 超过 1024 字符报错、超过 500 字符告警；正文超过 500 行告警（不含 frontmatter）；检查技能目录内所有 Markdown 的本地链接与 JSON 可解析性；校验 `.claude-plugin/` 清单的 semver 与 marketplace 版本一致性。
- 重参考放 `references/`，并在正文写明「何时读它」；正文建议保持在 500 行以内。
- 每次改动后运行 `scripts/validate-skills.py --strict`（以及上节列出的其他检查）。
- 发布技能变更时同步提升 `.claude-plugin/plugin.json` 版本，并与 `.claude-plugin/marketplace.json` 中的插件版本保持一致，同时更新 `CHANGELOG.md`。
- 自反馈相关单测必须使用临时 `YANG_SKILL_FEEDBACK_HOME` 与假 `gh`，严禁在测试或 CI 中创建真实 issue；真实配置与待提交队列保存在仓库外（默认 `~/.yang-skill/feedback/`），不得提交到本仓库。
- `evals/` 夹具尚未实测，在真实运行并记录结果前不得填写通过率或评分；业务澄清评测必须禁用真实资源，只把 `prompt` 交给执行者并分别做加载/不加载技能的对照。
- `yang-business-clarification` 的文档、模板与夹具只使用虚构脱敏样例，不写真实业务案例、账号或生产链接；实际连接飞书需本机 `lark-cli` 与对应权限，缺少时可离线完成分析与草稿，外部写入须获本轮明确授权且默认不代填、不代验收。

## 许可

MIT
