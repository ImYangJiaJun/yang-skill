# 批量编排（能力三）

## 定位与边界

把多个子任务拆成一个带依赖的 DAG，按文件重叠自动串行化，然后交给 Orca orchestration 在多台已配对 Windows 主机上以 worker 方式执行。默认只出计划，不创建 Orca Run/Task/Worker。`--execute` 才会实际创建并启动。

**重要边界：** Orca 的 Run 与协调器绑定本机 Orca；远端 worker 只负责执行。本机关机、休眠或断网时，批量 Run 无法继续监督/回收。所以：

- 关机离场、要把当前任务交给远端 Claude 继续 → 用能力二 `handoff`（独立 `agent launch`），不要用 `batch --execute` / `worker-start`。
- 批量编排适合本机保持在线的一段计划内工作；仍不自动合并、不自动 push master、不自动部署。

## 命令

```powershell
# 只读计划（默认）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" batch `
  --tasks-file "<tasks.json>" --objective "示例批量任务"

# 实际执行：创建 Run/Task/Worker 并等待完成（默认最多 4 worker、1800s）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" batch `
  --tasks-file "<tasks.json>" --objective "示例批量任务" `
  --project "<默认项目>" --target "<默认环境名>" --execute --wait

# 继续已有 Run（必须提供 --run-id 与 --tasks-file）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" batch `
  --tasks-file "<tasks.json>" --run-id "<runId>" --resume --wait
