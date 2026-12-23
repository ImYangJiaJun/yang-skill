# Changelog

本仓库变更记录，格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [Semantic Versioning](https://semver.org/lang/zh-CN/)。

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
