---
name: yang-system-architecture
description: Use when auditing architecture entropy, decomposing monolith modules or store files, building enforceable architecture gates, unifying worker/state/error boundaries, or introducing OpenAPI typed contracts in backend and frontend projects built on yang-base, yang-db, or yang-runtime (including legacy PostgreSQL/MySQL and React/Vue repositories). Skip for routine feature additions or single-point bugfixes covered by the project's AGENTS.md.
metadata:
  short-description: yang-base 同系项目架构降熵、门禁建设与渐进迁移规范
---

# yang-base 系项目架构规范与渐进降熵指南

核心原则：**单一事实来源（SSOT）、规范唯一实现、深模块、单向低耦合、删除优于累积、规范机械化强制、外部契约严格等价。**

**违反规则的字面要求，等同于违反规则的精神。** 严禁将示例仓的特定业务概念或历史包袱生搬硬套到异构项目；动刀前必须先完成第 1 节的代际分流诊断。

---

## 1. 动刀前代际分流诊断（Phase 0 Triage）

旧架构项目与参考仓存在代际差异。规划或改代码前，先核查以下 7 个可观测事实并锁定对应策略：

| 诊断维度 | 可观测事实 A | 可观测事实 B | 强制执行策略 |
|---|---|---|---|
| **1. Addon 层级** | 多业务域（如 `account` + `access` + `feishu`） | 单一业务 Addon（如全仓仅挂 1 个 `AddonSpec`） | A 走两级 `src/addon/<addon>/<module>/`；B 保持单级 `src/addon/<module>/`（除非业务确需拆独立授权/复用边界，禁止为凑层级硬套空壳 Addon） |
| **2. 数据库 Schema** | 已用 `fields!` 声明式同步、无 `migrations/` | 存量库已有 `migrations/*.sql` / `migrate.rs`（尤含 PG `app.*` schema、触发器、部分/表达式索引、多进程 ETL） | **一仓只准保留一套 Schema 事实源**：A 禁建 SQL 迁移；B **保留 `migrations/` 为唯一 DDL 事实源**（补「未登记 SQL 文件」门禁），未完成只读零差集 `adopted` 验证前严禁启用自动 `schema_sync` |
| **3. 认证与授权通道** | 已开启 `yang-base` `"token"` feature（内置 `TokenAuthMiddleware` 写 `ActionContext`） | 未开 `"token"` feature（走外层 axum `guard` 中间件或冻结的遗留 Cookie 会话） | 因 `yang-base` 的 `ActionContext::with_user` 为 `pub(crate)`，**B 若去掉 `.public()` 会触发框架内置守卫对全量请求一律拒 401**！A 用 `Action` 权限串声明（仅真公开标 `.public()`）；B 保持 `.public()` 绕开内置 JWT 守卫，但必须收口到**单一外层路由鉴权表/中间件**并用门禁锁死「每条路由必在鉴权表或免登白名单登记」 |
| **4. 路由与 Parity** | 新建接口或已统一 `/api/v1/` | 存量 `/api/...` 路径、旧错误码/文案或 `preserve_order` + `float_roundtrip` 逐字节对拍契约 | 存量对外路径、线格式、错误码数值与 JSON 键序属于**冻结契约，重构严禁改动**；新接口按项目既有前缀规整 |
| **5. 响应数据形态** | 编译期固定字段结构 | 运行期动态列矩阵 / 报表 / 透传 JSON 行 | 固定结构必须定义具名 `Input`/`Output`（`JsonSchema`）；动态矩阵只强类型化外层信封与列元数据，行数据保留 `Map<String, Value>` / `RawValue`，不得强转固定 struct 破坏键序或浮点精度 |
| **6. 前端栈与包管理** | React 19 + AntD + `shared/ui`（Radix）双轨 + `pnpm` | 纯 React + AntD 单轨，或 **Vue 3 + Element Plus**；使用 `npm`（`package-lock.json`） | **严禁跨框架重写前端、强升大版本或强改包管理器**。脚本按锁文件自适应 `pnpm` / `npm`；首屏禁 `@radix-ui` 仅在依赖含 `@radix-ui` 时启用 |
| **7. 脚本与 CI** | 已有 `check_architecture.py` / `run_ci.py` | 无门禁脚本、无 `openapi-dump`、甚至无独立 `[workspace]` | 先执行 **P0 冷启动移植**（补 Cargo 空 `[workspace]`、采集现有测试与路由快照、植入裁剪版门禁与棘轮），再进入业务重构 |

