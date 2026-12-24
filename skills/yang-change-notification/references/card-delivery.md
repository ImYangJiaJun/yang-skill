# 卡片渲染、投递与状态

先读[技能入口](../SKILL.md)与[内容来源](content-sources.md)。默认 `draft`：只在回复中给出预览和待确认项，不调用发送命令。`send` 仅在本轮明确授权后执行。访问飞书需本机 `lark-cli` 已登录并具备对应权限。

本文命令以 Linux 入口为例：`sh scripts/<name>.linux.sh`。macOS 改用 `sh scripts/<name>.mac.sh`；Windows cmd 改用 `scripts\<name>.cmd`，Windows PowerShell 5.1 改用 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\<name>.ps1`。脚本不依赖 Python；`*.core.sh`、`*.awk`、`lib/` 是共享实现，不直接调用。

## 1. 用脚本渲染，不手写卡片

卡片固定为[变更通知卡片](../assets/change-card.json)（Card 2.0，绿色标题“部署完成通知”、两张统计块、已完成需求、已处理问题、系统访问地址（有则）、部署信息与 AI 代发说明）。先在仓库外私有目录写 payload JSON：

```json
{
  "project_name": "示例项目",
  "deploy_time": "2026-01-05 10:30",
  "deploy_info": "版本 v1.2.0，部署脚本成功，关键检查通过",
  "system_url": "https://example.test/app",
  "scope": "group",
  "completed": [
    {
      "title": "导出订单支持按签收日期筛选",
      "record_id": "rec_demo_1",
      "record_url": "https://example.feishu.cn/base/base_demo?table=tbl_demo&view=vew_demo&record=rec_demo_1"
    }
  ],
  "questions": [
    {
      "text": "跨月订单默认按签收月展示",
      "source": "group",
      "source_name": "示例研发群",
      "message_id": "om_demo_1"
    }
  ]
}
```

- `system_url` 可选，填用户确认的系统访问地址（通常取自私有 profile 的 `system_url`，`pending` 会带回）；必须是 `http://` 或 `https://` 链接，不含账号密码、白空格、Markdown 不安全字符或 `token`/`password`/`passwd`/`secret`/`signature` 查询参数，并会做敏感凭据扫描。合法时用固定 `system_link` markdown 组件渲染为 `系统访问地址：[打开系统](URL)`；缺失或为空时不报错并隐藏该组件。不要从 Base 的 `origin` 推断系统地址。`scope`：`user` 表示私聊、`group` 表示群聊；它决定校验与文案，不决定收件人。
- `completed[].record_id`、`questions[].message_id` 用于追溯，不会展示；可省略但无法对账。
- `completed[].record_url` 可选，仅用于把已完成需求标题渲染为可点击的记录链接：应原样使用 `notify_state pending` 返回的 `record_url`。无法生成时（如电子表格选区链接、manual、缺少 `origin`）直接省略、不报错；提供了非法链接（非 https、非飞书域名、非 `/base/` 路径、缺少或重复 `table`/`record` 参数、含非法字符）会被渲染器拒绝。标题中的 Markdown 特殊字符由渲染器转义。
- `questions[].text` 只写问题本身的脱敏描述，不加“已在本次部署调整/处理/修复/解决”等状态后缀；出现在「已处理的问题」列表里即表示已处理。`questions[].source` 为 `group` 或 `private`；`questions[].source_name` 可选，填具体群名（群聊）或发送人显示名（私聊），来自核实过的会话/联系人信息，不填 `chat_id`/`open_id`、不猜测；缺失或为空时显示 `[群聊]`/`[私聊]`，填写后显示 `[群聊·群名]`/`[私聊·姓名]`（清洗后最多 40 字）。群聊卡片（`scope=group`）默认拒绝 `private` 来源；仅用户明确同意公开某条后，才可设置 `"allow_private_in_group": true`，此时 `source_name` 也会显示，需向用户说明若不愿暴露姓名可先移除 `source_name` 或改发私聊。
- `completed` 与 `questions` 不能同时为空；每类最多渲染 10 条，超出显示“另有 N 项未展示”；单条文本超过 100 字会截断。超过 10 条时只对实际展示并发送的 `record_id` 登记水位。
- 同一个问题不要同时放进 `completed` 和 `questions`：按[内容来源](content-sources.md)第 5 节请用户确认跨来源同题后，只保留在 `completed` 并计入「已完成需求」，统计与摘要按去重后的数量计算。只有单侧内容时另一侧留空，渲染器自动隐藏空的分区标题、内容与对应统计块（不显示 0 或「本次无…」占位），摘要只提及实际存在的内容；两侧都空会被渲染器拒绝。

