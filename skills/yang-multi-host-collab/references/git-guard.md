# Git 自动化护栏

## 策略（用户已确认的口径）

主开发分支为 **`master`**；默认 `protected_branches = ["master"]`，可在仓外 `$YANG_MULTI_HOST_HOME/config.json` 增加其他名字（匹配时忽略大小写和 `refs/heads/` 前缀）。

| 目标分支 | 动作 | 允许方式 | `guard` 决策 | 退出码 |
|---|---|---|---|---|
| 受保护（master 等） | `commit`、`merge` | 只允许本地操作；不自动推送、不改写历史 | `allow` / `protected_local_only` | 0 |
| 受保护 | `push` | 必须停下，展示待推提交与 diff，用户在当前轮明确确认后用 `--confirm` 执行 | 无 `--confirm`：`stop` / `confirmation_required`；有：`allow` / `confirmed_by_user` | 10 / 0 |
| 受保护 | `force`、`reset`、`delete` | **永不自动**（即使带 `--confirm` 也拒绝） | `deny` / `protected_history_forbidden` | 12 |
| 非保护 | `commit`、`merge`、`push`、`pull`、`create`、`worktree` | 自动允许（仍须遵守敏感文件与工作树规则） | `allow` / `non_protected_auto` | 0 |
| 非保护 | `delete` | 仅允许**自动化创建的分支**或**已证明合并进 master 的分支**；普通未合并分支保留并停下询问 | `--auto-created` 或 `--merged`：`allow` / `non_protected_deletable`；否则 `stop` / `unproven_branch_delete` | 0 / 10 |
| 任意（部署/发布） | `deploy` | 必须停下，展示内容并取得当前轮确认后用 `--confirm` | 无 `--confirm`：`stop` / `confirmation_required`；有：`allow` / `confirmed_by_user` | 10 / 0 |

- `guard` 是只读决策命令：`<script> guard --action <commit|merge|push|pull|create|worktree|delete|force|reset|deploy> --branch <分支> [--confirm] [--auto-created] [--merged]`。
- `--confirm` 仅表示“用户当前轮已明确确认”，**永远不要在未收到用户当轮确认时自行添加**。对于 `deploy` 不需要 `--branch`；其余动作必须有 `--branch`。
- 受保护分支的本地 commit/merge 可以自动，但绝不自动 push、绝不 force/reset/delete。非保护分支可以自动 create/commit/push/worktree/delete（删除限上述条件）。
- 在 `dispatch --execute`、`handoff` 等脚本内部也执行分支规则：需要推 master 或 push 其他保护分支时会要求 `--confirm`（无则退出 10），非保护分支自动推送；`handoff` 分支本身不得是保护分支。脚本不能替代你对其他自定义 git 操作的 guard 判断。

## 面向用户的确认话术（退出码 10）

当 `guard`、`dispatch`（推进受保护分支）、`deploy` 或删除普通分支返回 10 时，先停下并展示：

- 目标分支/环境、要执行的准确命令或动作；
- 待推送/待合并的提交列表与摘要，必要时附 `git diff --stat` 或关键 diff；
- 影响（例如：会影响远端 master、触发部署）；用户本轮明确回复同意后，才在原命令追加 `--confirm` 执行一次。若用户未确认或只对部分内容确认，缩小或继续等待，不要自动确认。
- `deploy*`/上线/发布操作即使没有经过 `guard`，也必须按同一原则停下确认。

## 实测的 Orca Git 细节

- 远端 `orca worktree create --name <name>` 生成的实际分支会被加仓库分支前缀（例如 `refs/heads/<prefix>/<name>`）；不要假设远端分支名等于 `name`，以 `worktree create` 返回的 `branch` 和 `worktree list` 为准。
- `orca worktree rm --environment <env> --worktree path:<abs> --force --json` 在分支未合并时会保留分支并返回 `branchDeleted=false`（或 `branchDeleteOutcome=preserved/skipped`），不会代删。要清理自动化分支，必须核对它属于“自动化创建”或“已证明合并入 master”，然后显式执行：
  ```
  git -C <repo> branch -D <localBranch>
  git push origin --delete <remoteBranch>
  ```
  远端工作树内的分支清理要在远端仓库/工作树确认无未提交内容后执行，或通过脚本的 `Remove-MhRemoteWorktree`（已包含允许条件下的删除）。
- 只对真正由自动化创建的分支传 `--auto-created`；只对已确认合并进 master 的分支传 `--merged`。不要用“反正是临时分支”来猜测。

## 三层兜底（脚本 + hook + 服务端）

1. **脚本护栏**：本技能所有 Git/部署操作（`guard` 决策、`dispatch` 分支解析、`handoff` 分支创建、worktree 清理）先按上表执行；退出 10/12 必须遵守。
2. **本地 pre-push hook**（建议安装，由用户确认后配置）：在仓库 `.git/hooks/pre-push` 中拒绝向 `refs/heads/master` 的 push（除非用户在当轮有明确凭据/一次性开关，具体实现由用户维护）。本技能不会自动改仓库 hooks。
3. **Gitea 服务端分支保护**（强烈建议）：在远端仓库设置 `master` 保护，禁止无人值守的 force push/删除，并要求推送权限。远端 Claude 可能处于 `bypass permissions` 运行，仅靠提示词无法保证不误操作，服务端保护是最终防线；不要为绕过保护而更改仓库设置。

## 其它规则

- 推送/删除/合并只能对明确的目标分支与远端操作：不要 `git push --all`、`git push --mirror`、`git push --force` 到保护分支，不要对未确认的其它分支顺手清理。
- `git status` 有未提交改动时，`dispatch --execute` 会以 `dirty_worktree` 失败；`handoff` 会把允许的改动做成 `handoff/*` 上的 WIP commit。绝不把未跟踪/被忽略（如 `config.toml`、`target/`）的大文件或秘密加入提交。
- 大文件/凭据文件/敏感内容扫描是启发式，不是完整的安全审计；怀疑时停下问用户，宁可不发也不泄露。
- 若在 `guard` 输出中看到 `exitCode=12` / `protected_history_forbidden`，不要试图直接跑等价原始 git 命令绕过。