---

## 2. 标准目录形状与单向依赖硬约束

### 2.1 后端目录（多 Addon vs 单 Addon 二选一）

```text
# 形态 A：多 Addon 项目                      # 形态 B：单 Addon 项目
src/                                         src/
├── addon/                                   ├── addon/
│   └── <addon>/                             │   ├── mod.rs          # 装配 AddonSpec（注册各 ModuleSpec）
│       ├── mod.rs      # AddonSpec 装配      │   ├── domain/         # Addon 级共享领域机制与持久化端口
│       ├── domain/     # Addon 级共享机制    │   ├── runtime/        # 常驻业务 Worker + handles.rs
│       ├── runtime/    # 业务 Worker+handles │   └── <module>/       # 业务模块三件套
│       └── <module>/   # mod/table/actions  │       ├── mod.rs      # ModuleSpec（路由/权限/投影）
├── infrastructure/     # 通用技术底座        │       ├── [table.rs]  # 仅 fields! 项目声明主表
├── config/                                  │       ├── actions/    # 一 Action 一文件（handle + register）
├── app.rs              # 唯一组合根          │       └── [domain/]   # 模块私有复杂领域逻辑（按需）
└── bootstrap.rs        # 启动/监督/停机排空  ├── infrastructure/     # DB/Redis/审计/限流/WorkerLifecycle
                                             ├── config/  app.rs  bootstrap.rs
```

后端硬规则：
1. **单向依赖链**：
   - 层间方向：`infrastructure` ← `addon::domain` ← `addon::<module>::actions`，且 `addon::domain` ← `addon::runtime`。
   - **`src/infrastructure/**` 生产代码对 `crate::addon` 零引用**（**注意方向**：`addon/domain` 正向调用 `infrastructure` 的 `audit`、`rate_limit`、DB 封装完全合法，严禁把箭头画反）。
   - 若 `infrastructure/` 中有跨多业务域的通用调度器（如定时作业执行器），必须在 `infrastructure` 定义抽象 `trait` 端口，在 `app.rs` / `bootstrap.rs` 组合根注入业务实现，不得在 `infrastructure` 直接 `use crate::addon::*`。
   - `domain/` 严禁反向引用 `runtime/`；`actions/` 只准经 `runtime::handles` 唤醒或查询后台 Worker。
2. **一 Action 一文件（防浅模块前提下）**：
   - `actions/<name>.rs` 内含强类型输入、恰好一个 `pub(super) async fn handle` 和一个自包含 `pub(super) fn register`；`actions/mod.rs` 只放模块清单与 `ACTIONS` 数组。
   - **先沉领域再拆路由**：面对 3,000–9,000 行的 `store.rs` 或巨型模块，必须先把查询/计算/状态机按业务概念沉入 `domain/`，再拆薄 `actions/`；禁止保留 9,000 行 `store.rs` 不动却机械拆出上百个 15 行纯转发壳。
3. **路由级鉴权单源化**：
   - 已开 `"token"` feature 的项目：除真公开入口外严禁标 `.public()`，权限全部声明在 `ActionBuilder` 上。
   - 未开 `"token"` feature 的外置鉴权旧仓：**保留 `ModuleSpec` 的 `.public()`**（防内置 `AuthorizationPolicy` 无用户上下文误拒 401），但严禁在几十个 `handle` 里各自手写散装 `require_session`——统一收敛到外层 axum `guard` 路由鉴权映射表（或集中式请求守卫 + 路由普查门禁），行/列级动态范围（如 `data_perm`）留在 `domain/` 查询层。