```bash
# Linux；macOS 用 render_card.mac.sh，Windows 用 render_card.cmd 或 render_card.ps1
sh scripts/render_card.linux.sh --input ./payload.json --output ./card.json
```

脚本不依赖 Python/第三方运行时（Windows PowerShell 5.1/cmd 或 POSIX sh+awk），执行：必填与未知字段检查、文本清洗（控制字符、`<at>` 提及、空白折叠）、记录链接与系统访问地址校验、疑似密钥/令牌扫描、占位符完整替换且无残留、`schema` 必须是字符串 `"2.0"`、`element_id` 唯一且合法、元素数 ≤200、卡片紧凑 JSON ≤30KB、禁止 `lark_md` 标签；除固定模板的 `completed_items`（转义后的已完成标题与校验过的记录链接）和 `system_link`（校验过的系统访问地址）两个 markdown 组件外，其余动态文本仅进入 `plain_text`。失败时退出码为 2 且不写出卡片。输出摘要包含 `content_hash`（卡片规范 JSON 的 SHA-256），用于幂等与对账；失败就修正 payload，不绕过脚本手改卡片。

实发前按本机 `lark-im` 的 `references/card/lark-im-card-create.md` 工作流与 P0–P7 自检核对最终卡片（固定模板只替换内容，不增删组件）。不自动降级到 Card 1.0 或纯文本：2.0 渲染或发送失败时停下报告，只有用户明确同意降级后才另行处理。

## 2. 发送对象与授权

- 每次只执行本轮明确授权的动作。私聊与指定群聊分别授权，不能因“发通知”就同时发，也不能把私聊授权用于群聊。发送前必须用 AskUserQuestion 询问目标，**每次都要问**；把 `notify_state targets` 返回的最近对象放在首位，并提供“其他私聊/其他群聊”选项。
- 目标解析：私聊用 `lark-cli contact +search-user --query "<姓名>" --has-chatted --as user` 核实唯一 `open_id`；群用 `lark-cli im +chat-search --query "<群名>" --format json --as user` 核实 `chat_id`，结合成员或描述确认不是同名群。重名、候选不全或对象不符时暂停该目标，向用户索取唯一依据；其他已核实目标可独立继续。不自动建群、不猜 ID、不改用机器人身份。
- 只有本轮目标与内容都确认后才进入下面的投递；未授权时停在脱敏预览并列出尚缺的授权。

## 3. 幂等键、预演、发送与回读

沿用 `yang-business-clarification` 的投递安全原则（本技能使用自己的状态记录，不共享其批次清单）。所有临时文件放仓库外私有目录，并以该目录为工作目录、CLI 文件参数用相对路径。

```bash
# 1. 用卡片 content_hash 生成稳定键，并检查是否已有同内容+同目标记录（平台入口见文首）
sh scripts/notify_state.linux.sh key --project "$project" --content-hash "$content_hash" --target-type user --target-id "$open_id"
sh scripts/notify_state.linux.sh check-duplicate --project "$project" --content-hash "$content_hash" --target-type user --target-id "$open_id"
# 2. 预演，核对身份、收件人、卡片类型与内容
lark-cli im +messages-send --user-id "$open_id" --msg-type interactive --content "@./card.json" --idempotency-key "$key" --as user --dry-run
# 3. 预演一致后再执行一次
lark-cli im +messages-send --user-id "$open_id" --msg-type interactive --content "@./card.json" --idempotency-key "$key" --as user
# 4. 按实际会话回读
lark-cli im +chat-messages-list --chat-id "$chat_id" --order desc --page-size 20 --format json --as user
```

群聊把 `--user-id "$open_id"` 换成 `--chat-id "$chat_id"`，`--target-type` 改为 `group`。`--content` 支持 `@文件` 读取卡片 JSON，避免 PowerShell 引号破坏长 JSON；`--idempotency-key` 最多 50 字符（脚本生成 24 字符，同一键在 CLI 1 小时内只发一次）。

状态流（全部通过 `notify_state` 的当前平台入口记录，先登记后发送）：

