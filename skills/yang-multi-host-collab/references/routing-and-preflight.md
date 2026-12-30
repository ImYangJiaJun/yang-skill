# 路由与环境预检

## 1. 任务分类

`<script> route --request "<文本>" [--repo <路径>]` 返回 `kind`、`route`、`reasonCode`、`ecosystem`、`command`、`needsConfirmation`、`profile`。它是规则辅助，分类优先级如下（先命中先返回）：

| 优先级 | 命中条件 | kind | route | 交给 |
|---|---|---|---|---|
| 1 | 部署、上线、发布、`deploy*`、`push master`、合并 master 并推送 | `confirm` | `confirm` | 停下，展示待执行内容；当前轮确认后走 Git 护栏 |
| 2 | 批量、多个任务、分别/并行/批量分发、`batch` | `batch` | `batch` | 能力三批量编排 |
| 3 | 修复、排查、实现、开发、重构、设计、优化、分析、改动、修改代码、新增功能、定位及对应英文词 | `needs-reasoning` | `handoff` | 能力二跨机 Handoff |
| 4 | 可识别为已知构建/测试命令或脚本（cargo、rustc、npm/pnpm/yarn/npx/bun、node、go、dotnet、mvn/gradle、pytest/python、docker、tsc、vite、webpack、esbuild） | `pure-command` | `dispatch` | 能力一资源感知分发 |
| 5 | 其余无法判断 | `unknown` | `ask` | 暂停并问用户，不默认本机 |

- `--repo` 会补充生态判断（`Cargo.toml` → rust，`package.json` → node，`go.mod` → go，`pom.xml`/`build.gradle` → java，`pyproject.toml` → python，`Dockerfile` → docker）；纯命令会从文本提取命令片段供参考。
- 以上关键词只用于自然语言请求（`route --request` / `coordinate --request`）；`coordinate --command <命令>` 直接按纯命令 `command` 路由，只保留确认闸门（push master、部署/发布等）命中时升级为 `confirm`，命令文本或路径里的 `batch`/`修复` 等词不会把它改判为批量或推理；需要批量请显式 `--kind batch --tasks-file`。
- 一次请求可能同时包含推理与执行（如“先改代码再部署”）：先拆分；需要推理的部分走 handoff，部署/发布停下确认，不要把整个请求当一个纯命令。
- **不存在“本机专属任务”类别。** 远端主机是完整等价开发环境；测试配置缺失、依赖服务或数据库配置不构成留在本机的理由。未知任务要问用户或先出计划，发现环境差缺按下方预检处理。

## 2. 命令估算规则

`Get-MhCommandProfile` 在无校准记录时给出初始值（MiB）：

| 命令形态 | ecosystem | 估算峰值 | target 估算 |
|---|---|---|---|
| `cargo test ...`（真实运行） | rust | 6144 | 5120 |
| `cargo test ... --no-run` | rust | 4608 | 5120 |
| `cargo check` / `cargo clippy` | rust | 2048 | 2048 |
| `cargo build` / `install` / `rustc` | rust | 4608 | 5120 |
| `npm` / `pnpm` / `yarn` / `npx` / `bun` | node | 4096 | 3072 |
| `node` | node | 2048 | 1024 |
| `go test/build/vet` | go | 3072 | 2048 |
| `dotnet ...` | dotnet | 4096 | 3072 |
| `mvn` / `gradle` / `gradlew` | java | 4096 | 3072 |
| `pytest` / `python` / `python3` | python | 2048 | 1024 |
| `docker build` / `docker compose build` | docker | 4096 | 2048 |
| 其他 | generic | 4096 | 2048 |

`dispatch` 会先查仓外校准库（`repoKey` 为远端项目 `projectId`，`commandKey` 为去掉前导 `set`/`$env:`/`cd`/`VAR=` 等 shell 前缀并折叠空白后的核心命令，含自动追加的 `-j`；查找与保存两侧都会做同样归一化）；命中后用实测的 `estimatePeakMiB` 与 `targetMiB`。任务 JSON 的显式 `estimateMiB` 优先于校准与规则（标为 `explicit`）。不要手改校准文件；通过实际执行自动写入。

