# yang-skill

个人 Agent 技能库：面向 `yang-base` / `yang-db` / `yang-runtime` 系项目（含 MySQL、PostgreSQL 存量库，React 与 Vue 3 前端）的架构治理规范。

一份仓库事实源，Claude Code / Codex / Gemini / Antigravity 等多套 Agent 工具都能直接拉取。

## 技能索引（按症状检索）

| 你的处境 / 触发词 | 该读的技能 |
|---|---|
| 「这个仓太乱了」「模块耦在一起」「9,000 行 store.rs 不敢动」 | `yang-system-architecture` |
| 「想加 CI 门禁，但不知道锁什么」「门禁能被绕过」 | `yang-system-architecture` §3 + `references/gate-patterns.md` |
| 「Worker panic 了进程还是绿的」「退出时任务被 abort」 | `yang-system-architecture` §2.1.5 + `references/contract-and-worker-templates.md` |
| 「后端接口没有类型，前端全靠手写」「`as never` 越来越多」 | `yang-system-architecture` §4 (P4) + `references/contract-and-worker-templates.md` |
| 「要照搬 yang-system 的做法，但我们是 PG + Vue」 | `yang-system-architecture` §1 Phase 0 + §6 参考索引 |

## 技能列表

### `yang-system-architecture`

`yang-base` 系项目的架构降熵 playbook。核心内容：

- **Phase 0 代际分流**：7 维诊断（Addon 层级 / Schema 事实源 / 认证通道 / 路由 parity / 响应形态 / 前端栈与包管理 / 脚本现状），先分流再动刀。
- **单向依赖硬约束**：`infrastructure ⇸ addon`、`domain ⇸ runtime`、前端 `shared ← engine ← features ← shell`，以及 `trait` 端口注入跨域调度器的标准解法。
- **门禁分层**：Tier A 通用必选（`production_source`、依赖方向、`static` 台账、契约传输唯一性、`--self-test` 元断言）／Tier B 条件启用（SQL 迁移完整性、管理员等价权限分类、首屏零 `@radix-ui` 等），含精确相等棘轮铁律。
- **六步闭环**：P0 冷启动建账 → P1 正确性缺口 → P2 巨石下沉 → P3 运行期解耦 → P4 契约贯通 → P5 遗留清扫。
- **等价性证明**：路由/测试快照 diff、跨层分类常量同批同步、摘除式变异检验。
- **红线反制表**：`as never`、时间戳 `0` 渲染成 1970、全跳过复用 partial 文案、跨框架重写、事务外预读撞唯一键、`openapi.rs` body/definitions 坑、Windows `os error 1455` 假故障等。
- **参考实现索引**：指向 `ImYangJiaJun/yang-system` 的精确文件路径（含 `references/` 离线模板兜底）。

按需加载的参考文件：

- `references/gate-patterns.md` — `check_architecture.py` / `run_ci.py` 编写与防绕过模式（嵌套块注释、`super::` 深度解析、前端路径归一化、棘轮函数、过滤串假绿）。
- `references/contract-and-worker-templates.md` — `WorkerLifecycle`（零外部依赖并发 join）、`examples/openapi-dump.rs` + `dump_openapi.py`、跨 React/Vue 通用 `typed-client.ts` 完整实现。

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
pwsh -File D:\code\yang-skill\scripts\sync-skills.ps1 -Targets codex
```

或使用官方的 `skill-installer` 技能（已安装时）：

```bash
python <skills 目录>/skill-installer/scripts/install-skill-from-github.py \
  --repo ImYangJiaJun/yang-skill \
  --path skills/yang-system-architecture \
  --dest ~/.codex/skills
```

### Gemini / Antigravity

```powershell
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git D:\code\yang-skill
pwsh -File D:\code\yang-skill\scripts\sync-skills.ps1
```

### 任意工具 / 本地开发（Junction 免拷贝）

```powershell
git clone --depth 1 https://github.com/ImYangJiaJun/yang-skill.git D:\code\yang-skill
pwsh -File D:\code\yang-skill\scripts\sync-skills.ps1 -Targets "claude","agents"
```

`sync-skills.ps1` 把 `skills/*` 以 Junction 方式挂到各工具的技能目录，之后改本仓库即时对所有工具生效。

## 维护约定

- 本仓库是唯一事实源；各 Agent 工具目录只放 Junction，不放副本。
- 新增技能：`skills/<name>/SKILL.md`，frontmatter 只写 `name` + `description`，description 只描述触发条件、不复述流程。
- 技巧类内容 < 500 行；重参考放 `references/`，并在正文写明「何时读它」。
- 每次改动后跑 `scripts/validate-skills.py` 做结构校验。

## 许可

MIT