```

选项：`--tasks-file`（必需）、`--objective`（默认 `multi-host batch`）、`--target <主机/环境>`、`--project <项目>`、`--base-branch <引用>`、`--model`、`--effort`、`--max-workers`（默认 4）、`--wait`（执行时默认开启；`--no-wait` 只创建启动一轮就返回）、`--timeout-sec`（默认 1800）、`--poll-ms`（默认 10000）、`--execute`、`--plan`、`--resume` + `--run-id`。

## `tasks-file` 结构

```json
{
  "tasks": [
    {
      "id": "t1",
      "title": "改动 A",
      "spec": "只改 src/a..，不修改其他文件……",
      "files": ["src/a.rs"],
      "deps": [],
      "target": "<环境名>",
      "project": "<项目名或 projectId>",
      "baseBranch": "master",
      "model": "sonnet",
      "effort": "medium",
      "agent": "claude"
    },
    {
      "id": "t2",
      "title": "改动 B",
      "specFile": "specs/t2.md",
      "files": ["src/b.rs"],
      "deps": ["t1"]
    }
  ]
}
```

字段：

| 字段 | 说明 |
|---|---|
| `id` | 任务唯一标识；重复、空、未知依赖、自依赖、环都会在 plan 阶段报错退出 2 |
| `title` | 传给 `task-create --task-title`（可选） |
| `spec` | 任务说明文本；`specFile` 是相对于 tasks-file 所在目录的文件路径（也可用 `-` 表示 stdin，但不建议）；`spec` 与 `specFile` 至少要有一个 |
| `deps` | 显式依赖任务 id 数组；依赖会在 `task-create --deps` 中以 JSON 数组传给 Orca |
| `files` | 任务涉及的文件/目录范围；用于文件冲突检测，可写 `.`、`*`、`**` 表示整仓/任意范围；省略即不参与自动冲突检测 |
| `target` / `on` | 目标环境名或 id（传给 `worker-start --on`） |
| `project` | 目标项目选择器；默认使用命令行 `--project` |
| `baseBranch` | 传给 `--base-branch`；默认使用命令行或省略 |
| `model` / `effort` | 传给 worker-start，用于按复杂度分层（例如文档/简单子任务用 `haiku`/`low`，核心实现用更强模型） |
| `agent` | 默认 `claude` |

## 文件冲突与依赖算法

`Get-MhBatchPlan`：

1. 校验 deps 引用的任务存在、无自依赖、无环（Kahn 拓扑）；出错退出 2。
2. 对每对没有显式依赖关系的任务比较 `files`：路径归一化后，任一为 `.`/`*`/`**`，或相等，或一方是另一方目录前缀即算重叠。重叠时自动给后一个任务追加自动依赖（`autoDeps` → 依赖 `a`），使同一文件范围的任务按输入顺序串行；输出 `conflictPairs[]`。
3. 按 Kahn 拓扑排序给出 `order[]`（在入度为 0 时按原顺序出队，后继在依赖满足后继续入队）。`tasks[].dependsOn` 为显式+自动依赖并集，`explicitDeps` / `autoDeps` 分开保留。
4. plan 输出 `dryRun=true`、`objective`、`order`、`conflictPairs`、`tasks[]`（含 `specPreview`，超过 180 字符截断加 `…`）。

文件重叠检测是路径/通配符级别的启发式，不理解代码语义；涉及相同模块、生成文件或共享资源的任务建议显式写 `deps`。任务规划与拆分（哪个需求对应哪些文件）需要由调用者先做，不要把整个需求原样塞进一条 worker。

## 执行细节（`Invoke-MhBatchCommand`）

- 默认 plan；`--plan` 强制 plan（即使同时出现 `--execute`）。
- **fresh execute**：实时读取主机与项目，验证每个任务的目标环境/项目存在并解析 `projectId`，失败即退出 2，不创建 Run；把每任务 spec 写到 `$YANG_MULTI_HOST_HOME/batch/specs/<slug>-<hash>.md`，状态文件写到 `$YANG_MULTI_HOST_HOME/batch/<hash>.json`。调用 `orca orchestration run-create --objective <objective> --json`，从返回中提取 `runId`（优先 `result.runId` / `result.run.id` / `result.id`，避免误取顶层请求 id）。
- 按拓扑顺序对每个任务调用 `orca orchestration task-create --spec-file <specPath> --task-title <title> --run <runId> [--deps <jsonArray>] --json`，提取 `orcaTaskId`（`result.taskId` / `taskId` / `result.task.id` / `result.id`），将 `orcaTaskId`、`dispatchId` 等随状态持久化。
- 启动循环：调用 `orca orchestration task-list --run <runId> --json` 拉取任务状态；找出“尚未尝试启动、且依赖全部 `completed`”的任务（最多 `max-workers` 个并发，默认 4），逐个调用：
  `orca orchestration worker-start --task <orcaTaskId> --run <runId> --worktree new-top-level --name <worktreeName> --repo <repoSelector> --agent <agent> [--on <targetEnv>] [--base-branch <ref>] [--model <model>] [--effort <effort>] --json`。
  `worktreeName` 形如 `mh-batch-<taskSlug>-<runHash>` 并在启动时随任务状态持久化（含 `dispatchId`），用于后续 `cleanup` 精确匹配本技能创建的 worker worktree。`repoSelector` 优先用 `id:<repoId>`（来自实时 project setups），否则 `name:<displayName>`。只有 `--on` 指定远端环境时 worker 在远端执行；Run 仍在本机。若某任务启动错误，记 `launchError`，继续其余任务；不静默丢弃。
- 状态轮询：`task-list` 更新 `status`；终态包括 `completed`、`failed`、`cancelled`、`blocked`。`--wait`（且非 `--no-wait`）循环直到全部终态、超时或停滞；默认每 `poll-ms`（10000）刷新，`--timeout-sec` 默认 1800。`--no-wait` 只做一轮创建/启动并返回状态，不等待终态。
- 退出码：全部成功 0；有任务失败/启动失败 2；等待超时 4；存在 blocked 且无 failed 3；参数/校验错误 2。
- `--resume --run-id <runId> --tasks-file <json>`：读取（或重建）对应 hash 状态文件，`--run-id` 必需；用于继续上次未完成的任务（不重新创建已有 Run；仍会按 tasks-file 校验/重建计划）。状态文件是私有运行数据，不要提交到仓库；不要手改 `orcaTaskId`/`dispatchId` 冒充结果。
- Orca 具体字段/版本可能略有差异；脚本对常见返回字段做兼容。若 `orca` 返回非 JSON 或缺少必要 id，会抛出错误并保留错误细节，不要自行猜测 id 继续。

## 验收与报告

报告应包含：`dryRun`、`objective`、`runId`、`order`、`conflictPairs`、每个任务的 `status` / `orcaTaskId` / `dispatchId` / `worktreeName` / `launchError`、等待耗时、状态文件路径。worker 启动后仍在目标 worktree 运行；不要因为本机收到“已启动”就宣布业务任务完成，必须等 `task-list` 终态并汇总每个 worker 的实际结果/失败。需要人工验收、合并或部署时按 [git-guard.md](git-guard.md) 停下确认。任务 worker 已 settled（`succeeded`/`failed`）且空闲超过阈值后，`cleanup` 会先 `orchestration worker-release`、确认无 live 终端，再不带 `--force` 移除登记 worktree（分支保留）；缺少 `dispatchId` 或 `worktreeName` 的旧状态任务会 `worktree_untracked` 保留，不按名字猜。见 [cleanup.md](cleanup.md)。

## 验证状态

- 已由离线测试覆盖：tasks-file 校验（重复/缺失 spec/未知依赖/环/自依赖）、文件冲突自动串行化、拓扑顺序、目标/model/effort 解析、参数错误与退出码；已有测试在 `tests/suites/multi_host.sh` 的 `batch_plan_conflicts` 用例中。
- 真实 Orca Run/worker 启动与多机并发尚未在本仓库的测试中自动执行（涉及远端 agent 与资源消耗）；交付前如需真机验收，按上文在用户授权下执行并记录真实输出，不写入猜测结果。