## 3. 环境预检

`preflight --host <本地名|环境名|id> --project <项目名或 projectId> [--path|--worktree <路径>]`；`dispatch` 与 `handoff` 在创建远端工作树后自动调用。预检在目标主机上执行，返回 `steps[]` 与 `blocked[]`；有任何 blocked 时 `ok=false`、命令退出码 3。

### 步骤

1. **repo**：工作树/仓库路径存在。
2. **toolchain**：按生态检查命令是否存在并记录版本：
   - rust → `cargo` + `rustc`；node → `node` + `npm`；go → `go`；dotnet → `dotnet`；java → `java`；python → `python`；docker → `docker`。
   - 缺少任一命令 → `blocked[].kind=toolchain_missing`（含 `host`、`path`、`ecosystem`、`missingCommands`、`purpose`）。不擅自安装工具链或改版本，停下向用户报告。
   - 未识别生态（generic）跳过工具链检查（仍检查配置与依赖文件）。
3. **test_config**（当前脚本针对 `config.toml`）：
   - 已存在 → `present`，记录 sha256，不覆盖。
   - 未要求配置（未加 `--require-config` 且任务 `requireConfig` 为 false）→ `not_required`。
   - 要求配置且缺失 → 只搜索模板：`config.example.toml`、`config.toml.example`、`config.sample.toml`、`config.template.toml`、`config/config.example.toml`、`config.example.json`、`config.example.yaml`、`config.example.yml`。
     - 无模板 → `blocked[].kind=test_config_missing`（含 `path`、`missingFiles`、`templateSearched`、`purpose`、`taskId`）。不编造配置。
     - 模板命中敏感模式 → `blocked[].kind=test_config_unsafe_template`（含 `template`、`reason`），不复制。
     - 模板安全 → 写入工作树内 `config.toml`（仅远端临时工作树，不提交），记录 `sourceTemplate` 与 `sha256`；`config.toml` 是测试配置，允许自建，但不要包含真实生产密钥。
4. **required_files**：对 `--require-file` 列出的相对路径（可重复）逐个检查存在性；缺失汇总为 `blocked[].kind=sensitive_file_missing`（含 `host`、`path`、`missingFiles`、`purpose`、`taskId`）。

### 测试配置与敏感文件边界

- **允许自建**：仅指由仓库模板/示例派生、无真实凭据的测试配置，且写入远端临时工作树并记录来源模板与 sha256，不写仓库、不提交。若模板里已有疑似真实密钥，视为不允许，阻塞并通知。
- **禁止自动复制**：任何真实凭据、私钥、token、生产数据、`.env` 等。不要以“先帮用户放过去”的方式绕过；把缺失项告诉用户，请用户在本机/远端安全补全后重跑。
- **阻塞时的沟通格式**：列出每项 `kind`、目标主机、远端路径、缺失文件/字段、用途、`taskId`/`purpose`；说明其他不依赖该文件的任务可以继续；用户补全后从被阻塞的任务重新预检。
- 预检结果只描述环境与文件存在性；不要把文件内容写入日志或回报。`test_config` 的生成只发生在显式 `--require-config` / 任务 `requireConfig=true` 时；不要求配置的任务不会自动写入 `config.toml`。

## 4. 旧/脏工作树与分支

- `dispatch --execute` 要求本地仓库工作树干净；有未提交改动时返回 `dirty_worktree`，不要把修改留在临时目录里硬跑。可先让用户处理，或改用 `handoff` 把工作树改动装入 `handoff/*` 分支（见 [handoff.md](handoff.md)）。
- `handoff` 默认可以扫描脏工作树并生成 WIP commit；遇到敏感/大文件会阻塞并将文件列表返回（[handoff.md](handoff.md) 有过滤清单）。
