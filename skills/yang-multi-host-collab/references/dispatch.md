# 资源调度与远端作业

## 命令摘要

```powershell
# 默认只读计划（不会创建 worktree / 推分支）
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" dispatch `
  --repo "<本地仓库路径>" --project "<远端项目名或 projectId>" --command "cargo test --locked"

# 执行；可加 --require-config / --require-file、--jobs N、--timeout-sec S、--wait-sec S、--poll-ms MS
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "<技能目录>\scripts\multi_host.ps1" dispatch `
  --repo "<本地仓库路径>" --project "<远端项目名或 projectId>" --command "cargo test --locked" --execute --require-config
```

常用选项：`--command <命令>` 或 `--tasks-file <json>`；`--repo`、`--project`、`--branch`、`--jobs`、`--timeout-sec`、`--require-config`、`--require-file`（可重复）、`--execute`、`--plan`、`--wait-sec`、`--poll-ms`、`--keep-worktree`、`--confirm`、`--probe-file`（仅离线计划/测试）、`--local` / `--remote`（候选范围，互斥，默认两者都在资源池）。`--plan` 优先级高于 `--execute`。

`--tasks-file` 结构：

```json
{
  "tasks": [
    {
      "id": "build-main",
      "command": "cargo test --locked",
      "repo": "D:/work/repo",
      "project": "repo-name",
      "branch": "master",
      "jobs": 6,
      "timeoutSec": 900,
      "requireConfig": true,
      "requireFiles": ["config/private.env"],
      "purpose": "verify main branch unit tests",
      "estimateMiB": 8192
    }
  ]
}
```

省略 `id` 会自动生成 `task-<时间戳>-<序号>-<随机>`；重复 id 报错。`command` 不能包含换行。`--command` 单个任务如未给 `taskId` 自动生成；`project` 省略时尝试用仓库 remote URL 推导 `git:<host>/<owner>/<repo>`，再退回目录名。

## 计划与主机选择

计划输出：

```json
{
  "ok": true, "command": "dispatch", "dryRun": true,
  "tasks": [{
    "taskId": "...", "command": "cargo test --locked -j 6",
    "project": "project-id-or-name", "repo": "D:/work/repo",
    "branch": "master", "dirtyWorktree": false,
    "estimateMiB": 6144, "estimateSource": "rule", "targetEstimateMiB": 5120,
    "requiredAvailableMiB": 9216, "requiredDiskMiB": 7168,
    "eligible": true, "host": "<主机名>", "availableMiB": 11353.6,
    "diskFreeMiB": 113602.1, "cpuPercent": 5.5, "score": 11350.8,
    "worktreeName": "offload-...", "status": "planned", "reasons": []
  }]
}
```

- 主机来自实时 `orca host list --json`（Windows 主机需要 `platform=win32`）与 `orca project setups`；本地主机名为 `local`，远端环境名为 Orca 返回的 `name`（也可用 host id）。**资源池始终包含本机 `local` 条目**（由 `Get-MhLocalHostEntry` 用本机 Argus/回退读数构造；它不属于 `orca host list`，也不需要项目 setup 才能在本地项目上工作）。`orca host list` 失败时降级为本机可用并带 `inventoryWarnings=["orca_unavailable"]`；`--local` 只选本机，`--remote` 跳过本机（即使本机合规），二者同传退出 2。项目必须已在目标主机 install/setup；否则原因 `project_missing`（本机若有 `--repo` 路径则直接匹配）。
- 每台主机资源来自 `Get-MhHostResources`：本机优先调用 Argus MCP（`argus.exe --mcp` stdio），远端通过 Orca 终端注入 PowerShell payload 调用 Argus（同一 `argus.exe --mcp`）；Argus 不可用/失败时回退 `orca diagnostics memory --environment <env> --json`，结果带 `warning` 与 `source`。`diskFreeMiB` 由 `Get-PSDrive` 获取（Argus `get_overview` 的 disks 字段没有剩余空间）。
- 资源门槛（均可通过仓外 `config.json` 覆盖）：
  - `availableMiB >= estimateMiB + reserve_mib`（默认 3072）
  - `diskFreeMiB >= targetEstimateMiB + disk_reserve_mib`（默认 2048）
  - 该主机正在使用的重型槽位数 `< max_heavy_per_host`（默认 1）；槽位记录在 `$YANG_MULTI_HOST_HOME/slots/`，进程退出后旧槽位按过期时间清理。
  - 不满足原因写入 `reasons`：`project_missing`、`platform_unsupported`、`resource_unavailable`、`insufficient_memory`、`disk_unknown`、`insufficient_disk`、`slots_busy`。