1. `check-duplicate` 若有 `sent`：已有成功回执，禁止重发；若有 `pending` 或 `unknown` 也先核对，不发送。
2. 发送前 `record --status pending`，带上目标、键、`content_hash`、本次涉及的 `--record-ids` 和 `--question-keys`。
3. 发送返回 `ok == true` 且有 `message_id` 后执行 `record --status sent --message-id ... --chat-id ... --target-label ...`。只有 `sent` 才把 `record_ids` 写入已通知水位并更新 `last_notified_at` 与 `last_targets`；回读用于核对目标会话、发送者、消息 ID 与内容，**回读不等于已读**。
4. 结果不明（超时、无回执、CLI 未确认）登记 `unknown`：保留键，先按目标会话和时间范围查证；查到证据再补记 `sent`，查不到或仍在延迟就保持 `unknown` 并向用户报告，**不换新键盲重试**。同一内容与目标已有 `pending`/`unknown`/`sent` 时，脚本拒绝用新键登记。
5. 明确未发送才登记 `failed`。只有明确失败、本轮授权仍有效、内容未变且在 CLI 一小时防重窗口内，才用**同一个键**重试一次；超窗或仍失败就停止，不降级、不改渠道。遗留的 `pending` 先核对实际会话；确认未发送才用同键登记 `failed` 后再按此规则处理。
6. 遇到 `confirmation_required` 或退出码 10：展示将执行的动作、对象与影响，等待用户明确确认，不自动加 `--yes`。权限不足时不切换身份；JSON 成功看 `ok == true` 与实际返回字段，不仅看顶层状态。

## 4. 更正与清理

- 已发送卡片需要更正时，先取得用户对该更正的明确授权；优先按本机 `lark-im` 的 `im messages patch` 能力更新原卡片（消息发送后 14 天内、内容 ≤30KB、新内容仍需渲染校验），并登记到私有状态；不删除或撤回消息，除非用户单独明确授权。不能更新时，重新渲染得到新的 `content_hash`，说明需再次确认后发送。
- 清理本次生成的临时 payload、卡片 JSON 与消息查询文件；只保留 `notify_state` 的私有状态（默认 `%LOCALAPPDATA%\yang-skill\change-notification\state.json`，POSIX 为 `$XDG_STATE_HOME/yang-skill/change-notification/state.json`，可用 `YANG_CHANGE_NOTIFICATION_HOME` 覆盖）。不删除用户提供的源文件或需求表。

## 5. 部署提醒 hook（Claude Code 插件）

- 插件根目录 `hooks/hooks.json` 注册 `PostToolUse`（matcher `Bash|PowerShell`，超时 15 秒），调用跨平台分发入口 `skills/yang-change-notification/scripts/deploy_notify_hook.sh`：Windows（Git Bash）转给 `deploy_notify_hook.ps1`，macOS 转给 `deploy_notify_hook.mac.sh`，Linux 转给 `deploy_notify_hook.linux.sh`；也可直接调用对应平台的 `deploy_notify_hook.cmd` / `.ps1` / `.mac.sh` / `.linux.sh`。脚本读取 stdin JSON，匹配时只输出 `hookSpecificOutput.additionalContext`，提醒 Claude 使用本技能先出 `draft` 并用 AskUserQuestion 询问是否发送与目标；hook 自身不发送、不写水位、不改需求表，出错也始终退出 0 且静默。
- 触发条件：命令确实执行了 `deploy*.ps1` 或 `deploy*.sh`（支持路径、`&` 调用以及 `&&`/`;` 链式命令中的执行），且不是 `-WhatIf`/`--dry-run`、不是只读命令（`cat`/`Get-Content`/`grep`/`git` 等）、不是 `run_in_background`、输出中没有明确的失败标记。同一 `session_id + prompt_id` 只提醒一次（标记在私有目录，可用 `YANG_CHANGE_NOTIFICATION_HOOK_STATE` 覆盖）。目前只匹配 `deploy*.(ps1|sh)` 脚本形式，不匹配其它命令。
- 限制：插件 hook 仅 Claude Code 支持；只有部署由 Claude 会话中的 Bash/PowerShell 工具执行时才可能触发，CI、手工终端、后台启动、脚本名不是 `deploy*` 或经其它封装启动的部署不会提醒；退出码与失败标记检查是尽力而为，可能漏报或误报。hook 不能自己弹出询问，只能在下一轮提示 Claude 询问。同步脚本只分发 skills、不包含插件 hook；已安装插件目录若是副本，需要更新插件副本（重装或刷新插件）并重启 Claude Code 后 hook 才生效。