4. **表归属（仅限 `fields!` 项目）**：`ModuleSpec::table` 仅受单个 `Option<TableSpec>`（框架硬形状：一张声明式表 = 一个 `ModuleSpec`）。无 Action 的从属子表可定义为 `domain/*_table.rs` 并在所属 `<addon>/mod.rs` 注册为纯表 `ModuleSpec`，严禁塞进 `infrastructure/schema.rs`。
5. **常驻 Worker 与关闭监督**：
   - Web 进程内所有常驻后台任务统一封装在 `WorkerLifecycle` 中（离线 cron CLI 独立二进制如 `*-etl` 不强改常驻 Worker）。
   - `shutdown()` 必须先广播停止信号，再**使用纯 `tokio::join!` 并发等待主任务与伴随任务（如 watchdog）退出并完整拼接全部失败原因**，严禁主任务报错即提前 `?` 返回导致伴随任务被 `Drop` 静默 abort。
   - 全部常驻 Worker 必须暴露 `has_exited()`，在 `bootstrap.rs` 中以 5 秒周期的 `worker_guard` 与 HTTP `serve` 放进同一 `tokio::select!`：**任一常驻 Worker 意外退出即主动退出 `select!`、进入有序停机并以非零码结束进程**（交由容器/进程管理器拉起，避免进程半残却对探针返 200）。

### 2.2 前端目录（React 与 Vue 3 通用四层单向依赖）

```text
frontend/src/
├── shared/             # 最底层：纯 UI 构件、格式化（唯一 locale/日期）、通用纯函数；禁引上三层
├── engine/ (或 core/)  # 框架无关契约与基础设施：contracts/api-types.ts、http/typed-client.ts、会话状态机；禁引 features/shell
├── features/<domain>/  # 按业务域内聚的视图、组件、域 API 与状态；各 <domain> 之间禁止互相引用，且禁引 shell
└── shell/              # 最高层组合：AppLayout、路由挂载、唯一路由清单 route-manifest.ts、全局守卫
```

- 演示或调试视图放在 `features/demo/`（或由 `import.meta.env.DEV` 门控），不在 `src/` 顶层单开 `demo/`。
- `features/` 引用 `engine/` 统一走 `@/engine` 公共出口，禁止 `@/engine/...` 或 `../../engine/...` 深层导入。

---

## 3. 可执行架构门禁分层（Enforceable Architecture）

只有写成脚本接入本地检查链与 CI 的规则才算「已强制」。编写或升级 `scripts/check_architecture.py` 时按两层裁剪，**严禁把其它项目的私有业务规则原样拷入**：

### Tier A：通用必选门禁（所有项目适用）
1. **生产代码精确扫描（`production_source`）**：剥离行内 `#[cfg(test)]` 单个 item（保留原换行符使报错行号精准），整文件测试仅在 `#[cfg(test)] mod tests;` 确认受控时豁免，处理嵌套块注释 `/* /* */ */`。
2. **依赖方向零容忍**：`infrastructure ⇸ addon`、`domain ⇸ runtime`、`actions → runtime::handles`（均须同时拦截绝对路径 `crate::...`、花括号组与按模块深度解析的 `super::` 链）；前端四层单向（`shared ← engine ← features ← shell`）与 `features/<domain>` 跨域隔离（先将 `./`、`../` 归一化为 `@/` 再判定）。
3. **Action 结构与鉴权声明**：`actions/` 一文件一 Action、`ACTIONS` 数组一致、每条路由的鉴权归属（内置权限串或外层 `guard` 映射表 + 显式免登白名单）无遗漏。
4. **进程内可变 `static` 台账**：扫描含**内部可变性**的全局状态（`static mut`，以及包裹 `Mutex`/`RwLock`/`Atomic*`/`DashMap` 的 `static`/`LazyLock`/`OnceLock`；排除 `OnceLock<Regex>` 等纯只读惰性常量），与 `docs/architecture/in-process-state.md` 登记集合精确相等。
5. **前端契约传输唯一性**：`features/` 裸 `fetch(` 棘轮归零、自建信封/裸 `.code === 0` 判定归零、禁止 `as never` / `as any` 强转架空 `requestTypedJson`。
6. **门禁元自测（`--self-test`）**：每条 `check_*` 函数必须在 `check()` 中实际挂载，并在 `self_test()` 中同时具备正例与反例夹具；`run_ci.py --self-test` 校验全部 `cargo test` 过滤串（覆盖 `--lib`、`--test <name>`、`--bin <name>`）能映射到真实源码与测试函数名。

