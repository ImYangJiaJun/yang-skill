# Changelog

本仓库变更记录，格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [Semantic Versioning](https://semver.org/lang/zh-CN/)。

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