- 选择顺序（`Select-MhDispatchHost`）：先过滤掉平台/项目/资源/槽位不合格的主机；当 `prefer_local=true`（默认）且本机合格时直接选本机；否则在合格主机中按 `availableMiB - cpuPercent*0.5` 打分取最高（handoff/coordinate 的偏好列表优先于分数）。没有合格主机时 `eligible=false`、`status=no_eligible_host`；执行模式会输出 `exitCode=5`（或等待超时）。不要为了跑起来把门槛调低而不告知用户。
- `--probe-file <json>` 读取离线主机/资源/项目文件（结构可直接参考 `tests/suites/multi_host.sh` 的 `mh_write_probe`），用于离线计划与测试；真实执行请用实时 Orca/Argus，`--probe-file` 与 `--execute` 不要一起用。

## 执行流程（`--execute`）

1. **分支来源**（`Resolve-MhRemoteSourceBranch`）：要求本地仓库有干净工作树；默认取当前分支或 `--branch`。比较 `git ls-remote origin refs/heads/<branch>`：
   - 本地与远端相同 → 直接使用；
   - 本地是远端祖先（本地落后）→ 不推送，使用远端最新提交；
   - 本地领先/分叉：非受保护分支自动 `git push origin refs/heads/<branch>:refs/heads/<branch>`；受保护分支（默认 `master`）在没有 `--confirm` 时失败退出码 10，必须按 [git-guard.md](git-guard.md) 向用户展示待推内容并取得当前轮确认后才传 `--confirm`。该确认也用于受保护分支的自动推送；不要自行补 `--confirm`。
   - 分支既不在本地也不在远端 → 失败。
2. **远端工作树**：先远端 `git fetch origin`（对刚 push 后的 Gitea 瞬时拒绝会按 1s/2s/3s 退避重试，最多 4 次），然后 `orca worktree create --project <projectId> --host runtime:<envId>|local --name offload-... --base-branch origin/<branch> --no-parent --setup skip --json`。实测远端新分支可能被 Orca 加仓库前缀（如 `refs/heads/<prefix>/<name>`），以返回 `remoteBranch` 为准。
3. **环境预检**：对远端工作树调用预检（见 [routing-and-preflight.md](routing-and-preflight.md)）；`--require-config` 可按模板自建 `config.toml`；缺失敏感文件/工具链时返回 `status=blocked`，保留工作树并退出码 3，不执行命令。
4. **远端作业**：把命令写入远端 `%LOCALAPPDATA%\yang-skill\multi-host\jobs\<taskId>.cmd`，通过 `orca terminal create --environment <env> --worktree path:<wt> --command "powershell.exe ... -EncodedCommand <base64>" --json` 在远端 Orca 终端启动。作业会：
   - 设置 `CARGO_TERM_COLOR=never`；若命令是 cargo check/test/build/clippy/run/bench 且未显式带 `-j/--jobs`，自动追加 `-j N`（默认 6，或任务/命令行指定）；
   - 以 `cmd /d /s /c` 重定向输出到 `.log`，约每 700ms 采样上述编译/运行进程 WorkingSet 之和及 `Win32_OperatingSystem.FreePhysicalMemory`；
   - 超时（`timeoutSec`，默认 1800 秒）用 `taskkill /T /F` 终止；写 `.result.json`（`exitCode`、`timedOut`、`elapsedSec`、`startedAt`/`finishedAt`、`peakProcBytes`/`peakProcMiB`、`preFreeMiB`、`minFreeMiB`、`postFreeMiB`、`samples`、`targetDir`、`targetMiB`、`logPath`、`resultPath`、`logTail`）；
   - 通过短分块标记（`MH_CHUNK:<base64>` / `MH_DONE:ok`）回传 JSON，避免 Orca `terminal read --json` 因终端宽度折行长 JSON；`Invoke-MhHostPayload` 轮询并在 finally 关闭终端。
5. **成功回收**：`exitCode=0` 且未超时 → 写校准条目（`repoKey`、`commandKey`、`toolchain`、`ecosystem`、`peakProcMiB`、`hostFreeDropMiB = preFreeMiB - minFreeMiB`、`estimatePeakMiB = ceil(max(peakProcMiB, hostFreeDropMiB)/64)*64` 且至少 512、`elapsedSec`、`targetMiB`、`host`、`measuredAt`），保存到 `$YANG_MULTI_HOST_HOME/calibration.json`；除非 `--keep-worktree`，移除远端 worktree 并尝试删除自动化创建的分支。移除时 Orca 对未合并分支会保留（`branchDeleted` 可能为 true 仅当 Orca 发现无未提交改动且策略允许？实测删除自动化工作树后远端分支由辅助函数验证/删除并返回 `branchDeleted`/`branchRemovedByHelper` 等字段）；如果无法证明可删除，保留分支并报告，绝不删除非自动化分支。
6. **失败/超时**：`status=failed`，保留工作树供排查；`error` 给退出码，`job.logTail` 可用于初步查看，完整日志在远端 `logPath`。若 `timedOut` 明确终止，不把结果算作成功，不写校准。