### Tier B：条件启用门禁（仅当项目命中对应前提时开启）
- **SQL 迁移完整性**（存量 `migrations/` 项目）：`migrations/*.sql` 文件集合必须 100% 在 `migrate.rs` 注册（防漏跑迁移文件）。
- **裸 SQL / OLAP 边界登记**（混用 `fields!` 与裸 SQL，或含 Doris 等跨库只读源）：裸 SQL 调用点必须带紧邻边界注释或收口在指定只读端口模块。
- **错误码/上游码收口**（非历史文案逐字 parity 锁死项目）：禁止业务代码直接写 `ApiResponse::fail(裸数字)`，统一收口常量模块（注意：若前端同步维护手抄码表，单测须做双向集合校验）。
- **管理员等价权限穷尽分类**（含可委派权限管理面的项目）：单测断言冻结 Catalog 的每条权限互斥且穷尽地落入 `ADMIN_EQUIVALENT` 或 `STANDARD` 清单。
- **首屏零 `@radix-ui` 静态闭包**（仅限含 shadcn/Radix 的双轨 React 项目）：从入口 `main.tsx` 递归追踪静态运行时 `import`（排除 `import type` / `export type`），结合构建产物 `manifest.json` 预算校验。

> **棘轮铁律**：存量历史违规一律用**精确相等棘轮**（`actual == baseline`，优先用 `dict[filepath, count]` 或 `set[filepath]` 逐文件锁定，禁用全局 `<=`），每清掉一批同步下调基线，防止「删 A 处补回 B 处」静默回潮。
>
> 门禁正则防绕过细节与自测脚手架见 [references/gate-patterns.md](references/gate-patterns.md)。

---

## 4. 渐进降熵六步闭环（支持零脚本旧仓冷启动）

每个批次只做一类正交变更，独立提交并在隔离 git worktree 中推进（注意：旧仓若在父 workspace 下新建 worktree，先确认自身 `Cargo.toml` 含独立 `[workspace]` 声明，且绑定挂载外部依赖 crate 目录）。

1. **P0 冷启动基线与门禁建账（零业务行为变更）**
   - 采集并固化基线快照：现有后端/前端测试通过数、全量 HTTP 路由表（`method + path + public/auth`）、既有 parity 测试结果。
   - 植入裁剪后的 `scripts/check_architecture.py`（存量违例按当前实测值写入逐文件精确棘轮）与 `scripts/run_ci.py`（含 `--self-test`）。
2. **P1 生产正确性缺口优先修复**
   - 先修审计发现的真实 Bug（如漏登记 SQL 迁移、分页游标 `has_more=true` 缺 token 死循环或静默截断、事务外无锁预读导致唯一键并发冲突、日志默认 filter 吞关键中间件事件、空数据误清空存量表等），每处必配回归单测。
3. **P2 巨石下沉与横切原语归一**
   - 先将巨型 `store.rs` / 大单文件中的领域计算、分页游标状态机、重试退避、限流脚本、错误转换抽入 `domain/` 或 `infrastructure/` 唯一权威实现，同批删除旧平行实现。
   - 再将多路由模块拆为一 Action 一文件，收口路由级鉴权声明。
