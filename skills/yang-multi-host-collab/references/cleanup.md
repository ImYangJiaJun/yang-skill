# 清理本技能创建且不再使用的资源

`cleanup` 清理本技能在仓外状态目录里登记过、且已确认不会再使用的远端 worktree 与会话窗口。它不扫描、不触碰用户自己创建的 worktree 或分支，不调用 Orca 全局 `orca workspace cleanup` 规则，也不删除任何分支。默认只预览，`--execute` 才执行。

## 命令

```text
<script> cleanup [--older-than-min <分钟>] [--execute]
```

- 默认只读预览：列出登记资源及 `would_clean` / `kept` / `already_absent` 判定，不改动 Orca 或记录。
- `--execute` 才执行清理；`--plan` 强制预览（即使同时给出 `--execute`）。
- `--older-than-min <N>` 覆盖空闲阈值，默认取 config 的 `cleanup_idle_min`（默认 30 分钟），必须为非负整数；`0` 仅用于明确要求立即清理的排查场景，仍要过全部安全闸门。
- 预览总退出 0；执行时有任一资源 `failed` 退出 2，否则 0。`kept` 不算失败。

## 只清本技能登记的资源

扫描三类仓外记录（`$YANG_MULTI_HOST_HOME`，默认 `%LOCALAPPDATA%\yang-skill\multi-host\`）：

| 来源 | 位置 | 可清理前提 | 说明 |
|---|---|---|---|
| `dispatch` | `dispatch/records/*.json` | 记录状态为 `created` / `running` / `done` / `failed`，无 `keepRequested`，非 `blocked`，且未记录过完成清理 | `dispatch --execute` 建 worktree 后写入；成功路径若已即时清理会带 `cleanup.removed=true`，后续跳过 |
| `handoff` | `handoff/records/*.json` | 仅 `status=acked` | `needs_attention`、`blocked`、`sent`、`worktree_created` 等一律保留，等用户先处理回执/预检 |
| `batch` | `batch/*.json` 的 `tasks[]` | 任务有 `dispatchId` 且登记了 `worktreeName`；非 `blocked` | 旧状态文件缺 `worktreeName` 会报 `worktree_untracked` 跳过，不按名字猜；批量 worker 必须先 settled 并 `worker-release` |

已写入 `cleanup.status=cleaned` 或 `cleanup.status=already_absent` 的记录直接跳过，重复执行幂等。`dispatch --keep-worktree`（`keepRequested=true`）与 `blocked` 不自动清理；需要用户先处理阻塞/移除保留标记。

## 安全闸门

只有全部闸门通过才进入 `would_clean`；任一失败原因进入 `kept`，不执行任何动作。顺序与原因码：

1. 归属与登记：`host_unknown`、`owner_status_<状态>`、`owner_blocked`、`user_keep_requested`、`worktree_untracked`、`dispatch_id_missing`（批量 worker 缺 `dispatchId`）、`record_invalid`。
2. 远端列表读取：`worktree_list_unavailable`、`terminal_list_unavailable`、`agent_list_unavailable`——Orca 查询失败时只保留，不冒险。
3. worktree 精确匹配：dispatch / handoff 按规范化绝对路径精确匹配；batch 按 `worktreeName` 唯一匹配 `displayName` 或路径末端目录名，多个命中报 `worktree_ambiguous`，匹配不到视为已不存在（terminal 也不存在则 `already_absent`）。拒绝 `worktree_main`、`worktree_pinned`。
4. 关联 agent：按 worktree 路径、worktreeId、terminalHandle、`paneKey` 匹配；存在任一 agent 状态不是 `done`（或 `mainAgentState` 不是 `done`、状态缺失）就报 `agent_<状态|unknown>` 并保留。没有关联 agent 才通过。
5. 会话窗口：handoff 只检查自身记录的 `termHandle`。若 `verdict` 为 `live`/`exited` 之外的值（如 `unverifiable`）报 `terminal_<verdict>` 保留；同 worktree 下还有其它 live/未知终端时（非批量模式）报 `other_live_terminal`。没有记录的终端 handle 时不会按 worktree 批量关闭终端（`--worktree ... --all` 不在本命令行为中）。
6. 批量 worker：通过 `orca orchestration worker-list --include-remote --limit 100 --json` 查状态，缺失时用 `worker-show --dispatch <id>` 回退；空状态报 `worker_state_unavailable`，非 `succeeded`/`failed` 报 `worker_not_settled`。执行时先 `worker-release`，再重新拉终端列表确认该 worktree 下没有 live 终端；仍存在则保留 `live_terminal_after_release`。
7. 空闲时长：取以下时间的最新值：记录里的 `createdAt`/`updatedAt`/`ackedAt`/`launchedAt`、`worktree.lastActivityAt`、`terminal.lastOutputAt`、关联 agent 的 `updatedAt`。缺失时间报 `activity_time_unknown`；空闲分钟数小于阈值报 `active_recently`（`idleMinutes` 为保留两位的小数）。
8. 工作树干净：通过本地 `git -C <path> status --porcelain=v1 --untracked-files=all`（本地主机）或远端 payload 执行同一命令。命令失败报 `worktree_status_unavailable`；有未提交/未跟踪改动报 `worktree_dirty`（`dirty=true`）；忽略文件（如 `target/`、`config.toml`）不算脏。

## 执行顺序（`--execute`）

先完成上面的全部检查，再按以下顺序调用 Orca：

1. 批量 worker：`orca orchestration worker-release --dispatch <dispatchId> --json`。识别 `released` / `already_released` / `release_pending` / `retained` / `release_unknown`；`ok=false`（如 `release_unknown`）记 `failed`/`worker_release_failed`，不更新记录。随后重新拉终端列表，仍有 live 终端则 `kept`/`live_terminal_after_release`。
2. 关闭登记的会话窗口（handoff）：仅当该终端在 tab 内没有其它终端时用 `--tab`，否则只关闭该终端本身：
   ```text
   orca terminal close [--environment <env>] --terminal <termHandle> [--tab] --json
   ```
   失败记 `failed`/`terminal_close_failed`，不更新记录、不继续删 worktree。
3. 移除工作树：不带 `--force`、不带 `--delete-branch`：
   ```text
   orca worktree rm [--environment <env>] --worktree path:<绝对路径> --json
   ```
   只有返回 `removed=true` 才算成功；未移除/调用失败记 `failed`/`worktree_remove_failed`。**分支始终保留**，不执行 `git branch -D` / `git push origin --delete`；需要删分支时按 [git-guard.md](git-guard.md) 单独判断与执行。
4. 成功或已不存在后，把 `cleanup` 对象回写对应记录：`status`（`cleaned` / `already_absent`）、`checkedAt`、`cleanedAt`、`olderThanMin`、`auto`、`branchPreserved=true`、`terminalClosed`、`worktreeRemoved`、`worktreePath`、`terminalHandle`、`closeMode`、`workerRelease` 等。清理失败不改记录，便于下次重试。

已经先删除 worktree、后删终端等手动打乱现场的情况，本命令只做保守判断；不确认就不清。

## 自动清理

- 配置在 `$YANG_MULTI_HOST_HOME/config.json`：`cleanup_idle_min`（默认 30）与 `cleanup_auto`（默认 `true`）。
- 非预览的 `dispatch` / `handoff` / `batch` 完成后，若 `cleanup_auto=true` 且未传 `--no-auto-cleanup`，会附加执行一次 `cleanup --execute`（`auto=true`），结果挂在主命令 JSON 的 `autoCleanup` 字段。当前刚创建的记录因空闲不足不会立即被删，只会清掉此前已登记且超过阈值的安全资源。
- 预览/plan（`--plan` 或默认 plan、handoff 批量全为 plan）不触发自动清理。自动清理失败只写入 `autoCleanup`，**不改变**主命令退出码；需要检查时单独重跑 `cleanup`。
- `--no-auto-cleanup` 只跳过本次自动清理，不影响显式 `cleanup --execute`。

## 输出示意

```json
{
  "ok": true,
  "command": "cleanup",
  "dryRun": true,
  "execute": false,
  "auto": false,
  "olderThanMin": 30,
  "idleBefore": "2026-12-28T09:30:00.0000000+08:00",
  "tracked": 2,
  "counts": { "cleaned": 0, "wouldClean": 1, "alreadyAbsent": 0, "kept": 1, "failed": 0 },
  "results": [
    {
      "resourceId": "handoff:<记录名>",
      "source": "handoff",
      "ownerId": "<slug>",
      "ownerStatus": "acked",
      "host": "<主机名>",
      "hostId": "<hostId>",
      "envName": "<环境名>",
      "worktreeName": "handoff-<slug>-<HHmmss>",
      "worktreePath": "<远端 worktree 路径>",
      "branch": "refs/heads/<prefix>/handoff-<slug>-<HHmmss>",
      "termHandle": "term_<handle>",
      "status": "would_clean",
      "reason": null,
      "reasons": [],
      "terminal": { "handle": "term_<handle>", "present": true, "verdict": "exited", "tabId": "<tab>", "leafId": "<leaf>", "closeMode": "tab", "closed": false },
      "worker": null,
      "lastActivityAt": "2026-12-28T08:00:00.0000000+08:00",
      "idleMinutes": 90.0,
      "checkedAt": "2026-12-28T10:00:00.0000000+08:00"
    }
  ]
}
```

字段是示意，不是真实主机输出。批量 worker 的 `worker` 对象含 `dispatchId`、`state`、`releaseAttempted`、`releaseOk`、`releaseOutcome`；`ownerStatus` 为原记录状态。`ok=false` 仅出现在有 `failed` 时（退出 2）；`kept` 原因看 `reasons` 与 `reason`（第一个原因）。

## 与其它文档的关系

- 调度作业的登记与即时清理见 [dispatch.md](dispatch.md)；交接记录与回执见 [handoff.md](handoff.md)；批量 worker 与状态文件见 [batch.md](batch.md)。
- 分支删除、master 保护和三层兜底见 [git-guard.md](git-guard.md)；Orca 字段与“不调用全局 cleanup”的边界见 [platform-notes.md](platform-notes.md)。