结果示例（成功）：

```json
{
  "ok": true, "command": "dispatch", "dryRun": false, "exitCode": 0,
  "results": [{
    "taskId": "...", "status": "done", "exitCode": 0,
    "host": "<主机名>", "worktreePath": "...", "remoteBranch": "refs/heads/<prefix>/offload-...",
    "preflight": {"ok": true, "toolchain": "...", "testConfig": {"status": "created", "sourceTemplate": "config.example.toml", "sha256": "..."}},
    "job": {"exitCode": 0, "timedOut": false, "elapsedSec": 58.7, "peakProcMiB": 5865.8, "minFreeMiB": 6988.5, "targetMiB": 3693.8},
    "calibration": {"estimatePeakMiB": 5888, "measuredAt": "..."},
    "cleanup": {"removed": true, "branchDeleted": true}
  }]
}
```

### 本机执行路径（选中的是 `local`）

- `Invoke-MhLocalDispatchExecution` 在选定本机时运行，不要求 Orca 可用，不创建远端 worktree、不 push 分支、不检查当前工作树是否干净（直接在 `--repo` 当前目录跑，用户需知道未提交改动会参与构建/测试）。
- 仍先走本地 `Invoke-MhPreflight`（工具链、`--require-config` 测试配置模板自建、`--require-file`）；预检阻塞不执行。
- 通过 `cmd.exe` 运行作业，日志/结果在 `$YANG_MULTI_HOST_HOME/jobs/`，仍做超时终止、进程峰值与主机空闲采样、写校准；记录写 `mode=local`、`host=local`、`envName=""`、`worktreePath=<仓库路径>`，`cleanup.removed=false` 且 `cleanup.reason=local_mode`。`cleanup` 不会清理 `mode=local` 记录（不会把用户仓库当 worktree 移除）。
- 委派上下文中的 `dispatch` 强制仅本机（显式 `--remote` 退出 2 `delegated_loop_blocked`）；见 [passive-mode.md](passive-mode.md)。

## 清理与恢复

- 成功且未 `--keep-worktree`：脚本关闭作业终端并清理本次创建的远端 worktree；只有在满足 Git 护栏（自动化创建或已证明合并）时才删除远端分支，并在 dispatch 记录里写 `cleanup.removed=true`。`mode=local` 记录跳过清理。失败/阻塞与 `--keep-worktree` 的登记记录保留；之后可用 `cleanup`（默认预览，`--execute` 才执行）在确认空闲/无 agent/无 live 终端/工作树干净后清掉登记工作树与窗口，**分支保留**，见 [cleanup.md](cleanup.md)。
- 不要在未检查的情况下用 `--force` 清现场；若需人工排查，先看报告中的 `worktreePath` 与记录文件，确实已不再使用时优先用 `cleanup`。分支删除仍按 [git-guard.md](git-guard.md) 单独判断与显式执行。
- 等待资源：未传 `--wait-sec` 时执行前最多等待 300 秒（`--wait-sec 0` 只尝试一次）；超时退出 5 并给出未执行任务列表。等待期间不要并发启动多个重型任务绕开槽位限制。
- 不要用手写 worktree/终端命令替代脚本，除非是在排查脚本返回的现场；作业日志和结果文件只含命令输出与资源数值，不要写入密钥。

## 实测校准案例（不是固定容量）

2026-12-27 在测试用 Rust 服务仓、已配对的 Windows 主机上观测（主机资源随运行变化）：

| 作业 | 结果 | 耗时 | 进程峰值 | 主机最小空闲 | target 大小 |
|---|---|---|---|---|---|
| `cargo check --tests --locked -j 6` | exit 0 | 37.5 s | ~1.63 GB | 10.01 GiB（起始空闲约 11.5 GiB） | 883 MB |
| `cargo test --no-run --locked -j 6` | exit 0 | 58.1 s | 4.11 GB（3.83 GiB） | 7.03 GiB | 4,396.3 MB |
| `cargo test --locked -j 6`（`--execute --require-config`，测试配置由模板生成） | exit 0，7 个单元测试通过 | 58.7 s | 5,865.8 MiB（5.73 GiB） | 6,988.5 MiB（起始 11,212.1 MiB） | 3,693.8 MiB |

- 真实 `cargo test` 运行比 `--no-run` 多了测试运行与更多 crate 编译，实测峰值约 5.7 GiB；调度规则默认 6144 MiB 是保守起点，校准库会记录 5888 MiB，之后以校准值为准。
- 目标机实测基线（Argus，一次性快照）：本机 16 核/22 逻辑处理器，可用约 10.1 GiB；远端 Windows 主机 24 核/32 逻辑处理器（i9-14900K 级），可用约 11.3 GiB。不要把这两个数字写死成容量；每次调度都重新读 Argus。