4. **P3 运行期解耦与状态归位**
   - 业务 Worker 迁入 `addon/[<addon>/]runtime/` 并统一包入并发 join 的 `WorkerLifecycle` + `bootstrap.rs` 全量 `worker_guard` 监督；消除 `infrastructure -> addon` 反向引用（棘轮清零）。
   - 应用上下文在 `app.rs` 构造单份共享实例，构造期强注入必选端口（消除 `Option` 端口 `None => Ok(true)` 静默放行）；审计与业务写操作同事务提交；登记进程内可变 `static` 台账。
5. **P4 接口强类型化与前后端 OpenAPI 契约贯通**
   - 为固定结构 Action 补齐具名 `Input`/`Output`（`Serialize + JsonSchema`，返回 `ApiResponse` 时显式挂 `.output_schema::<T>()` 防双层包裹）；接入 `examples/openapi-dump.rs` 与 `scripts/dump_openapi.py --check` 入门禁。
   - 前端（React 或 Vue 3）生成 `api-types.ts` 并经 `requestTypedJson` / `requestTypedBlob` 统一处理超时、401 续期重放、`AbortSignal` 与信封解包，清零 `features/` 裸 `fetch`。
   - `WorkerLifecycle`、OpenAPI 导出与跨框架 `typed-client.ts` 标准模板见 [references/contract-and-worker-templates.md](references/contract-and-worker-templates.md)。
6. **P5 遗留清扫与权威文档如实化**
   - 清理一次性原型、废弃兼容包装、过期 `#![allow(dead_code)]`（先核查跨端契约自解析常量）；同步 `AGENTS.md` 与 `docs/contracts/`，**未完成的留白项如实记录，严禁把部分达成写成「已全量清零」**。

---

## 5. 等价性证明与高频踩坑红线

### 5.1 每次变更必做的三项证明
- **契约与路由快照 Diff**：比对重构前后的路由全集（path + method + 鉴权位）、OpenAPI 快照、`cargo test -- --list` 测试函数全集与 parity 用例结果；任何增减必须逐条给出书面原因。
- **跨层分类常量同批同步**：凡修改权限分级、状态枚举或错误码表，**同一提交**内同步仓内实际存在的全部镜像副本（生产常量清单、单元/集成测试独立复述数组［含固定长度与字典序！］、契约文档表格、前端兜底标题/码表）。漏改任一副本即导致集成测试或跨端校验必红。
- **摘除式变异检验（Surgical Mutation）**：对**每一条**新增守卫、门禁规则和边界测试（如页数上限 `MAX_PAGES`），亲手把新逻辑注释/改错一次，亲眼确认对应测试**变红**后再恢复——没见过它红的测试（如上限 10 页却只喂 2 页数据）等于没测。

### 5.2 红线与常见借口反制表（命中任一条立即停手纠正）

| 常见错误动作 / 借口 | 真实后果与强制修正 |
|---|---|
| 「动态路径不好写类型，包一层 `request(method as never, path as never, opts as never)`」 | **`typecheck` 全绿但整文件契约彻底报废**。必须删掉包装，直接向 `requestTypedJson` 传字面量路由模板 `"/api/.../{id}"` + `{ params: { id }, query, body }`（注意 OpenAPI 路径已含 `/api` 前缀，旧仓迁移时须将原 `API_BASE = "/api"` 置空为 `""`，防拼出 `/api/api/...`） |
| 「把所有日期/时间戳都指到同一个共享 `formatUnixSeconds` 就行了」 | 后端常以 `0` 表示「从未同步/无下次重试」，而通用纪元函数会把 `0` 渲染成 **`1970/01/01 08:00`**！合并前逐站点核对 `0` / `null` 与原输出格式（补零斜杠 vs 中文日期），业务入口层必须保留 `value <= 0 => "—"` 守卫 |
| 「整表 0 个字段成功时直接复用 `skipped_summary` 报错」 | 把 `"其余字段照常同步"` 写进全败告警，误导运维以为部分成功。`0 成功` 与 `部分成功` 必须走独立文案分支并单测断言 |
| 「`SKILL` 写了 React / `fields!` / `/api/v1/`，我把旧仓的 Vue / `migrations/` / `/api/` 全改掉」 | **灾难性越界**。保留存量前端框架、存量 PG `migrations/` 与存量对外路由/parity 线格式，只引入分层边界、门禁与 OpenAPI 类型契约 |
| 「先在事务外 `SELECT` 看存不存在，再 `insert_in_tx` / `update_in_tx`」 | 并发首次保存必撞唯一键。MySQL 直接用 `TableQuery::upsert_batch_in_tx(tx, vec![row], update_cols)`，PG 用 `upsert_batch_in_tx_with_update_columns(tx, vec![row], conflict_cols, update_cols)`（注意 `upsert_batch_in_tx` 第 3 参数在 MySQL 是更新列、在 PG 是冲突列！） |
| 「`yang-base` Action 同时有路径参数和复杂 Body/`UploadedFile`，我在 `params()` 只写 Path 参数」 | `yang-base` `openapi.rs` 当前在 `params()` 非空时会丢弃 `input_schema`（JSON 无 `ParamSource::Body` 甚至会直接抹掉 `requestBody`）。若修基础库：克隆 `input_schema` 仅裁剪非 Body 属性、**原样保留局部 `definitions`**（兼容前端独立 Ajv 编译），且剩余属性为空时令 `has_body = false`；未修基础库前：JSON 接口把 Body 字段同步声明进 `params()`，Multipart 接口暂保持 `Params::new()` 并加注释 |
| 「Windows 上 `cargo test --all-targets` 报 `crate X required to be available in rlib format`，说明环境坏了跳过集成测试编译」 | 实为全核并发链接耗尽 Windows 页面文件（`os error 1455`）导致的 mmap 假报错。用 `cargo test --tests --no-run --locked -j 2`（或 `CARGO_BUILD_JOBS=2`）即可正常编过全部集成测试目标 |
| 「把前端权限/模块兜底标题直接迁到后端全局 `display_name`」 | 前端原展示可能来自「按当前登录者权限裁剪后的 `ui-catalog`」，直接换全局名会改变受限角色看到的文案或暴露未授权模块信息；迁移前先核对查看者权限视角 |

---

## 6. 参考实现索引（`ImYangJiaJun/yang-system`）

本 Skill 的判据、门禁写法与模板均出自参考仓 `yang-system`（`https://github.com/ImYangJiaJun/yang-system`）。**它只是参考范本，不是规范本身**：本文件与目标项目自身 `AGENTS.md`、既有 parity 测试永远是更高权威；其 MySQL + `fields!` + 多 Addon + React 双轨 + `feishu` 业务前提在目标仓不成立时，严禁照搬（见第 1 节）。

### 6.1 三级读取策略（按成本从低到高，禁止整仓漫游）

1. **优先读本地副本**：若同处 `lib_yang/project/` 下有 `../yang-system`，直接读本地文件（零网络开销、版本与当前工作树一致）。
2. **次选读远端**：本机无副本时再取远端（私仓用 `gh repo clone ImYangJiaJun/yang-system -- --depth 1`，或 `gh api repos/ImYangJiaJun/yang-system/contents/<path>` 单文件读取；已配置 SSH 时 `git clone --depth 1 git@github.com:ImYangJiaJun/yang-system.git`）。
3. **离线/无权限降级**：无法访问时直接用 `references/` 自带模板，**不得因此中断任务或凭记忆编造实现**。

> **版本锚定**：照抄前先记录 `git rev-parse --short HEAD`。参考仓会持续演进（例如 `openapi.rs` 的 `body_schema` 若已修复，第 5.2 节末条的工作区兜底做法即应作废）。引用结论时写明「参考 commit」。

### 6.2 机制 → 精确路径索引（只打开需要的那一个）

| 需要参考的机制 | 参考仓路径 | 移植时的边界提醒 |
|---|---|---|
| 架构门禁全套（含 `--self-test`、棘轮函数、`production_source`） | `scripts/check_architecture.py` | 只复用 Tier A 通用框架与棘轮工具；**禁抄** `feishu`/多租户/`@radix-ui` 等私有检查 |
| CI 编排与测试过滤串自测 | `scripts/run_ci.py` | 包管理器与测试目标形态按目标仓改造（`npm`、`--bin`、`--test`） |
| OpenAPI 导出 + 局部 `definitions` 提升 | `examples/openapi-dump.rs`、`scripts/dump_openapi.py` | PG 仓改 `PgPoolOptions::connect_lazy`；`npm` 仓改 `npx --no-install` |
| 常驻 Worker 并发退出与组合根监督 | `src/infrastructure/worker_shutdown.rs`、`src/bootstrap.rs` | 无 `yang-runtime` 时用本地 `OwnedTask`；监督语义是「退出即进程有序停机」而非置标志位 |
| Addon 装配与唯一组合根 | `src/app.rs`、`src/addon/account/mod.rs`、`src/addon/access/mod.rs` | 单 Addon 仓保持单级 `src/addon/<module>/`，不造空壳 Addon |
| 自包含 Action 与 `ACTIONS` 注册表 | `src/addon/access/grants/actions/` | 先沉 `domain/` 再拆 `actions/`，杜绝纯转发壳 |
| 进程内可变 `static` 台账范式 | `docs/architecture/in-process-state.md` | 只登记含内部可变性的 `static`；`OnceLock<Regex>` 之类只读缓存不登记 |
| 权限目录与管理员等价分类 | `src/addon/access/domain/sensitive_permissions.rs`、`tests/permission_groups_integration.rs`、`docs/contracts/AUTHZ_GRANTS.md` | 改分类必须同批同步「生产清单 + 测试复述数组（含长度与字典序）+ 契约文档 + 前端码表」 |
| 前端强类型请求层 | `frontend/src/engine/http/typed-client.ts` | Vue 3 / 纯 AntD 仓只借契约与分层；`apiBase` 必须置空防 `/api/api/...` |
| 路由单源与 Catalog 降级 | `frontend/src/shell/route-manifest.ts`、`frontend/src/shell/AppLayout.tsx` | `shared/ui` 双轨规则不适用于单轨仓 |
| 一次完整降熵的决策与留白记录 | `docs/assessments/2026-11-28-architecture-entropy-analysis.md` | 学其「如实记录未完成项」的写法，勿抄具体业务条目 |

---

## 7. 合并前最终验收清单

- [ ] `python scripts/check_architecture.py` 与 `--self-test` 全绿，棘轮无未解释上调
- [ ] `python scripts/run_ci.py --self-test` 通过（凡搬迁/重命名过模块或 Worker 必跑，防测试过滤串匹配 0 条静默假绿）
- [ ] 已接入 OpenAPI 的项目：`python scripts/dump_openapi.py --check` 零漂移通过
- [ ] `cargo fmt --all -- --check` 与 `cargo clippy --all-targets --all-features --locked -- -D warnings` 零警告通过（开启 `unwrap_used/expect_used = deny` 的项目测试内统一用显式 `match + panic!` 或 `MustExt` 辅助 trait）
- [ ] `cargo test --lib --locked` 全绿且用例数不低于治理前；`cargo test --tests --no-run --locked -j 2` 确认全部集成测试可编译（有测试库环境时跑完真实 DB/Redis 集成与既有 parity 套件）
- [ ] 前端完整检查链（`typecheck` + `lint` + `test` + `build` + 项目既有契约校验）全绿，`features/` 零 `as never` 契约绕过
- [ ] 等价性快照 diff 零意外漂移；每条新门禁/新守卫完成过摘除式变异检验；至少经独立只读对抗视角交叉复核且阻断项清零
